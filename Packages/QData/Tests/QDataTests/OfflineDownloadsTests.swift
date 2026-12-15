import XCTest
import QModel
import QNetwork
@testable import QData

final class OfflineDownloadsTests: XCTestCase {
    private func sha(_ body: String) -> String { Sha256.hex(Data(body.utf8)) }

    /// Three units, one lesson each; each lesson plays its own recording in voice v1, and lessons 2 and 3 share one.
    private var manifestJSON: String {
        "{\"courseCode\":\"fa\",\"version\":3,\"units\":[" +
            "{\"id\":\"u1\",\"path\":\"units/u1.json\",\"bytes\":10,\"audioBytes\":{\"v1\":5}}," +
            "{\"id\":\"u2\",\"path\":\"units/u2.json\",\"bytes\":20,\"audioBytes\":{\"v1\":5}}," +
            "{\"id\":\"u3\",\"path\":\"units/u3.json\",\"bytes\":30,\"audioBytes\":{\"v1\":5}}]," +
            "\"lexemeIndexPath\":\"lexemes.json\",\"themeIndexPath\":\"themes.json\",\"audioIndexPath\":\"audio.json\"," +
            "\"verbIndexPath\":\"verbs.json\",\"sizes\":{\"indexBytes\":100,\"themeLessonBytes\":0,\"themeLessonAudioBytes\":{}}}"
    }

    private func files() -> [String: String] {
        var files: [String: String] = [
            "/course/fa/v3/manifest.json": manifestJSON,
            "/course/fa/v3/lexemes.json": "{}",
            "/course/fa/v3/verbs.json": "{}",
            "/course/fa/v3/themes.json": "{\"themes\":[]}",
            "/course/fa/v3/audio.json": "{\"voices\":[{\"id\":\"v1\",\"name\":\"V\",\"bytes\":15}],\"phrases\":[]}",
        ]
        let recordings = ["r1", "shared", "shared"]
        for n in 1...3 {
            files["/course/fa/v3/units/u\(n).json"] =
                "{\"id\":\"u\(n)\",\"title\":\"U\(n)\",\"positions\":[{\"skills\":[{\"id\":\"s\(n)\",\"path\":\"skills/s\(n).json\"}]}]}"
            let body = recordings[n - 1]
            files["/course/fa/v3/skills/s\(n).json"] =
                "{\"exercises\":[{\"promptAudio\":{\"v1\":[\"../../../audio/\(sha(body)).mp3\"]}}]}"
            files["/audio/\(sha(body)).mp3"] = body
        }
        return files
    }

    private var course: CourseRef { CourseRef(code: "fa", version: 3, manifestSha256: sha(manifestJSON)) }

    private func make(_ store: ContentFileStore, choices: DownloadChoiceStore) -> OfflineDownloads {
        let served = files()
        StubURLProtocol.install { request in
            guard let path = request.url?.path, let body = served[path] else { return StubResponse(404) }
            return StubResponse(200, body)
        }
        let session = StubURLProtocol.makeSession()
        let cdn = CdnClient(baseURL: URL(string: "https://cdn.test")!, session: session)
        return OfflineDownloads(downloader: CourseDownloader(cdn: cdn, store: store, session: session), choices: choices)
    }

    func testBeforeAChoiceOnlyTheCurrentUnitsLessonIsKept() async throws {
        let store = InMemoryContentStore()
        let offline = make(store, choices: InMemoryDownloadChoiceStore())
        try await offline.downloadVersion(course: course, currentUnitKey: "u2")
        XCTAssertTrue(offline.isOnDevice(course))
        XCTAssertTrue(store.keys.isSuperset(of: ["course/fa/v3/units/u1.json", "course/fa/v3/units/u3.json", "course/fa/v3/skills/s2.json"]))
        XCTAssertFalse(store.keys.contains("course/fa/v3/skills/s1.json"))
        XCTAssertFalse(store.keys.contains("course/fa/v3/skills/s3.json"))
        XCTAssertFalse(store.keys.contains { $0.hasPrefix("audio/") })
    }

    func testCompletingAUnitMovesTheWindowAndRemovesWhatFellOut() async throws {
        let store = InMemoryContentStore()
        let choices = InMemoryDownloadChoiceStore(["fa": OfflineDownloadChoice(text: .currentUnit, audio: .currentUnit, voices: ["v1"])])
        let offline = make(store, choices: choices)
        try await offline.downloadVersion(course: course, currentUnitKey: "u1")
        XCTAssertTrue(store.keys.contains("course/fa/v3/skills/s1.json"))
        XCTAssertTrue(store.keys.contains("audio/\(sha("r1")).mp3"))

        await offline.sync(course: course, currentUnitKey: "u2")
        XCTAssertFalse(store.keys.contains("course/fa/v3/skills/s1.json"))
        XCTAssertFalse(store.keys.contains("audio/\(sha("r1")).mp3"))
        XCTAssertTrue(store.keys.contains("course/fa/v3/skills/s2.json"))
        XCTAssertTrue(store.keys.contains("audio/\(sha("shared")).mp3"))
        // Unit JSONs stay, so every unit's header can be drawn offline.
        XCTAssertTrue(store.keys.contains("course/fa/v3/units/u1.json"))

        // The recording unit 3 shares with unit 2 is kept when the window moves on.
        await offline.sync(course: course, currentUnitKey: "u3")
        XCTAssertFalse(store.keys.contains("course/fa/v3/skills/s2.json"))
        XCTAssertTrue(store.keys.contains("course/fa/v3/skills/s3.json"))
        XCTAssertTrue(store.keys.contains("audio/\(sha("shared")).mp3"))
    }

