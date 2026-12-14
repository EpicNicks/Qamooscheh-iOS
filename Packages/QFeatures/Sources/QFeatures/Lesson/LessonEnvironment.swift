import SwiftUI
import QModel
import QDomain
import QNetwork
import QData

// How the app opens a lesson from the path: a route (which skill, practice or not), a loader that turns it into a
// playable setup, and the environment that wires the submit pipeline and the device prefs into a `LessonSession`.

/// Where the learner tapped on the path.
public struct LessonRoute: Identifiable, Equatable, Sendable {
    public let id: UUID
    public var unitKey: String?
    public var skillKey: String
    /// "Practice": played, nothing submitted.
    public var practice: Bool
    /// A test-out of the skills before this one (Android checkpoint), with the "Skipping 3 lessons" line.
    public var checkpointSummary: String?
    /// A test-out to this skill: the loader plans it (`CheckpointRepository.plan`, then `CheckpointLogic.setup`) instead of the cursor's lesson.
    public var checkpoint: Bool
    /// Non-nil for a remix: the topics to blend (the loader picks the lessons).
    public var remixThemeIds: [String]?
    /// Non-nil for saved-words practice: the exact exercises to play, in order (the server picked them).
    public var exerciseRefs: [StarredPracticeExercise]?
    /// The course version the server picked `exerciseRefs` against; the loader refuses a different one.
    public var exerciseCourseVersion: Int?
    /// Non-nil for a Deep Dive remix: the standard lesson to blend more of (the loader finds its topics and picks the other lessons).
    public var deepDiveLessonKey: String?
    /// What a remix holds, once the learner has chosen; nil until then (the cover asks first).
    public var remixContents: RemixContents?
    /// Fill in the blank without typo tolerance; only read when the remix holds cloze cards.
    public var hardcore: Bool
    /// Where the lesson was launched from: names the "Back to ..." buttons. Defaults to the Journey.
    public var origin: LessonOrigin
    /// A remix that opens with the learner's rough spots (the server's words they keep missing); alone, or ahead of the picked topics.
    public var includeRoughSpots: Bool
    /// A stowed lesson tried again: planned by name (GET /v1/sessions/for-lesson, Android's DeepDiveRoute), not from the cursor.
    public var stowedRetry: Bool
    /// A practice route to a fork alternate passed over when its sibling moved the cursor on (Android PracticeRoute
    /// `first`): a first attempt, played whole and submitted unless this device has it completed since.
    public var firstAttempt: Bool

    public init(id: UUID = UUID(), unitKey: String? = nil, skillKey: String, practice: Bool = false, checkpointSummary: String? = nil, checkpoint: Bool = false, remixThemeIds: [String]? = nil, exerciseRefs: [StarredPracticeExercise]? = nil, exerciseCourseVersion: Int? = nil, deepDiveLessonKey: String? = nil, remixContents: RemixContents? = nil, hardcore: Bool = false, includeRoughSpots: Bool = false, origin: LessonOrigin = .path, stowedRetry: Bool = false, firstAttempt: Bool = false) {
        self.id = id
        self.unitKey = unitKey
        self.skillKey = skillKey
        self.practice = practice
        self.checkpointSummary = checkpointSummary
        self.checkpoint = checkpoint
        self.remixThemeIds = remixThemeIds
        self.exerciseRefs = exerciseRefs
        self.exerciseCourseVersion = exerciseCourseVersion
        self.deepDiveLessonKey = deepDiveLessonKey
        self.remixContents = remixContents
        self.hardcore = hardcore
        self.includeRoughSpots = includeRoughSpots
        self.origin = origin
        self.stowedRetry = stowedRetry
        self.firstAttempt = firstAttempt
    }

    /// This route launched from `origin`.
    public func from(_ origin: LessonOrigin) -> LessonRoute {
        var tagged = self
        tagged.origin = origin
        return tagged
    }

    /// Whether this route is a remix of topics, picked or found from a lesson (a Deep Dive), or of rough spots.
    public var isRemix: Bool { return remixThemeIds != nil || deepDiveLessonKey != nil }

