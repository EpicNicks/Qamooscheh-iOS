import Combine
import Foundation
import QModel
import QNetwork

/// Runs one job's download. The coordinator's seam: `CourseDownloaderRunner` in the app, a fake in tests.
public protocol CourseDownloadRunning: Sendable {
    /// Whether the version is on the device as the job's plan asks, so there is nothing to fetch.
    func isDownloaded(_ job: CourseDownloadJob) async -> Bool
    /// What the job will fetch, for the progress shown outside the app; nil when it can't be told.
    func size(_ job: CourseDownloadJob) async -> DownloadSize?
    /// Downloads the job's base and its plan. Resumable: files already on the device are kept.
    func run(_ job: CourseDownloadJob, onProgress: @escaping @Sendable (DownloadProgress) -> Void) async throws
    /// The learner cancelled `courseCode`: its transfers that go on without the run (a background session) stop too.
    /// Other courses' transfers go on.
    func cancelTransfers(courseCode: String)
}

extension CourseDownloadRunning {
    public func cancelTransfers(courseCode: String) {}
}

/// Runs jobs with a `CourseDownloader`, whose `ContentFetcher` decides how files are fetched.
public struct CourseDownloaderRunner: CourseDownloadRunning {
    private let downloader: CourseDownloader
    private let sizer: (@Sendable (CourseDownloadJob) async -> DownloadSize?)?

    public init(downloader: CourseDownloader, sizer: (@Sendable (CourseDownloadJob) async -> DownloadSize?)? = nil) {
        self.downloader = downloader
        self.sizer = sizer
    }

    public func isDownloaded(_ job: CourseDownloadJob) async -> Bool {
        guard downloader.isComplete(courseCode: job.courseCode, version: job.version, manifestSha256: job.manifestSha256),
              let manifest = try? await downloader.manifest(
                courseCode: job.courseCode, version: job.version, manifestSha256: job.manifestSha256) else { return false }
        let selection = job.plan.selection(unitIds: manifest.units.map { $0.id })
        return downloader.appliedSelection(courseCode: job.courseCode, version: job.version) == selection
    }

    public func size(_ job: CourseDownloadJob) async -> DownloadSize? {
        guard let sizer else { return nil }
        return await sizer(job)
    }

    public func cancelTransfers(courseCode: String) {
        downloader.cancelTransfers(courseCode: courseCode)
    }

    public func run(_ job: CourseDownloadJob, onProgress: @escaping @Sendable (DownloadProgress) -> Void) async throws {
        let manifest = try await downloader.manifest(
            courseCode: job.courseCode, version: job.version, manifestSha256: job.manifestSha256)
        let selection = job.plan.selection(unitIds: manifest.units.map { $0.id })
        // Only a version that may be in use is pruned: an update still coming in leaves every file where it is, so
        // nothing the version in use plays is removed meanwhile.
        if downloader.isUsable(courseCode: job.courseCode, version: job.version, manifestSha256: job.manifestSha256),
           let old = downloader.appliedSelection(courseCode: job.courseCode, version: job.version), old != selection {
            // Units that left the window: their lessons and the recordings nothing in the window still plays.
            _ = try? await downloader.prune(
                courseCode: job.courseCode, version: job.version, manifestSha256: job.manifestSha256, from: old, to: selection)
        }
        try await downloader.download(
            courseCode: job.courseCode, version: job.version, manifestSha256: job.manifestSha256,
            selection: selection, currentUnitId: job.plan.currentUnitKey, onProgress: onProgress)
    }
}

/// A course download that failed in a way that won't fix itself (`CourseDownloadCoordinator.download`).
public struct CourseDownloadFailedError: Error, Equatable, Sendable {
    public init() {}
}

/// A course's download as the app shows it.
public struct CourseDownloadStatus: Equatable, Sendable {
    public var course: CourseRef
    public var kind: CourseDownloadKind
    public var state: CourseDownloadState
    /// Files done of those known so far; nil before the first run starts.
    public var progress: DownloadProgress?
    /// The size of what the run fetches, once known.
    public var size: DownloadSize?

    public init(
        course: CourseRef, kind: CourseDownloadKind, state: CourseDownloadState,
        progress: DownloadProgress? = nil, size: DownloadSize? = nil
    ) {
        self.course = course
        self.kind = kind
        self.state = state
        self.progress = progress
        self.size = size
    }
}

