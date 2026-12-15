import XCTest
import QModel
import QNetwork
@testable import QData

private final class ProgressEvents: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [DownloadProgress] = []

    func record(_ progress: DownloadProgress) {
        lock.lock()
        items.append(progress)
        lock.unlock()
    }

    var all: [DownloadProgress] {
        lock.lock()
        defer { lock.unlock() }
        return items
    }
}

/// The download of an update stays out of use until it is whole, and goes unit by unit with checkpoints.
final class UnitCheckpointTests: XCTestCase {
    private func sha(_ body: String) -> String { Sha256.hex(Data(body.utf8)) }

    private let manifestJSON = "{\"courseCode\":\"fa\",\"version\":3,\"units\":[" +
        "{\"id\":\"u1\",\"path\":\"units/u1.json\"},{\"id\":\"u2\",\"path\":\"units/u2.json\"},{\"id\":\"u3\",\"path\":\"units/u3.json\"}]," +
        "\"lexemeIndexPath\":\"lexemes.json\",\"themeIndexPath\":\"themes.json\",\"audioIndexPath\":\"audio.json\",\"verbIndexPath\":\"verbs.json\"}"

    private var course: CourseRef { CourseRef(code: "fa", version: 3, manifestSha256: sha(manifestJSON)) }

    /// Three units, one lesson each, each lesson playing its own recording in voice v1.
    private func files() -> [String: String] {
        var files: [String: String] = [
            "/course/fa/v3/manifest.json": manifestJSON,
            "/course/fa/v3/lexemes.json": "{}",
            "/course/fa/v3/verbs.json": "{}",
            "/course/fa/v3/themes.json": "{\"themes\":[]}",
            "/course/fa/v3/audio.json": "{\"voices\":[{\"id\":\"v1\",\"name\":\"V\"}],\"phrases\":[]}",
        ]
        for n in 1...3 {
            files["/course/fa/v3/units/u\(n).json"] =
                "{\"id\":\"u\(n)\",\"title\":\"U\(n)\",\"positions\":[{\"skills\":[{\"id\":\"s\(n)\",\"path\":\"skills/s\(n).json\"}]}]}"
            files["/course/fa/v3/skills/s\(n).json"] =
                "{\"exercises\":[{\"promptAudio\":{\"v1\":[\"../../../audio/\(sha("r\(n)")).mp3\"]}}]}"
            files["/audio/\(sha("r\(n)")).mp3"] = "r\(n)"
        }
        return files
    }

    private func serve(_ files: [String: String], missing: Set<String> = []) {
        StubURLProtocol.install { request in
            guard let path = request.url?.path, !missing.contains(path), let body = files[path] else { return StubResponse(404) }
            return StubResponse(200, body)
        }
    }

    private func makeDownloader(_ store: ContentFileStore, parallelism: Int = 3) -> CourseDownloader {
        let session = StubURLProtocol.makeSession()
        let cdn = CdnClient(baseURL: URL(string: "https://cdn.test")!, session: session)
        return CourseDownloader(cdn: cdn, store: store, session: session, parallelism: parallelism, retryDelay: 0)
    }

    private let all = DownloadSelection(text: .units(["u1", "u2", "u3"]), audio: .units(["u1", "u2", "u3"]), voices: ["v1"])

    private func download(_ downloader: CourseDownloader, _ selection: DownloadSelection, from unit: String? = nil) async throws {
        try await downloader.download(
            courseCode: "fa", version: 3, manifestSha256: course.manifestSha256, selection: selection, currentUnitId: unit)
    }

    private func checkpoint(_ store: ContentFileStore, _ unit: String) throws -> UnitCheckpoint? {
        guard let data = try store.read(ContentStoreKeys.unitCheckpoint(courseCode: "fa", version: 3, unitId: unit)) else { return nil }
        return try JSONDecoder().decode(UnitCheckpoint.self, from: data)
    }

    private var requestedPaths: [String] { StubURLProtocol.requests.compactMap { $0.url?.path } }

    // MARK: An update stays out of use until it is whole

