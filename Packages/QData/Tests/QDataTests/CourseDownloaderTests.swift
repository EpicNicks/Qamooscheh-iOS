import XCTest
import QModel
import QNetwork
@testable import QData

private final class ProgressLog: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [DownloadProgress] = []
    var onEvent: (@Sendable (DownloadProgress) -> Void)?

    func record(_ progress: DownloadProgress) {
        lock.lock()
        items.append(progress)
        let callback = onEvent
        lock.unlock()
        callback?(progress)
    }

    var all: [DownloadProgress] {
        lock.lock()
        defer { lock.unlock() }
        return items
    }
}

private final class TaskBox: @unchecked Sendable {
    private let lock = NSLock()
    private var task: Task<Void, Error>?
    private var cancelRequested = false

    func set(_ value: Task<Void, Error>) {
        lock.lock()
        task = value
        let pending = cancelRequested
        lock.unlock()
        if pending { value.cancel() }
    }

    func cancel() {
        lock.lock()
        cancelRequested = true
        let current = task
        lock.unlock()
        current?.cancel()
    }
}

final class CourseDownloaderTests: XCTestCase {
    private let audioBody = "audio-one"
    private let variantBody = "audio-variant"
    private var audioSha: String { Sha256.hex(Data(audioBody.utf8)) }
    private var variantSha: String { Sha256.hex(Data(variantBody.utf8)) }

    private let manifestJSON = "{\"courseCode\":\"fa\",\"version\":3,\"units\":[{\"id\":\"u1\",\"path\":\"units/u1.json\"}],\"lexemeIndexPath\":\"lexemes.json\",\"themeIndexPath\":\"themes.json\",\"audioIndexPath\":\"audio.json\",\"verbIndexPath\":\"verbs.json\"}"

    /// URL path to body for every file the fixture course serves.
    private func fixture() -> [String: String] {
        let audioPath = "../../../audio/\(audioSha).mp3"
        let variantPath = "../../../audio/\(variantSha).mp3"
        return [
            "/course/fa/v3/manifest.json": manifestJSON,
            "/course/fa/v3/units/u1.json": "{\"id\":\"u1\",\"title\":\"U\",\"positions\":[{\"skills\":[{\"id\":\"s1\",\"path\":\"skills/s1.json\"}]}]}",
            "/course/fa/v3/lexemes.json": "{}",
            "/course/fa/v3/verbs.json": "{}",
            "/course/fa/v3/themes.json": "{\"themes\":[{\"id\":\"t1\",\"lessons\":[{\"id\":\"l1\",\"path\":\"lessons/l1.json\"}]}]}",
            "/course/fa/v3/audio.json": "{\"voices\":[{\"id\":\"v1\",\"name\":\"V\"}],\"phrases\":[{\"text\":\"x\",\"voice\":\"v1\",\"path\":\"\(audioPath)\"}]}",
            "/course/fa/v3/skills/s1.json": "{\"exercises\":[{\"answerVariantAudio\":[{\"v1\":[\"\(variantPath)\"]}]}]}",
            "/course/fa/v3/lessons/l1.json": "{\"exercises\":[]}",
            "/audio/\(audioSha).mp3": audioBody,
            "/audio/\(variantSha).mp3": variantBody,
        ]
    }

    private func serve(_ files: [String: String]) {
        StubURLProtocol.install { request in
            guard let path = request.url?.path, let body = files[path] else { return StubResponse(404) }
            return StubResponse(200, body)
        }
    }

    private func makeDownloader(_ store: ContentFileStore, parallelism: Int = 3) -> CourseDownloader {
        let session = StubURLProtocol.makeSession()
        let cdn = CdnClient(baseURL: URL(string: "https://cdn.test")!, session: session)
        return CourseDownloader(cdn: cdn, store: store, session: session, parallelism: parallelism)
    }

    private var manifestSha: String { Sha256.hex(Data(manifestJSON.utf8)) }

    private let expectedKeys: (String, String) -> Set<String> = { audio, variant in
        [
            "course/fa/v3/units/u1.json", "course/fa/v3/lexemes.json", "course/fa/v3/verbs.json",
            "course/fa/v3/themes.json", "course/fa/v3/audio.json", "course/fa/v3/skills/s1.json",
            "course/fa/v3/lessons/l1.json", "audio/\(audio).mp3", "audio/\(variant).mp3",
            "course/fa/v3/.complete", "course/fa/v3/manifest.json", "course/fa/v3/.selection",
            "course/fa/v3/.usable", "course/fa/v3/.units/u1.json",
        ]
    }