    /// A remix whose contents the learner hasn't chosen yet: the cover shows the contents picker first.
    public var needsContentsChoice: Bool { return isRemix && remixContents == nil }

    /// This remix route with what it holds chosen.
    public func choosing(_ contents: RemixContents, hardcore: Bool) -> LessonRoute {
        var chosen = self
        chosen.remixContents = contents
        chosen.hardcore = hardcore
        return chosen
    }

    /// The route the saved-words practice's "Continue" leads to.
    public static func forSavedPractice(_ picked: SavedPracticeExercises) -> LessonRoute {
        // The picked set is part of the skill key, so an abandoned run's draft is only offered for the same set (the draft key has no other room for it).
        let skillKey = "saved-practice-v\(picked.courseVersion)-" + stableDigest(picked.exercises)
        return LessonRoute(skillKey: skillKey, exerciseRefs: picked.refs, exerciseCourseVersion: picked.courseVersion)
    }

    /// The route the Library's remix picker leads to.
    public static func forRemix(themeIds: [String], includeRoughSpots: Bool = false, contents: RemixContents? = nil, hardcore: Bool = false) -> LessonRoute {
        return LessonRoute(skillKey: includeRoughSpots ? "remix-rough-spots" : "remix", remixThemeIds: themeIds, remixContents: contents, hardcore: hardcore, includeRoughSpots: includeRoughSpots)
    }

    /// A remix of the rough spots alone: no topics.
    public static func forRoughSpots(contents: RemixContents? = nil, hardcore: Bool = false) -> LessonRoute {
        return forRemix(themeIds: [], includeRoughSpots: true, contents: contents, hardcore: hardcore)
    }

    /// The route a Deep Dive sheet's "Remix all topics" leads to: more like `lessonKey`, from the topics it touches.
    public static func forDeepDive(lessonKey: String, contents: RemixContents? = nil, hardcore: Bool = false) -> LessonRoute {
        return LessonRoute(skillKey: "remix-" + lessonKey, deepDiveLessonKey: lessonKey, remixContents: contents, hardcore: hardcore)
    }

    /// The route a path node's "Test out" leads to: `unitKey`/`skillKey` name the position to jump to.
    public static func forCheckpoint(unitKey: String, skillKey: String) -> LessonRoute {
        return LessonRoute(unitKey: unitKey, skillKey: skillKey, checkpoint: true)
    }

    /// The route a path node's "Start" or "Practice" leads to.
    public static func forNode(_ node: PathCurrentNode, practice: Bool = false) -> LessonRoute {
        return LessonRoute(unitKey: node.unitKey, skillKey: node.skillKey, practice: practice)
    }
}

/// FNV-1a over the UTF-8 bytes, in hex: stable across launches (unlike `Hasher`), so it can name a draft.
func stableDigest(_ text: String) -> String {
    var hash: UInt64 = 0xcbf29ce484222325
    for byte in text.utf8 {
        hash ^= UInt64(byte)
        hash = hash &* 0x100000001b3
    }
    return String(hash, radix: 16)
}

/// Turns a route into a playable lesson: the session plan, the skills' content from disk and the learner's cards (`buildInstances`).
public protocol LessonSetupLoading: Sendable {
    /// nil when there is nothing to play.
    func setup(for route: LessonRoute) async throws -> LessonSetup?
    /// What a remix route's fill-in-the-blank round is cut from; nil when the route isn't a remix.
    func remixCloze(for route: LessonRoute) async throws -> RemixClozePool?
    func serverPrefs() async -> LessonServerPrefs
    func saveScriptMode(_ mode: ScriptMode) async
    /// Which recordings a lesson in `courseCode` plays: its lexemes and voice order. `.none` when unknown.
    func lessonAudio(courseCode: String) async -> LessonAudio
    /// Where the route's lesson sits on the path (0 is the first unit); nil when unknown.
    func unitIndex(for route: LessonRoute) async -> Int?
}

