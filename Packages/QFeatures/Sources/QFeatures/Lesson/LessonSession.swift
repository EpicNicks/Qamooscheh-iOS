import Foundation
import QModel
import QDomain
import QData
import QKeyboard

/// Hands one finished session to the offline queue and the server (production: `LessonSubmitter.submit`, which enqueues first, then flushes).
public typealias LessonSubmitFunction = @Sendable (SubmittedSession) async throws -> LessonSubmitResult

/// Writes one finished session to the offline queue before anything else happens to it (write-ahead).
public typealias LessonEnqueueFunction = @Sendable (SubmittedSession) async throws -> Void

/// Sends a finished checkpoint (all its answers at once) and returns the server's verdict. Online only: there is no queue.
public typealias CheckpointSubmitFunction = @Sendable (SubmitCheckpointRequest) async throws -> CheckpointSubmitResponse

/// What the lesson screen needs from the outside, as plain closures so tests and snapshots inject fakes.
public struct LessonDependencies {
    /// Grades answers on the device. nil (with `gradingOnDevice == false`) makes every answer "checked when you sync".
    /// The production grader (JavaScriptCore or a hidden WKWebView over the shared .NET WASM grader) is decided by item M1;
    /// until it lands the app injects `PlaceholderGraderSource`.
    public var grader: Grader?
    public var gradingOnDevice: Bool
    public var submit: LessonSubmitFunction
    /// Write-ahead persistence of a finished session; awaited before the submit. Production: `OfflineQueue.enqueue`.
    public var enqueue: LessonEnqueueFunction
    /// The lesson in progress, kept across a killed app and cleared once the lesson is saved or left.
    public var draft: LessonDraftStore
    /// Where a practice-again round of a counted lesson is kept, apart from the counted lesson's draft; nil uses `draft`.
    public var practiceDraft: LessonDraftStore?
    /// Called once when a counted lesson completes (Android bumps `localPrefs.lessonsCompleted`).
    public var onLessonCounted: @Sendable () -> Void
    /// Streak and daily goal after the lesson, for the results screen. Called once per finished lesson.
    public var loadExtras: @Sendable () async -> LessonResultsExtras
    /// Persists the device prefs the lesson changes (settings popover, switching keyboards).
    public var savePrefs: (LocalPrefs) -> Void
    /// Persists the one server pref the lesson changes (text mode).
    public var saveScriptMode: (ScriptMode) -> Void
    /// Plays the lesson's recordings (prompts, answers, tiles, listening); nil leaves every play button doing nothing.
    public var recordings: RecordingPlaying?
    /// Whether the media volume is too low to hear a listening play; nil never warns.
    public var mediaVolume: MediaVolumeReading?
    /// Which recording to play: the course's lexemes and voice order. There is no text-to-speech.
    public var audio: LessonAudio
    public var courseHints: [String: WordHint]
    public var onFeedback: (FeedbackEvent) -> Void
    /// Plays each feedback event's sound and haptic as the learner's prefs allow; nil plays nothing (tests).
    public var effects: FeedbackEffects?
    /// Sends a learner's exercise report (POST /v1/exercise-reports); nil hides "Report".
    public var sendReport: ((SubmitExerciseReportRequest) async throws -> Void)?
    /// The clock (latency, session timestamps).
    public var now: () -> Date
    /// Sends a checkpoint; nil (or a throw) leaves the answers in place with a retry.
    public var submitCheckpoint: CheckpointSubmitFunction?
    /// Told which submissions this lesson's own end screen reports as rejected, so the background banner doesn't repeat them.
    public var onRejectionShown: @Sendable ([String]) -> Void
    /// Where a finished checkpoint's answers wait for the send; survives a kill.
    public var checkpointDraft: CheckpointDraftStore
    /// Mints a checkpoint's submission id (once per attempt; a retry after a failed send reuses it).
    public var newSubmissionId: () -> String
    /// Records the vowel-marks offer's answer on the account (true: the marks were turned off).
    public var answerVowelMarksOffer: (Bool) -> Void

