import Foundation
import Combine
import QModel
import QDomain
import QData

/// Sends queued results through a closure (the Stow flow flushes before it stows).
struct ClosureStowFlusher: StowQueueFlushing {
    let run: @Sendable () async -> Void

    func flushQueue() async {
        await run()
    }
}

/// Everything behind the Learn tab that is not drawing: it reloads the path from each bootstrap, downloads the pinned
/// course when it is not on the device, drives the update banner's roll-forward and builds the Stow models once the
/// user is known. SwiftUI-free, so `swift test` covers it.
@MainActor
public final class PathHostModel: ObservableObject {
    public let path: PathModel
    public let banner: UpdateBannerModel
    /// Non-nil while the pinned course is being fetched, or when that failed.
    @Published public private(set) var download: CourseDownloadPhase?
    @Published public private(set) var themeIndex: ThemeIndexArtifact?
    @Published public private(set) var stowFlow: StowFlowModel?
    @Published public private(set) var stowReminder: StowReminderModel?
    /// A course update waiting for the learner's go-ahead (on mobile data), with its size.
    @Published public private(set) var updateConsent: UpdateDownloadConsent?
    /// The download modal showing (first open of a course with no saved choice), or nil.
    @Published public var choicePrompt: DownloadChoiceModel?

    private let services: PathServices?
    private weak var shell: SignedInShell?
    private let reminderPrefs: StowReminderPrefs
    private var stowUserId: String?
    private var downloadingCourse: CourseRef?
    private var downloadTask: Task<Void, Never>?
    /// Downloads that finished but still failed the on-disk check, for the current course.
    private var unverifiedDownloads = 0
    /// How many finished-but-unverified downloads are retried before the screen shows Try again.
    static let maxUnverifiedDownloads = 2
    /// A course update downloading in the background (the older version stays in use meanwhile).
    private var updatingCourse: CourseRef?
    /// An update the learner said "Not now" to; not asked again until the app is next launched.
    private var declinedUpdate: CourseRef?
    /// An offered roll-forward version fetched ahead on Wi-Fi.
    private var prefetchedOffer: Int?
    private var syncTask: Task<Void, Never>?
    /// The modal last put up by the first-open flow.
    private var shownPromptKind: DownloadChoiceKind?
    /// Courses whose download modals were shown this launch (a dismissed modal saves nothing, so it may show next launch).
    private static var promptedCourses = Set<String>()

    public init(shell: SignedInShell, services: PathServices? = nil, reminderPrefs: StowReminderPrefs = UserDefaultsStowReminderPrefs()) {
        let resolved = services ?? shell.app?.path
        self.services = resolved
        self.shell = shell
        self.reminderPrefs = reminderPrefs
        self.path = PathModel(repository: resolved?.repository ?? UnavailablePathRepository())
        self.banner = UpdateBannerModel()
    }

    // MARK: Bootstrap

    /// A new bootstrap arrived: reload the path, offer any update, and fetch the course if it is missing.
    ///
    /// A course with nothing on the device downloads at once (a first download doesn't ask). A newer version of one
    /// already here is an update: on Wi-Fi it downloads in the background without asking, on mobile data the learner is
    /// asked first with its size, and the older version stays in use until it is on the device (course-download-consent).
    public func bootstrapChanged(_ bootstrap: BootstrapResponse) async {
        banner.setOffer(ContentUpdateOffer.detect(course: bootstrap.course, update: bootstrap.update))
        prepareStow()
        // Start the download first, so the screen never flashes "couldn't read" for a course that isn't on the device yet.
        var missing = false
        var shown = bootstrap.course
        if let course = bootstrap.course, let services = services, !services.isDownloaded(course) {
            if let older = services.newestDownloaded(course.code, course.version) {
                cancelDownload()
                download = nil
                shown = older
                updateArrived(course, older: older, unitKey: bootstrap.position?.unitKey)
            } else {
                missing = true
                if downloadingCourse != course { startDownload(course) }
            }
        } else {
            cancelDownload()
            download = nil
            updateConsent = nil
        }
        await path.refresh(bootstrap: bootstrap)
        if !missing, let course = shown, let services = services {
            themeIndex = await services.themeIndex(course)
        }
        if let course = bootstrap.course, let services = services, services.isDownloaded(course) {
            keepDownloadsInLine(course, unitKey: bootstrap.position?.unitKey)
            promptForChoiceIfNeeded(course, unitKey: bootstrap.position?.unitKey)
            prefetchOfferOnWiFi(bootstrap)
        }
    }

    // MARK: Download choices

    /// The pinned version's files follow the saved choice and the learner's unit: completing a unit downloads the next
    /// one in the window and removes what fell out. Runs in the background.
    private func keepDownloadsInLine(_ course: CourseRef, unitKey: String?) {
        guard let offline = services?.offline else { return }
        syncTask = Task.detached(priority: .utility) {
            await offline.sync(course: course, currentUnitKey: unitKey)
        }
    }