public extension LessonSetupLoading {
    func remixCloze(for route: LessonRoute) async throws -> RemixClozePool? { return nil }
    func lessonAudio(courseCode: String) async -> LessonAudio { return .none }
    func unitIndex(for route: LessonRoute) async -> Int? { return nil }
}

/// The exercises of a remix's lessons and the words its fill-in-the-blank cards are cut from, due words first (`remixClozeTags`).
public struct RemixClozePool: Equatable, Sendable {
    public var courseCode: String
    public var exercises: [ExerciseArtifact]
    public var tags: [String]

    public init(courseCode: String, exercises: [ExerciseArtifact], tags: [String]) {
        self.courseCode = courseCode
        self.exercises = exercises
        self.tags = tags
    }
}

/// A loader that opens nothing: every lesson fails to start, visibly. Tests only; the app uses `LiveLessonSetupLoader`.
public struct UnwiredLessonSetupLoader: LessonSetupLoading {
    public struct NotWired: Error, Equatable {}

    public init() {}

    public func setup(for route: LessonRoute) async throws -> LessonSetup? {
        throw NotWired()
    }

    public func serverPrefs() async -> LessonServerPrefs { LessonServerPrefs() }
    public func saveScriptMode(_ mode: ScriptMode) async {}
}

/// Submit and write-ahead functions that take the user the lesson was started for (resolved once, before the lesson begins).
public typealias LessonUserSubmitFunction = @Sendable (String, SubmittedSession) async throws -> LessonSubmitResult
public typealias LessonUserEnqueueFunction = @Sendable (String, SubmittedSession) async throws -> Void
public typealias CheckpointUserSubmitFunction = @Sendable (String, SubmitCheckpointRequest) async throws -> CheckpointSubmitResponse

public struct LessonEnvironment {
    public var loader: LessonSetupLoading
    public var userId: @Sendable () async -> String?
    public var prefsStore: LocalPrefsStore
    public var submit: LessonUserSubmitFunction
    public var enqueue: LessonUserEnqueueFunction
    /// Sends a checkpoint for the user it was started for; nil leaves checkpoints unable to submit.
    public var submitCheckpoint: CheckpointUserSubmitFunction?
    /// Where in-progress lessons are kept; nil keeps none.
    public var draftDirectory: URL?
    public var loadExtras: @Sendable () async -> LessonResultsExtras
    /// PLACEHOLDER until M1 decides the grader runtime (JavaScriptCore vs a hidden WKWebView over the shared grader build): nil grades nothing, so answers are "checked when you sync".
    public var grader: Grader?
    public var gradingOnDevice: Bool
    /// Plays the lessons' recordings; nil leaves their play buttons doing nothing. There is no text-to-speech.
    public var recordings: RecordingPlaying?
    /// Reads the media volume for the low-volume warning; nil never warns.
    public var mediaVolume: MediaVolumeReading?
    public var courseHints: [String: WordHint]
    public var onFeedback: (FeedbackEvent) -> Void
    /// Sounds and haptics for feedback events; nil plays none.
    public var effects: FeedbackEffects?
    /// Sends a learner's exercise report; nil hides "Report".
    public var sendReport: ((SubmitExerciseReportRequest) async throws -> Void)?
    /// Dismisses rejections a lesson's end screen has shown (user, submission ids).
    public var dismissRejections: @Sendable (String, [String]) async -> Void
    /// The background rejections for the banner; nil shows none.
    public var rejections: RejectionSource?
    /// Whether the one-time vowel-marks offer was answered, and where its answer goes; nil never offers it.
    public var vowelMarksOffer: VowelMarksOfferSource?