    public init(
        grader: Grader? = nil,
        gradingOnDevice: Bool = false,
        submit: @escaping LessonSubmitFunction,
        enqueue: @escaping LessonEnqueueFunction = { _ in },
        draft: LessonDraftStore = .none,
        practiceDraft: LessonDraftStore? = nil,
        onLessonCounted: @escaping @Sendable () -> Void = {},
        loadExtras: @escaping @Sendable () async -> LessonResultsExtras = { LessonResultsExtras.none },
        savePrefs: @escaping (LocalPrefs) -> Void = { _ in },
        saveScriptMode: @escaping (ScriptMode) -> Void = { _ in },
        courseHints: [String: WordHint] = emptyHintMap,
        onFeedback: @escaping (FeedbackEvent) -> Void = { _ in },
        effects: FeedbackEffects? = nil,
        sendReport: ((SubmitExerciseReportRequest) async throws -> Void)? = nil,
        recordings: RecordingPlaying? = nil,
        mediaVolume: MediaVolumeReading? = nil,
        audio: LessonAudio = .none,
        now: @escaping () -> Date = { Date() },
        submitCheckpoint: CheckpointSubmitFunction? = nil,
        newSubmissionId: @escaping () -> String = { UUID().uuidString.lowercased() },
        onRejectionShown: @escaping @Sendable ([String]) -> Void = { _ in },
        checkpointDraft: CheckpointDraftStore = .none,
        answerVowelMarksOffer: @escaping (Bool) -> Void = { _ in }
    ) {
        self.answerVowelMarksOffer = answerVowelMarksOffer
        self.checkpointDraft = checkpointDraft
        self.onRejectionShown = onRejectionShown
        self.grader = grader
        self.gradingOnDevice = gradingOnDevice
        self.submit = submit
        self.enqueue = enqueue
        self.draft = draft
        self.practiceDraft = practiceDraft
        self.onLessonCounted = onLessonCounted
        self.loadExtras = loadExtras
        self.savePrefs = savePrefs
        self.saveScriptMode = saveScriptMode
        self.recordings = recordings
        self.mediaVolume = mediaVolume
        self.audio = audio
        self.courseHints = courseHints
        self.onFeedback = onFeedback
        self.effects = effects
        self.sendReport = sendReport
        self.now = now
        self.submitCheckpoint = submitCheckpoint
        self.newSubmissionId = newSubmissionId
    }
}

/// The grader the app uses until item M1 decides the runtime. PLACEHOLDER: it grades nothing, so every answer is
/// pending ("checked when you sync", the server grades on submit) exactly like Android with no grader loaded.
public enum PlaceholderGraderSource {
    public static var grader: Grader? { nil }
    public static var gradingOnDevice: Bool { false }
}

/// The low-volume warning's two dialogs (features.yaml listening-low-volume-warning, listening-low-volume-ignore).
public enum VolumeWarning: Equatable {
    /// "Your volume seems to be low. Raise it?" with the volume slider, Ok and Ignore.
    case low
    /// "Ignore low volume warning?": Ignore, or Ignore for rest of this lesson.
    case ignoreHowLong
}

public enum LessonPhase: Equatable {
    /// Answering exercises (the review panel shows between an answer and Continue).
    case active
    /// Finished; submitting the sessions.
    case saving
    /// The finished lesson could not be written to the phone's queue; the draft is kept and "Try again" saves it again.
    case saveFailed
    case ended(LessonEndKind)
    /// A checkpoint with every question answered (or none to answer): "Ready to submit" / "No test needed".
    case checkpointReady
    /// The checkpoint's answers are being sent.
    case checkpointSubmitting
    /// The server's verdict on the checkpoint.
    case checkpointDone(CheckpointOutcome)
}

/// One lesson being played: the engine, what is typed or picked, the verdict under review, the keyboard,
/// and the hand-off of the finished sessions. Port of the Session state in Android LessonScreen plus
/// LessonViewModel's submit/continue/restart.
/// Not annotated `@MainActor` so view closures can call it freely on any SDK; every call comes from the main thread (views, and the finish task, which hops back to it).
public final class LessonSession: ObservableObject {
    public let setup: LessonSetup
    private let deps: LessonDependencies

    @Published public private(set) var engine: LessonEngine
    @Published public private(set) var review: FeedbackReview?
    @Published public private(set) var phase: LessonPhase = .active
    @Published public private(set) var stats: LessonResultsStats?
    @Published public private(set) var prefs: LocalPrefs
    @Published public private(set) var serverPrefs: LessonServerPrefs
    @Published public private(set) var keyboard: KeyboardState?
    /// The typing field's text and the caret in it (a Unicode-scalar offset).
    @Published public private(set) var typed: String = ""
    @Published public private(set) var caret: Int = 0
    /// Word bank / match: the built answer, or nil until every tile is placed.
    @Published public private(set) var tileAnswer: String?
    @Published public private(set) var usedHint = false
    /// A listening take is running: both play buttons stay locked until it ends, so stopping each play early can't give free plays.
    @Published public private(set) var listenPlaying = false
    /// The last listening play could not be loaded or broke off; it was not counted.
    @Published public private(set) var listenFailed = false
    /// The low-volume warning on screen, if any (features.yaml listening-low-volume-warning). No play starts while it is up.
    @Published public private(set) var volumeWarning: VolumeWarning?
    /// A bumped value re-creates the exercise views, so a retry of the same exercise starts fresh.
    @Published public private(set) var exerciseRound = 0
    /// Each story line's first answer, right or not, by ordinal: the transcript's marks.
    @Published public private(set) var storyResults: [Int: Bool] = [:]
    @Published public var showingSettings = false
    @Published public var confirmingLeave = false
    /// The one-time "read without vowel marks?" offer is up (ledger vowel-marks-offer); it comes before the first exercise.
    @Published public private(set) var vowelMarksOffer: Bool
    /// Why the last checkpoint submit failed; the answers are kept and the learner can try again.
    @Published public private(set) var checkpointError: String?

