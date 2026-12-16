import XCTest
import QModel
import QDomain
import QData
@testable import QFeatures

private let course = CourseRef(code: "ja", version: 3, manifestSha256: "x")

private func skill(_ key: String) -> PathSkillInput {
    PathSkillInput(skillKey: key, title: key, category: .standard)
}

private let units: [PathUnitInput] = [
    PathUnitInput(
        unitKey: "u1", title: "Unit 1",
        standardPositions: [
            PathPositionInput(skills: [skill("a")]),
            PathPositionInput(skills: [skill("b")]),
            PathPositionInput(skills: [skill("c")]),
        ],
        otherSkills: [])
]

private func bootstrap(stowable: [String] = [], update: CourseUpdateRef? = nil) -> BootstrapResponse {
    BootstrapResponse(
        course: course, position: PositionRef(unitKey: "u1", skillKey: "b"), graders: [], enrolledCourseCodes: ["ja"],
        onboardingComplete: true, update: update, stowage: [], stowableLessonKeys: stowable)
}

private struct StubRepo: PathRepository {
    func pathContent(course: CourseRef) async throws -> PathContent { PathContent(units: units) }
    func completedLessonKeys(courseCode: String) async throws -> Set<String> { ["a"] }
    func prefs() async throws -> PrefsResponse { throw URLError(.notConnectedToInternet) }
    func activity(courseCode: String) async throws -> ActivityResponse { throw URLError(.notConnectedToInternet) }
}

private struct StubStow: StowService {
    func stow(lessonKey: String) async throws -> StowResponse { throw URLError(.notConnectedToInternet) }
    func snoozeStowage() async throws -> StowageResponse { throw URLError(.notConnectedToInternet) }
    func muteStowage() async throws -> StowageResponse { throw URLError(.notConnectedToInternet) }
}

private final class Calls: @unchecked Sendable {
    var downloads = 0
    var previews: [String] = []
}

private func services(
    downloaded: Bool = true, downloadFails: Bool = false, calls: Calls = Calls(),
    older: CourseRef? = nil, network: NetworkKind = .unknown, applyFails: Bool = false
) -> PathServices {
    PathServices(
        repository: StubRepo(),
        themeIndex: { _ in nil },
        isDownloaded: { _ in downloaded },
        download: { _, _ in
            calls.downloads += 1
            if downloadFails { throw URLError(.notConnectedToInternet) }
        },
        stow: StubStow(),
        flushQueue: { _ in },
        rollForwardPreview: { code, version in
            calls.previews.append("\(code)/\(version)")
            return RollForwardPreviewResponse(
                courseCode: code, fromVersion: 3, toVersion: version, manifestSha256: "m", clamped: false, unitClamped: false, lessonClamped: false)
        },
        applyUpdate: { _, _, _ in
            if applyFails { throw URLError(.notConnectedToInternet) }
            return bootstrap()
        },
        newestDownloaded: { _, _ in older },
        network: { network })
}

/// Counts the app's download runs; each one finishes at once, or throws `error`.
private final class CountingRunner: CourseDownloadRunning, @unchecked Sendable {
    private let lock = NSLock()
    private var ran: [CourseDownloadJob] = []
    private let error: Error?

    init(error: Error? = nil) {
        self.error = error
    }

    var jobs: [CourseDownloadJob] {
        lock.lock()
        defer { lock.unlock() }
        return ran
    }

    func isDownloaded(_ job: CourseDownloadJob) async -> Bool { false }

    func size(_ job: CourseDownloadJob) async -> DownloadSize? { nil }

    func run(_ job: CourseDownloadJob, onProgress: @escaping @Sendable (DownloadProgress) -> Void) async throws {
        lock.lock()
        ran.append(job)
        lock.unlock()
        if let error = error { throw error }
    }
}

@MainActor
final class PathHostTests: XCTestCase {
    private func makeHost(
        _ services: PathServices, downloads: CourseDownloadCoordinator? = nil, shell: SignedInShell? = nil
    ) -> PathHostModel {
        PathHostModel(
            shell: shell ?? SignedInShell(app: nil), services: services, downloads: downloads,
            reminderPrefs: UserDefaultsStowReminderPrefs(defaults: UserDefaults(suiteName: "PathHostTests") ?? .standard))
    }

