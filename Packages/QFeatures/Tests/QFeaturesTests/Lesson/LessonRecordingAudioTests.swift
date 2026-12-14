import XCTest
import QModel
import QDomain
import QData
@testable import QFeatures

private final class PromptPlayerSpy: RecordingPlaying {
    var ends: [PlayEnd] = []
    private(set) var keys: [[String]] = []
    private(set) var rates: [Double] = []
    func play(keys: [String], rate: Double, onEnd: @escaping (PlayEnd) -> Void) {
        self.keys.append(keys)
        rates.append(rate)
        onEnd(ends.isEmpty ? .completed : ends.removeFirst())
    }
    func stop() {}
}

/// Lesson audio is recordings only (recording-voice-fallback): the learner's voice, else the next of the course's voices
/// that recorded the line; with no recording nothing plays and the play buttons don't show. There is no text-to-speech.
final class LessonRecordingAudioTests: XCTestCase {
    private let setareh = "../../../audio/" + String(repeating: "a", count: 64) + ".mp3"
    private let maryam = "../../../audio/" + String(repeating: "b", count: 64) + ".mp3"
    private let slowMaryam = "../../../audio/" + String(repeating: "c", count: 64) + ".mp3"
    private let tile = "../../../audio/" + String(repeating: "d", count: 64) + ".mp3"

    /// The learner chose hooman, who recorded nothing here; audio.json lists setareh, then maryam.
    private let audio = LessonAudio(
        lexemes: ["کتاب<n>": LexemeIndexEntry(gloss: "book", romanizationIsAuthored: false, audio: ["setareh": [
            "../../../audio/" + String(repeating: "d", count: 64) + ".mp3"]])],
        voices: ["setareh", "maryam", "hooman"],
        preferredVoice: "hooman")

    private func key(_ path: String) -> String? {
        RecordingKeys.storeKey(courseCode: "fa", version: 4, path: path)
    }

    private func session(
        player: PromptPlayerSpy, promptAudio: AudioMap?, slowAudio: SlowAudioMap? = nil, type: ExerciseType = .wordBank
    ) -> LessonSession {
        let exercise = ExerciseArtifact(
            type: type, scriptMode: .native, prompt: "کتاب من", tiles: ["کتاب", "من"], answer: ["my", "book"], tags: ["کتاب<n>"],
            promptAudio: promptAudio, promptSlowAudio: slowAudio)
        let instance = ExerciseInstance(key: "u/s/0", unitKey: "u", skillKey: "s", ordinal: 0, exercise: exercise, renderType: type)
        let setup = LessonSetup(courseCode: "fa", courseVersion: 4, instances: [instance])
        let deps = LessonDependencies(submit: { _ in LessonSubmitResult.queued }, recordings: player, audio: audio)
        return LessonSession(setup: setup, dependencies: deps)
    }

    func testThePromptPlaysInTheFirstCourseVoiceThatRecordedItWhenTheLearnersDidNot() {
        let player = PromptPlayerSpy()
        let lesson = session(player: player, promptAudio: ["maryam": [maryam], "setareh": [setareh]])
        XCTAssertTrue(lesson.canPlayPrompt)
        lesson.playPrompt(slow: false)
        XCTAssertEqual(player.keys, [[key(setareh), key(maryam)].compactMap { $0 }], "audio.json's order, every voice offered")
        XCTAssertEqual(player.rates, [1])
    }

    func testAPromptNoVoiceRecordedPlaysNothingAndHidesItsButtons() {
        let player = PromptPlayerSpy()
        let lesson = session(player: player, promptAudio: nil)
        XCTAssertFalse(lesson.canPlayPrompt)
        lesson.playPrompt(slow: false)
        lesson.playPrompt(slow: true)
        XCTAssertTrue(player.keys.isEmpty)
    }

    func testSlowPlaysTheVoicesDedicatedSlowTakeElseTheNormalOnesSlowed() {
        let player = PromptPlayerSpy()
        let withSlow = session(player: player, promptAudio: ["maryam": [maryam]], slowAudio: ["maryam": slowMaryam])
        withSlow.playPrompt(slow: true)
        XCTAssertEqual(player.keys.first, [key(slowMaryam)].compactMap { $0 })
        XCTAssertEqual(player.rates.first, 1)

        let other = PromptPlayerSpy()
        session(player: other, promptAudio: ["maryam": [maryam]]).playPrompt(slow: true)
        XCTAssertEqual(other.keys, [[key(maryam)].compactMap { $0 }])
        XCTAssertEqual(other.rates, [Recordings.slowRate])
    }

    func testASlowTakeThatFailsToLoadFallsBackToTheSlowedNormalTake() {
        let player = PromptPlayerSpy()
        player.ends = [.failed]
        session(player: player, promptAudio: ["maryam": [maryam]], slowAudio: ["maryam": slowMaryam]).playPrompt(slow: true)
        XCTAssertEqual(player.keys.count, 2)
        XCTAssertEqual(player.keys.last, [key(maryam)].compactMap { $0 })
        XCTAssertEqual(player.rates, [1, Recordings.slowRate])
    }

    func testAPickedTilePlaysItsWordsRecordingAndAnUnrecordedTilePlaysNothing() {
        let player = PromptPlayerSpy()
        let lesson = session(player: player, promptAudio: nil)
        lesson.speakTile("کتاب")
        XCTAssertEqual(player.keys, [[key(tile)].compactMap { $0 }])
        lesson.speakTile("من")
        XCTAssertEqual(player.keys.count, 1, "no recording, no speech")
    }

    func testLessonAudioPutsTheLinesSpeakerFirst() {
        let cast = LessonAudio(
            voices: ["setareh", "maryam"], preferredVoice: "setareh",
            speakers: [AudioSpeakerEntry(id: "sara", name: "Sara", voices: ["maryam"])])
        let paths = Recordings.recordingCandidates(["setareh": [setareh], "maryam": [maryam]], choice: cast.choice(speaker: "sara"))
        XCTAssertEqual(paths, [maryam, setareh])
        XCTAssertEqual(Recordings.recordingCandidates(["setareh": [setareh], "maryam": [maryam]], choice: cast.choice(speaker: nil)), [setareh, maryam])
    }
}