    /// "Ignore": the next listening play goes through without the warning.
    private var volumeIgnoredOnce = false
    /// "Ignore for rest of this lesson": no warning until this lesson ends.
    private var volumeIgnoredForLesson = false
    private var keyboardMethod: InputMethod?
    private var shownAt: Date
    private var finishing = false
    private var pending: PendingDelivery?
    private var deliveryTask: Task<Void, Never>?
    /// A checkpoint's answers by instance key. Not marked and not saved to disk: all sent at the end, or lost on leaving.
    private var checkpointAnswers: [String: String] = [:]
    /// The plays behind each listening answer of a checkpoint (instance key to playsUsed).
    private var checkpointPlays: [String: Int] = [:]
    /// The prompt recordings each exercise has played so far (instance key to version-root-relative paths), for a report.
    /// Only listening prompts play a recording; every other prompt and every answer is spoken by the voice, so cites no file.
    private var playedPromptTakes: [String: [String]] = [:]
    private var checkpointSubmissionId: String
    /// Stamped on the first send and reused by every retry, like the submission id.
    private var checkpointOccurredAt: Date?

    /// What `finish` hands to the delivery step, kept so a failed save can be retried.
    private struct PendingDelivery {
        var sessions: [SubmittedSession]
        var locallyCompleted: Bool?
        var state: LessonState
    }

    struct Delivery: Equatable {
        var results: [LessonSubmitResult]
        /// A session that is neither in the queue nor accepted by the server.
        var unsaved: Bool
    }

    public init(setup: LessonSetup, prefs: LocalPrefs = LocalPrefs(), serverPrefs: LessonServerPrefs = LessonServerPrefs(), dependencies: LessonDependencies, offerVowelMarks: Bool = false) {
        self.vowelMarksOffer = offerVowelMarks
        self.setup = setup
        self.deps = dependencies
        self.prefs = prefs
        self.serverPrefs = serverPrefs
        self.checkpointSubmissionId = dependencies.newSubmissionId()
        var initial = LessonState(queue: setup.instances, practice: setup.practice)
        // A checkpoint keeps no draft: nothing is marked, and leaving drops the answers.
        let savedDraft = setup.checkpoint == nil ? dependencies.draft.load() : nil
        if let saved = savedDraft {
            // A finished draft is self-contained and may be the only copy of the answers: deliver it, whatever the setup is now.
            if saved.finished || LessonSession.isRestorable(saved, for: setup) {
                initial = saved
            } else {
                dependencies.draft.clear()
            }
        }
        self.engine = LessonEngine(
            state: initial,
            courseCode: setup.courseCode,
            grader: dependencies.grader,
            gradingOnDevice: dependencies.gradingOnDevice
        )
        self.shownAt = dependencies.now()
        rebuildKeyboard()
        // A resumed story: the lines already answered show their marks again.
        if setup.story != nil {
            storyResults = LessonSession.storyResults(from: initial, setup: setup, engine: engine)
        }
        // A draft saved at the very end (killed while saving): deliver it again; the queue dedupes by submission id.
        if setup.checkpoint == nil && engine.state.finished && !engine.state.items.isEmpty { finish(resumed: true) }
        // A checkpoint killed at "Ready to submit": its answers, id and time come back, so the send is the same request.
        if setup.checkpoint != nil, let saved = dependencies.checkpointDraft.load(),
           !saved.answers.isEmpty, Set(saved.answers.keys) == Set(setup.instances.map { $0.key }) {
            checkpointAnswers = saved.answers
            checkpointPlays = saved.plays ?? [:]
            checkpointSubmissionId = saved.submissionId
            checkpointOccurredAt = saved.occurredAt
            while !engine.state.finished && !engine.state.queue.isEmpty { engine.advancePastCurrent() }
        }
        // A checkpoint with nothing to ask is still submitted, to move the learner on.
        if setup.checkpoint != nil && engine.state.finished { phase = .checkpointReady }
    }

    /// The marks of a resumed story: each line's first recorded answer, graded again the way it was (an unchecked answer counts as right).
    static func storyResults(from state: LessonState, setup: LessonSetup, engine: LessonEngine) -> [Int: Bool] {
        var results: [Int: Bool] = [:]
        for recorded in state.items where recorded.item.attempt == 1 {
            guard let instance = setup.instances.first(where: { $0.ordinal == recorded.item.exerciseOrdinal && $0.skillKey == recorded.skillKey }) else { continue }
            let verdict = engine.grade(instance, text: recorded.item.submittedText).verdict
            results = StoryTranscript.recording(results, ordinal: instance.ordinal, verdict: verdict)
        }
        return results
    }

    /// A saved lesson belongs to this setup when it was cut from the same exercises.
    static func isRestorable(_ saved: LessonState, for setup: LessonSetup) -> Bool {
        if saved.totalCount != setup.instances.count { return false }
        let keys = Set(setup.instances.map { $0.key })
        return saved.queue.allSatisfy { keys.contains($0.key) }
    }