    /// Every unit, the theme lessons and voice v1: what the old whole-course download held.
    private let whole = DownloadSelection(text: .whole, audio: .whole, voices: ["v1"])

    func testWholeCourseStoresEveryFileAndMarksComplete() async throws {
        serve(fixture())
        let store = InMemoryContentStore()
        let log = ProgressLog()
        let downloader = makeDownloader(store)
        try await downloader.download(courseCode: "fa", version: 3, manifestSha256: manifestSha, selection: whole) { log.record($0) }

        XCTAssertEqual(store.keys, expectedKeys(audioSha, variantSha))
        XCTAssertTrue(downloader.isComplete(courseCode: "fa", version: 3, manifestSha256: manifestSha))
        XCTAssertEqual(try store.read("course/fa/v3/manifest.json"), Data(manifestJSON.utf8))
        let last = try XCTUnwrap(log.all.last)
        XCTAssertEqual(last.done, last.discovered)
        XCTAssertEqual(last.done, 9)
    }

    func testJourneyBasicsComesWithTheBaseAndItsRecordingsWithAnyVoice() async throws {
        let basicsBody = "audio-basics"
        let basicsAudio = Sha256.hex(Data(basicsBody.utf8))
        let manifest = manifestJSON.replacingOccurrences(
            of: "\"verbIndexPath\"", with: "\"basicsPath\":\"basics.json\",\"verbIndexPath\"")
        var files = fixture()
        files["/course/fa/v3/manifest.json"] = manifest
        files["/course/fa/v3/basics.json"] = "{\"lessons\":[{\"key\":\"a\",\"title\":\"A\",\"cards\":[{\"text\":\"t\",\"examples\":[{\"show\":\"x\",\"audio\":{\"v1\":[\"../../../audio/\(basicsAudio).mp3\"]}}]}],\"questions\":[]}]}"
        files["/audio/\(basicsAudio).mp3"] = basicsBody
        serve(files)
        let sha = Sha256.hex(Data(manifest.utf8))

        let silent = InMemoryContentStore()
        try await makeDownloader(silent).download(
            courseCode: "fa", version: 3, manifestSha256: sha, selection: DownloadSelection(text: .whole)) { _ in }
        XCTAssertTrue(silent.exists("course/fa/v3/basics.json"))
        XCTAssertFalse(silent.exists("audio/\(basicsAudio).mp3"))

        let store = InMemoryContentStore()
        try await makeDownloader(store).download(
            courseCode: "fa", version: 3, manifestSha256: sha,
            selection: DownloadSelection(text: .whole, audio: .units(["u1"]), voices: ["v1"])) { _ in }
        XCTAssertTrue(store.exists("audio/\(basicsAudio).mp3"))
        XCTAssertFalse(store.exists("audio/\(audioSha).mp3"), "the whole-course phrases stay out of a window")
    }

    /// The downloader with every kept file on a background session that serves the fixture; reads stay foreground.
    private func makeBackgroundDownloader(
        _ store: ContentFileStore, _ files: [String: String], session: FakeTransferSession = FakeTransferSession()
    ) -> CourseDownloader {
        let downloads = BackgroundContentDownloads(store: store, identifier: "test", events: BackgroundSessionEvents()) { _ in session }
        session.onResume = { [weak downloads] task in
            DispatchQueue.global().async {
                guard let downloads, let key = TransferTag(task.taskDescription)?.key else { return }
                let body = files[task.url.path]
                let location = (try? temporaryDownload(body ?? "")) ?? URL(fileURLWithPath: "/nonexistent")
                downloads.finished(
                    taskIdentifier: task.taskIdentifier, key: key, url: task.url, status: body == nil ? 404 : 200, location: location)
                downloads.completed(taskIdentifier: task.taskIdentifier, key: key, error: nil)
            }
        }
        let foreground = StubURLProtocol.makeSession()
        let cdn = CdnClient(baseURL: URL(string: "https://cdn.test")!, session: foreground)
        return CourseDownloader(
            cdn: cdn, store: store, fetcher: URLSessionContentFetcher(session: foreground), files: downloads, retryDelay: 0)
    }