/// Keeps course downloads going for the whole app, not one screen (Android `ContentRepository` and
/// `CourseDownloadWorker`): one job per course, kept in a `CourseDownloadJobStore` until it completes so a download
/// cut off or cancelled resumes on the next launch. A run that fails in a way worth retrying waits out WorkManager's
/// backoff (30 s, doubling, at most 5 hours); one that won't fix itself fails until asked again. A job waits for a
/// connection (Wi-Fi for an update nobody agreed to). Progress is published at most once a second.
@MainActor
public final class CourseDownloadCoordinator: ObservableObject {
    /// The shortest gap between two progress updates (Android's notification).
    public static let progressInterval: TimeInterval = 1
    /// How long a run waits for its size before going on without it.
    public static let sizeTimeout: TimeInterval = 10

    /// Each course's download, by course code.
    @Published public private(set) var statuses: [String: CourseDownloadStatus] = [:]

    private let runner: CourseDownloadRunning
    private let jobs: CourseDownloadJobStore
    private let choices: DownloadChoiceStore
    private let network: @Sendable () -> NetworkKind
    private let now: @Sendable () -> TimeInterval
    private let sleep: @Sendable (TimeInterval) async throws -> Void
    private var runs: [String: Run] = [:]

    /// One job in memory: its task, and how many of its runs have failed (WorkManager's run attempt count).
    private final class Run: @unchecked Sendable {
        let job: CourseDownloadJob
        var task: Task<Void, Never>?
        var attempts = 0
        var running = false
        var shownAt: TimeInterval?
        var latestAt: TimeInterval = -.infinity

        init(job: CourseDownloadJob) {
            self.job = job
        }
    }

    public init(
        runner: CourseDownloadRunning,
        jobs: CourseDownloadJobStore,
        choices: DownloadChoiceStore,
        network: @escaping @Sendable () -> NetworkKind,
        now: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { seconds in
            try await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
        }
    ) {
        self.runner = runner
        self.jobs = jobs
        self.choices = choices
        self.network = network
        self.now = now
        self.sleep = sleep
    }

    // MARK: Reading

    /// `course`'s download, if it is this version's.
    public func status(of course: CourseRef) -> CourseDownloadStatus? {
        guard let status = statuses[course.code], status.course == course else { return nil }
        return status
    }

    public func state(of course: CourseRef) -> CourseDownloadState? {
        status(of: course)?.state
    }

    /// The job kept for `courseCode`, if any.
    public func job(courseCode: String) -> CourseDownloadJob? {
        jobs.jobs().first { $0.courseCode == courseCode }
    }

    // MARK: Asking

    /// Makes sure `course` is (being) downloaded under the saved choice around `currentUnitKey`. A job already running
    /// or waiting for the same version and plan carries on; another version of the course is cancelled and replaced; a
    /// cancelled one stays cancelled until the next launch or `resume`, unless `resumingCancelled` (the learner asked
    /// for it, as Download on the update prompt).
    public func enqueue(
        _ course: CourseRef, kind: CourseDownloadKind, currentUnitKey: String?, unmeteredOnly: Bool = false,
        resumingCancelled: Bool = false
    ) {
        let plan = CourseDownloadPlan(choice: choices.choice(courseCode: course.code), currentUnitKey: currentUnitKey)
        let job = CourseDownloadJob(course: course, plan: plan, kind: kind, unmeteredOnly: unmeteredOnly)
        if !resumingCancelled, let kept = self.job(courseCode: course.code), kept.course == course, kept.cancelled {
            publish(job, .cancelled)
            return
        }
        if let run = runs[course.code], run.job.sameWork(as: job) { return }
        start(job)
    }

    /// A newer version the learner hasn't agreed to: shown with Download until they do (`enqueue` it then).
    /// A cancelled download of that version stays cancelled (its kept job resumes on the next launch).
    public func awaitApproval(_ course: CourseRef) {
        if let run = runs[course.code], run.job.course == course { return }
        if let kept = self.job(courseCode: course.code), kept.course == course, kept.cancelled {
            publish(kept, .cancelled)
            return
        }
        statuses[course.code] = CourseDownloadStatus(course: course, kind: .update, state: .awaitingApproval(course))
    }

    /// Stops `course`'s download until the learner asks again or next opens the app. Files already fetched are kept.
    public func cancel(_ course: CourseRef) {
        guard var job = self.job(courseCode: course.code), job.course == course else { return }
        // Marked first, so the cancelled run is never read as a failure.
        job.cancelled = true
        jobs.save(job)
        if let run = runs.removeValue(forKey: course.code) { run.task?.cancel() }
        // This course's transfers on the background session stop too; the kept job resumes them on the next launch.
        runner.cancelTransfers(courseCode: course.code)
        publish(job, .cancelled)
    }