    /// The draft of the round on screen: a practice-again round of a counted lesson has its own, so a later counted start never resumes it.
    private var activeDraft: LessonDraftStore {
        if engine.state.practice && !setup.practice, let other = deps.practiceDraft { return other }
        return deps.draft
    }

    // MARK: Derived

    public var state: LessonState { engine.state }
    /// The exercise on screen: the one under review, else the next.
    public var instance: ExerciseInstance? { review?.instance ?? engine.state.current }
    public var courseCode: String { setup.courseCode }
    public var isTypeIn: Bool {
        guard let renderType = instance?.renderType else { return false }
        return LessonScreenLogic.isTypeIn(renderType)
    }
    public var inAppKeyboard: Bool { LessonScreenLogic.usesInAppKeyboard(method: keyboardMethod, prefs: prefs) && keyboard != nil }
    /// `keyboardPending` is the in-app keyboard's uncommitted letters (the view observes the keyboard, so it passes them in).
    public func canCheck(keyboardPending: String?) -> Bool {
        LessonScreenLogic.canCheck(typeIn: isTypeIn, typed: typed, keyboardPending: inAppKeyboard ? keyboardPending : nil, tileAnswer: tileAnswer)
    }
    public var showsSyncNote: Bool { !engine.gradingOnDevice && !setup.isCheckpoint }
    public var textLook: LessonTextLook {
        LessonScreenLogic.textLook(prefs: prefs, serverPrefs: serverPrefs, courseCode: setup.courseCode, hints: deps.courseHints)
    }
    /// Whether the review's answer has a recording to play (there is no text-to-speech).
    public var canPlayAnswer: Bool {
        guard let shown = review, deps.recordings != nil else { return false }
        return !answerKeys(shown).isEmpty
    }
    /// Whether the prompt has a recording to play: its play buttons show only then.
    public var canPlayPrompt: Bool {
        guard let current = instance else { return false }
        return !storeKeys(Recordings.recordingCandidates(current.exercise.promptAudio, choice: deps.audio.choice(speaker: current.exercise.speaker))).isEmpty
    }
    /// The report form for the answer under review (its stage from the verdict); nil when there is nothing to report on or no report channel is wired.
    public var reportForm: ExerciseReportForm? {
        guard let shown = review else { return nil }
        return reportForm(shown.instance, submittedText: shown.submittedText, stage: reportStage(feedbackKind(shown.feedback.verdict)))
    }

    /// The report form for the exercise still being asked; nil once it's answered or when no report channel is wired.
    public var askedReportForm: ExerciseReportForm? {
        guard review == nil, phase == .active, let current = engine.state.current else { return nil }
        return reportForm(current, submittedText: nil, stage: .unanswered)
    }

    private func reportForm(_ reported: ExerciseInstance, submittedText: String?, stage: ExerciseReportStage) -> ExerciseReportForm? {
        guard let send = deps.sendReport, !reported.exercise.tags.isEmpty else { return nil }
        // The answer is spoken by the voice, never a recording, so an answered report adds no answer takes.
        let audio = reportPlayedPaths(promptTakes: playedPromptTakes[reported.key] ?? [], answerTakes: [], answered: submittedText != nil)
        let version = setup.courseVersion
        return ExerciseReportForm(
            stage: stage,
            build: { reasons, details in
                exerciseReportRequest(instance: reported, submittedText: submittedText, reasons: reasons, details: details, courseVersion: version, audioFiles: audio)
            },
            submit: { request in try await send(request) }
        )
    }

    /// Tells the host a feedback event happened and plays its sound and haptic.
    private func emit(_ event: FeedbackEvent) {
        deps.onFeedback(event)
        // The answer's recording starts after its sound, so nothing is playing yet to keep the sound quiet over.
        deps.effects?.play(event, prefs: prefs, isSpeaking: false)
    }

    // MARK: Answering

    public func setTileAnswer(_ answer: String?) {
        tileAnswer = answer
        emit(.tilePlaced)
    }

    public func markHintUsed() { usedHint = true }

    /// The in-app keyboard (or the phone's, through the field's binding) changed the text.
    public func setTyped(_ text: String) {
        typed = text
        caret = text.unicodeScalars.count
    }

    public func applyEdit(_ edit: Edit) {
        let result = edit.applyAt(typed, caret: caret)
        typed = result.text
        caret = result.caret
    }

    /// Commits a half-typed letter where it was typed (web: finalize before a caret move or a tap).
    public func commitPending() {
        guard let board = keyboard else { return }
        applyEdit(board.finalize())
    }

    /// A tap in the answer at `to`, an index into the text as it was shown.
    public func tapCaret(to: Int) {
        let oldCaret = caret
        let oldLength = typed.unicodeScalars.count
        commitPending()
        caret = LessonScreenLogic.caretAfterTap(to: to, oldCaret: oldCaret, oldLength: oldLength, newLength: typed.unicodeScalars.count)
    }