    public init(
        loader: LessonSetupLoading,
        userId: @escaping @Sendable () async -> String?,
        prefsStore: LocalPrefsStore = LocalPrefsStore(),
        submit: @escaping LessonUserSubmitFunction,
        enqueue: @escaping LessonUserEnqueueFunction = { _, _ in },
        submitCheckpoint: CheckpointUserSubmitFunction? = nil,
        draftDirectory: URL? = nil,
        loadExtras: @escaping @Sendable () async -> LessonResultsExtras = { LessonResultsExtras.none },
        grader: Grader? = PlaceholderGraderSource.grader,
        gradingOnDevice: Bool = PlaceholderGraderSource.gradingOnDevice,
        recordings: RecordingPlaying? = nil,
        mediaVolume: MediaVolumeReading? = nil,
        courseHints: [String: WordHint] = emptyHintMap,
        onFeedback: @escaping (FeedbackEvent) -> Void = { _ in },
        effects: FeedbackEffects? = nil,
        sendReport: ((SubmitExerciseReportRequest) async throws -> Void)? = nil,
        dismissRejections: @escaping @Sendable (String, [String]) async -> Void = { _, _ in },
        rejections: RejectionSource? = nil,
        vowelMarksOffer: VowelMarksOfferSource? = nil
    ) {
        self.vowelMarksOffer = vowelMarksOffer
        self.dismissRejections = dismissRejections
        self.rejections = rejections
        self.loader = loader
        self.userId = userId
        self.prefsStore = prefsStore
        self.submit = submit
        self.enqueue = enqueue
        self.submitCheckpoint = submitCheckpoint
        self.draftDirectory = draftDirectory
        self.loadExtras = loadExtras
        self.grader = grader
        self.gradingOnDevice = gradingOnDevice
        self.recordings = recordings
        self.mediaVolume = mediaVolume
        self.courseHints = courseHints
        self.onFeedback = onFeedback
        self.effects = effects
        self.sendReport = sendReport
    }

    /// The real submit pipeline: each finished session is written to the offline queue first, then every unsent session is flushed (Android order), and the server's cards are merged into the device's card store.
    public static func live(
        baseURL: URL,
        clientHeader: String,
        store: SessionStore,
        loader: LessonSetupLoading,
        onFeedback: @escaping (FeedbackEvent) -> Void = { _ in },
        effects: FeedbackEffects? = .shared,
        onCheckpointSubmitted: @escaping @Sendable (CheckpointSubmitResponse) async -> Void = { _ in }
    ) -> LessonEnvironment {
        let client = ApiClient(baseURL: baseURL, clientHeader: clientHeader, store: store)
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let queue = OfflineQueue(storage: FileOfflineQueueStorage(directory: support.appendingPathComponent("offline-queue", isDirectory: true)))
        let cards = CardStateStore(store: FileContentStore(root: support.appendingPathComponent("content", isDirectory: true)))
        let flusher = QueueFlusher(queue: queue, submitter: LessonRepository(client: client), onSettled: { userId, results in
            _ = try? await cards.merge(userId: userId, cards: results.flatMap { $0.cards })
        })
        let submitter = LessonSubmitter(queue: queue, flusher: flusher)
        let completedLessons = CompletedLessonsStore(store: FileContentStore(root: support.appendingPathComponent("content", isDirectory: true)))
        let checkpoints = CheckpointRepository(client: client)
        let reports = ExerciseReportRepository(client: client)
        let recordingFiles = FileContentStore(root: support.appendingPathComponent("content", isDirectory: true))
        let recordingPlayer: RecordingPlaying? = StoreRecordingPlayer(read: { key in try? recordingFiles.read(key) })
        return LessonEnvironment(
            loader: loader,
            userId: { await store.load()?.userId },
            submit: { userId, session in
                let result = try await submitter.submit(userId: userId, session: session)
                switch result {
                case .queued, .queuedPermanentFailure:
                    // Offline: the lesson counts as completed on this device now (Android #132).
                    if session.completed {
                        try? await completedLessons.recordLocalCompletion(userId: userId, courseCode: session.courseCode, skillKey: session.skillKey)
                    }
                case .submitted, .rejected:
                    break
                }
                return result
            },
            enqueue: { userId, session in
                _ = try await queue.enqueue(userId: userId, session: session)
                if session.completed {
                    try? await completedLessons.recordLocalCompletion(userId: userId, courseCode: session.courseCode, skillKey: session.skillKey)
                }
            },
            submitCheckpoint: { userId, request in
                let response = try await checkpoints.submit(request)
                // The server moved the learner's cards; a pass also moves the cursor (the caller refreshes the bootstrap).
                _ = try? await cards.merge(userId: userId, cards: response.cards)
                await onCheckpointSubmitted(response)
                return response
            },
            draftDirectory: support.appendingPathComponent("lesson-drafts", isDirectory: true),
            recordings: recordingPlayer,
            mediaVolume: SystemMediaVolumeSource.live,
            onFeedback: onFeedback,
            effects: effects,
            sendReport: { request in _ = try await reports.submit(request) },
            dismissRejections: { userId, ids in try? await queue.dismissRejected(userId: userId, submissionIds: ids) },
            rejections: QueueRejectionSource(queue: queue, userId: { await store.load()?.userId })
        )
    }