    func testAnUpdateStaysOutOfUseUntilItsBaseAndSelectionAreIn() async throws {
        let store = InMemoryContentStore()
        let older = CourseRef(code: "fa", version: 2, manifestSha256: "sha2")
        try ContentStoreKeys.markComplete(store, courseCode: "fa", version: 2, manifestSha256: "sha2")
        serve(files(), missing: ["/audio/\(sha("r2")).mp3"])
        let downloader = makeDownloader(store)
        do {
            try await download(downloader, all)
            XCTFail("expected the missing recording to fail the download")
        } catch let error as CdnFetchError {
            XCTAssertEqual(error.status, 404)
        }
        XCTAssertTrue(downloader.isComplete(courseCode: "fa", version: 3, manifestSha256: course.manifestSha256))
        XCTAssertFalse(DownloadedCourses.isDownloaded(course, store: store))
        XCTAssertEqual(DownloadedCourses.contentCourse(course, store: store), older)

        serve(files())
        try await download(downloader, all)
        XCTAssertTrue(DownloadedCourses.isDownloaded(course, store: store))
        XCTAssertEqual(DownloadedCourses.contentCourse(course, store: store), course)
        XCTAssertTrue(DownloadedCourses.isDownloaded(older, store: store), "the older version is left as it was")
    }

    func testAnUpdateDownloadedAsTheBaseAloneStaysOutOfUse() async throws {
        let store = InMemoryContentStore()
        try ContentStoreKeys.markComplete(store, courseCode: "fa", version: 2, manifestSha256: "sha2")
        serve(files())
        try await download(makeDownloader(store), .base)
        XCTAssertFalse(DownloadedCourses.isDownloaded(course, store: store))
        XCTAssertNil(try store.read(ContentStoreKeys.selectionMarker(courseCode: "fa", version: 3)),
                     "an update's base alone records no selection, which would count as whole")
    }

    func testAFirstDownloadIsInUseOnceItsBaseIsIn() async throws {
        let store = InMemoryContentStore()
        serve(files(), missing: ["/audio/\(sha("r2")).mp3"])
        do {
            try await download(makeDownloader(store), all)
            XCTFail("expected the missing recording to fail the download")
        } catch {}
        XCTAssertTrue(DownloadedCourses.isDownloaded(course, store: store))

        let fresh = InMemoryContentStore()
        serve(files())
        try await download(makeDownloader(fresh), .base)
        XCTAssertTrue(DownloadedCourses.isDownloaded(course, store: fresh))
    }

    // MARK: Unit by unit

    func testUnitsComeFromTheLearnersUnitThenTheOnesAfterThenBefore() async throws {
        let store = InMemoryContentStore()
        serve(files())
        try await download(makeDownloader(store, parallelism: 1), all, from: "u2")
        let order = requestedPaths.compactMap { path -> String? in
            if path.contains("/skills/") { return String(path.split(separator: "/").last ?? "") }
            if path.hasPrefix("/audio/") { return ["r1", "r2", "r3"].first { path.contains(sha($0)) } }
            return nil
        }
        XCTAssertEqual(order, ["s2.json", "r2", "s3.json", "r3", "s1.json", "r1"])
        for unit in ["u1", "u2", "u3"] {
            let saved = try checkpoint(store, unit)
            XCTAssertEqual(saved?.voices, ["v1"])
            XCTAssertEqual(saved?.text, true)
        }
    }

    func testResumeSkipsACheckpointedUnitWithoutReadingItsFiles() async throws {
        let store = InMemoryContentStore()
        serve(files())
        try await download(makeDownloader(store), all)
        let selectionKey = ContentStoreKeys.selectionMarker(courseCode: "fa", version: 3)
        try store.remove(selectionKey)
        // Checked file by file, this recording would no longer verify; the checkpoint vouches for it unread.
        try store.write(Data("junk".utf8), to: "audio/\(sha("r1")).mp3")

        serve(files())
        let events = ProgressEvents()
        try await makeDownloader(store).download(
            courseCode: "fa", version: 3, manifestSha256: course.manifestSha256, selection: all) { events.record($0) }
        XCTAssertEqual(requestedPaths, [])
        XCTAssertEqual(try store.read("audio/\(sha("r1")).mp3"), Data("junk".utf8))
        XCTAssertNotNil(try store.read(selectionKey))
        let last = try XCTUnwrap(events.all.last)
        XCTAssertEqual(last.done, last.discovered)
        XCTAssertEqual(last.done, 6)
    }