    /// The learner asked for `course` again after cancelling it.
    public func resume(_ course: CourseRef) {
        guard var job = self.job(courseCode: course.code), job.course == course, job.cancelled else { return }
        job.cancelled = false
        start(job)
    }

    /// "Try now" or "Try again": a download waiting out its retry delay, or one that failed, starts over at once.
    /// Nil for every course.
    public func tryNow(_ course: CourseRef? = nil) {
        for job in jobs.jobs() where !job.cancelled && (course == nil || job.course == course) {
            if let run = runs[job.courseCode] {
                let waitingToRetry = run.attempts > 0 && !run.running
                guard waitingToRetry else { continue }
            } else if statuses[job.courseCode]?.state != .failed {
                continue
            }
            start(job)
        }
    }

    /// The app was opened afresh: every kept job runs again, without its retry delay, cancelled ones included. A job
    /// cut off when the app was killed picks up where it was.
    public func resumeIfNeeded() {
        for var job in jobs.jobs() {
            if let run = runs[job.courseCode], run.running, !job.cancelled { continue }
            job.cancelled = false
            start(job)
        }
    }

    /// The network changed: jobs waiting for a connection start. A run under way that lost its connection shows as
    /// waiting (offline) until it is back: a background session waits for the connection where Android's worker fails
    /// and waits.
    public func networkChanged() {
        let offline = network() == .offline
        for run in Array(runs.values) {
            if run.task == nil {
                launch(run)
            } else if run.running {
                let status = statuses[run.job.courseCode]
                if offline {
                    publish(run.job, .waiting(offline: true))
                } else if status?.state == .waiting(offline: true) {
                    let progress = status?.progress ?? DownloadProgress(done: 0, discovered: 0)
                    publish(run.job, .downloading(done: progress.done, total: progress.discovered))
                }
            } else if run.attempts > 0 {
                publish(run.job, .waiting(offline: offline))
            }
        }
    }

    /// Downloads `course` (as `enqueue` does) and returns once it is on the device. Throws when it fails, is cancelled,
    /// or is replaced by another version of the course; waiting for a connection or a retry just waits.
    public func download(_ course: CourseRef, kind: CourseDownloadKind, currentUnitKey: String?) async throws {
        enqueue(course, kind: kind, currentUnitKey: currentUnitKey)
        for await all in $statuses.values {
            try Task.checkCancellation()
            guard let status = all[course.code], status.course == course else { throw CancellationError() }
            switch status.state {
            case .complete: return
            case .failed: throw CourseDownloadFailedError()
            case .cancelled: throw CancellationError()
            default: continue
            }
        }
        throw CancellationError()
    }

    /// A download that finished, yet the version still can't be opened on the device: it is shown as failed and kept,
    /// so Try again (or the next launch) starts it over. An update nobody agreed to keeps to Wi-Fi (`unmeteredOnly`).
    public func markFailed(_ course: CourseRef, kind: CourseDownloadKind, currentUnitKey: String?, unmeteredOnly: Bool = false) {
        if let run = runs.removeValue(forKey: course.code) { run.task?.cancel() }
        let plan = CourseDownloadPlan(choice: choices.choice(courseCode: course.code), currentUnitKey: currentUnitKey)
        let job = CourseDownloadJob(course: course, plan: plan, kind: kind, unmeteredOnly: unmeteredOnly)
        jobs.save(job)
        publish(job, .failed)
    }

    /// The app has moved onto `course`: its finished download, or the offer to download it, is no longer shown.
    public func finished(_ course: CourseRef) {
        guard let status = statuses[course.code], status.course == course,
              status.state == .complete || status.state == .awaitingApproval(course) else { return }
        statuses[course.code] = nil
    }

    // MARK: Running

    private func start(_ job: CourseDownloadJob) {
        if let old = runs.removeValue(forKey: job.courseCode) { old.task?.cancel() }
        jobs.save(job)
        let run = Run(job: job)
        runs[job.courseCode] = run
        var status = CourseDownloadStatus(course: job.course, kind: job.kind, state: .queued)
        if let old = statuses[job.courseCode], old.course == job.course { status.size = old.size }
        statuses[job.courseCode] = status
        launch(run)
    }

    private func networkAllows(_ job: CourseDownloadJob) -> Bool {
        switch network() {
        case .offline: return false
        case .unmetered: return true
        case .metered, .unknown: return !job.unmeteredOnly
        }
    }

