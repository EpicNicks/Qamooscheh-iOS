import XCTest
import QModel
import QDomain
import QData
@testable import QFeatures

private final class WordPlayerSpy: RecordingPlaying {
    var end: PlayEnd = .completed
    private(set) var keys: [[String]] = []
    func play(keys: [String], rate: Double, onEnd: @escaping (PlayEnd) -> Void) {
        self.keys.append(keys)
        onEnd(end)
    }
    func stop() {}
}

/// A tapped story word plays its own recording, in the reader's voice or the next voice that recorded it; nothing when none did.
final class StoryWordRecordingsTests: XCTestCase {
    private let book = "../../../audio/" + String(repeating: "b", count: 64) + ".mp3"
    private let bookMaryam = "../../../audio/" + String(repeating: "m", count: 64) + ".mp3"

    private func words(player: WordPlayerSpy) -> StoryWordRecordings {
        let words = StoryWordRecordings(makePlayer: { player })
        let lexemes = ["کتاب<n>": LexemeIndexEntry(
            gloss: "book", romanizationIsAuthored: false, audio: ["maryam": [bookMaryam], "setareh": [book]])]
        // The learner chose hooman, who didn't record the word: setareh (audio.json's first) stands in, then maryam.
        words.remember(
            courseCode: "fa", version: 3, lexemes: lexemes,
            choice: VoiceChoice(preferredVoice: "hooman", defaultVoice: "setareh", fallbackVoices: ["setareh", "maryam", "hooman"]))
        return words
    }

    func testPlaysTheWordInTheNextVoiceThatRecordedIt() {
        let player = WordPlayerSpy()
        var played: [Bool] = []
        words(player: player).play(courseCode: "fa", text: "کتاب") { played.append($0) }
        XCTAssertEqual(played, [true])
        XCTAssertEqual(player.keys.count, 1)
        XCTAssertEqual(player.keys.first?.count, 2, "every voice's take is offered, best first")
        XCTAssertEqual(player.keys.first?.first, RecordingKeys.storeKey(courseCode: "fa", version: 3, path: book))
    }

    func testReportsNothingPlayedForAnUnrecordedWordOrAFailedLoad() {
        let player = WordPlayerSpy()
        let words = words(player: player)
        var played: [Bool] = []
        words.play(courseCode: "fa", text: "نان") { played.append($0) }
        XCTAssertTrue(player.keys.isEmpty)
        player.end = .failed
        words.play(courseCode: "fa", text: "کتاب") { played.append($0) }
        XCTAssertEqual(played, [false, false])
    }

    func testAnotherCoursesWordHasNoKeys() {
        XCTAssertEqual(words(player: WordPlayerSpy()).keys(courseCode: "ja", text: "کتاب"), [])
    }
}