    func testACheckpointWhoseFileIsGoneFallsBackToTheFiles() async throws {
        let store = InMemoryContentStore()
        serve(files())
        try await download(makeDownloader(store), all)
        try store.remove(ContentStoreKeys.selectionMarker(courseCode: "fa", version: 3))
        // Another version's prune took a shared recording.
        try store.remove("audio/\(sha("r3")).mp3")

        serve(files())
        try await download(makeDownloader(store), all)
        XCTAssertEqual(requestedPaths, ["/audio/\(sha("r3")).mp3"])
    }

    func testACheckpointInOtherVoicesFallsBackToTheFiles() async throws {
        let store = InMemoryContentStore()
        serve(files())
        let downloader = makeDownloader(store)
        try await download(downloader, DownloadSelection(text: .units(["u1"])))
        XCTAssertEqual(try checkpoint(store, "u1")?.voices, [])

        serve(files())
        try await download(downloader, DownloadSelection(text: .units(["u1"]), audio: .units(["u1"]), voices: ["v1"]))
        XCTAssertEqual(requestedPaths, ["/audio/\(sha("r1")).mp3"])
        XCTAssertEqual(try checkpoint(store, "u1")?.voices, ["v1"])
    }

    func testOneFailingUnitDoesNotStopTheOthers() async throws {
        let store = InMemoryContentStore()
        serve(files(), missing: ["/course/fa/v3/skills/s1.json"])
        do {
            try await download(makeDownloader(store), DownloadSelection(text: .units(["u1", "u2", "u3"])))
            XCTFail("expected unit 1's lesson to fail the download")
        } catch let error as CdnFetchError {
            XCTAssertEqual(error.status, 404)
        }
        XCTAssertNil(try checkpoint(store, "u1"))
        XCTAssertNotNil(try checkpoint(store, "u2"))
        XCTAssertNotNil(try checkpoint(store, "u3"))
        XCTAssertTrue(store.keys.isSuperset(of: ["course/fa/v3/skills/s2.json", "course/fa/v3/skills/s3.json"]))
        XCTAssertNil(try store.read(ContentStoreKeys.selectionMarker(courseCode: "fa", version: 3)))
    }

    func testTheDownloadStopsAfterTooManyFailuresInARow() async throws {
        let store = InMemoryContentStore()
        var served = files()
        // Seven lessons in unit 1, none of which can be fetched.
        let skills = (1...7).map { "{\"id\":\"k\($0)\",\"path\":\"skills/k\($0).json\"}" }.joined(separator: ",")
        served["/course/fa/v3/units/u1.json"] = "{\"id\":\"u1\",\"title\":\"U1\",\"positions\":[{\"skills\":[\(skills)]}]}"
        serve(served)
        do {
            try await download(makeDownloader(store, parallelism: 1), DownloadSelection(text: .units(["u1", "u2", "u3"])))
            XCTFail("expected the download to fail")
        } catch {}
        let lessons = requestedPaths.filter { $0.contains("/skills/") }
        XCTAssertEqual(lessons.count, CourseDownloader.maxFailuresInARow)
        XCTAssertNil(try checkpoint(store, "u2"))
    }

    func testPruneDropsACheckpointThatNamedARemovedFile() async throws {
        let store = InMemoryContentStore()
        serve(files())
        let downloader = makeDownloader(store)
        let window = DownloadSelection(text: .units(["u1", "u2"]), audio: .units(["u1", "u2"]), voices: ["v1"])
        try await download(downloader, window)
        XCTAssertNotNil(try checkpoint(store, "u1"))

        let next = DownloadSelection(text: .units(["u2"]), audio: .units(["u2"]), voices: ["v1"])
        try await downloader.prune(courseCode: "fa", version: 3, manifestSha256: course.manifestSha256, from: window, to: next)
        XCTAssertNil(try checkpoint(store, "u1"))
        XCTAssertNotNil(try checkpoint(store, "u2"))
    }

