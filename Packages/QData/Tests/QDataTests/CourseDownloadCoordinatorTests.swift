import Combine
import XCTest
import QModel
import QNetwork
@testable import QData

/// Opens once; waiting on it can be cancelled.
private final class CoordinatorGate: @unchecked Sendable {
    private let lock = NSLock()
    private var opened = false

    var isOpen: Bool {
        lock.lock()
        defer { lock.unlock() }
        return opened
    }

    func open() {
        lock.lock()
        opened = true
        lock.unlock()
    }

    func wait() async throws {
        while !isOpen { try await Task.sleep(nanoseconds: 1_000_000) }
    }
}

private final class Box<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: T

    init(_ value: T) {
        stored = value
    }

    var value: T {
        get {
            lock.lock()
            defer { lock.unlock() }
            return stored
        }
        set {
            lock.lock()
            stored = newValue
            lock.unlock()
        }
    }
}

private typealias Step = @Sendable (CourseDownloadJob, @escaping @Sendable (DownloadProgress) -> Void) async throws -> Void

/// Runs scripted steps, one per run; a run past the script succeeds at once.
private final class FakeRunner: CourseDownloadRunning, @unchecked Sendable {
    private let lock = NSLock()
    private var steps: [Step]
    private var ran: [CourseDownloadJob] = []
    let downloaded = Box(false)
    let cancelledTransfers = Box<[String]>([])

    init(_ steps: [Step] = []) {
        self.steps = steps
    }

    var calls: Int { jobs.count }

    var jobs: [CourseDownloadJob] {
        lock.lock()
        defer { lock.unlock() }
        return ran
    }

    func isDownloaded(_ job: CourseDownloadJob) async -> Bool { downloaded.value }

    func cancelTransfers(courseCode: String) {
        cancelledTransfers.value.append(courseCode)
    }

    func size(_ job: CourseDownloadJob) async -> DownloadSize? { DownloadSize(bytes: 1_000, approximate: true) }

    func run(_ job: CourseDownloadJob, onProgress: @escaping @Sendable (DownloadProgress) -> Void) async throws {
        lock.lock()
        let index = ran.count
        ran.append(job)
        let step = index < steps.count ? steps[index] : nil
        lock.unlock()
        try await step?(job, onProgress)
    }
}

private func fails(_ error: Error) -> Step {
    { _, _ in throw error }
}

private func blocks(_ gate: CoordinatorGate) -> Step {
    { _, _ in try await gate.wait() }
}

final class CourseDownloadCoordinatorTests: XCTestCase {
    private let course = CourseRef(code: "fa", version: 3, manifestSha256: String(repeating: "0", count: 64))

    @MainActor
    private func coordinator(
        _ runner: FakeRunner,
        jobs: CourseDownloadJobStore = InMemoryCourseDownloadJobStore(),
        choices: DownloadChoiceStore = InMemoryDownloadChoiceStore(),
        network: Box<NetworkKind> = Box(.unmetered),
        clock: Box<TimeInterval> = Box(0),
        sleeps: Recorder<TimeInterval> = Recorder(),
        sleepGate: CoordinatorGate? = nil
    ) -> CourseDownloadCoordinator {
        CourseDownloadCoordinator(
            runner: runner, jobs: jobs, choices: choices,
            network: { network.value },
            now: { clock.value },
            sleep: { seconds in
                sleeps.add(seconds)
                if let sleepGate { try await sleepGate.wait() }
            })
    }

    @MainActor
    private func waitUntil(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        let deadline = Date().addingTimeInterval(5)
        while !condition() && Date() < deadline {
            try? await Task.sleep(nanoseconds: 2_000_000)
        }
        XCTAssertTrue(condition(), "timed out", file: file, line: line)
    }

    /// Lets queued main-actor work run, for checks that nothing happened.
    @MainActor
    private func settle() async {
        for _ in 0..<20 { try? await Task.sleep(nanoseconds: 1_000_000) }
    }

    // MARK: State transitions