    /// The modals, at the first open of a course with no saved choice on this device; once per launch.
    private func promptForChoiceIfNeeded(_ course: CourseRef, unitKey: String?) {
        guard let offline = services?.offline, choicePrompt == nil,
              offline.choiceStore.choice(courseCode: course.code) == nil,
              !Self.promptedCourses.contains(course.code) else { return }
        Self.promptedCourses.insert(course.code)
        shownPromptKind = .content
        choicePrompt = DownloadChoiceContext(
            offline: offline, course: course, currentUnitKey: unitKey, preferredVoice: preferredVoice
        ).model(.content)
    }

    /// A choice or "Not now" in the modal: put it away (`choicePromptDismissed` follows once the sheet is gone).
    public func closeChoicePrompt() {
        choicePrompt = nil
    }

    /// The sheet is gone (chosen, "Not now" or swiped away): after the content modal the audio modal follows, unless
    /// audio is already chosen.
    public func choicePromptDismissed() {
        let closed = shownPromptKind
        shownPromptKind = nil
        guard choicePrompt == nil, closed == .content, let offline = services?.offline, let course = shell?.course,
              offline.choiceStore.choice(courseCode: course.code)?.audio == nil else { return }
        shownPromptKind = .audio
        choicePrompt = DownloadChoiceContext(
            offline: offline, course: course, currentUnitKey: shell?.bootstrap?.position?.unitKey, preferredVoice: preferredVoice
        ).model(.audio)
    }

    /// The learner's preferred voice, for the audio modal's default tick.
    private var preferredVoice: @Sendable () async -> String? {
        let app = shell?.app
        let code = shell?.course?.code
        return {
            guard let app, let code, let uid = await app.currentUserId() else { return nil }
            return await app.makePrefsSync(uid, code).prefs?.preferredVoice
        }
    }

    // MARK: Course updates

    private func updateArrived(_ course: CourseRef, older: CourseRef, unitKey: String?) {
        guard let services = services, updatingCourse != course else { return }
        switch UpdateDownloadPolicy.decide(firstDownload: false, network: services.network()) {
        case .download:
            updateConsent = nil
            startBackgroundUpdate(course, unitKey: unitKey)
        case .ask:
            guard declinedUpdate != course, updateConsent?.course != course else { return }
            updateConsent = UpdateDownloadConsent(course: course, sizeLine: nil)
            guard let offline = services.offline else { return }
            Task { @MainActor [weak self] in
                let size = await offline.updateSize(course: course, current: older, currentUnitKey: unitKey)
                guard let self = self, self.updateConsent?.course == course else { return }
                self.updateConsent = UpdateDownloadConsent(course: course, sizeLine: DownloadChoiceOptions.updateSizeLine(size))
            }
        case .wait:
            break
        }
    }

    /// "Download" on the update prompt.
    public func acceptUpdateDownload() {
        guard let consent = updateConsent else { return }
        updateConsent = nil
        startBackgroundUpdate(consent.course, unitKey: shell?.bootstrap?.position?.unitKey)
    }

    /// "Not now" on the update prompt: the older version stays in use; asked again next launch.
    public func declineUpdateDownload() {
        declinedUpdate = updateConsent?.course
        updateConsent = nil
    }

    /// Downloads a newer pinned version without blocking the path, then reloads onto it.
    private func startBackgroundUpdate(_ course: CourseRef, unitKey: String?) {
        guard let services = services else { return }
        updatingCourse = course
        Task { @MainActor [weak self] in
            var ok = true
            do {
                if let offline = services.offline {
                    try await offline.downloadVersion(course: course, currentUnitKey: unitKey)
                } else {
                    try await services.download(course, { _ in })
                }
            } catch {
                ok = false
            }
            guard let self = self, self.updatingCourse == course else { return }
            self.updatingCourse = nil
            if ok, services.isDownloaded(course), let bootstrap = self.shell?.bootstrap, bootstrap.course == course {
                await self.bootstrapChanged(bootstrap)
            }
        }
    }

    /// On Wi-Fi, an offered roll-forward's version downloads ahead in the background, so Update is quick; the
    /// roll-forward itself still waits for the learner.
    private func prefetchOfferOnWiFi(_ bootstrap: BootstrapResponse) {
        guard let services = services, let offline = services.offline, let code = bootstrap.course?.code,
              let offer = banner.offer, offer.canUpdate, prefetchedOffer != offer.version,
              services.network() == .unmetered else { return }
        prefetchedOffer = offer.version
        let next = CourseRef(code: code, version: offer.version, manifestSha256: offer.manifestSha256)
        let unitKey = bootstrap.position?.unitKey
        Task.detached(priority: .utility) {
            try? await offline.downloadVersion(course: next, currentUnitKey: unitKey)
        }
    }

    /// Try again after a failed download.
    public func retryDownload() {
        guard let course = shell?.course, let services = services, !services.isDownloaded(course) else { return }
        downloadingCourse = nil
        unverifiedDownloads = 0
        startDownload(course)
    }

