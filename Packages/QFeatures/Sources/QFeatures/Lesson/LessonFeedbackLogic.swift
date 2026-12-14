import Foundation
import QModel
import QDomain

// Pure logic behind the answer feedback panel, the session progress bar, the report form and the
// results screen (SwiftUI-free so `swift test` covers it). Ports Android feature/lesson
// LessonScreen.kt (FeedbackPanel, ProgressBar, Results) and ExerciseReport.kt.

/// How the panel presents a verdict: accepted-with-correction counts as correct, as on Android.
public enum FeedbackKind: Equatable, Sendable {
    case pending
    case correct
    case incorrect
}

public func feedbackKind(_ verdict: AnswerVerdict) -> FeedbackKind {
    switch verdict {
    case .pending: return .pending
    case .correct, .acceptedWithCorrection: return .correct
    case .incorrect: return .incorrect
    }
}

/// 0...1 for the session progress bar; 0 for an empty lesson.
public func sessionProgressFraction(completed: Int, total: Int) -> Double {
    if total <= 0 { return 0 }
    return min(1, max(0, Double(completed) / Double(total)))
}

/// The results score as a whole percent (rounds half away from zero, like Math.round for positives).
public func scorePercent(_ score: Double) -> Int {
    return Int((score * 100).rounded())
}

/// The accepted answer lines to reveal after a wrong answer, closest to the submission first. Word bank
/// and match answers are tokens of one selection, so they collapse to a single space-joined line.
public func revealedAnswerLines(_ exercise: ExerciseArtifact, submittedText: String) -> [String] {
    if exercise.type == .wordBank || exercise.type == .match {
        return [WordBankOrders.revealedTileOrder(exercise, submittedText: submittedText).joined(separator: " ")]
    }
    return closestAnswerFirst(submittedText, exercise.answer)
}

/// What the Closest answer reveal shows after a wrong answer (issue #167): the closest accepted answer (the grader's,
/// else the device's pick) first, then the other accepted answers for the "Also accepted" fold. Word bank and match
/// answers are tokens of one selection, so they show the single closest line, as before.
public func closestAnswerLines(_ exercise: ExerciseArtifact, feedback: AnswerFeedback, submittedText: String) -> [String] {
    let closest = closestAnswerVariant(exercise, feedback: feedback, submittedText: submittedText).text
    if exercise.type == .wordBank || exercise.type == .match { return [closest] }
    return [closest] + revealedAnswerLines(exercise, submittedText: submittedText).filter { $0 != closest }
}

/// Match and speak answers are not typed, so the revealed answer also echoes what was submitted.
public func showsYourAnswer(_ renderType: ExerciseType) -> Bool {
    return renderType == .match || renderType == .speak
}

public func yourAnswerLine(_ submittedText: String) -> String {
    return "Your answer: " + (submittedText.isEmpty ? "(nothing submitted)" : submittedText)
}

public func alsoAcceptedTitle(count: Int) -> String {
    return "Also accepted (\(count))"
}

// MARK: Answer reveals (issue #167)

/// The reveal button's visible label, also the heading over the revealed answer.
public func answerRevealTitle(_ kind: AnswerRevealKind) -> String {
    switch kind {
    case .closest: return "Closest answer"
    case .textbook: return "Textbook answer"
    case .informal: return "Informal answer"
    }
}

/// The SF Symbol on the reveal button.
public func answerRevealSymbol(_ kind: AnswerRevealKind) -> String {
    switch kind {
    case .closest: return "scope"
    case .textbook: return "graduationcap"
    case .informal: return "bubble.left.and.bubble.right"
    }
}

/// The reveal button's accessible name: "Show the closest answer" while closed, "Hide the closest answer" while open.
public func answerRevealAccessibilityLabel(_ kind: AnswerRevealKind, open: Bool) -> String {
    return (open ? "Hide the " : "Show the ") + answerRevealTitle(kind).lowercased()
}

/// Whether opening a reveal plays its recording: Textbook and Informal do; Closest doesn't (the play button speaks it).
public func playsOnReveal(_ kind: AnswerRevealKind) -> Bool {
    return kind != .closest
}

/// Whether a reveal's accordion shows a play button beside its header (ledger register-answer-accordions): Closest when
/// the shown answer can be played; Textbook and Informal when that variant has a recording of its own.
public func revealShowsPlay(_ reveal: AnswerReveal, exercise: ExerciseArtifact, canPlayAnswer: Bool) -> Bool {
    switch reveal.kind {
    case .closest: return canPlayAnswer
    case .textbook, .informal: return revealRecording(exercise, variantIndex: reveal.variantIndex) != nil
    }
}

/// Whether the verdict line keeps the play-answer button: not when a Closest answer card carries it instead.
public func verdictShowsPlay(_ reveals: [AnswerReveal]) -> Bool {
    return !reveals.contains { $0.kind == .closest }
}