    @MainActor
    func testADownloadGoesQueuedDownloadingComplete() async {
        let gate = CoordinatorGate()
        let runner = FakeRunner([{ _, progress in
            progress(DownloadProgress(done: 0, discovered: 5))
            try await gate.wait()
        }])
        let jobs = InMemoryCourseDownloadJobStore()
        let downloads = coordinator(runner, jobs: jobs)

        downloads.enqueue(course, kind: .first, currentUnitKey: "u1")
        XCTAssertEqual(downloads.state(of: course), .queued)
        XCTAssertEqual(downloads.status(of: course)?.kind, .first)
        await waitUntil { downloads.state(of: course) == .downloading(done: 0, total: 5) }
        XCTAssertEqual(downloads.status(of: course)?.size, DownloadSize(bytes: 1_000, approximate: true))
        XCTAssertEqual(jobs.jobs().map { $0.course }, [course])

        gate.open()
        await waitUntil { downloads.state(of: course) == .complete }
        XCTAssertEqual(jobs.jobs(), [], "a finished download leaves no job behind")

        downloads.finished(course)
        XCTAssertNil(downloads.status(of: course))
    }

    @MainActor
    func testAVersionAlreadyOnTheDeviceAsPlannedIsNotFetched() async {
        let runner = FakeRunner()
        runner.downloaded.value = true
        let downloads = coordinator(runner)
        downloads.enqueue(course, kind: .first, currentUnitKey: nil)
        await waitUntil { downloads.state(of: course) == .complete }
        XCTAssertEqual(runner.calls, 0)
    }

    @MainActor
    func testTheJobKeepsTheSavedDownloadChoice() async {
        let choice = OfflineDownloadChoice(text: .wholeCourse, audio: .currentUnit, voices: ["v1"])
        let runner = FakeRunner()
        let downloads = coordinator(runner, choices: InMemoryDownloadChoiceStore(["fa": choice]))
        downloads.enqueue(course, kind: .update, currentUnitKey: "u2")
        await waitUntil { downloads.state(of: course) == .complete }
        XCTAssertEqual(runner.jobs.first?.plan, CourseDownloadPlan(choice: choice, currentUnitKey: "u2"))
        XCTAssertEqual(runner.jobs.first?.kind, .update)
    }

    @MainActor
    func testANetworkErrorWaitsOutTheBackoffThenRetries() async {
        let sleepGate = CoordinatorGate()
        let sleeps = Recorder<TimeInterval>()
        let runner = FakeRunner([fails(URLError(.networkConnectionLost))])
        let downloads = coordinator(runner, sleeps: sleeps, sleepGate: sleepGate)

        downloads.enqueue(course, kind: .first, currentUnitKey: nil)
        await waitUntil { downloads.state(of: course) == .waiting(offline: false) }
        XCTAssertEqual(downloads.state(of: course)?.action, .tryNow)
        XCTAssertEqual(sleeps.all, [30])

        sleepGate.open()
        await waitUntil { downloads.state(of: course) == .complete }
        XCTAssertEqual(runner.calls, 2)
    }

    @MainActor
    func testServerErrorsBackOffExponentially() async {
        let sleeps = Recorder<TimeInterval>()
        let runner = FakeRunner([fails(CdnFetchError(url: "u", status: 503)), fails(CdnFetchError(url: "u", status: 500))])
        let downloads = coordinator(runner, sleeps: sleeps)
        downloads.enqueue(course, kind: .first, currentUnitKey: nil)
        await waitUntil { downloads.state(of: course) == .complete }
        XCTAssertEqual(sleeps.all, [30, 60])
        XCTAssertEqual(runner.calls, 3)
    }

    @MainActor
    func testA404FailsForGoodUntilTriedAgain() async {
        let sleeps = Recorder<TimeInterval>()
        let runner = FakeRunner([fails(CdnFetchError(url: "u", status: 404))])
        let jobs = InMemoryCourseDownloadJobStore()
        let downloads = coordinator(runner, jobs: jobs, sleeps: sleeps)

        downloads.enqueue(course, kind: .first, currentUnitKey: nil)
        await waitUntil { downloads.state(of: course) == .failed }
        XCTAssertEqual(downloads.state(of: course)?.action, .tryAgain)
        XCTAssertEqual(sleeps.all, [])
        await settle()
        XCTAssertEqual(runner.calls, 1)
        XCTAssertEqual(jobs.jobs().count, 1, "kept, so the next launch tries again")

        downloads.tryNow()
        await waitUntil { downloads.state(of: course) == .complete }
        XCTAssertEqual(runner.calls, 2)
    }