    func testBackgroundSessionLandsEveryFileThenWritesCheckpointAndMarkers() async throws {
        serve(fixture())
        let store = InMemoryContentStore()
        let session = FakeTransferSession()
        let downloader = makeBackgroundDownloader(store, fixture(), session: session)
        try await downloader.download(courseCode: "fa", version: 3, manifestSha256: manifestSha, selection: whole)

        XCTAssertEqual(store.keys, expectedKeys(audioSha, variantSha))
        XCTAssertTrue(downloader.isUsable(courseCode: "fa", version: 3, manifestSha256: manifestSha))
        // Every kept file went through the background session, once, tagged with its course version and store key.
        let tags = session.created.compactMap { TransferTag($0.taskDescription) }
        XCTAssertEqual(tags.count, session.created.count)
        XCTAssertTrue(tags.allSatisfy { $0.courseCode == "fa" && $0.version == 3 })
        let tagged = tags.map { $0.key }
        XCTAssertEqual(tagged.count, Set(tagged).count)
        XCTAssertEqual(Set(tagged), expectedKeys(audioSha, variantSha).subtracting([
            "course/fa/v3/.complete", "course/fa/v3/manifest.json", "course/fa/v3/.selection",
            "course/fa/v3/.usable", "course/fa/v3/.units/u1.json",
        ]))
    }

    func testBackgroundFailureLeavesNoSelectionOrCheckpoint() async throws {
        var files = fixture()
        files["/audio/\(variantSha).mp3"] = nil
        serve(fixture())
        let store = InMemoryContentStore()
        let downloader = makeBackgroundDownloader(store, files)
        do {
            try await downloader.download(courseCode: "fa", version: 3, manifestSha256: manifestSha, selection: whole)
            XCTFail("expected a failure")
        } catch let error as CdnFetchError {
            XCTAssertEqual(error.status, 404)
        }
        XCTAssertTrue(downloader.isComplete(courseCode: "fa", version: 3, manifestSha256: manifestSha))
        XCTAssertNil(downloader.appliedSelection(courseCode: "fa", version: 3))
        XCTAssertFalse(store.keys.contains("course/fa/v3/.units/u1.json"))
    }

    func testProgressIsMonotonic() async throws {
        serve(fixture())
        let log = ProgressLog()
        try await makeDownloader(InMemoryContentStore()).download(courseCode: "fa", version: 3, manifestSha256: manifestSha, selection: whole) { log.record($0) }

        let events = log.all
        XCTAssertFalse(events.isEmpty)
        var previous = DownloadProgress(done: 0, discovered: 0)
        for event in events {
            XCTAssertGreaterThanOrEqual(event.done, previous.done)
            XCTAssertGreaterThanOrEqual(event.discovered, previous.discovered)
            XCTAssertLessThanOrEqual(event.done, event.discovered)
            previous = event
        }
    }

    func testHashMismatchDiscardsFileAndFailsWithoutRecordingTheSelection() async throws {
        var files = fixture()
        files["/audio/\(audioSha).mp3"] = "tampered"
        serve(files)
        let store = InMemoryContentStore()
        let downloader = makeDownloader(store)
        do {
            try await downloader.download(courseCode: "fa", version: 3, manifestSha256: manifestSha, selection: whole)
            XCTFail("expected hash mismatch")
        } catch let error as FileHashMismatchError {
            XCTAssertEqual(error.path, "audio/\(audioSha).mp3")
            XCTAssertEqual(error.expected, audioSha)
        }
        XCTAssertFalse(store.keys.contains("audio/\(audioSha).mp3"))
        // The base verified, so the version opens; the audio choice is retried on the next sync.
        XCTAssertTrue(downloader.isComplete(courseCode: "fa", version: 3, manifestSha256: manifestSha))
        XCTAssertNil(downloader.appliedSelection(courseCode: "fa", version: 3))
    }

    func testResumeSkipsFilesAlreadyPresentAndVerified() async throws {
        serve(fixture())
        let store = InMemoryContentStore()
        try await makeDownloader(store).download(courseCode: "fa", version: 3, manifestSha256: manifestSha, selection: whole)
        try store.remove("course/fa/v3/.complete")

        serve(fixture())
        try await makeDownloader(store).download(courseCode: "fa", version: 3, manifestSha256: manifestSha, selection: whole)

        // The stored manifest still verifies against the hash, so nothing is fetched.
        let paths = StubURLProtocol.requests.compactMap { $0.url?.path }
        XCTAssertEqual(paths, [])
        XCTAssertTrue(store.keys.contains("course/fa/v3/.complete"))
    }