    func testSizingLeavesOutWhatIsOnTheDevice() async throws {
        let store = InMemoryContentStore()
        let choices = InMemoryDownloadChoiceStore(["fa": OfflineDownloadChoice(text: .currentUnit, audio: .currentUnit, voices: ["v1"])])
        let offline = make(store, choices: choices)
        try await offline.downloadVersion(course: course, currentUnitKey: "u1")
        let sized = await offline.sizing(course: course, currentUnitKey: "u1")
        let info = try XCTUnwrap(sized)
        XCTAssertEqual(info.voices.map { $0.name }, ["V"])
        XCTAssertEqual(info.currentIndex, 0)
        // Indexes and unit 1 are there: the window of three needs units 2 and 3 only.
        XCTAssertEqual(
            DownloadSizes.text(manifest: info.manifest, scope: .currentAndNextTwo, currentIndex: info.currentIndex, onDevice: info.onDevice),
            DownloadSize(bytes: 50))
        XCTAssertEqual(
            DownloadSizes.audio(
                manifest: info.manifest, voices: info.voices, ticked: ["v1"], scope: .currentAndNextTwo,
                currentIndex: info.currentIndex, onDevice: info.onDevice),
            DownloadSize(bytes: 10))
    }

    /// A v4 of the same course: every lesson and recording is the same, so the update's audio is already on the device.
    private func serveUpdate(changing changed: Bool = false, failing: Bool = false) -> CourseRef {
        let v4Manifest = manifestJSON.replacingOccurrences(of: "\"version\":3", with: "\"version\":4")
        var served: [String: String] = [:]
        for (path, body) in files() {
            if path.hasPrefix("/course/fa/v3/") {
                served[path.replacingOccurrences(of: "/v3/", with: "/v4/")] = body
            } else {
                served[path] = body
            }
        }
        served["/course/fa/v4/manifest.json"] = v4Manifest
        if changed {
            served["/course/fa/v4/skills/s1.json"] =
                "{\"exercises\":[{\"promptAudio\":{\"v1\":[\"../../../audio/\(sha("r1")).mp3\",\"../../../audio/\(sha("new")).mp3\"]}}]}"
        }
        StubURLProtocol.install { request in
            guard let path = request.url?.path, let body = served[path] else { return StubResponse(404) }
            if failing && path.contains("/v4/skills/") { return StubResponse(500) }
            return StubResponse(200, body)
        }
        return CourseRef(code: "fa", version: 4, manifestSha256: sha(v4Manifest))
    }

    func testUpdateSizeLeavesOutRecordingsTheDeviceAlreadyHolds() async throws {
        let store = InMemoryContentStore()
        let choices = InMemoryDownloadChoiceStore(["fa": OfflineDownloadChoice(text: .currentUnit, audio: .currentUnit, voices: ["v1"])])
        let offline = make(store, choices: choices)
        try await offline.downloadVersion(course: course, currentUnitKey: "u1")
        let next = serveUpdate()
        let session = StubURLProtocol.makeSession()
        let cdn = CdnClient(baseURL: URL(string: "https://cdn.test")!, session: session)
        let updater = OfflineDownloads(downloader: CourseDownloader(cdn: cdn, store: store, session: session), choices: choices)

        // Text: indexes (100) plus unit 1 (10). Audio: unit 1's one recording is on the device, so nothing.
        let size = await updater.updateSize(course: next, current: course, currentUnitKey: "u1")
        XCTAssertEqual(size, DownloadSize(bytes: 110))
        // The lessons read for sizing were not kept.
        XCTAssertFalse(store.keys.contains { $0.hasPrefix("course/fa/v4/") })
    }

    func testUpdateSizeCountsOnlyTheRecordingThatChanged() async throws {
        let store = InMemoryContentStore()
        let choices = InMemoryDownloadChoiceStore(["fa": OfflineDownloadChoice(text: .currentUnit, audio: .currentUnit, voices: ["v1"])])
        let offline = make(store, choices: choices)
        try await offline.downloadVersion(course: course, currentUnitKey: "u1")
        let next = serveUpdate(changing: true)
        let session = StubURLProtocol.makeSession()
        let cdn = CdnClient(baseURL: URL(string: "https://cdn.test")!, session: session)
        let updater = OfflineDownloads(downloader: CourseDownloader(cdn: cdn, store: store, session: session), choices: choices)

        // Unit 1 now plays two recordings, one missing: half of its 5 audio bytes (2.5, rounded).
        let size = await updater.updateSize(course: next, current: course, currentUnitKey: "u1")
        XCTAssertEqual(size?.bytes, 113)
        XCTAssertEqual(size?.approximate, true)
    }

    func testUpdateSizeFallsBackToTheEstimateWhenTheLessonsCantBeRead() async throws {
        let store = InMemoryContentStore()
        let choices = InMemoryDownloadChoiceStore(["fa": OfflineDownloadChoice(text: .currentUnit, audio: .currentUnit, voices: ["v1"])])
        let offline = make(store, choices: choices)
        try await offline.downloadVersion(course: course, currentUnitKey: "u1")
        let next = serveUpdate(failing: true)
        let session = StubURLProtocol.makeSession()
        let cdn = CdnClient(baseURL: URL(string: "https://cdn.test")!, session: session)
        let updater = OfflineDownloads(downloader: CourseDownloader(cdn: cdn, store: store, session: session), choices: choices)

        let size = await updater.updateSize(course: next, current: course, currentUnitKey: "u1")
        XCTAssertEqual(size, DownloadSize(bytes: 115, approximate: true))
    }
}