    @MainActor
    func testUnreadableContentFailsForGood() async {
        let decode = DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "not a unit"))
        let runner = FakeRunner([fails(decode)])
        let downloads = coordinator(runner)
        downloads.enqueue(course, kind: .first, currentUnitKey: nil)
        await waitUntil { downloads.state(of: course) == .failed }
        await settle()
        XCTAssertEqual(runner.calls, 1)
    }

    @MainActor
    func testTryNowStartsAWaitingDownloadWithoutItsDelay() async {
        let sleepGate = CoordinatorGate()
        let runner = FakeRunner([fails(URLError(.timedOut))])
        let downloads = coordinator(runner, sleepGate: sleepGate)
        downloads.enqueue(course, kind: .first, currentUnitKey: nil)
        await waitUntil { downloads.state(of: course) == .waiting(offline: false) }

        downloads.tryNow(course)
        await waitUntil { downloads.state(of: course) == .complete }
        XCTAssertFalse(sleepGate.isOpen)
        XCTAssertEqual(runner.calls, 2)
    }

    @MainActor
    func testOfflineItWaitsForAConnection() async {
        let network = Box<NetworkKind>(.offline)
        let runner = FakeRunner()
        let downloads = coordinator(runner, network: network)
        downloads.enqueue(course, kind: .first, currentUnitKey: nil)
        XCTAssertEqual(downloads.state(of: course), .waiting(offline: true))
        XCTAssertEqual(downloads.state(of: course)?.action, .tryNow)

        downloads.tryNow()
        await settle()
        XCTAssertEqual(runner.calls, 0)

        network.value = .metered
        downloads.networkChanged()
        await waitUntil { downloads.state(of: course) == .complete }
        XCTAssertEqual(runner.calls, 1)
    }

    @MainActor
    func testAnUpdateNobodyAgreedToWaitsForWiFi() async {
        let network = Box<NetworkKind>(.metered)
        let runner = FakeRunner()
        let downloads = coordinator(runner, network: network)
        downloads.enqueue(course, kind: .update, currentUnitKey: nil, unmeteredOnly: true)
        await settle()
        XCTAssertEqual(downloads.state(of: course), .queued)
        XCTAssertEqual(runner.calls, 0)

        network.value = .unmetered
        downloads.networkChanged()
        await waitUntil { downloads.state(of: course) == .complete }
    }

    @MainActor
    func testTheSameDownloadCarriesOnAndANewPlanStartsOver() async {
        let gate = CoordinatorGate()
        let runner = FakeRunner([blocks(gate), blocks(gate)])
        let downloads = coordinator(runner)
        downloads.enqueue(course, kind: .first, currentUnitKey: "u1")
        await waitUntil { runner.calls == 1 }
        downloads.enqueue(course, kind: .first, currentUnitKey: "u1")
        await settle()
        XCTAssertEqual(runner.calls, 1)

        downloads.enqueue(course, kind: .first, currentUnitKey: "u2")
        await waitUntil { runner.calls == 2 }
        XCTAssertEqual(runner.jobs.last?.plan.currentUnitKey, "u2")
        gate.open()
        await waitUntil { downloads.state(of: course) == .complete }
    }

    @MainActor
    func testANewVersionReplacesTheCoursesOlderDownload() async {
        let gate = CoordinatorGate()
        let runner = FakeRunner([blocks(gate)])
        let jobs = InMemoryCourseDownloadJobStore()
        let downloads = coordinator(runner, jobs: jobs)
        downloads.enqueue(course, kind: .first, currentUnitKey: nil)
        await waitUntil { runner.calls == 1 }

        var next = course
        next.version = 4
        downloads.enqueue(next, kind: .update, currentUnitKey: nil)
        await waitUntil { downloads.state(of: next) == .complete }
        XCTAssertNil(downloads.status(of: course))
        XCTAssertEqual(jobs.jobs(), [])
    }

    // MARK: Progress

    @MainActor
    func testProgressIsShownAtMostOnceASecond() async {
        let clock = Box<TimeInterval>(0)
        let gate = CoordinatorGate()
        let runner = FakeRunner([{ _, progress in
            clock.value = 0
            progress(DownloadProgress(done: 1, discovered: 10))
            clock.value = 0.5
            progress(DownloadProgress(done: 2, discovered: 10))
            clock.value = 1.2
            progress(DownloadProgress(done: 3, discovered: 10))
            try await gate.wait()
        }])
        let downloads = coordinator(runner, clock: clock)
        var seen: [CourseDownloadState] = []
        let watch = downloads.$statuses.sink { statuses in
            if let state = statuses["fa"]?.state { seen.append(state) }
        }
        defer { watch.cancel() }

        downloads.enqueue(course, kind: .first, currentUnitKey: nil)
        await waitUntil { downloads.state(of: course) == .downloading(done: 3, total: 10) }
        await settle()
        XCTAssertTrue(seen.contains(.downloading(done: 1, total: 10)))
        XCTAssertFalse(seen.contains(.downloading(done: 2, total: 10)))
        XCTAssertEqual(downloads.status(of: course)?.progress, DownloadProgress(done: 3, discovered: 10))
        gate.open()
        await waitUntil { downloads.state(of: course) == .complete }
    }

    // MARK: Cancel and resume

    @MainActor
    func testACancelledDownloadStaysCancelledUntilTheNextLaunch() async {
        let gate = CoordinatorGate()
        let runner = FakeRunner([blocks(gate)])
        let jobs = InMemoryCourseDownloadJobStore()
        let downloads = coordinator(runner, jobs: jobs)
        downloads.enqueue(course, kind: .first, currentUnitKey: "u1")
        await waitUntil { runner.calls == 1 }

        downloads.cancel(course)
        XCTAssertEqual(downloads.state(of: course), .cancelled)
        XCTAssertNil(downloads.state(of: course)?.action)
        XCTAssertEqual(jobs.jobs().first?.cancelled, true)

        // Asking again in this launch, or Try now, doesn't bring it back.
        downloads.enqueue(course, kind: .first, currentUnitKey: "u1")
        downloads.tryNow()
        await settle()
        XCTAssertEqual(downloads.state(of: course), .cancelled)
        XCTAssertEqual(runner.calls, 1)

        // The next launch.
        let relaunched = coordinator(runner, jobs: jobs)
        relaunched.resumeIfNeeded()
        await waitUntil { relaunched.state(of: course) == .complete }
        XCTAssertEqual(runner.calls, 2)
        XCTAssertEqual(runner.jobs.last?.plan.currentUnitKey, "u1")
        XCTAssertEqual(jobs.jobs(), [])
    }

    @MainActor
    func testCancelStopsOnlyThatCoursesTransfers() async {
        let gate = CoordinatorGate()
        let runner = FakeRunner([blocks(gate)])
        let downloads = coordinator(runner)
        downloads.enqueue(course, kind: .first, currentUnitKey: nil)
        await waitUntil { runner.calls == 1 }
        downloads.cancel(course)
        XCTAssertEqual(runner.cancelledTransfers.value, ["fa"])
    }

    @MainActor
    func testANewerVersionLeavesTheTransfersForTheNewRunToPickUp() async {
        let gate = CoordinatorGate()
        let runner = FakeRunner([blocks(gate), blocks(gate)])
        let downloads = coordinator(runner)
        downloads.enqueue(course, kind: .first, currentUnitKey: nil)
        await waitUntil { runner.calls == 1 }
        // The same version asked for again carries on without touching its transfers.
        downloads.enqueue(course, kind: .first, currentUnitKey: nil)
        XCTAssertEqual(runner.cancelledTransfers.value, [])
        let newer = CourseRef(code: "fa", version: 4, manifestSha256: String(repeating: "1", count: 64))
        downloads.enqueue(newer, kind: .update, currentUnitKey: nil)
        await waitUntil { runner.calls == 2 }
        XCTAssertEqual(runner.cancelledTransfers.value, [])
        XCTAssertEqual(runner.jobs.last?.course, newer)
    }

    @MainActor
    func testMarkFailedStopsTheDroppedRunsTransfers() async {
        let gate = CoordinatorGate()
        let runner = FakeRunner([blocks(gate)])
        let downloads = coordinator(runner)
        downloads.enqueue(course, kind: .first, currentUnitKey: nil)
        await waitUntil { runner.calls == 1 }
        downloads.markFailed(course, kind: .first, currentUnitKey: nil)
        XCTAssertEqual(runner.cancelledTransfers.value, ["fa"])
        XCTAssertEqual(downloads.state(of: course), .failed)
    }

    @MainActor
    func testARunThatLosesItsConnectionShowsWaitingOfflineUntilItIsBack() async {
        let gate = CoordinatorGate()
        let runner = FakeRunner([{ _, onProgress in
            onProgress(DownloadProgress(done: 2, discovered: 5))
            try await gate.wait()
        }])
        let network = Box<NetworkKind>(.unmetered)
        let downloads = coordinator(runner, network: network)
        downloads.enqueue(course, kind: .first, currentUnitKey: nil)
        await waitUntil { downloads.state(of: course) == .downloading(done: 2, total: 5) }

        // A background session waits for the connection instead of failing.
        network.value = .offline
        downloads.networkChanged()
        XCTAssertEqual(downloads.state(of: course), .waiting(offline: true))
        XCTAssertEqual(runner.calls, 1)

        network.value = .unmetered
        downloads.networkChanged()
        XCTAssertEqual(downloads.state(of: course), .downloading(done: 2, total: 5))
        gate.open()
        await waitUntil { downloads.state(of: course) == .complete }
        XCTAssertEqual(runner.calls, 1)
    }

    @MainActor
    func testTheLearnerCanAskForACancelledDownloadAgain() async {
        let gate = CoordinatorGate()
        let runner = FakeRunner([blocks(gate)])
        let downloads = coordinator(runner)
        downloads.enqueue(course, kind: .first, currentUnitKey: nil)
        await waitUntil { runner.calls == 1 }
        downloads.cancel(course)

        downloads.resume(course)
        await waitUntil { downloads.state(of: course) == .complete }
        XCTAssertEqual(runner.calls, 2)
    }

    @MainActor
    func testADownloadCutOffByTheAppBeingKilledResumesOnTheNextLaunch() async {
        let plan = CourseDownloadPlan(choice: OfflineDownloadChoice(text: .currentUnit), currentUnitKey: "u3")
        let jobs = InMemoryCourseDownloadJobStore([CourseDownloadJob(course: course, plan: plan, kind: .update)])
        let runner = FakeRunner()
        let downloads = coordinator(runner, jobs: jobs)
        XCTAssertNil(downloads.status(of: course))

        downloads.resumeIfNeeded()
        XCTAssertEqual(downloads.status(of: course)?.kind, .update)
        await waitUntil { downloads.state(of: course) == .complete }
        XCTAssertEqual(runner.jobs.map { $0.plan }, [plan])
        XCTAssertEqual(jobs.jobs(), [])
    }

    @MainActor
    func testAFailedDownloadRunsAgainOnTheNextLaunch() async {
        let runner = FakeRunner([fails(CdnFetchError(url: "u", status: 404))])
        let jobs = InMemoryCourseDownloadJobStore()
        let downloads = coordinator(runner, jobs: jobs)
        downloads.enqueue(course, kind: .first, currentUnitKey: nil)
        await waitUntil { downloads.state(of: course) == .failed }

        let relaunched = coordinator(runner, jobs: jobs)
        relaunched.resumeIfNeeded()
        await waitUntil { relaunched.state(of: course) == .complete }
    }

    @MainActor
    func testAnUpdateAwaitingApprovalOffersDownload() async {
        let runner = FakeRunner()
        let downloads = coordinator(runner)
        downloads.awaitApproval(course)
        XCTAssertEqual(downloads.state(of: course), .awaitingApproval(course))
        XCTAssertEqual(downloads.state(of: course)?.action, .download)
        await settle()
        XCTAssertEqual(runner.calls, 0)

        downloads.enqueue(course, kind: .update, currentUnitKey: nil)
        await waitUntil { downloads.state(of: course) == .complete }
    }

    @MainActor
    func testAwaitingApprovalLeavesACancelledDownloadCancelled() async {
        let gate = CoordinatorGate()
        let runner = FakeRunner([blocks(gate)])
        let downloads = coordinator(runner)
        downloads.enqueue(course, kind: .update, currentUnitKey: nil)
        await waitUntil { runner.calls == 1 }
        downloads.cancel(course)

        downloads.awaitApproval(course)
        XCTAssertEqual(downloads.state(of: course), .cancelled)

        // A kept cancelled job from an earlier launch, with nothing shown yet, shows as cancelled too.
        let jobs = InMemoryCourseDownloadJobStore([
            CourseDownloadJob(course: course, plan: CourseDownloadPlan(), kind: .update, cancelled: true)
        ])
        let relaunched = coordinator(FakeRunner(), jobs: jobs)
        relaunched.awaitApproval(course)
        XCTAssertEqual(relaunched.state(of: course), .cancelled)
    }

    @MainActor
    func testAnUpdateAgreedToStartsAKeptCancelledJob() async {
        let jobs = InMemoryCourseDownloadJobStore([
            CourseDownloadJob(course: course, plan: CourseDownloadPlan(), kind: .update, unmeteredOnly: true, cancelled: true)
        ])
        let runner = FakeRunner()
        let downloads = coordinator(runner, jobs: jobs, network: Box(.metered))
        downloads.enqueue(course, kind: .update, currentUnitKey: nil)
        await settle()
        XCTAssertEqual(downloads.state(of: course), .cancelled, "not asked for: stays cancelled")
        XCTAssertEqual(runner.calls, 0)

        downloads.enqueue(course, kind: .update, currentUnitKey: nil, resumingCancelled: true)
        await waitUntil { downloads.state(of: course) == .complete }
        XCTAssertEqual(runner.calls, 1)
        XCTAssertEqual(runner.jobs.first?.unmeteredOnly, false)
    }

    // MARK: Awaiting a download, and a version that still won't open

    @MainActor
    func testDownloadReturnsOnceTheVersionIsOnTheDevice() async throws {
        let runner = FakeRunner()
        let downloads = coordinator(runner)
        try await downloads.download(course, kind: .update, currentUnitKey: "u1")
        XCTAssertEqual(downloads.state(of: course), .complete)
        XCTAssertEqual(runner.jobs.first?.plan.currentUnitKey, "u1")
    }

    @MainActor
    func testDownloadThrowsWhenTheRunFailsForGood() async {
        let runner = FakeRunner([fails(CdnFetchError(url: "u", status: 404))])
        let downloads = coordinator(runner)
        do {
            try await downloads.download(course, kind: .update, currentUnitKey: nil)
            XCTFail("expected a failure")
        } catch {
            XCTAssertTrue(error is CourseDownloadFailedError)
        }
    }

    @MainActor
    func testMarkFailedKeepsTheJobSoTryAgainStartsItOver() async {
        let runner = FakeRunner()
        let jobs = InMemoryCourseDownloadJobStore()
        let downloads = coordinator(runner, jobs: jobs)
        downloads.markFailed(course, kind: .first, currentUnitKey: "u1")
        XCTAssertEqual(downloads.state(of: course), .failed)
        XCTAssertEqual(downloads.state(of: course)?.action, .tryAgain)
        XCTAssertEqual(jobs.jobs().map { $0.course }, [course])

        downloads.tryNow(course)
        await waitUntil { downloads.state(of: course) == .complete }
        XCTAssertEqual(runner.calls, 1)
    }
}