    func testResumeRefetchesCorruptAudioOnly() async throws {
        serve(fixture())
        let store = InMemoryContentStore()
        try await makeDownloader(store).download(courseCode: "fa", version: 3, manifestSha256: manifestSha, selection: whole)
        try store.remove("course/fa/v3/.complete")
        try store.write(Data("junk".utf8), to: "audio/\(audioSha).mp3")

        serve(fixture())
        try await makeDownloader(store).download(courseCode: "fa", version: 3, manifestSha256: manifestSha, selection: whole)

        let paths = StubURLProtocol.requests.compactMap { $0.url?.path }
        XCTAssertEqual(Set(paths), ["/audio/\(audioSha).mp3"])
        XCTAssertEqual(try store.read("audio/\(audioSha).mp3"), Data(audioBody.utf8))
    }

    func testCompleteVersionIsNotFetchedAgain() async throws {
        serve(fixture())
        let store = InMemoryContentStore()
        let downloader = makeDownloader(store)
        try await downloader.download(courseCode: "fa", version: 3, manifestSha256: manifestSha, selection: whole)
        serve(fixture())
        try await downloader.download(courseCode: "fa", version: 3, manifestSha256: manifestSha, selection: whole)
        XCTAssertTrue(StubURLProtocol.requests.isEmpty)
    }

    func testBaseHoldsManifestIndexesAndEveryUnitButNoLessonsOrAudio() async throws {
        serve(fixture())
        let store = InMemoryContentStore()
        let downloader = makeDownloader(store)
        try await downloader.download(courseCode: "fa", version: 3, manifestSha256: manifestSha)
        XCTAssertEqual(store.keys, [
            "course/fa/v3/units/u1.json", "course/fa/v3/lexemes.json", "course/fa/v3/verbs.json",
            "course/fa/v3/themes.json", "course/fa/v3/audio.json", "course/fa/v3/manifest.json",
            "course/fa/v3/.complete", "course/fa/v3/.selection",
        ])
        XCTAssertTrue(downloader.isComplete(courseCode: "fa", version: 3, manifestSha256: manifestSha))
        XCTAssertEqual(downloader.appliedSelection(courseCode: "fa", version: 3), .base)
    }

    func testUnitTextWithoutAudioTakesOnlyThatUnitsLessons() async throws {
        serve(fixture())
        let store = InMemoryContentStore()
        try await makeDownloader(store).download(
            courseCode: "fa", version: 3, manifestSha256: manifestSha, selection: DownloadSelection(text: .units(["u1"])))
        XCTAssertTrue(store.keys.contains("course/fa/v3/skills/s1.json"))
        XCTAssertFalse(store.keys.contains("course/fa/v3/lessons/l1.json"))
        XCTAssertFalse(store.keys.contains { $0.hasPrefix("audio/") })
    }

    func testUnitAudioTakesTheTickedVoicesRecordingsOfThatUnit() async throws {
        let other = "audio-other-voice"
        let otherSha = Sha256.hex(Data(other.utf8))
        var files = fixture()
        files["/course/fa/v3/skills/s1.json"] = "{\"exercises\":[{\"answerVariantAudio\":[{\"v1\":[\"../../../audio/\(variantSha).mp3\"],\"v2\":[\"../../../audio/\(otherSha).mp3\"]}]}]}"
        files["/audio/\(otherSha).mp3"] = other
        files["/course/fa/v3/audio.json"] = "{\"voices\":[{\"id\":\"v1\",\"name\":\"V\"},{\"id\":\"v2\",\"name\":\"W\"}],\"phrases\":[]}"
        serve(files)
        let store = InMemoryContentStore()
        try await makeDownloader(store).download(
            courseCode: "fa", version: 3, manifestSha256: manifestSha,
            selection: DownloadSelection(text: .units(["u1"]), audio: .units(["u1"]), voices: ["v1"]))
        XCTAssertTrue(store.keys.contains("audio/\(variantSha).mp3"))
        XCTAssertFalse(store.keys.contains("audio/\(otherSha).mp3"))
    }