    /// Commits a half-typed letter, then grades what is in the box or the built tile order. Nothing happens without an answer.
    public func check() {
        if review != nil || phase != .active { return }
        guard let current = engine.state.current else { return }
        if isTypeIn { commitPending() }
        guard let text = LessonScreenLogic.submittableText(typeIn: isTypeIn, typed: typed, tileAnswer: tileAnswer) else { return }
        if setup.checkpoint != nil {
            recordCheckpointAnswer(current, text)
            return
        }
        if current.listening { deps.recordings?.stop() }
        let latency = max(0, Int(deps.now().timeIntervalSince(shownAt) * 1000))
        guard let outcome = engine.submit(text, usedHint: usedHint, latencyMs: latency) else { return }
        if setup.story != nil {
            storyResults = StoryTranscript.recording(storyResults, ordinal: current.ordinal, verdict: outcome.feedback.verdict)
            // A story is read once through: a missed line is not asked again.
            engine.dropFromQueue(key: current.key)
        }
        let shown = FeedbackReview(feedback: outcome.feedback, instance: current, submittedText: text, xp: outcome.xpGained, extraPlays: outcome.extraPlays)
        review = shown
        switch outcome.feedback.verdict {
        case .correct, .acceptedWithCorrection: emit(.correct)
        case .incorrect: emit(.incorrect)
        case .pending: break
        }
        if prefs.speakAnswers { playAnswer() }
    }

    /// No marking mid-checkpoint (Android submit): record the answer and move straight on.
    private func recordCheckpointAnswer(_ current: ExerciseInstance, _ text: String) {
        checkpointAnswers[current.key] = text
        if current.listening { deps.recordings?.stop() }
        if current.listening { checkpointPlays[current.key] = Listening.playsUsed(current.plays) }
        engine.advancePastCurrent()
        resetAnswer()
        if engine.state.finished {
            phase = .checkpointReady
            let occurredAt = checkpointOccurredAt ?? deps.now()
            checkpointOccurredAt = occurredAt
            deps.checkpointDraft.save(CheckpointDraft(
                submissionId: checkpointSubmissionId, occurredAt: occurredAt, answers: checkpointAnswers, plays: checkpointPlays))
        } else {
            rebuildKeyboard()
            exerciseShown()
        }
    }

    /// True when the checkpoint has nothing to ask (the plan needs no test), so the ready screen says "No test needed".
    public var checkpointNeedsNoTest: Bool { setup.checkpoint != nil && setup.instances.isEmpty }

    /// Sends every checkpoint answer at once; the server grades them and moves the cursor on a pass.
    public func submitCheckpoint() {
        guard phase == .checkpointReady, let info = setup.checkpoint else { return }
        phase = .checkpointSubmitting
        checkpointError = nil
        let occurredAt = checkpointOccurredAt ?? deps.now()
        checkpointOccurredAt = occurredAt
        let request = CheckpointLogic.request(
            info: info, instances: setup.instances, answers: checkpointAnswers, plays: checkpointPlays,
            submissionId: checkpointSubmissionId, occurredAt: occurredAt
        )
        let send = deps.submitCheckpoint
        deliveryTask = Task { @MainActor [weak self] in
            do {
                guard let send = send else { throw URLError(.notConnectedToInternet) }
                let response = try await send(request)
                guard let self = self else { return }
                let outcome = CheckpointOutcome(response)
                if outcome.passed { self.emit(.lessonComplete) }
                self.deps.checkpointDraft.clear()
                self.phase = .checkpointDone(outcome)
            } catch {
                self?.checkpointError = CheckpointLogic.submitFailure
                self?.phase = .checkpointReady
            }
        }
    }

    /// Leaves the verdict panel: on to the next exercise, or the end of the lesson.
    public func continueOn() {
        guard review != nil else { return }
        review = nil
        resetAnswer()
        if engine.state.finished {
            finish()
        } else {
            activeDraft.save(engine.state)
            rebuildKeyboard()
            exerciseShown()
        }
    }

    private func resetAnswer() {
        typed = ""
        caret = 0
        tileAnswer = nil
        usedHint = false
        exerciseRound += 1
        shownAt = deps.now()
    }

    /// Autoplay of the prompt, once per exercise shown (Android LaunchedEffect on instance.key).
    public func exerciseShown() {
        guard serverPrefs.autoplayAudio, let current = engine.state.current, review == nil, !current.listening else { return }
        if Languages.isNativeText(setup.courseCode, current.exercise.prompt) { playPrompt(slow: false) }
    }

    // MARK: Finish

    private func finish(resumed: Bool = false) {
        if finishing { return }
        finishing = true
        phase = .saving
        if !resumed { emit(.lessonComplete) }
        let completion = engine.completion(
            courseCode: setup.courseCode,
            courseVersion: setup.courseVersion,
            occurredAt: deps.now(),
            exerciseCountBySkill: setup.exerciseCountBySkill
        )
        let state = engine.state
        let sessions = completion?.sessions ?? []
        pending = PendingDelivery(sessions: sessions, locallyCompleted: completion?.locallyCompleted, state: state)
        if state.practice || sessions.isEmpty {
            activeDraft.clear()
        } else {
            // The finished state, with its submission ids, is on disk before the first await.
            activeDraft.save(state)
        }
        startDelivery()
    }

