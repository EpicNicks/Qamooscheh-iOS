import XCTest
import QModel
import QDomain
import QData
@testable import QFeatures

private final class PlayerSpy: RecordingPlaying {
    private(set) var keys: [[String]] = []
    func play(keys: [String], rate: Double, onEnd: @escaping (PlayEnd) -> Void) {
        self.keys.append(keys)
        onEnd(.completed)
    }
    func stop() {}
}

private final class SynthSpy: SpeechSynthesizing {
    private(set) var spoken: [String] = []
    func installedVoiceLanguages() -> [String] { ["fa-IR", "en-US"] }
    var isSpeaking: Bool { false }
    func speak(text: String, voiceLanguage: String, rate: Double, onEnd: @escaping () -> Void) {
        spoken.append(text)
        onEnd()
    }
    func stop() {}
}

/// A grader on the issue #167 contract: a wrong answer comes back with the nearest accepted variant.
private final class ClosestGrader: Grader {
    func gradeEnvelope(_ request: GraderRequest) -> GraderResponse {
        if request.acceptedAnswers.contains(request.submitted) {
            return GraderResponse(verdict: "Correct", matchedAnswer: request.submitted, correct: true, xp: 10)
        }
        return GraderResponse(verdict: "Incorrect", xp: 0, closestAnswer: request.acceptedAnswers[1], closestAnswerIndex: 1)
    }

    func xp(verdict: String, attempt: Int, usedHint: Bool, retype: Bool, retypeNumber: Int?) -> Int { 0 }
}

/// Issue #167 in a lesson: Closest replaces "Reveal answer?" and plays nothing itself; Textbook and Informal play
/// their own variant's take; all of it is free.
final class AnswerRevealSessionTests: XCTestCase {
    private let take0 = "../../../audio/" + String(repeating: "a", count: 64) + ".mp3"
    private let take1 = "../../../audio/" + String(repeating: "b", count: 64) + ".mp3"
    private let take2 = "../../../audio/" + String(repeating: "c", count: 64) + ".mp3"

    /// Read-aloud-after-answering is off unless a test asks for it, so `check()` itself speaks nothing.
    private func session(player: PlayerSpy, synth: SynthSpy = SynthSpy(), informalTake: Bool = true, speakAnswers: Bool = false) -> LessonSession {
        let exercise = ExerciseArtifact(
            type: .typeIn, scriptMode: .native, prompt: "p", answer: ["a", "b", "c"], tags: ["t"],
            answerAudio: ["v": [take0]], answerVariantAudio: [["v": [take0]], ["v": [take1]], informalTake ? ["v": [take2]] : nil],
            answerRegisters: ["formal", "literal", "informal"],
            textbookAnswerIndex: 0, textbookAnswer: "a", informalAnswerIndex: 2, informalAnswer: "c"
        )
        let instance = ExerciseInstance(key: "u/s/0", unitKey: "u", skillKey: "s", ordinal: 0, exercise: exercise, renderType: .typeIn)
        let setup = LessonSetup(courseCode: "fa", courseVersion: 4, instances: [instance])
        let deps = LessonDependencies(grader: ClosestGrader(), gradingOnDevice: true, submit: { _ in LessonSubmitResult.queued }, speech: SpeechService(synthesizer: synth), recordings: player)
        var prefs = LocalPrefs()
        prefs.speakAnswers = speakAnswers
        return LessonSession(setup: setup, prefs: prefs, dependencies: deps)
    }

    func testAWrongAnswerOffersClosestThenTextbookThenInformal() throws {
        let lesson = session(player: PlayerSpy())
        lesson.setTyped("zz")
        lesson.check()
        let review = try XCTUnwrap(lesson.review)
        XCTAssertEqual(answerReveals(review.instance.exercise, feedback: review.feedback, submittedText: review.submittedText), [
            AnswerReveal(kind: .closest, text: "b", variantIndex: 1),
            AnswerReveal(kind: .textbook, text: "a", variantIndex: 0),
            AnswerReveal(kind: .informal, text: "c", variantIndex: 2),
        ])
        XCTAssertEqual(closestAnswerLines(review.instance.exercise, feedback: review.feedback, submittedText: review.submittedText).first, "b",
                       "the Closest reveal leads with the grader's closest answer")
    }

    func testOpeningTextbookOrInformalPlaysItsOwnTakeAndChangesNothingElse() throws {
        let player = PlayerSpy()
        let lesson = session(player: player)
        lesson.setTyped("zz")
        lesson.check()
        let before = lesson.state
        let review = try XCTUnwrap(lesson.review)

        lesson.playReveal(AnswerReveal(kind: .informal, text: "c", variantIndex: 2))
        lesson.playReveal(AnswerReveal(kind: .textbook, text: "a", variantIndex: 0))
        XCTAssertEqual(player.keys.count, 2)
        XCTAssertTrue(player.keys[0].first?.contains(String(repeating: "c", count: 64)) ?? false)
        XCTAssertTrue(player.keys[1].first?.contains(String(repeating: "a", count: 64)) ?? false)

        XCTAssertEqual(lesson.state, before, "revealing costs no attempt and earns no XP")
        XCTAssertEqual(lesson.review?.feedback, review.feedback)
    }

    func testClosestPlaysNothingItselfAndAVariantWithoutATakeStaysSilent() {
        let player = PlayerSpy()
        let synth = SynthSpy()
        let lesson = session(player: player, synth: synth, informalTake: false)
        lesson.setTyped("zz")
        lesson.check()
        lesson.playReveal(AnswerReveal(kind: .closest, text: "b", variantIndex: 1))
        lesson.playReveal(AnswerReveal(kind: .informal, text: "c", variantIndex: 2))
        XCTAssertTrue(player.keys.isEmpty, "Closest plays nothing; Informal has no take of its own and never borrows another")
        XCTAssertTrue(synth.spoken.isEmpty, "a reveal never falls back to speech")
    }

    func testThePlayButtonSpeaksTheClosestAnswerAfterAWrongAnswer() {
        let synth = SynthSpy()
        let lesson = session(player: PlayerSpy(), synth: synth)
        lesson.setTyped("zz")
        lesson.check()
        lesson.playAnswer()
        XCTAssertEqual(synth.spoken, ["b"])
    }

    func testReadAloudAfterAWrongAnswerSpeaksTheClosestAnswerOnce() {
        let synth = SynthSpy()
        let lesson = session(player: PlayerSpy(), synth: synth, speakAnswers: true)
        lesson.setTyped("zz")
        lesson.check()
        XCTAssertEqual(synth.spoken, ["b"])
    }

    func testNothingPlaysBeforeTheAnswerIsChecked() {
        let player = PlayerSpy()
        let lesson = session(player: player)
        lesson.playReveal(AnswerReveal(kind: .textbook, text: "a", variantIndex: 0))
        XCTAssertTrue(player.keys.isEmpty)
    }
}