/// The reveals shown after tapping `kind`: a tap reveals that answer, a second tap hides it again.
public func toggledReveals(_ shown: Set<AnswerRevealKind>, _ kind: AnswerRevealKind) -> Set<AnswerRevealKind> {
    var next = shown
    if next.contains(kind) { next.remove(kind) } else { next.insert(kind) }
    return next
}

// MARK: Report

public let maxReportDetails = 4000
public let maxReportAnswer = 1000
public let maxReportAudioFiles = 10

/// Whether the form can be sent: a reason picked, and "Something else" explained.
public func canSendReport(reasons: Set<ExerciseReportReason>, details: String) -> Bool {
    if reasons.isEmpty { return false }
    if reasons.contains(.other) && details.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return false }
    return true
}

/// The report stage for a verdict shown in the feedback panel: an answer waiting on sync hasn't been marked wrong.
public func reportStage(_ kind: FeedbackKind) -> ExerciseReportStage {
    switch kind {
    case .pending: return .pending
    case .correct: return .correct
    case .incorrect: return .incorrect
    }
}

/// The report for an exercise, asked or answered (Android exerciseReport): the exercise and its tags, the
/// reasons in the form's order, what was graded (nil while still asked), how it was shown, its location (all or
/// nothing, needs a course version >= 1) and the recordings it played. Details go only with "Something else".
public func exerciseReportRequest(
    instance: ExerciseInstance,
    submittedText: String?,
    reasons: Set<ExerciseReportReason>,
    details: String,
    courseVersion: Int?,
    audioFiles: [String]
) -> SubmitExerciseReportRequest {
    var located: Int? = nil
    if let version = courseVersion, version >= 1 { located = version }
    let item = ReportableItem(
        prompt: instance.exercise.prompt, tags: instance.exercise.tags, renderType: instance.renderType,
        unitKey: instance.unitKey, skillKey: instance.skillKey, ordinal: instance.ordinal
    )
    let context = reportContextFor(item, submittedText: submittedText, courseVersion: located, playedPaths: audioFiles.map { Optional($0) })
    let trimmed = details.trimmingCharacters(in: .whitespacesAndNewlines)
    var detailText: String? = nil
    if reasons.contains(.other) && !trimmed.isEmpty { detailText = String(trimmed.prefix(maxReportDetails)) }
    var answerText: String? = nil
    if let text = context.submittedText, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        answerText = String(text.prefix(maxReportAnswer))
    }
    let limitedAudio = Array(context.audioFiles.prefix(maxReportAudioFiles))
    return SubmitExerciseReportRequest(
        exercisePrompt: context.prompt,
        exerciseTags: context.exerciseTags,
        reasons: exerciseReportReasons.map { $0.value }.filter { reasons.contains($0) },
        details: detailText,
        submittedAnswer: answerText,
        renderType: context.renderType,
        courseVersion: context.location?.courseVersion,
        unitKey: context.location?.unitKey,
        skillKey: context.location?.skillKey,
        exerciseOrdinal: context.location?.exerciseOrdinal,
        audioFiles: limitedAudio.isEmpty ? nil : limitedAudio
    )
}

/// What a report form needs: where the exercise stood, how to build the report from the form, and how to send it.
/// A plain value so the session can hand it out anywhere; the sheet makes its `ReportIssueModel` from it.
public struct ExerciseReportForm {
    public let stage: ExerciseReportStage
    public let build: (Set<ExerciseReportReason>, String) -> SubmitExerciseReportRequest
    public let submit: (SubmitExerciseReportRequest) async throws -> Void

    public init(
        stage: ExerciseReportStage,
        build: @escaping (Set<ExerciseReportReason>, String) -> SubmitExerciseReportRequest,
        submit: @escaping (SubmitExerciseReportRequest) async throws -> Void
    ) {
        self.stage = stage
        self.build = build
        self.submit = submit
    }
}

public enum ReportStatus: Equatable, Sendable {
    case idle
    case sending
    case failed
    case sent
}

/// State of the report form. `submit` is injected (POST /v1/exercise-reports is wired by the app).
@MainActor
public final class ReportIssueModel: ObservableObject {
    @Published public var reasons: Set<ExerciseReportReason> = []
    @Published public var details: String = ""
    @Published public private(set) var status: ReportStatus = .idle
    /// Where the exercise stood when the form opened; picks the reasons offered.
    public let stage: ExerciseReportStage

    private let build: (Set<ExerciseReportReason>, String) -> SubmitExerciseReportRequest
    private let submit: (SubmitExerciseReportRequest) async throws -> Void

    public init(
        stage: ExerciseReportStage,
        build: @escaping (Set<ExerciseReportReason>, String) -> SubmitExerciseReportRequest,
        submit: @escaping (SubmitExerciseReportRequest) async throws -> Void
    ) {
        self.stage = stage
        self.build = build
        self.submit = submit
    }

    public convenience init(form: ExerciseReportForm) {
        self.init(stage: form.stage, build: form.build, submit: form.submit)
    }