    /// Writes each session to the queue, then submits it; only then does the lesson end. A thrown submit after the
    /// session is queued is "saved offline", never a rejection (only the server can reject).
    static func deliver(sessions: [SubmittedSession], enqueue: LessonEnqueueFunction, submit: LessonSubmitFunction) async -> Delivery {
        var results: [LessonSubmitResult] = []
        var unsaved = false
        for session in sessions {
            var persisted = true
            do {
                try await enqueue(session)
            } catch {
                persisted = false
            }
            do {
                results.append(try await submit(session))
            } catch {
                if persisted {
                    results.append(.queued)
                } else {
                    unsaved = true
                }
            }
        }
        return Delivery(results: results, unsaved: unsaved)
    }

    private func startDelivery() {
        guard let work = pending else { return }
        let deps = self.deps
        deliveryTask = Task { @MainActor [weak self] in
            let delivery = await LessonSession.deliver(sessions: work.sessions, enqueue: deps.enqueue, submit: deps.submit)
            let practice = work.state.practice
            if delivery.unsaved {
                // Keep the draft: reopening the lesson delivers it again.
                self?.finishing = false
                self?.phase = .saveFailed
                return
            }
            deps.draft.clear()
            let end = LessonScreenLogic.endKind(results: delivery.results, locallyCompleted: work.locallyCompleted, practice: practice)
            if !practice && LessonSession.countsAsCompleted(end) { deps.onLessonCounted() }
            var extras = LessonResultsExtras.none
            if !practice { extras = await deps.loadExtras() }
            // Gone with the lesson screen: leave the rejection for the background banner.
            guard let self = self else { return }
            // A rejection returned to this open lesson shows on its own end screen only.
            let shown = zip(work.sessions, delivery.results).compactMap { pair -> String? in
                if case .rejected = pair.1 { return pair.0.submissionId }
                return nil
            }
            if !shown.isEmpty { deps.onRejectionShown(shown) }
            let state = work.state
            self.stats = LessonResultsStats(
                correct: state.firstTryCorrect, total: state.totalCount, score: state.score, xp: state.xp,
                streakDays: extras.streakDays, goalXpToday: extras.goalXpToday, goalXp: extras.goalXp
            )
            self.phase = .ended(end)
            self.finishing = false
            self.pending = nil
        }
    }

    /// Android: lessonsCompleted counts saved or queued lessons unless the device knows it was not completed.
    static func countsAsCompleted(_ end: LessonEndKind) -> Bool {
        switch end {
        case .saved(let completed, _): return completed != false
        case .queued(let completed): return completed != false
        default: return false
        }
    }

    /// "Try again" on the save-failed screen.
    public func retrySave() {
        guard phase == .saveFailed, !finishing else { return }
        finishing = true
        phase = .saving
        startDelivery()
    }

    /// Waits for the save-and-submit step started by the last Continue (tests, and callers that must not move on before it).
    public func waitForDelivery() async {
        await deliveryTask?.value
    }

    /// Leaving the lesson: stops any recording, and drops the draft of a lesson abandoned part way.
    public func leave() {
        deps.recordings?.stop()
        if phase == .active || phase == .checkpointReady { deps.checkpointDraft.clear() }
        if phase == .active {
            deps.draft.clear()
            deps.practiceDraft?.clear()
        }
    }

    /// The same lesson again from the top, counting this time ("Try again" after a miss).
    public func tryAgain() { restart(practice: false) }

    /// The same lesson again as practice: nothing is submitted ("Practice again").
    public func practiceAgain() { restart(practice: true) }

    private func restart(practice: Bool) {
        engine.restart(setup.instances, practice: practice)
        // Only one of the two drafts is live: the round that just ended leaves none behind.
        if practice { deps.draft.clear() } else { deps.practiceDraft?.clear() }
        activeDraft.save(engine.state)
        review = nil
        stats = nil
        phase = .active
        resetAnswer()
        rebuildKeyboard()
        exerciseShown()
    }

    // MARK: Prefs

    /// The vowel-marks offer was answered; closing it any other way keeps the marks. Asked once per account.
    public func answerVowelMarksOffer(turnOff: Bool) {
        guard vowelMarksOffer else { return }
        vowelMarksOffer = false
        if turnOff { updatePrefs { $0.showVowelMarks = false } }
        deps.answerVowelMarksOffer(turnOff)
    }

    public func updatePrefs(_ change: (inout LocalPrefs) -> Void) {
        commitPending()
        var next = prefs
        change(&next)
        if next == prefs { return }
        prefs = next
        deps.savePrefs(next)
        rebuildKeyboard()
    }

    public func setScriptMode(_ mode: ScriptMode) {
        if serverPrefs.scriptMode == mode { return }
        serverPrefs.scriptMode = mode
        deps.saveScriptMode(mode)
    }