    /// The setup with the exercises this build can't play dealt with. A lesson, story or checkpoint is submitted with an answer for every exercise, so one holding such an exercise is declined (`LessonLoadError.unplayable`); a remix, saved-words practice or a practice replay (nothing submitted) just leaves it out (Android: only submitted modes decline).
    static func screened(_ setup: LessonSetup, route: LessonRoute) throws -> LessonSetup {
        let submitted = !route.isRemix && route.exerciseRefs == nil && !setup.practice
        switch screenUnplayable(setup.instances, submitted: submitted, exercise: { $0.exercise }) {
        case .decline:
            throw LessonLoadError.unplayable
        case .play(let playable):
            var kept = setup
            kept.instances = playable
            return kept
        }
    }

    /// A ready session for the route, or nil when there is nothing to play. Throws when the lesson can't be set up.
    public func makeSession(for route: LessonRoute) async throws -> LessonSession? {
        // The queue is per user: with nobody signed in the lesson must not start, because its answers would have nowhere to be saved.
        guard let id = await userId(), !id.isEmpty else { throw LessonEnvironmentError.signedOut }
        guard var setup = try await loader.setup(for: route) else { return nil }
        // A passed-over fork alternate's first attempt is graded; the loader decides (it knows the completed lessons).
        if route.practice && !route.firstAttempt { setup.practice = true }
        setup = try Self.screened(setup, route: route)
        // A checkpoint with nothing left to test is still submitted, to move the learner on.
        if setup.instances.isEmpty && setup.checkpoint?.requiresTest != false { return nil }
        if route.checkpointSummary != nil { setup.checkpointSummary = route.checkpointSummary }
        let offerVowelMarks = await shouldOfferVowelMarks(route: route, setup: setup, userId: id)
        let prefs = prefsStore.current(userId: id)
        let server = await loader.serverPrefs()
        let audio = await loader.lessonAudio(courseCode: setup.courseCode)
        let store = prefsStore
        let dismiss = dismissRejections
        let loader = self.loader
        let submit = self.submit
        let enqueue = self.enqueue
        var checkpointDraft = CheckpointDraftStore.none
        var checkpointSend: CheckpointSubmitFunction?
        if let send = self.submitCheckpoint {
            checkpointSend = { request in try await send(id, request) }
        }
        var draft = LessonDraftStore.none
        var practiceDraft: LessonDraftStore?
        if let directory = draftDirectory {
            let key = LessonDraftStore.key(
                userId: id, courseCode: setup.courseCode, unitKey: route.unitKey, skillKey: route.skillKey,
                practice: setup.practice, checkpoint: setup.isCheckpoint
            )
            draft = LessonDraftStore.file(directory: directory, key: key)
            if setup.isCheckpoint {
                checkpointDraft = CheckpointDraftStore.file(directory: directory, key: CheckpointDraftStore.key(lessonKey: key))
            }
            if !setup.practice {
                let practiceKey = LessonDraftStore.key(
                    userId: id, courseCode: setup.courseCode, unitKey: route.unitKey, skillKey: route.skillKey,
                    practice: true, checkpoint: setup.isCheckpoint
                )
                practiceDraft = LessonDraftStore.file(directory: directory, key: practiceKey)
            }
        }
        let deps = LessonDependencies(
            grader: grader,
            gradingOnDevice: gradingOnDevice,
            submit: { session in try await submit(id, session) },
            enqueue: { session in try await enqueue(id, session) },
            draft: draft,
            practiceDraft: practiceDraft,
            onLessonCounted: { _ = store.update(userId: id) { $0.lessonsCompleted += 1 } },
            loadExtras: loadExtras,
            // The session's snapshot predates any sync since it opened: the sync's own bookkeeping is kept as stored.
            savePrefs: { next in _ = store.update(userId: id) { $0 = next.keepingSyncState(of: $0) } },
            saveScriptMode: { mode in Task { await loader.saveScriptMode(mode) } },
            courseHints: courseHints,
            onFeedback: onFeedback,
            effects: effects,
            sendReport: sendReport,
            recordings: recordings,
            mediaVolume: mediaVolume,
            audio: audio,
            submitCheckpoint: checkpointSend,
            onRejectionShown: { ids in Task { await dismiss(id, ids) } },
            checkpointDraft: checkpointDraft,
            answerVowelMarksOffer: { [vowelMarksOffer] turnOff in
                guard let offer = vowelMarksOffer else { return }
                let course = setup.courseCode
                Task { await offer.answer(id, course, turnOff) }
            }
        )
        return LessonSession(
            setup: setup, prefs: prefs, serverPrefs: server, dependencies: deps, offerVowelMarks: offerVowelMarks)
    }

