import XCTest
import QModel
import QNetwork
@testable import QData

final class CourseDownloadStateTests: XCTestCase {
    private let course = CourseRef(code: "fa", version: 3, manifestSha256: String(repeating: "0", count: 64))

    // MARK: Wording and actions

    func testEachStateSaysWhatAndroidSays() {
        XCTAssertEqual(CourseDownloadState.queued.label, "Downloading your course\u{2026}")
        XCTAssertEqual(CourseDownloadState.downloading(done: 0, total: 0).label, "Downloading your course\u{2026}")
        XCTAssertEqual(CourseDownloadState.downloading(done: 12, total: 40).label, "Downloading your course\u{2026} 12 of 40")
        XCTAssertEqual(CourseDownloadState.waiting(offline: true).label, "Waiting for a connection to download your course\u{2026}")
        XCTAssertEqual(CourseDownloadState.waiting(offline: false).label, "Your course download was interrupted. It will try again shortly.")
        XCTAssertEqual(CourseDownloadState.failed.label, "Couldn't download this course.")
        XCTAssertEqual(CourseDownloadState.cancelled.label, "Download cancelled. It resumes the next time you open the app.")
        XCTAssertEqual(CourseDownloadState.awaitingApproval(course).label, "A course update is available.")
        XCTAssertEqual(CourseDownloadState.complete.label, "Finishing your course update\u{2026}")
    }

    func testEachStateOffersAndroidsAction() {
        XCTAssertEqual(CourseDownloadState.waiting(offline: true).action, .tryNow)
        XCTAssertEqual(CourseDownloadState.waiting(offline: false).action, .tryNow)
        XCTAssertEqual(CourseDownloadState.failed.action, .tryAgain)
        XCTAssertEqual(CourseDownloadState.awaitingApproval(course).action, .download)
        XCTAssertNil(CourseDownloadState.queued.action)
        XCTAssertNil(CourseDownloadState.downloading(done: 1, total: 2).action)
        XCTAssertNil(CourseDownloadState.cancelled.action)
        XCTAssertNil(CourseDownloadState.complete.action)
        XCTAssertEqual(CourseDownloadAction.tryNow.label, "Try now")
        XCTAssertEqual(CourseDownloadAction.tryAgain.label, "Try again")
        XCTAssertEqual(CourseDownloadAction.download.label, "Download")
    }

    func testOnlyQueuedAndDownloadingShowAProgressBar() {
        XCTAssertTrue(CourseDownloadState.queued.isDownloading)
        XCTAssertTrue(CourseDownloadState.downloading(done: 1, total: 2).isDownloading)
        XCTAssertFalse(CourseDownloadState.waiting(offline: true).isDownloading)
        XCTAssertFalse(CourseDownloadState.failed.isDownloading)
        XCTAssertFalse(CourseDownloadState.complete.isDownloading)
    }

    // MARK: Retry or fail

    func testNetworkErrorsAndServerErrorsAreRetried() {
        XCTAssertEqual(CourseDownloadRetry.outcome(of: URLError(.notConnectedToInternet)), .retry)
        XCTAssertEqual(CourseDownloadRetry.outcome(of: URLError(.timedOut)), .retry)
        XCTAssertEqual(CourseDownloadRetry.outcome(of: URLError(.networkConnectionLost)), .retry)
        XCTAssertEqual(CourseDownloadRetry.outcome(of: CdnFetchError(url: "u", status: 500)), .retry)
        XCTAssertEqual(CourseDownloadRetry.outcome(of: CdnFetchError(url: "u", status: 503)), .retry)
        XCTAssertEqual(CourseDownloadRetry.outcome(of: InvalidResponseError()), .retry)
    }

    func testA404FailsForGoodAndOtherStatusesAreRetriedAsOnAndroid() {
        XCTAssertEqual(CourseDownloadRetry.outcome(of: CdnFetchError(url: "u", status: 404)), .fail)
        XCTAssertEqual(CourseDownloadRetry.outcome(of: CdnFetchError(url: "u", status: 403)), .retry)
        XCTAssertEqual(CourseDownloadRetry.outcome(of: CdnFetchError(url: "u", status: 408)), .retry)
        XCTAssertEqual(CourseDownloadRetry.outcome(of: CdnFetchError(url: "u", status: 429)), .retry)
    }

