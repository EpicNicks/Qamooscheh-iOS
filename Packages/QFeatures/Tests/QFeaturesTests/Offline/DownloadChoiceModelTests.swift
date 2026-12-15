import XCTest
import QModel
import QNetwork
import QData
@testable import QFeatures

/// A version whose base is on the device (read from the store; nothing is fetched): two units, two voices.
private func installedCourse() throws -> (InMemoryContentStore, CourseRef) {
    let manifest = """
    {"courseCode":"fa","version":3,"units":[{"id":"u1","path":"units/u1.json","bytes":1000,"audioBytes":{"a":300,"b":30}},\
    {"id":"u2","path":"units/u2.json","bytes":2000,"audioBytes":{"a":400,"b":40}}],"lexemeIndexPath":"lexemes.json",\
    "themeIndexPath":"themes.json","audioIndexPath":"audio.json","verbIndexPath":"verbs.json",\
    "sizes":{"indexBytes":5000,"themeLessonBytes":100,"themeLessonAudioBytes":{}}}
    """
    let store = InMemoryContentStore()
    let files: [String: String] = [
        "course/fa/v3/manifest.json": manifest,
        "course/fa/v3/lexemes.json": "{}",
        "course/fa/v3/verbs.json": "{}",
        "course/fa/v3/themes.json": "{\"themes\":[]}",
        "course/fa/v3/audio.json": "{\"voices\":[{\"id\":\"a\",\"name\":\"Setareh\",\"bytes\":700},{\"id\":\"b\",\"name\":\"Hooman\",\"bytes\":70}],\"phrases\":[]}",
        "course/fa/v3/units/u1.json": "{\"id\":\"u1\",\"title\":\"One\",\"positions\":[{\"skills\":[{\"id\":\"s1\",\"path\":\"skills/s1.json\"}]}]}",
        "course/fa/v3/units/u2.json": "{\"id\":\"u2\",\"title\":\"Two\",\"positions\":[{\"skills\":[{\"id\":\"s2\",\"path\":\"skills/s2.json\"}]}]}",
    ]
    for (key, body) in files { try store.write(Data(body.utf8), to: key) }
    let sha = Sha256.hex(Data(manifest.utf8))
    try ContentStoreKeys.markComplete(store, courseCode: "fa", version: 3, manifestSha256: sha)
    return (store, CourseRef(code: "fa", version: 3, manifestSha256: sha))
}

private func offline(_ store: ContentFileStore, choices: DownloadChoiceStore) -> OfflineDownloads {
    let config = URLSessionConfiguration.ephemeral
    // Nothing here is served: a fetch fails fast, as offline.
    config.timeoutIntervalForRequest = 2
    config.timeoutIntervalForResource = 2
    let session = URLSession(configuration: config)
    let downloader = CourseDownloader(cdn: CdnClient(baseURL: URL(string: "https://cdn.invalid")!, session: session), store: store, session: session)
    return OfflineDownloads(downloader: downloader, choices: choices)
}

@MainActor
final class DownloadChoiceModelTests: XCTestCase {
    func testContentModalSizesEachChoiceLeavingOutTheIndexesOnTheDevice() async throws {
        let (store, course) = try installedCourse()
        let context = DownloadChoiceContext(offline: offline(store, choices: InMemoryDownloadChoiceStore()), course: course, currentUnitKey: "u1")
        let model = context.model(.content)
        await model.load()
        XCTAssertEqual(model.options.map { $0.label }, ["Current unit and next 2 units", "Current unit only", "Whole Course"])
        // The indexes are on the device already: only the units' text (and the theme lessons for Whole Course).
        XCTAssertEqual(model.options.map { $0.size }, ["3 KB", "1 KB", "3 KB"])
        XCTAssertEqual(model.kind.title, "Download Course Content?")
    }

    func testAudioModalTicksThePreferredVoiceAndSizesOnlyTickedVoices() async throws {
        let (store, course) = try installedCourse()
        let context = DownloadChoiceContext(
            offline: offline(store, choices: InMemoryDownloadChoiceStore()), course: course, currentUnitKey: "u2",
            preferredVoice: { "b" })
        let model = context.model(.audio)
        await model.load()
        XCTAssertEqual(model.voices.map { $0.name }, ["Setareh", "Hooman"])
        XCTAssertEqual(model.ticked, ["b"])
        XCTAssertEqual(model.options.map { $0.size }, ["1 KB", "1 KB", "1 KB"])
        model.selectAll()
        XCTAssertTrue(model.allTicked)
        XCTAssertEqual(model.ticked, ["a", "b"])
        model.toggle("b")
        XCTAssertEqual(model.ticked, ["a"])
        model.toggle("a")
        XCTAssertFalse(model.canChoose)
        XCTAssertNil(model.choose(.wholeCourse), "no voice ticked, nothing saved")
    }

    func testChoosingSavesOnThisDeviceAndKeepsTheOtherHalf() async throws {
        let (store, course) = try installedCourse()
        let choices = InMemoryDownloadChoiceStore()
        let context = DownloadChoiceContext(offline: offline(store, choices: choices), course: course, currentUnitKey: "u1")
        let content = context.model(.content)
        await content.load()
        await content.choose(.currentUnit)?.value
        XCTAssertEqual(choices.choice(courseCode: "fa"), OfflineDownloadChoice(text: .currentUnit))
        XCTAssertEqual(content.saved, .currentUnit)

        let audio = context.model(.audio)
        await audio.load()
        XCTAssertEqual(audio.ticked, ["a"], "the course default voice")
        await audio.choose(.wholeCourse)?.value
        XCTAssertEqual(choices.choice(courseCode: "fa"), OfflineDownloadChoice(text: .currentUnit, audio: .wholeCourse, voices: ["a"]))
    }
}