    public func setKeyboardMode(_ mode: KeyboardMode) {
        if serverPrefs.keyboardMode == mode { return }
        serverPrefs.keyboardMode = mode
        rebuildKeyboard()
    }

    /// (Re)creates the in-app keyboard for the exercise on screen; kept when the method is unchanged so half-typed state survives.
    private func rebuildKeyboard() {
        guard let current = instance, LessonScreenLogic.isTypeIn(current.renderType) else {
            keyboard = nil
            keyboardMethod = nil
            return
        }
        let method = TypeInModel.inputMethod(
            courseCode: setup.courseCode,
            scriptMode: current.exercise.scriptMode,
            prefs: prefs,
            keyboardMode: serverPrefs.keyboardMode.rawValue
        )
        if method == keyboardMethod && (keyboard != nil) == (method != nil) { return }
        keyboardMethod = method
        if let method = method {
            keyboard = KeyboardState(method: method)
        } else {
            keyboard = nil
        }
    }

    // MARK: Audio

    /// Presses the listening ready screen's button (features.yaml listening-ready-screen): the question's first play, at
    /// normal speed, and the question shows. At low volume the warning shows instead and nothing is pressed.
    public func startListening() {
        guard review == nil, phase == .active, let current = engine.state.current, current.awaitingFirstPlay, !listenPlaying else { return }
        guard volumeAllowsPlay() else { return }
        engine.startListening(key: current.key)
        if setup.checkpoint == nil { activeDraft.save(engine.state) }
        playListen(slow: false)
    }

    /// Plays the current listening exercise's recording (Backend#44): only the recording, never speech, and slow replays count too.
    /// A play is charged when the take finishes; one that fails or is cut off costs nothing. Does nothing while a take runs or once the three are used.
    /// At low volume the warning shows instead.
    public func playListening(slow: Bool) {
        guard review == nil, phase == .active, let current = engine.state.current, current.listening, current.playsLeft > 0, !listenPlaying else { return }
        guard volumeAllowsPlay() else { return }
        playListen(slow: slow)
    }

    /// Whether a listening play may start now; if not, the low-volume warning is up.
    private func volumeAllowsPlay() -> Bool {
        if volumeIgnoredForLesson { return true }
        if volumeIgnoredOnce {
            volumeIgnoredOnce = false
            return true
        }
        guard let volume = deps.mediaVolume, volume.isLow else { return true }
        volumeWarning = .low
        return false
    }

    /// "Ok": closes the warning at whatever level the slider was left (iOS can't set the volume). Doesn't play: the
    /// learner taps play again, and while the volume is still low that tap asks again.
    public func confirmLowVolume() { volumeWarning = nil }

    /// "Ignore": asks for how long.
    public func ignoreLowVolume() { volumeWarning = .ignoreHowLong }

    /// "Ignore" in the second dialog: the next play tap goes through, then the warning is back.
    public func ignoreLowVolumeOnce() {
        volumeIgnoredOnce = true
        volumeWarning = nil
    }

    /// "Ignore for rest of this lesson".
    public func ignoreLowVolumeForLesson() {
        volumeIgnoredForLesson = true
        volumeWarning = nil
    }

    /// Closed without a choice (tapped outside): nothing changes.
    public func dismissVolumeWarning() { volumeWarning = nil }

    private func playListen(slow: Bool) {
        guard review == nil, phase == .active, let current = engine.state.current, current.listening, let player = deps.recordings else { return }
        let choice = deps.audio.choice(speaker: current.exercise.speaker)
        let paths = Recordings.recordingCandidates(current.exercise.promptAudio, choice: choice).filter {
            RecordingKeys.storeKey(courseCode: setup.courseCode, version: setup.courseVersion, path: $0) != nil
        }
        let keys = paths.compactMap {
            RecordingKeys.storeKey(courseCode: setup.courseCode, version: setup.courseVersion, path: $0)
        }
        var plays = ListeningPlays(finished: current.plays, playing: listenPlaying)
        if keys.isEmpty || !plays.begin() { return }
        listenPlaying = true
        listenFailed = false
        let key = current.key
        let take = paths.first
        let done: (PlayEnd) -> Void = { [weak self] end in self?.listenEnded(end, key: key, take: take) }
        let slowRate = Recordings.slowRate
        // The slow button plays the playing voice's dedicated slow take at normal speed when it has one; if that file
        // won't load (or there is none) it slows the normal take down, as before.
        if slow, let dedicated = Recordings.pickSlowRecording(
            current.exercise.promptAudio, slowAudio: current.exercise.promptSlowAudio, choice: choice),
           let slowKey = RecordingKeys.storeKey(courseCode: setup.courseCode, version: setup.courseVersion, path: dedicated) {
            player.play(keys: [slowKey], rate: 1) { end in
                if end == .failed { player.play(keys: keys, rate: slowRate, onEnd: done) } else { done(end) }
            }
            return
        }
        player.play(keys: keys, rate: slow ? slowRate : 1, onEnd: done)
    }