    /// The reasons the form lists, in order.
    public var reasonOptions: [ExerciseReportReasonOption] { reportReasonsFor(stage) }

    public var canSend: Bool {
        return status != .sending && status != .sent && canSendReport(reasons: reasons, details: details)
    }

    public func toggle(_ reason: ExerciseReportReason) {
        if reasons.contains(reason) { reasons.remove(reason) } else { reasons.insert(reason) }
    }

    /// Sends the report; true when it landed.
    @discardableResult
    public func send() async -> Bool {
        if !canSend { return false }
        status = .sending
        do {
            try await submit(build(reasons, details))
            status = .sent
            return true
        } catch {
            status = .failed
            return false
        }
    }

    public var statusMessage: String? {
        switch status {
        case .failed: return "Couldn't send that \u{2014} try again?"
        case .sent: return "Thanks \u{2014} we'll look into it."
        case .idle, .sending: return nil
        }
    }
}

// MARK: Results

/// How a finished lesson ended (Android LessonEnd).
public enum LessonEndKind: Equatable, Sendable {
    case saving
    case saved(completed: Bool?, alreadyRecorded: Bool)
    case queued(completed: Bool?)
    case practice
    case rejected(partial: Bool, reason: String?)
}

/// The results screen's text and which parts show, from Android Results/EndScreen.
public struct LessonResultsCopy: Equatable, Sendable {
    public var title: String
    public var body: String
    public var showsScore: Bool
    /// 0...1 tick on the score bar, or nil.
    public var passMark: Double?
    public var passed: Bool
}

public func lessonResultsCopy(end: LessonEndKind, savedPractice: Bool = false) -> LessonResultsCopy {
    let passPercent = Int((lessonPassThreshold * 100).rounded())
    var completed: Bool? = nil
    var queued = false
    var already = false
    var practice = false
    switch end {
    case .saving:
        return LessonResultsCopy(title: "Saving your progress\u{2026}", body: "", showsScore: false, passMark: nil, passed: false)
    case .rejected(let partial, let reason):
        return LessonResultsCopy(
            title: partial ? "Only part of this lesson was saved" : "This lesson wasn't saved",
            body: reason ?? "The server didn't record this session, so it won't count toward your review schedule.",
            showsScore: true, passMark: nil, passed: false)
    case .saved(let c, let a):
        completed = c
        already = a
    case .queued(let c):
        completed = c
        queued = true
    case .practice:
        practice = true
    }
    if savedPractice {
        return LessonResultsCopy(title: "Saved words practised!", body: queued ? "Your answers will sync when you're back online." : "", showsScore: true, passMark: nil, passed: true)
    }
    if completed == false {
        return LessonResultsCopy(
            title: "Not passed yet",
            body: "You need \(passPercent)% to pass this lesson and unlock the next one (a right answer on a retry earns half credit). Your answers still count toward your reviews \u{2014} take it again to pass.",
            showsScore: true, passMark: lessonPassThreshold, passed: false)
    }
    var notes: [String] = []
    if completed == true { notes.append("The next lesson is unlocked.") }
    if queued { notes.append("You're offline, so this lesson is saved on your phone. It'll sync when you're back online.") }
    if already { notes.append("Already recorded.") }
    if practice { notes.append("Practice round \u{2014} doesn't count toward your review schedule.") }
    return LessonResultsCopy(title: "Lesson complete!", body: notes.joined(separator: "\n"), showsScore: true, passMark: completed == nil ? nil : lessonPassThreshold, passed: true)
}

/// "5 day streak" / "1 day streak".
public func streakLine(days: Int) -> String {
    return days == 1 ? "1 day streak" : "\(days) day streak"
}

/// "30 of 50 XP today. Nice work." (Android GoalCelebration).
public func goalCelebrationLine(xpToday: Int, goalXp: Int) -> String {
    return "\(xpToday) of \(goalXp) XP today. Nice work."
}

/// Key that resets per-answer UI state (Android keys revealed on instance key + submitted text).
public func feedbackResetKey(instanceKey: String, submittedText: String) -> String {
    return instanceKey + "|" + submittedText
}

/// Spoken when the verdict panel appears (Android: polite live region).
public func feedbackAnnouncement(_ kind: FeedbackKind) -> String {
    switch kind {
    case .correct: return "Correct!"
    case .incorrect: return "Not quite."
    case .pending: return "Answer saved. It will be checked when you sync."
    }
}

/// Try again is never offered for a rejected save; a rejected session is never resubmitted.
public func offersTryAgain(end: LessonEndKind) -> Bool {
    if case .rejected = end { return false }
    return true
}

/// Physical x offset of the pass-mark tick; mirrored under right-to-left layout.
public func passMarkOffset(width: Double, mark: Double, rightToLeft: Bool) -> Double {
    let x = width * mark
    return rightToLeft ? -x : x
}