    func testPruneRemovesWhatLeftTheSelectionAndKeepsTheBase() async throws {
        serve(fixture())
        let store = InMemoryContentStore()
        let downloader = makeDownloader(store)
        let window = DownloadSelection(text: .units(["u1"]), audio: .units(["u1"]), voices: ["v1"])
        try await downloader.download(courseCode: "fa", version: 3, manifestSha256: manifestSha, selection: window)
        XCTAssertTrue(store.keys.contains("course/fa/v3/skills/s1.json"))
        XCTAssertTrue(store.keys.contains("audio/\(variantSha).mp3"))

        let removed = try await downloader.prune(
            courseCode: "fa", version: 3, manifestSha256: manifestSha, from: window, to: .base)
        XCTAssertEqual(removed, ["course/fa/v3/skills/s1.json", "audio/\(variantSha).mp3"])
        XCTAssertFalse(store.keys.contains("course/fa/v3/skills/s1.json"))
        XCTAssertTrue(store.keys.contains("course/fa/v3/units/u1.json"))
        XCTAssertTrue(store.keys.contains("course/fa/v3/audio.json"))
    }

    func testPruneKeepsARecordingTheNewSelectionStillPlays() async throws {
        serve(fixture())
        let store = InMemoryContentStore()
        let downloader = makeDownloader(store)
        let withAudio = DownloadSelection(text: .units(["u1"]), audio: .units(["u1"]), voices: ["v1"])
        try await downloader.download(courseCode: "fa", version: 3, manifestSha256: manifestSha, selection: withAudio)
        // Dropping the unit's text but keeping its audio keeps the shared recording.
        let audioOnly = DownloadSelection(text: .nothing, audio: .units(["u1"]), voices: ["v1"])
        let removed = try await downloader.prune(
            courseCode: "fa", version: 3, manifestSha256: manifestSha, from: withAudio, to: audioOnly)
        XCTAssertEqual(removed, ["course/fa/v3/skills/s1.json"])
        XCTAssertTrue(store.keys.contains("audio/\(variantSha).mp3"))
    }

    func testOnDeviceReportsIndexesUnitsAndVoices() async throws {
        serve(fixture())
        let store = InMemoryContentStore()
        let downloader = makeDownloader(store)
        try await downloader.download(courseCode: "fa", version: 3, manifestSha256: manifestSha)
        let manifest = try await downloader.manifest(courseCode: "fa", version: 3, manifestSha256: manifestSha)
        let before = downloader.onDevice(courseCode: "fa", version: 3, manifest: manifest, voices: ["v1"])
        XCTAssertTrue(before.indexes)
        XCTAssertEqual(before.unitText, [])
        XCTAssertEqual(before.voiceShare["v1"], 0)

        try await downloader.download(courseCode: "fa", version: 3, manifestSha256: manifestSha, selection: whole)
        let after = downloader.onDevice(courseCode: "fa", version: 3, manifest: manifest, voices: ["v1"])
        XCTAssertEqual(after.unitText, ["u1"])
        XCTAssertTrue(after.themeLessons)
        XCTAssertEqual(after.unitAudio["v1"], ["u1"])
        XCTAssertEqual(after.voiceShare["v1"], 1)
    }

    func testCancelLeavesVersionIncomplete() async throws {
        serve(fixture())
        let store = InMemoryContentStore()
        let downloader = makeDownloader(store, parallelism: 1)
        let box = TaskBox()
        let log = ProgressLog()
        log.onEvent = { event in
            if event.done == 1 { box.cancel() }
        }
        let task = Task {
            try await downloader.download(courseCode: "fa", version: 3, manifestSha256: self.manifestSha) { log.record($0) }
        }
        box.set(task)
        do {
            try await task.value
            XCTFail("expected cancellation")
        } catch {
            // CancellationError or URLError.cancelled; either way the download stopped.
        }
        XCTAssertFalse(downloader.isComplete(courseCode: "fa", version: 3, manifestSha256: manifestSha))
        XCTAssertFalse(store.keys.contains("course/fa/v3/.complete"))
    }

    func testFileContentStoreRoundTripAndRejectsEscapingKeys() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("qdata-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = FileContentStore(root: root)
        XCTAssertNil(try store.read("course/fa/v3/a.json"))
        try store.write(Data("one".utf8), to: "course/fa/v3/a.json")
        try store.write(Data("two".utf8), to: "course/fa/v3/a.json")
        XCTAssertEqual(try store.read("course/fa/v3/a.json"), Data("two".utf8))
        try store.remove("course/fa/v3/a.json")
        XCTAssertNil(try store.read("course/fa/v3/a.json"))
        XCTAssertThrowsError(try store.write(Data(), to: "../escape"))
        XCTAssertThrowsError(try store.read("/abs"))
    }
}