    private func cancelDownload() {
        downloadTask?.cancel()
        downloadTask = nil
        downloadingCourse = nil
    }

    private func startDownload(_ course: CourseRef) {
        guard let services = services else { return }
        downloadTask?.cancel()
        downloadingCourse = course
        download = .downloading(done: 0, total: 0)
        downloadTask = Task { @MainActor [weak self] in
            do {
                try await services.download(course, { progress in
                    Task { @MainActor [weak self] in self?.downloadProgressed(progress, course: course) }
                })
                guard let self = self, self.downloadingCourse == course else { return }
                if !services.isDownloaded(course) {
                    // Finished, yet the files don't verify on disk: retry a bounded number of times, then offer Try again.
                    self.unverifiedDownloads += 1
                    if self.unverifiedDownloads < PathHostModel.maxUnverifiedDownloads {
                        self.startDownload(course)
                    } else {
                        self.downloadTask = nil
                        self.download = .failed
                    }
                    return
                }
                self.unverifiedDownloads = 0
                self.downloadingCourse = nil
                self.downloadTask = nil
                self.download = nil
                if let bootstrap = self.shell?.bootstrap { await self.bootstrapChanged(bootstrap) }
            } catch {
                guard let self = self, self.downloadingCourse == course, !(error is CancellationError) else { return }
                self.download = .failed
            }
        }
    }

    private func downloadProgressed(_ progress: DownloadProgress, course: CourseRef) {
        guard downloadingCourse == course else { return }
        download = CourseDownloadPhase(progress)
    }

    // MARK: Stow

    /// The Stow models need the signed-in user (to flush that user's queue); build them once it is known.
    private func prepareStow() {
        guard let services = services, let shell = shell, let userId = shell.userId, !userId.isEmpty else { return }
        if stowFlow != nil && stowUserId == userId { return }
        stowUserId = userId
        let flush = services.flushQueue
        stowFlow = StowFlowModel(
            service: services.stow,
            flusher: ClosureStowFlusher(run: { await flush(userId) }),
            host: path,
            refresh: { [weak shell] in await shell?.refresh() })
        stowReminder = StowReminderModel(service: services.stow, prefs: reminderPrefs, host: path)
    }

    /// A graded lesson finished: the Journey animates it once the path reflects it.
    public func lessonFinished(_ skillKey: String) {
        path.noteFinished(skillKey: skillKey)
    }

    /// A submit result's `stowCleared`: the lesson was passed, so it leaves the Stowage now.
    public func stowCleared(_ lessonKey: String) async {
        await path.applyStowCleared(lessonKey)
    }

    // MARK: Roll-forward

    /// Update tapped on the banner: fetch the preview and open the confirm dialog, which shows the download's size.
    public func openRollForward() async {
        guard let services = services, let current = shell?.course else { return }
        let code = current.code
        if let offline = services.offline, let offer = banner.offer {
            let next = CourseRef(code: code, version: offer.version, manifestSha256: offer.manifestSha256)
            let unitKey = shell?.bootstrap?.position?.unitKey
            let banner = self.banner
            Task { @MainActor in
                var size: DownloadSize? = DownloadSize(bytes: 0)
                if !offline.isOnDevice(next) {
                    size = await offline.updateSize(course: next, current: current, currentUnitKey: unitKey)
                }
                banner.setDownloadSize(DownloadChoiceOptions.updateSizeLine(size))
            }
        }
        await banner.requestUpdate(courseCode: code, loadPreview: { code, version in
            try await services.rollForwardPreview(code, version)
        })
    }

    /// Confirm tapped: download, roll the pin forward, and take the new bootstrap. A failure shows on the banner.
    @discardableResult
    public func confirmRollForward() -> Task<Void, Never>? {
        guard let services = services, let shell = shell, let code = shell.course?.code else { return nil }
        return banner.confirm { offer, onProgress in
            let next = try await services.applyUpdate(code, offer, onProgress)
            await shell.apply(next)
        }
    }

    public func cancelRollForward() {
        banner.cancelConfirmation()
    }
}

/// A course update that waits for the learner's go-ahead (on mobile data): what it is and its size.
public struct UpdateDownloadConsent: Equatable, Sendable {
    public let course: CourseRef
    /// "Download size: 31.2 MB", or nil while it is worked out (or when the version has no sizes).
    public let sizeLine: String?

    public init(course: CourseRef, sizeLine: String?) {
        self.course = course
        self.sizeLine = sizeLine
    }

    public var title: String { "Download course update?" }

    public var message: String {
        let lines = [
            "Version \(course.version) of your course is ready to download. You're on mobile data, so it waits for your go-ahead; the version you have stays in use until then.",
            sizeLine,
        ]
        return lines.compactMap { $0 }.joined(separator: "\n\n")
    }

    public static let download = "Download"
    public static let notNow = "Not now"
}