    /// Starts `run`'s task, or leaves it waiting for a network that allows it.
    private func launch(_ run: Run) {
        guard run.task == nil, isCurrent(run) else { return }
        guard networkAllows(run.job) else {
            let offline = network() == .offline
            publish(run.job, offline ? .waiting(offline: true) : (run.attempts > 0 ? .waiting(offline: false) : .queued))
            return
        }
        run.task = Task { @MainActor [weak self] in
            await self?.execute(run)
        }
    }

    private func isCurrent(_ run: Run) -> Bool {
        runs[run.job.courseCode] === run
    }

    private func execute(_ run: Run) async {
        let job = run.job
        if await runner.isDownloaded(job) {
            guard isCurrent(run) else { return }
            done(run)
            return
        }
        while isCurrent(run), !Task.isCancelled {
            guard networkAllows(job) else {
                run.task = nil
                launch(run)
                return
            }
            run.running = true
            run.shownAt = nil
            run.latestAt = -.infinity
            publish(job, .downloading(done: 0, total: 0), progress: DownloadProgress(done: 0, discovered: 0))
            if let size = await sized(job), isCurrent(run) { statuses[job.courseCode]?.size = size }
            do {
                let clock = now
                try await runner.run(job) { [weak self] progress in
                    let at = clock()
                    Task { @MainActor [weak self] in self?.progressed(progress, at: at, run: run) }
                }
                guard isCurrent(run), !Task.isCancelled else { return }
                done(run)
                return
            } catch {
                run.running = false
                guard isCurrent(run), !Task.isCancelled, !(error is CancellationError) else { return }
                switch CourseDownloadRetry.outcome(of: error) {
                case .fail:
                    // The job is kept: the next launch, or Try again, starts it over.
                    runs[job.courseCode] = nil
                    publish(job, .failed)
                    return
                case .retry:
                    run.attempts += 1
                    publish(job, .waiting(offline: network() == .offline))
                    do {
                        try await sleep(CourseDownloadRetry.delay(attempt: run.attempts))
                    } catch {
                        return
                    }
                }
            }
        }
    }

    private func sized(_ job: CourseDownloadJob) async -> DownloadSize? {
        let runner = self.runner
        let timeout = Self.sizeTimeout
        return await withTaskGroup(of: DownloadSize?.self) { group in
            group.addTask { await runner.size(job) }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    private func done(_ run: Run) {
        run.running = false
        runs[run.job.courseCode] = nil
        jobs.remove(courseCode: run.job.courseCode)
        let last = statuses[run.job.courseCode]?.progress
        publish(run.job, .complete, progress: last)
    }

    private func progressed(_ progress: DownloadProgress, at time: TimeInterval, run: Run) {
        guard isCurrent(run), run.running, time >= run.latestAt else { return }
        run.latestAt = time
        if let shown = run.shownAt, time - shown < Self.progressInterval { return }
        run.shownAt = time
        publish(run.job, .downloading(done: progress.done, total: progress.discovered), progress: progress)
    }

    private func publish(_ job: CourseDownloadJob, _ state: CourseDownloadState, progress: DownloadProgress? = nil) {
        var status = statuses[job.courseCode].flatMap { $0.course == job.course ? $0 : nil }
            ?? CourseDownloadStatus(course: job.course, kind: job.kind, state: state)
        status.kind = job.kind
        status.state = state
        if let progress { status.progress = progress }
        statuses[job.courseCode] = status
    }
}

extension CourseDownloadCoordinator {
    /// The app's coordinator: files on the background session `transfers`, jobs and choices in UserDefaults, the
    /// system's connection.
    public static func background(
        transfers: BackgroundContentDownloads = .shared, cdnBaseURL: URL = ContentCdn.defaultBaseURL
    ) -> CourseDownloadCoordinator {
        let downloader = CourseDownloader(
            cdn: CdnClient(baseURL: cdnBaseURL), store: BackgroundContentDownloads.appContentStore(),
            fetcher: URLSessionContentFetcher(), files: transfers)
        #if canImport(Network)
        let network: @Sendable () -> NetworkKind = { SystemNetworkCost.shared.current() }
        #else
        let network: @Sendable () -> NetworkKind = { .unknown }
        #endif
        return CourseDownloadCoordinator(
            runner: CourseDownloaderRunner(downloader: downloader),
            jobs: UserDefaultsCourseDownloadJobStore(), choices: UserDefaultsDownloadChoiceStore(), network: network)
    }
}