    func testContentThisBuildCantReadFailsForGood() {
        let decode = DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "bad"))
        XCTAssertEqual(CourseDownloadRetry.outcome(of: decode), .fail)
        let missing = DecodingError.keyNotFound(TestKey.units, .init(codingPath: [], debugDescription: "no units"))
        XCTAssertEqual(CourseDownloadRetry.outcome(of: missing), .fail)
        XCTAssertEqual(CourseDownloadRetry.outcome(of: InvalidContentPathError(path: "../x")), .fail)
        XCTAssertEqual(CourseDownloadRetry.outcome(of: InvalidStoreKeyError(key: "../x")), .fail)
        XCTAssertEqual(CourseDownloadRetry.outcome(of: Unknown()), .fail)
    }

    func testFilesThatDidntVerifyAreRetriedAsAndroidsIOExceptionIs() {
        XCTAssertEqual(CourseDownloadRetry.outcome(of: FileHashMismatchError(path: "a", expected: "1", actual: "2")), .retry)
        XCTAssertEqual(CourseDownloadRetry.outcome(of: ManifestHashMismatchError(expected: "1", actual: "2")), .retry)
    }

    func testDiskErrorsAreRetried() {
        XCTAssertEqual(CourseDownloadRetry.outcome(of: CocoaError(.fileWriteOutOfSpace)), .retry)
        XCTAssertEqual(CourseDownloadRetry.outcome(of: POSIXError(.ENOSPC)), .retry)
    }

    func testBackoffIsWorkManagersExponentialFromThirtySecondsUpToFiveHours() {
        XCTAssertEqual(CourseDownloadRetry.delay(attempt: 1), 30)
        XCTAssertEqual(CourseDownloadRetry.delay(attempt: 2), 60)
        XCTAssertEqual(CourseDownloadRetry.delay(attempt: 3), 120)
        XCTAssertEqual(CourseDownloadRetry.delay(attempt: 10), 15_360)
        XCTAssertEqual(CourseDownloadRetry.delay(attempt: 11), 18_000)
        XCTAssertEqual(CourseDownloadRetry.delay(attempt: 100), 18_000)
    }

    // MARK: One file, tried again

    func testATransientFileFailureIsTriedUpToThreeTimes() async throws {
        let fetcher = ScriptedFetcher([CdnFetchError(url: "u", status: 503), URLError(.timedOut), nil])
        let sleeps = Recorder<TimeInterval>()
        let retrying = RetryingContentFetcher(fetcher, retryDelay: 1, sleep: { sleeps.add($0) })
        let data = try await retrying.fetch(URL(string: "https://cdn.test/a.json")!)
        XCTAssertEqual(data, Data("ok".utf8))
        XCTAssertEqual(fetcher.calls, 3)
        XCTAssertEqual(sleeps.all, [1, 2])
    }

    func testA404IsNotFetchedAgain() async {
        let fetcher = ScriptedFetcher([CdnFetchError(url: "u", status: 404), nil])
        let retrying = RetryingContentFetcher(fetcher, sleep: { _ in })
        do {
            _ = try await retrying.fetch(URL(string: "https://cdn.test/a.json")!)
            XCTFail("expected a 404")
        } catch {
            XCTAssertEqual(error as? CdnFetchError, CdnFetchError(url: "u", status: 404))
        }
        XCTAssertEqual(fetcher.calls, 1)
    }

    // MARK: The job record

    func testJobsOutliveTheProcessInUserDefaults() throws {
        let suite = "CourseDownloadStateTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let plan = CourseDownloadPlan(choice: OfflineDownloadChoice(text: .wholeCourse, audio: .currentUnit, voices: ["v1"]), currentUnitKey: "u2")
        let job = CourseDownloadJob(course: course, plan: plan, kind: .update, unmeteredOnly: true, cancelled: true)
        UserDefaultsCourseDownloadJobStore(defaults: defaults).save(job)
        let other = CourseDownloadJob(course: CourseRef(code: "ar", version: 1, manifestSha256: "a"), plan: CourseDownloadPlan(), kind: .first)
        UserDefaultsCourseDownloadJobStore(defaults: defaults).save(other)

        let reopened = UserDefaultsCourseDownloadJobStore(defaults: defaults)
        XCTAssertEqual(reopened.jobs(), [other, job])
        reopened.remove(courseCode: "ar")
        XCTAssertEqual(UserDefaultsCourseDownloadJobStore(defaults: defaults).jobs(), [job])
    }

    func testANewVersionOfACourseReplacesItsJob() {
        let store = InMemoryCourseDownloadJobStore()
        store.save(CourseDownloadJob(course: course, plan: CourseDownloadPlan(), kind: .first))
        var next = course
        next.version = 4
        store.save(CourseDownloadJob(course: next, plan: CourseDownloadPlan(), kind: .update))
        XCTAssertEqual(store.jobs().map { $0.version }, [4])
    }

    func testAPlanStandsForTheSavedChoiceAroundTheCurrentUnit() {
        let plan = CourseDownloadPlan(choice: OfflineDownloadChoice(text: .currentAndNextTwo, audio: .currentUnit, voices: ["v1"]), currentUnitKey: "u2")
        XCTAssertEqual(
            plan.selection(unitIds: ["u1", "u2", "u3", "u4", "u5"]),
            DownloadSelection(text: .units(["u2", "u3", "u4"]), audio: .units(["u2"]), voices: ["v1"]))
        XCTAssertEqual(CourseDownloadPlan(currentUnitKey: "u1").selection(unitIds: ["u1", "u2"]), DownloadSelection(text: .units(["u1"])))
    }

    // MARK: The downloader reads through its fetcher

    func testTheRunnerDownloadsThroughTheInjectedFetcher() async throws {
        let manifest = "{\"courseCode\":\"fa\",\"version\":3,\"units\":[],\"lexemeIndexPath\":\"lexemes.json\"}"
        let sha = Sha256.hex(Data(manifest.utf8))
        let fetcher = MapFetcher(["/course/fa/v3/manifest.json": manifest, "/course/fa/v3/lexemes.json": "{}"])
        let store = InMemoryContentStore()
        let cdn = CdnClient(baseURL: URL(string: "https://cdn.test")!)
        let runner = CourseDownloaderRunner(downloader: CourseDownloader(cdn: cdn, store: store, fetcher: fetcher))
        let job = CourseDownloadJob(course: CourseRef(code: "fa", version: 3, manifestSha256: sha), plan: CourseDownloadPlan(), kind: .first)

        let before = await runner.isDownloaded(job)
        XCTAssertFalse(before)
        try await runner.run(job) { _ in }
        let after = await runner.isDownloaded(job)
        XCTAssertTrue(after)
        XCTAssertEqual(Set(fetcher.paths.all), ["/course/fa/v3/manifest.json", "/course/fa/v3/lexemes.json"])
        XCTAssertTrue(store.keys.contains("course/fa/v3/.complete"))
    }
}

private enum TestKey: String, CodingKey {
    case units
}

private struct Unknown: Error {}

final class Recorder<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [T] = []

    func add(_ item: T) {
        lock.lock()
        items.append(item)
        lock.unlock()
    }

    var all: [T] {
        lock.lock()
        defer { lock.unlock() }
        return items
    }
}

/// Fails with each scripted error in turn; nil answers "ok".
private final class ScriptedFetcher: ContentFetcher, @unchecked Sendable {
    private let lock = NSLock()
    private var script: [Error?]
    private var count = 0

    init(_ script: [Error?]) {
        self.script = script
    }

    var calls: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }

    func fetch(_ url: URL) async throws -> Data {
        lock.lock()
        let index = count
        count += 1
        let error = index < script.count ? script[index] : nil
        lock.unlock()
        if let error { throw error }
        return Data("ok".utf8)
    }
}

private struct MapFetcher: ContentFetcher {
    let files: [String: String]
    let paths = Recorder<String>()

    init(_ files: [String: String]) {
        self.files = files
    }

    func fetch(_ url: URL) async throws -> Data {
        paths.add(url.path)
        guard let body = files[url.path] else { throw CdnFetchError(url: url.absoluteString, status: 404) }
        return Data(body.utf8)
    }
}