    /// The vowel-marks offer comes before a journey Parsle from unit 2 on, while the marks are on, once the server has
    /// said it wasn't answered on this account (ledger vowel-marks-offer-trigger). Offline it waits for another day.
    func shouldOfferVowelMarks(route: LessonRoute, setup: LessonSetup, userId: String) async -> Bool {
        guard let offer = vowelMarksOffer,
              VowelMarksOfferRule.routeQualifies(route, setup: setup),
              VowelMarksOfferRule.stillWanted(prefsStore.current(userId: userId), courseCode: setup.courseCode),
              let unit = await loader.unitIndex(for: route), unit >= 1 else { return false }
        let answered = await VowelMarksOfferRule.withTimeout(seconds: 3) {
            await offer.answered(userId, setup.courseCode)
        }
        guard answered == false else { return false }
        // The lookup synced: marks the learner turned off on another device are off here now.
        return VowelMarksOfferRule.stillWanted(prefsStore.current(userId: userId), courseCode: setup.courseCode)
    }
}

public enum LessonEnvironmentError: Error, Equatable, Sendable {
    case signedOut
}

private struct StartLessonKey: EnvironmentKey {
    static let defaultValue: (LessonRoute) -> Void = { _ in }
}

public extension EnvironmentValues {
    /// Called by a path node's Start / Practice / Test-out to open the lesson; the app's shell presents it.
    var startLesson: (LessonRoute) -> Void {
        get { self[StartLessonKey.self] }
        set { self[StartLessonKey.self] = newValue }
    }
}

#if os(iOS)
public extension View {
    /// Presents the lesson for `route` full screen; clearing the route (leave, or back to path) dismisses it.
    /// A remix asks what it should hold first, through the model `remixHost` makes for it.
    func lessonCover(route: Binding<LessonRoute?>, environment: LessonEnvironment, remixHost: ((LessonRoute) -> RemixHostModel)? = nil, connectivity: ConnectivityModel? = nil) -> some View {
        fullScreenCover(item: route) { current in
            Group {
                if current.needsContentsChoice, let make = remixHost {
                    RemixHostView(model: make(current), onExit: { route.wrappedValue = nil })
                } else {
                    LessonHostView(
                        load: { try await environment.makeSession(for: current) },
                        onExit: { route.wrappedValue = nil }
                    )
                }
            }
            .environment(\.lessonBackLabel, current.origin.backLabel)
            // A cover is its own hierarchy, so the shell's strip does not reach it.
            .offlineStrip(connectivity)
        }
    }
}
#endif
