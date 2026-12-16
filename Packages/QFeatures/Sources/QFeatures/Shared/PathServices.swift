import Foundation
import QModel
import QDomain
import QNetwork
import QData

/// Everything the Learn tab's host calls that touches the disk or the network: the path's content, the course
/// download, the Stow calls and the roll-forward. Closures, so tests can stub each one.
public struct PathServices: @unchecked Sendable {
    public var repository: PathRepository
    /// The course's theme index (Deep Dive); nil when it has none or it can't be read.
    public var themeIndex: @Sendable (CourseRef) async -> ThemeIndexArtifact?
    /// True when every file of the pinned version is on disk.
    public var isDownloaded: @Sendable (CourseRef) -> Bool
    /// Downloads the pinned version; throws when it can't finish.
    public var download: @Sendable (CourseRef, @escaping @Sendable (DownloadProgress) -> Void) async throws -> Void
    public var stow: StowService
    /// Sends the user's queued lesson results (before a stow).
    public var flushQueue: @Sendable (String) async -> Void
    /// GET /v1/courses/{code}/roll-forward-preview?toVersion=.
    public var rollForwardPreview: @Sendable (_ courseCode: String, _ toVersion: Int) async throws -> RollForwardPreviewResponse
    /// Downloads the offered version, then POST /v1/courses/{code}/roll-forward; returns the new bootstrap.
    public var applyUpdate: @Sendable (_ courseCode: String, _ offer: ContentUpdateOffer, _ onProgress: @escaping @Sendable (DownloadProgress) -> Void) async throws -> BootstrapResponse
    /// The newest version of a course below a version that can be opened on the device, or nil.
    public var newestDownloaded: @Sendable (_ code: String, _ below: Int) -> CourseRef?
    /// The learner's download choices and the background download that keeps the device in line with them; nil in
    /// previews and tests that don't exercise them.
    public var offline: OfflineDownloads?
    /// What the connection costs now (updates download silently on Wi-Fi only).
    public var network: @Sendable () -> NetworkKind
    /// Runs the app-scoped course downloads (`makeDownloadCoordinator`); nil in previews and tests.
    public var downloadRunner: CourseDownloadRunning?

    public init(
        repository: PathRepository,
        themeIndex: @escaping @Sendable (CourseRef) async -> ThemeIndexArtifact?,
        isDownloaded: @escaping @Sendable (CourseRef) -> Bool,
        download: @escaping @Sendable (CourseRef, @escaping @Sendable (DownloadProgress) -> Void) async throws -> Void,
        stow: StowService,
        flushQueue: @escaping @Sendable (String) async -> Void,
        rollForwardPreview: @escaping @Sendable (String, Int) async throws -> RollForwardPreviewResponse,
        applyUpdate: @escaping @Sendable (String, ContentUpdateOffer, @escaping @Sendable (DownloadProgress) -> Void) async throws -> BootstrapResponse,
        newestDownloaded: @escaping @Sendable (String, Int) -> CourseRef? = { _, _ in nil },
        offline: OfflineDownloads? = nil,
        network: @escaping @Sendable () -> NetworkKind = { .unknown },
        downloadRunner: CourseDownloadRunning? = nil
    ) {
        self.downloadRunner = downloadRunner
        self.newestDownloaded = newestDownloaded
        self.offline = offline
        self.network = network
        self.repository = repository
        self.themeIndex = themeIndex
        self.isDownloaded = isDownloaded
        self.download = download
        self.stow = stow
        self.flushQueue = flushQueue
        self.rollForwardPreview = rollForwardPreview
        self.applyUpdate = applyUpdate
    }

    /// A course code that is safe to put in a URL path.
    static func isSafeCode(_ code: String) -> Bool {
        !code.isEmpty && code.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
    }

