import Foundation
import QModel

// The answers the feedback panel can reveal on a tap (issue #167, API_SPEC.md §7 "Closest answer" and
// "Answer registers"): the textbook (first formal) and informal (first informal) answers after any graded
// answer, when the lesson artifact names them, and the closest accepted answer after a wrong one.
// Revealing is free: no XP, attempt or scheduling effect, and nothing is sent to the server.

public enum AnswerRevealKind: String, CaseIterable, Equatable, Sendable {
    case closest
    case textbook
    case informal
}

public struct AnswerReveal: Equatable, Sendable {
    public var kind: AnswerRevealKind
    public var text: String
    /// The answer-variant index (word_bank/match: 0 = answer, i = alternativeAnswers[i - 1]; otherwise answer[i]),
    /// for its recording. nil when the artifact gave the text without an index.
    public var variantIndex: Int?

    public init(kind: AnswerRevealKind, text: String, variantIndex: Int?) {
        self.kind = kind
        self.text = text
        self.variantIndex = variantIndex
    }
}

/// The accepted answer nearest the submission: the grader's `closestAnswer` when it sent one, otherwise the
/// device's own pick (the answer the wrong-answer reveal shows first, which is the first accepted answer for an empty submission).
public func closestAnswerVariant(_ exercise: ExerciseArtifact, feedback: AnswerFeedback, submittedText: String) -> AnswerVariant {
    if let closest = feedback.closest { return closest }
    return shownAnswerVariant(exercise, submittedText: submittedText)
}

/// The reveal buttons the panel offers for this answer, in display order: Closest (wrong answers only), then
/// Textbook and Informal, each only when the artifact's textbookAnswer / informalAnswer is set. None while the
/// answer is pending, since it hasn't been graded as correct, corrected or wrong.
public func answerReveals(_ exercise: ExerciseArtifact, feedback: AnswerFeedback, submittedText: String) -> [AnswerReveal] {
    if feedback.verdict == .pending { return [] }
    var reveals: [AnswerReveal] = []
    if feedback.verdict == .incorrect {
        let closest = closestAnswerVariant(exercise, feedback: feedback, submittedText: submittedText)
        if !closest.text.isEmpty {
            reveals.append(AnswerReveal(kind: .closest, text: closest.text, variantIndex: closest.index))
        }
    }
    if let text = exercise.textbookAnswer, !text.isEmpty {
        reveals.append(AnswerReveal(kind: .textbook, text: text, variantIndex: exercise.textbookAnswerIndex))
    }
    if let text = exercise.informalAnswer, !text.isEmpty {
        reveals.append(AnswerReveal(kind: .informal, text: text, variantIndex: exercise.informalAnswerIndex))
    }
    return reveals
}

/// The recording a reveal plays: that variant's own answerVariantAudio take. Variant 0 is the main answer, so
/// it falls back to answerAudio; any other variant without a take of its own plays nothing rather than a
/// different sentence. nil index: nothing.
public func revealRecording(_ exercise: ExerciseArtifact, variantIndex: Int?) -> AudioMap? {
    guard let index = variantIndex, index >= 0 else { return nil }
    if let variants = exercise.answerVariantAudio, index < variants.count,
       let entry = variants[index], entry.values.contains(where: { !$0.isEmpty }) {
        return entry
    }
    if index == 0, let main = exercise.answerAudio, main.values.contains(where: { !$0.isEmpty }) {
        return main
    }
    return nil
}