    func testTheRunnerLeavesAnIncompleteUpdateUnpruned() async throws {
        let store = InMemoryContentStore()
        try ContentStoreKeys.markComplete(store, courseCode: "fa", version: 2, manifestSha256: "sha2")
        serve(files())
        let downloader = makeDownloader(store)
        // An earlier pass recorded the base alone: the update is not in use yet.
        try await download(downloader, DownloadSelection(text: .units(["u1"])))
        try store.remove(ContentStoreKeys.usableMarker(courseCode: "fa", version: 3))
        try store.remove(ContentStoreKeys.selectionMarker(courseCode: "fa", version: 3))
        XCTAssertFalse(downloader.isUsable(courseCode: "fa", version: 3, manifestSha256: course.manifestSha256))

        serve(files())
        let runner = CourseDownloaderRunner(downloader: downloader)
        let job = CourseDownloadJob(course: course, plan: CourseDownloadPlan(currentUnitKey: "u2"), kind: .update)
        try await runner.run(job) { _ in }
        XCTAssertTrue(store.keys.contains("course/fa/v3/skills/s1.json"), "nothing pruned while the update was incomplete")
        XCTAssertTrue(store.keys.contains("course/fa/v3/skills/s2.json"))
        XCTAssertTrue(DownloadedCourses.isDownloaded(course, store: store))
    }

    // MARK: A checkpoint records which plan picked its recordings

    func testACheckpointCoversOnlyTheSameKindOfAudioPlan() {
        let whole = UnitCheckpoint(text: true, voices: ["v1"], wholeAudio: true, keys: [])
        XCTAssertTrue(whole.covers(text: true, voices: ["v1"], wholeAudio: true))
        XCTAssertFalse(whole.covers(text: true, voices: ["v1"], wholeAudio: false))
        let window = UnitCheckpoint(text: true, voices: ["v1"], wholeAudio: false, keys: [])
        XCTAssertFalse(window.covers(text: true, voices: ["v1"], wholeAudio: true))
        let older = UnitCheckpoint(text: true, voices: ["v1"], wholeAudio: nil, keys: [])
        XCTAssertFalse(older.covers(text: true, voices: ["v1"], wholeAudio: false), "a checkpoint without the plan kind is checked file by file")
        XCTAssertTrue(older.covers(text: true, voices: [], wholeAudio: nil), "lessons alone need no plan kind")
    }

    func testAWholeCourseCheckpointDoesNotStandInForAWindowPlan() async throws {
        let store = InMemoryContentStore()
        var served = files()
        // Unit 1's lesson introduces a word whose recording only a window plan fetches.
        let word = "/audio/\(sha("w1")).mp3"
        served["/course/fa/v3/lexemes.json"] = "{\"w1\":{\"audio\":{\"v1\":[\"../../..\(word)\"]}}}"
        served["/course/fa/v3/skills/s1.json"] =
            "{\"newLexemes\":[\"w1\"],\"exercises\":[{\"promptAudio\":{\"v1\":[\"../../../audio/\(sha("r1")).mp3\"]}}]}"
        served[word] = "w1"
        serve(served)
        let downloader = makeDownloader(store)
        try await download(downloader, DownloadSelection(text: .units(["u1"]), audio: .whole, voices: ["v1"]))
        XCTAssertEqual(try checkpoint(store, "u1")?.wholeAudio, true)
        XCTAssertFalse(store.keys.contains(String(word.dropFirst())))

        serve(served)
        try await download(downloader, DownloadSelection(text: .units(["u1"]), audio: .units(["u1"]), voices: ["v1"]))
        XCTAssertTrue(store.keys.contains(String(word.dropFirst())), "the window plan fetched the word recording")
        XCTAssertEqual(try checkpoint(store, "u1")?.wholeAudio, false)
    }
}