    private func listenEnded(_ end: PlayEnd, key: String, take: String?) {
        listenPlaying = false
        // A take that was heard, even cut off, is one the learner may report. The player takes the first candidate it holds.
        if end != .failed, let take = take, !(playedPromptTakes[key] ?? []).contains(take) {
            playedPromptTakes[key, default: []].append(take)
        }
        listenFailed = end == .failed
        var plays = ListeningPlays(finished: engine.state.current?.plays ?? 0, playing: true)
        let before = plays.finished
        plays.end(end)
        if plays.finished > before {
            engine.recordPlay(key: key)
            // The count survives the app being killed mid-exercise.
            if setup.checkpoint == nil { activeDraft.save(engine.state) }
        }
    }

    /// Ends a running recording (leaving the lesson); the take is not charged.
    public func stopListening() { deps.recordings?.stop() }

    /// Plays the prompt's recording (web usePhraseAudio, Android LessonViewModel.play): in the learner's voice (a story
    /// line's speaker's first), else the next of the course's voices that recorded it. Slowed, the voice's dedicated slow
    /// take plays at normal speed when it has one. A prompt no voice recorded plays nothing: there is no text-to-speech.
    public func playPrompt(slow: Bool) {
        guard let current = instance, let player = deps.recordings else { return }
        let exercise = current.exercise
        let choice = deps.audio.choice(speaker: exercise.speaker)
        let keys = storeKeys(Recordings.recordingCandidates(exercise.promptAudio, choice: choice))
        guard !keys.isEmpty else { return }
        let slowRate = Recordings.slowRate
        if slow, let dedicated = Recordings.pickSlowRecording(exercise.promptAudio, slowAudio: exercise.promptSlowAudio, choice: choice),
           let slowKey = RecordingKeys.storeKey(courseCode: setup.courseCode, version: setup.courseVersion, path: dedicated) {
            player.play(keys: [slowKey], rate: 1) { end in
                if end == .failed { player.play(keys: keys, rate: slowRate) { _ in } }
            }
            return
        }
        player.play(keys: keys, rate: slow ? slowRate : 1) { _ in }
    }

    /// Plays the answer the review shows (web useAnswerAudio): after a wrong answer the closest one the Closest reveal leads
    /// with (issue #167), else the accepted answer shown for the submission, from its own recording. Nothing for an answer
    /// that isn't in the course's language or that no voice recorded.
    public func playAnswer() {
        guard let shown = review, let player = deps.recordings else { return }
        let keys = answerKeys(shown)
        if !keys.isEmpty { player.play(keys: keys, rate: 1) { _ in } }
    }

    /// Plays a revealed Textbook or Informal answer's own recording (issue #167), when it has one; a reveal without a
    /// take stays silent, and Closest plays nothing here. Free: it touches no plays, XP or attempt state.
    public func playReveal(_ reveal: AnswerReveal) {
        guard playsOnReveal(reveal.kind), let shown = review, let player = deps.recordings else { return }
        let exercise = shown.instance.exercise
        let audio = revealRecording(exercise, variantIndex: reveal.variantIndex)
        let keys = storeKeys(Recordings.recordingCandidates(audio, choice: deps.audio.choice(speaker: exercise.speaker)))
        if !keys.isEmpty { player.play(keys: keys, rate: 1) { _ in } }
    }

    /// Plays a picked word-bank tile (web speakWordBankTiles): the word's own recording, found by spelling with the
    /// exercise's tags first, in the next voice that recorded it when the learner's didn't. Nothing when none did.
    public func speakTile(_ tile: String) {
        guard prefs.speakWordBankTiles, Languages.isNativeText(setup.courseCode, tile),
              let current = instance, let player = deps.recordings else { return }
        let paths = Recordings.wordRecordings(
            text: tile, exerciseTags: current.exercise.tags, lexemeIndex: deps.audio.lexemes, choice: deps.audio.choice(speaker: nil))
        let keys = storeKeys(paths)
        if !keys.isEmpty { player.play(keys: keys, rate: 1) { _ in } }
    }

    /// The store keys of the review's answer recording, best first; empty when there is nothing to play.
    private func answerKeys(_ shown: FeedbackReview) -> [String] {
        let exercise = shown.instance.exercise
        let variant = shown.feedback.verdict == .incorrect
            ? closestAnswerVariant(exercise, feedback: shown.feedback, submittedText: shown.submittedText)
            : shownAnswerVariant(exercise, submittedText: shown.submittedText)
        guard Languages.isNativeText(setup.courseCode, variant.text) else { return [] }
        let audio = variantAudio(exercise, index: variant.index)
        return storeKeys(Recordings.recordingCandidates(audio, choice: deps.audio.choice(speaker: exercise.speaker)))
    }

    /// Version-root-relative recording paths as content-store keys, dropping any that can't be one.
    private func storeKeys(_ paths: [String]) -> [String] {
        return paths.compactMap { RecordingKeys.storeKey(courseCode: setup.courseCode, version: setup.courseVersion, path: $0) }
    }
}