    /// The production services on `client`, with course files in `contentStore` and the course CDN at `cdnBaseURL`.
    ///
    /// `flushQueue` is the app's single shared queue flush (`SharedOfflineQueue.flush`); no second queue is built here.
    /// Without one the Stow flow skips its pre-flush (the lesson submit already flushes).
    /// With `storeFiles` (the app's background session, `BackgroundContentDownloads.shared`), the app-scoped course
    /// downloads hand every file they keep to it, so they carry on while the app is suspended or terminated.
    public static func live(
        client: ApiClient, contentStore: ContentFileStore, cdnBaseURL: URL,
        flushQueue: (@Sendable (String) async -> Void)? = nil,
        completedStore: CompletedLessonsStore? = nil,
        userId: @escaping @Sendable () async -> String? = { nil },
        storeFiles: StoreFileDownloading? = nil
    ) -> PathServices {
        let reader = CourseContentReader(store: contentStore)
        let lessons = LessonRepository(client: client)
        let repository = LivePathRepository(
            reader: reader,
            completed: { code in
                let fetch: @Sendable () async throws -> [String] = { try await lessons.completedLessons(courseCode: code).completedLessonKeys }
                guard let completedStore else { return try await fetch() }
                // Server keys fold into the per-user file; offline, the held keys stand in (Android #132).
                return Array(try await completedStore.resolve(userId: await userId(), courseCode: code, fetch: fetch))
            },
            prefs: { try await PrefsRepository(client: client).fetch() },
            activity: { code in
                guard PathServices.isSafeCode(code) else { throw URLError(.badURL) }
                return try await client.send(.get, "/v1/activity/\(code)")
            })
        // The downloader checks and fills the device's own store, never the files fetched for reading.
        let diskStore = (contentStore as? RemoteContentStore)?.diskStore ?? contentStore
        let downloader = CourseDownloader(cdn: CdnClient(baseURL: cdnBaseURL), store: diskStore)
        let choices = UserDefaultsDownloadChoiceStore()
        let updater = ContentUpdater(downloader: downloader, choices: choices)
        let offline = OfflineDownloads(downloader: downloader, choices: choices)
        // The course downloads' runner, on the background session when there is one; its sizer gives the size of what
        // a job still has to fetch.
        let jobDownloader = storeFiles.map { files in
            CourseDownloader(cdn: CdnClient(baseURL: cdnBaseURL), store: diskStore, fetcher: URLSessionContentFetcher(), files: files)
        } ?? downloader
        let runner = CourseDownloaderRunner(downloader: jobDownloader, sizer: { job in
            let current = reader.newestDownloaded(code: job.courseCode, below: job.version)
            return await offline.updateSize(course: job.course, current: current, currentUnitKey: job.plan.currentUnitKey)
        })
        // Start watching the connection now, so the first bootstrap already knows whether it is on Wi-Fi.
        _ = currentNetworkKind()

        return PathServices(
            repository: repository,
            themeIndex: { course in
                await reader.prefetchThemeLessons(course)
                return (try? reader.themeLibrary(course))?.index
            },
            isDownloaded: { course in reader.isDownloaded(course) },
            download: { course, onProgress in
                try await downloader.download(
                    courseCode: course.code, version: course.version,
                    manifestSha256: course.manifestSha256, onProgress: onProgress)
            },
            stow: StowApi(client: client),
            flushQueue: flushQueue ?? { _ in },
            rollForwardPreview: { code, version in
                guard isSafeCode(code) else { throw URLError(.badURL) }
                return try await client.send(.get, "/v1/courses/\(code)/roll-forward-preview?toVersion=\(version)")
            },
            applyUpdate: { code, offer, onProgress in
                guard isSafeCode(code) else { throw URLError(.badURL) }
                let rolled = RolledForward()
                // Where the learner lands in the new version, so the saved choice's window is downloaded around it.
                let preview: RollForwardPreviewResponse? = try? await client.send(
                    .get, "/v1/courses/\(code)/roll-forward-preview?toVersion=\(offer.version)")
                try await updater.accept(
                    courseCode: code, offer: offer, currentUnitKey: preview?.to?.unitKey, onProgress: onProgress,
                    commit: { version in
                        let response: BootstrapResponse = try await client.send(
                            .post, "/v1/courses/\(code)/roll-forward", body: RollForwardRequest(toVersion: version))
                        rolled.bootstrap = response
                    })
                guard let bootstrap = rolled.bootstrap else { throw URLError(.badServerResponse) }
                return bootstrap
            },
            newestDownloaded: { code, version in reader.newestDownloaded(code: code, below: version) },
            offline: offline,
            network: { currentNetworkKind() },
            downloadRunner: runner)
    }

    /// Posted when the connection's kind changes (`SystemNetworkCost`): the app's downloads start waiting jobs on it.
    public static let networkKindChanged: Notification.Name = .networkKindChanged

    /// The app's one course download coordinator (created once, by the app); nil without a runner or download choices.
    @MainActor
    public func makeDownloadCoordinator(
        jobs: CourseDownloadJobStore = UserDefaultsCourseDownloadJobStore()
    ) -> CourseDownloadCoordinator? {
        guard let runner = downloadRunner, let choices = offline?.choiceStore else { return nil }
        return CourseDownloadCoordinator(runner: runner, jobs: jobs, choices: choices, network: network)
    }
}

/// Carries the roll-forward answer out of `ContentUpdater.accept`'s commit step.
private final class RolledForward: @unchecked Sendable {
    var bootstrap: BootstrapResponse?
}

/// The path's content from the downloaded course, the completed lessons and the daily-goal sources.
public struct LivePathRepository: PathRepository {
    private let reader: CourseContentReader
    private let completed: @Sendable (String) async throws -> [String]
    private let prefsFetch: @Sendable () async throws -> PrefsResponse
    private let activityFetch: @Sendable (String) async throws -> ActivityResponse

