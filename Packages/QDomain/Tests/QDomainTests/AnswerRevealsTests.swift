import XCTest
import QModel
@testable import QDomain

/// Issue #167: which answers the feedback panel can reveal, and the recording each plays.
final class AnswerRevealsTests: XCTestCase {
    private let wrong = AnswerFeedback(verdict: .incorrect, note: nil, xp: 0, separators: nil)
    private let right = AnswerFeedback(verdict: .correct, note: nil, xp: 10, separators: nil)
    private let corrected = AnswerFeedback(verdict: .acceptedWithCorrection, note: "Close", xp: 7, separators: nil)
    private let pending = AnswerFeedback(verdict: .pending, note: nil, xp: 0, separators: nil)

    private func typeIn(textbook: Bool = true, informal: Bool = true, variantAudio: [AudioMap?]? = nil, answerAudio: AudioMap? = nil) -> ExerciseArtifact {
        return ExerciseArtifact(
            type: .typeIn, scriptMode: .native, prompt: "p", answer: ["سلام", "درود", "های"],
            answerAudio: answerAudio, answerVariantAudio: variantAudio,
            answerRegisters: ["formal", nil, "informal"],
            textbookAnswerIndex: textbook ? 0 : nil, textbookAnswer: textbook ? "سلام" : nil,
            informalAnswerIndex: informal ? 2 : nil, informalAnswer: informal ? "های" : nil
        )
    }

    private func kinds(_ reveals: [AnswerReveal]) -> [AnswerRevealKind] { reveals.map { $0.kind } }

    // answerReveals

    func testAWrongAnswerOffersClosestThenTextbookThenInformal() {
        let reveals = answerReveals(typeIn(), feedback: wrong, submittedText: "درو")
        XCTAssertEqual(reveals, [
            AnswerReveal(kind: .closest, text: "درود", variantIndex: 1),
            AnswerReveal(kind: .textbook, text: "سلام", variantIndex: 0),
            AnswerReveal(kind: .informal, text: "های", variantIndex: 2),
        ])
    }

    func testARightOrCorrectedAnswerOffersOnlyTheRegisterAnswers() {
        XCTAssertEqual(kinds(answerReveals(typeIn(), feedback: right, submittedText: "سلام")), [.textbook, .informal])
        XCTAssertEqual(kinds(answerReveals(typeIn(), feedback: corrected, submittedText: "سلام")), [.textbook, .informal])
    }

    func testEachRegisterButtonOnlyWhenTheArtifactNamesThatAnswer() {
        XCTAssertEqual(kinds(answerReveals(typeIn(textbook: false), feedback: right, submittedText: "x")), [.informal])
        XCTAssertEqual(kinds(answerReveals(typeIn(informal: false), feedback: right, submittedText: "x")), [.textbook])
        let unclassified = ExerciseArtifact(type: .typeIn, scriptMode: .native, prompt: "p", answer: ["a"])
        XCTAssertEqual(answerReveals(unclassified, feedback: right, submittedText: "a"), [])
        XCTAssertEqual(kinds(answerReveals(unclassified, feedback: wrong, submittedText: "b")), [.closest])
    }

    func testNothingToRevealWhileTheAnswerIsPending() {
        XCTAssertEqual(answerReveals(typeIn(), feedback: pending, submittedText: "x"), [])
    }

    func testTheGradersClosestAnswerWinsOverTheDevicesPick() {
        var feedback = wrong
        feedback.closest = AnswerVariant(index: 2, text: "های")
        XCTAssertEqual(answerReveals(typeIn(), feedback: feedback, submittedText: "درو").first, AnswerReveal(kind: .closest, text: "های", variantIndex: 2))
    }

    func testWithoutTheGradersAnswerAnEmptySubmissionGetsTheFirstAcceptedAnswer() {
        XCTAssertEqual(closestAnswerVariant(typeIn(), feedback: wrong, submittedText: ""), AnswerVariant(index: 0, text: "سلام"))
    }

    func testAWordBankFallbackIndexesItsAlternativeOrders() {
        let bank = ExerciseArtifact(type: .wordBank, scriptMode: .native, prompt: "p", tiles: ["a", "b"], answer: ["a", "b"], alternativeAnswers: [["b", "a"]])
        XCTAssertEqual(closestAnswerVariant(bank, feedback: wrong, submittedText: "b a"), AnswerVariant(index: 1, text: "b a"))
    }

    // revealRecording

    private let a0: AudioMap = ["setareh": ["a0.mp3"]]
    private let a2: AudioMap = ["setareh": ["a2.mp3"]]

    func testPlaysThatVariantsOwnTake() {
        XCTAssertEqual(revealRecording(typeIn(variantAudio: [a0, nil, a2], answerAudio: a0), variantIndex: 2), a2)
    }

    func testAVariantWithoutATakePlaysNothingRatherThanAnotherSentence() {
        XCTAssertNil(revealRecording(typeIn(variantAudio: [a0, nil, [:]], answerAudio: a0), variantIndex: 1))
        XCTAssertNil(revealRecording(typeIn(variantAudio: [a0, nil, [:]], answerAudio: a0), variantIndex: 2))
        XCTAssertNil(revealRecording(typeIn(variantAudio: nil, answerAudio: a0), variantIndex: 1))
        XCTAssertNil(revealRecording(typeIn(variantAudio: [a0], answerAudio: a0), variantIndex: nil))
    }

    func testTheFirstVariantFallsBackToTheAnswerAudio() {
        XCTAssertEqual(revealRecording(typeIn(variantAudio: nil, answerAudio: a0), variantIndex: 0), a0)
        XCTAssertNil(revealRecording(typeIn(variantAudio: nil, answerAudio: nil), variantIndex: 0))
    }
}
