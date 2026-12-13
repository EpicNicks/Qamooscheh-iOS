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
/// answer is pending, since it hasn't been graded as correct, corrected or wrong. Except (ledger register-label):
/// an answer in the learner's own language (`inCourseLanguage` false, an English translation) gets neither, since
/// its register is no news to them; and after a right answer the one that is the answer given is left out, since
/// it would only show what they typed (answerRegisterLabel names it instead).
public func answerReveals(_ exercise: ExerciseArtifact, feedback: AnswerFeedback, submittedText: String, inCourseLanguage: Bool = true) -> [AnswerReveal] {
    if feedback.verdict == .pending { return [] }
    var reveals: [AnswerReveal] = []
    if feedback.verdict == .incorrect {
        let closest = closestAnswerVariant(exercise, feedback: feedback, submittedText: submittedText)
        if !closest.text.isEmpty {
            reveals.append(AnswerReveal(kind: .closest, text: closest.text, variantIndex: closest.index))
        }
    }
    if !inCourseLanguage { return reveals }
    let given: AnswerVariant? = feedback.verdict == .incorrect ? nil : shownAnswerVariant(exercise, submittedText: submittedText)
    func isGiven(_ index: Int?, _ text: String) -> Bool {
        guard let given = given else { return false }
        if let index = index { return index == given.index }
        return text == given.text
    }
    if let text = exercise.textbookAnswer, !text.isEmpty, !isGiven(exercise.textbookAnswerIndex, text) {
        reveals.append(AnswerReveal(kind: .textbook, text: text, variantIndex: exercise.textbookAnswerIndex))
    }
    if let text = exercise.informalAnswer, !text.isEmpty, !isGiven(exercise.informalAnswerIndex, text) {
        reveals.append(AnswerReveal(kind: .informal, text: text, variantIndex: exercise.informalAnswerIndex))
    }
    return reveals
}

/// Whether the exercise's answers are in the course's language (Persian script for fa) rather than the learner's
/// own: false for a translation into English.
public func answersInCourseLanguage(_ exercise: ExerciseArtifact, courseCode: String?) -> Bool {
    return Languages.isNativeText(courseCode, exercise.answer.joined(separator: " "))
}

/// The register of the answer the learner gave, as the label beside their XP (ledger register-label): "Textbook",
/// "Informal" or "Literal". nil after a wrong or pending answer, for an answer in the learner's own language, and
/// when the variant they gave is unclassified.
public func answerRegisterLabel(_ exercise: ExerciseArtifact, feedback: AnswerFeedback, submittedText: String, inCourseLanguage: Bool = true) -> String? {
    guard inCourseLanguage, feedback.verdict == .correct || feedback.verdict == .acceptedWithCorrection,
          let registers = exercise.answerRegisters else { return nil }
    let index = shownAnswerVariant(exercise, submittedText: submittedText).index
    guard index >= 0, index < registers.count else { return nil }
    switch registers[index] ?? "" {
    case "formal": return "Textbook"
    case "informal": return "Informal"
    case "literal": return "Literal"
    default: return nil
    }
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