    public init(
        reader: CourseContentReader,
        completed: @escaping @Sendable (String) async throws -> [String],
        prefs: @escaping @Sendable () async throws -> PrefsResponse,
        activity: @escaping @Sendable (String) async throws -> ActivityResponse
    ) {
        self.reader = reader
        self.completed = completed
        self.prefsFetch = prefs
        self.activityFetch = activity
    }

    /// The pinned version's path; while a newer pin is still downloading, the newest older version on the device
    /// (the older version stays in use until the update is on the device). Lessons outside the download are fetched
    /// when online; offline, their units show only a header.
    public func pathContent(course: CourseRef) async throws -> PathContent {
        var found = course
        if !reader.isDownloaded(course) {
            guard let older = reader.newestDownloaded(code: course.code, below: course.version) else {
                throw PathContentError.notDownloaded
            }
            found = older
        }
        await reader.prefetchSkills(found)
        guard let content = try reader.pathUnits(found) else { throw PathContentError.unreadable }
        return PathContent(units: content)
    }

    public func completedLessonKeys(courseCode: String) async throws -> Set<String> {
        Set(try await completed(courseCode))
    }

    public func prefs() async throws -> PrefsResponse {
        try await prefsFetch()
    }

    public func activity(courseCode: String) async throws -> ActivityResponse {
        try await activityFetch(courseCode)
    }
}

public enum PathContentError: Error, Equatable, LocalizedError, Sendable {
    case notDownloaded
    case unreadable

    public var errorDescription: String? {
        switch self {
        case .notDownloaded: return "This course isn't downloaded yet."
        case .unreadable: return "Couldn't read this course from the device."
        }
    }
}

/// Stands in for the repository where there are no services (previews, snapshot tests): every read fails.
struct UnavailablePathRepository: PathRepository {
    func pathContent(course: CourseRef) async throws -> PathContent { throw PathContentError.unreadable }
    func completedLessonKeys(courseCode: String) async throws -> Set<String> { [] }
    func prefs() async throws -> PrefsResponse { throw URLError(.notConnectedToInternet) }
    func activity(courseCode: String) async throws -> ActivityResponse { throw URLError(.notConnectedToInternet) }
}

/// The path's category for a skill artifact (QModel's as QDomain's); a skill whose file is missing counts as standard.
/// A category this build doesn't know maps to `.unknown`, which the path leaves out.
func pathCategory(of header: SkillArtifact?) -> QDomain.SkillCategory {
    guard let header = header else { return .standard }
    return QDomain.SkillCategory(rawValue: header.category.rawValue) ?? .unknown
}

public extension CourseContentReader {
    /// The course's units as path inputs (web `useCoursePath`, Android `buildPathUnitInputs`): only standard skills
    /// form positions, in published order; the rest are the unit's other skills. nil when the manifest or a unit is missing.
    func pathUnits(_ course: CourseRef) throws -> [PathUnitInput]? {
        guard let manifest = try manifest(course) else { return nil }
        var inputs: [PathUnitInput] = []
        for ref in manifest.units {
            guard let unit = try unitArtifact(course, path: ref.path) else { return nil }
            let skillRefs = unit.positions.flatMap { $0.skills }
            // A skill neither downloaded nor fetched (offline, outside the window): the unit shows only its header.
            if canReachCdn, skillRefs.contains(where: { !hasFile(course, path: $0.path) }) {
                inputs.append(PathUnitInput(unitKey: unit.id, title: unit.title, standardPositions: [], otherSkills: [], unavailableOffline: true))
                continue
            }
            var standard: [PathPositionInput] = []
            var others: [PathSkillInput] = []
            for position in unit.positions {
                var lessons: [PathSkillInput] = []
                var sides: [PathSkillInput] = []
                for skillRef in position.skills {
                    let header = try skill(course, path: skillRef.path)
                    // The artifact's category (QModel) as the path's own (QDomain).
                    let category = pathCategory(of: header)
                    // A category this build doesn't know is declined: left off the path, never shown as a story or a lesson.
                    if category == .unknown { continue }
                    let input = PathSkillInput(
                        skillKey: skillRef.id, title: header?.title ?? skillRef.id,
                        category: category, arc: header?.arc)
                    if category == QDomain.SkillCategory.standard {
                        lessons.append(input)
                    } else {
                        sides.append(input)
                    }
                }
                if !lessons.isEmpty { standard.append(PathPositionInput(skills: lessons)) }
                // Each side lesson remembers the last standard position before it, -1 before the first; one sharing a
                // position with lessons anchors to that same position (Android splitUnitPositions).
                for var side in sides {
                    side.afterPosition = standard.count - 1
                    others.append(side)
                }
            }
            inputs.append(PathUnitInput(unitKey: unit.id, title: unit.title, standardPositions: standard, otherSkills: others))
        }
        return inputs
    }
}

/// The system's connection cost; unknown where the Network framework isn't available.
func currentNetworkKind() -> NetworkKind {
    #if canImport(Network)
    return SystemNetworkCost.shared.current()
    #else
    return .unknown
    #endif
}