    private func coordinator(_ runner: CountingRunner, network: NetworkKind = .unmetered) -> CourseDownloadCoordinator {
        CourseDownloadCoordinator(
            runner: runner, jobs: InMemoryCourseDownloadJobStore(), choices: InMemoryDownloadChoiceStore(),
            network: { network })
    }

    private func waitUntil(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        let deadline = Date().addingTimeInterval(5)
        while !condition() && Date() < deadline {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertTrue(condition(), "timed out", file: file, line: line)
    }

    private func stowOffered(_ host: PathHostModel) -> [String] {
        let state = host.path.state
        let keys = Set(state.stowableLessonKeys)
        var offered: [String] = []
        for unit in state.units {
            for position in unit.standardPositions {
                for skill in position.skills {
                    let actions = lessonPopoverActions(skill, nextSkipTarget: state.nextSkipTarget, themeIndex: nil, stowableLessonKeys: keys)
                    if actions.stowOffered { offered.append(skill.skillKey) }
                }
            }
        }
        return offered
    }

    func testStowActionAppearsOnTheStowableLessonOnly() async {
        let host = makeHost(services())
        await host.bootstrapChanged(bootstrap(stowable: ["b"]))
        XCTAssertEqual(stowOffered(host), ["b"])
    }

    func testNoStowActionWithoutStowableKeys() async {
        let host = makeHost(services())
        await host.bootstrapChanged(bootstrap())
        XCTAssertEqual(stowOffered(host), [])
    }

    func testBootstrapLoadsTheRoad() async {
        let host = makeHost(services())
        await host.bootstrapChanged(bootstrap())
        XCTAssertEqual(host.path.state.status, .ready)
        XCTAssertEqual(host.path.state.units.count, 1)
        XCTAssertNil(host.download)
    }

    func testAnUpdateOfferShowsOnTheBanner() async {
        let host = makeHost(services())
        await host.bootstrapChanged(bootstrap(update: CourseUpdateRef(version: 4, manifestSha256: "n", eligible: true)))
        XCTAssertEqual(host.banner.offer?.version, 4)
        XCTAssertTrue(host.banner.isVisible)
        await host.bootstrapChanged(bootstrap())
        XCTAssertNil(host.banner.offer)
    }

    func testMissingCourseStartsADownloadAndAFailureShowsTryAgain() async throws {
        let runner = CountingRunner(error: DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "bad")))
        let downloads = coordinator(runner)
        let host = makeHost(services(downloaded: false), downloads: downloads)
        await host.bootstrapChanged(bootstrap())
        XCTAssertNotNil(host.download, "the path shows the first download's status in place of the road")
        XCTAssertEqual(downloads.status(of: course)?.kind, .first)
        await waitUntil { host.download == .failed }
        XCTAssertEqual(runner.jobs.count, 1)
        XCTAssertEqual(PathDownloadStatus(host.download ?? .queued).action, .tryAgain)
        XCTAssertEqual(courseDownloadBannerStatus(downloads.statuses, course: course)?.state, .failed, "the tabs' banner shows it too")
    }

    func testADownloadThatNeverVerifiesOnDiskRetriesBoundedlyThenShowsTryAgain() async throws {
        let runner = CountingRunner()
        let downloads = coordinator(runner)
        // Every download "succeeds" but the on-disk check keeps failing.
        let host = makeHost(services(downloaded: false), downloads: downloads)
        await host.bootstrapChanged(bootstrap())
        await waitUntil { host.download == .failed }
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(runner.jobs.count, PathHostModel.maxUnverifiedDownloads)
        XCTAssertEqual(host.download, .failed)
        XCTAssertEqual(downloads.state(of: course), .failed)
    }

    func testAnUpdateOnMobileDataAsksFirstAndKeepsTheOlderVersion() async throws {
        let runner = CountingRunner()
        let downloads = coordinator(runner, network: .metered)
        let older = CourseRef(code: "ja", version: 2, manifestSha256: "w")
        let host = makeHost(services(downloaded: false, older: older, network: .metered), downloads: downloads)
        await host.bootstrapChanged(bootstrap())
        XCTAssertEqual(host.updateConsent?.course, course)
        XCTAssertNil(host.download, "the path stays on the older version, no download screen")
        XCTAssertEqual(host.path.state.status, .ready)
        XCTAssertEqual(downloads.state(of: course), .awaitingApproval(course), "the tabs' banner offers Download")
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(runner.jobs.count, 0)

        host.declineUpdateDownload()
        XCTAssertNil(host.updateConsent)
        await host.bootstrapChanged(bootstrap())
        XCTAssertNil(host.updateConsent, "Not now holds until the next launch")
        XCTAssertEqual(downloads.state(of: course), .awaitingApproval(course), "the banner still offers it")
    }

    func testAcceptingTheUpdatePromptDownloadsThroughTheAppsDownloads() async throws {
        let runner = CountingRunner()
        let downloads = coordinator(runner, network: .metered)
        let older = CourseRef(code: "ja", version: 2, manifestSha256: "w")
        let host = makeHost(services(downloaded: false, older: older, network: .metered), downloads: downloads)
        await host.bootstrapChanged(bootstrap())
        host.acceptUpdateDownload()
        await waitUntil { runner.jobs.count >= 1 }
        XCTAssertEqual(runner.jobs.first?.kind, .update)
        XCTAssertEqual(runner.jobs.first?.unmeteredOnly, false, "agreed to on mobile data")
        XCTAssertEqual(runner.jobs.first?.plan.currentUnitKey, nil, "the shell has no bootstrap here")
        XCTAssertNil(host.updateConsent)
        XCTAssertNil(host.download)
    }

    func testAnUpdateOnWiFiDownloadsWithoutAskingOnWiFiOnly() async throws {
        let runner = CountingRunner()
        let downloads = coordinator(runner)
        let older = CourseRef(code: "ja", version: 2, manifestSha256: "w")
        let host = makeHost(services(downloaded: false, older: older, network: .unmetered), downloads: downloads)
        await host.bootstrapChanged(bootstrap())
        XCTAssertNil(host.updateConsent)
        await waitUntil { runner.jobs.count >= 1 }
        XCTAssertEqual(runner.jobs.first?.unmeteredOnly, true, "moved without the learner's agreement")
        XCTAssertEqual(runner.jobs.first?.plan.currentUnitKey, "u1")
        XCTAssertNil(host.download)
    }

    func testTheDownloadCarriesOnWhenTheLearnTabGoesAway() async throws {
        let runner = CountingRunner()
        let downloads = coordinator(runner)
        var host: PathHostModel? = makeHost(services(downloaded: false), downloads: downloads)
        await host?.bootstrapChanged(bootstrap())
        host = nil
        await waitUntil { runner.jobs.count >= 1 }
        await waitUntil { downloads.state(of: course) == .complete }
    }

    func testAKeptUpdateFromAnEarlierLaunchIsNotAskedAgain() async throws {
        let runner = CountingRunner()
        let jobs = InMemoryCourseDownloadJobStore([CourseDownloadJob(course: course, plan: CourseDownloadPlan(), kind: .update)])
        let downloads = CourseDownloadCoordinator(
            runner: runner, jobs: jobs, choices: InMemoryDownloadChoiceStore(), network: { .metered })
        let older = CourseRef(code: "ja", version: 2, manifestSha256: "w")
        let host = makeHost(services(downloaded: false, older: older, network: .metered), downloads: downloads)
        await host.bootstrapChanged(bootstrap())
        XCTAssertNil(host.updateConsent)
    }

    func testAnUpdateThatNeverVerifiesOnDiskRetriesBoundedlyThenShowsTryAgain() async throws {
        let runner = CountingRunner()
        let downloads = coordinator(runner)
        let older = CourseRef(code: "ja", version: 2, manifestSha256: "w")
        // Every update download "succeeds" but the new version never opens on the device.
        let host = makeHost(services(downloaded: false, older: older, network: .unmetered), downloads: downloads)
        await host.bootstrapChanged(bootstrap())
        await waitUntil { downloads.state(of: course) == .failed }
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(runner.jobs.count, PathHostModel.maxUnverifiedDownloads)
        XCTAssertEqual(downloads.state(of: course), .failed, "not left on 'Finishing your course update'")
        XCTAssertEqual(downloads.state(of: course)?.action, .tryAgain)
        XCTAssertEqual(downloads.job(courseCode: "ja")?.unmeteredOnly, true, "Try again keeps to Wi-Fi")
        XCTAssertEqual(host.path.state.status, .ready, "the older version stays in use")
        XCTAssertNil(host.download)

        // Try again on the banner: the on-disk check gets its retries afresh.
        downloads.tryNow(course)
        await waitUntil { runner.jobs.count == 2 * PathHostModel.maxUnverifiedDownloads }
        await waitUntil { downloads.state(of: course) == .failed }
    }

    func testAFailedRollForwardAfterItsDownloadClearsTheTabsBanner() async throws {
        let runner = CountingRunner()
        let downloads = coordinator(runner)
        let shell = SignedInShell(app: nil)
        let offered = bootstrap(update: CourseUpdateRef(version: 4, manifestSha256: "n", eligible: true))
        shell.apply(offered)
        let host = makeHost(services(applyFails: true), downloads: downloads, shell: shell)
        await host.bootstrapChanged(offered)
        await host.openRollForward()
        let task = host.confirmRollForward()
        XCTAssertNotNil(task)
        await task?.value
        let next = CourseRef(code: "ja", version: 4, manifestSha256: "n")
        XCTAssertEqual(runner.jobs.map { $0.course }, [next])
        XCTAssertNil(downloads.status(of: next), "no stuck 'Finishing your course update'")
        XCTAssertNil(courseDownloadBannerStatus(downloads.statuses, course: shell.course))
        if case .failed = host.banner.state {} else { XCTFail("the failure shows on the update banner: \(host.banner.state)") }
    }

    func testDownloadOnTheUpdatePromptStartsAKeptCancelledUpdate() async throws {
        let runner = CountingRunner()
        let jobs = InMemoryCourseDownloadJobStore([
            CourseDownloadJob(course: course, plan: CourseDownloadPlan(), kind: .update, unmeteredOnly: true, cancelled: true)
        ])
        let downloads = CourseDownloadCoordinator(
            runner: runner, jobs: jobs, choices: InMemoryDownloadChoiceStore(), network: { .metered })
        let older = CourseRef(code: "ja", version: 2, manifestSha256: "w")
        let host = makeHost(services(downloaded: false, older: older, network: .metered), downloads: downloads)
        await host.bootstrapChanged(bootstrap())
        XCTAssertEqual(downloads.state(of: course), .cancelled, "not overwritten by the offer")
        XCTAssertEqual(host.updateConsent?.course, course)

        host.acceptUpdateDownload()
        await waitUntil { runner.jobs.count >= 1 }
        XCTAssertEqual(runner.jobs.first?.unmeteredOnly, false)
        XCTAssertNotEqual(downloads.state(of: course), .cancelled)
    }

    func testOpenRollForwardNeedsAnActiveCourse() async {
        let calls = Calls()
        let host = makeHost(services(calls: calls))
        await host.openRollForward()
        XCTAssertEqual(calls.previews, [])
        XCTAssertNil(host.banner.dialog)
    }

    func testStowClearedDropsTheLessonFromTheStowage() async {
        let host = makeHost(services())
        var next = bootstrap()
        next.stowage = [StowageUnit(unitKey: "u1", lessons: [StowedLesson(lessonKey: "a", stowedAt: Date(timeIntervalSince1970: 0), lessonsCompletedSince: 0, readyPromptDue: false, muted: false)])]
        await host.bootstrapChanged(next)
        XCTAssertEqual(host.path.state.stowedLessonKeys, ["a"])
        await host.stowCleared("a")
        XCTAssertEqual(host.path.state.stowedLessonKeys, [])
    }
}
