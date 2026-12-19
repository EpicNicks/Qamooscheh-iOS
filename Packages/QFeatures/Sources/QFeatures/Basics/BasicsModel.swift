import Foundation
import Combine
import QModel
import QDomain
import QNetwork
import QData

/// Journey Basics as read from the course on this device.
public struct BasicsCourse: Equatable, Sendable {
    /// The version the lessons came from, which is also where their recordings are.
    public var course: CourseRef
    public var lessons: [BasicsLesson]

    public init(course: CourseRef, lessons: [BasicsLesson]) {
        self.course = course
        self.lessons = lessons
    }
}

public enum BasicsContentError: Error, Equatable, Sendable {
    /// The course, or its basics.json, is neither on the device nor reachable.
    case unavailable
}

/// Everything Journey Basics reads and writes.
public struct BasicsServices: Sendable {
    public let repository: BasicsRepository
    public let userId: @Sendable () async -> String?
    /// The pinned course's lessons, from the version of it this device can use; nil when it has none.
    public let load: @Sendable (CourseRef) async throws -> BasicsCourse?
    public let voices: @Sendable (CourseRef) async -> VoiceChoice
    public let makePlayer: @MainActor @Sendable () -> RecordingPlaying?

    public init(
        repository: BasicsRepository,
        userId: @escaping @Sendable () async -> String?,
        load: @escaping @Sendable (CourseRef) async throws -> BasicsCourse?,
        voices: @escaping @Sendable (CourseRef) async -> VoiceChoice = { _ in VoiceChoice(preferredVoice: nil, defaultVoice: nil) },
        makePlayer: @escaping @MainActor @Sendable () -> RecordingPlaying? = { nil }
    ) {
        self.repository = repository
        self.userId = userId
        self.load = load
        self.voices = voices
        self.makePlayer = makePlayer
    }

    static func live(
        repository: BasicsRepository, reader: CourseContentReader, contentStore: ContentFileStore,
        userId: @escaping @Sendable () async -> String?, preferredVoice: @escaping @Sendable (String) async -> String?
    ) -> BasicsServices {
        BasicsServices(
            repository: repository,
            userId: userId,
            load: { pinned in try await readBasics(pinned, reader: reader) },
            voices: { course in
                let voices = ((try? reader.settingsVoices(course)) ?? []).map { $0.id }
                return VoiceChoice(
                    preferredVoice: await preferredVoice(course.code), defaultVoice: voices.first, fallbackVoices: voices)
            },
            makePlayer: {
                #if canImport(AVFoundation)
                guard let remote = contentStore as? RemoteContentStore else {
                    return StoreRecordingPlayer(read: { key in try? contentStore.read(key) })
                }
                return StoreRecordingPlayer(
                    read: { key in try? remote.read(key) }, fetch: { key in await remote.fetch(key) })
                #else
                return nil
                #endif
            })
    }

    static func readBasics(_ pinned: CourseRef, reader: CourseContentReader) async throws -> BasicsCourse? {
        let course = reader.isDownloaded(pinned)
            ? pinned : reader.newestDownloaded(code: pinned.code, below: pinned.version) ?? pinned
        guard let manifest = try reader.manifest(course) else { throw BasicsContentError.unavailable }
        guard let path = manifest.basicsPath else { return nil }
        await reader.prefetchPath(course, path: path)
        guard let artifact = try reader.basics(course, path: path) else { throw BasicsContentError.unavailable }
        return artifact.lessons.isEmpty ? nil : BasicsCourse(course: course, lessons: artifact.lessons)
    }

    /// Sends what is still queued (the app became active, or the connection came back).
    public func flush() async {
        guard let user = await userId() else { return }
        try? await repository.flush(userId: user)
    }
}

/// Posted when a Basics lesson earned XP, so the shell reloads the streak, the total and the daily goal.
public enum BasicsRefresh {
    public static let notification = Notification.Name("QamooschehBasicsEarned")

    public static func announce(center: NotificationCenter = .default) {
        DispatchQueue.main.async { center.post(name: notification, object: nil) }
    }
}

/// Posted when a Parsle is quit partway ("Leave this lesson?" answered with Leave), which may bring up the offer.
public enum LessonQuit {
    public static let notification = Notification.Name("QamooschehLessonQuit")
    static let skillKeyKey = "skillKey"

    /// The Parsle the offer would be about: one opened from the Journey, not a test-out, a remix or saved-words practice.
    static func offerableSkillKey(_ route: LessonRoute) -> String? {
        guard route.origin == .path, !route.checkpoint, !route.isRemix, route.exerciseRefs == nil else { return nil }
        return route.skillKey
    }

    public static func announce(_ route: LessonRoute, center: NotificationCenter = .default) {
        guard let key = offerableSkillKey(route) else { return }
        DispatchQueue.main.async { center.post(name: notification, object: nil, userInfo: [skillKeyKey: key]) }
    }

    public static func skillKey(in note: Notification) -> String? {
        note.userInfo?[skillKeyKey] as? String
    }
}

public enum BasicsState: Equatable, Sendable {
    case loading
    /// The course has no Journey Basics.
    case none
    case failed
    case ready(BasicsCourse, [String: BasicsStatus])
}

/// The glossary page `ref` names, if this course has it; nil for a folder or a stale ref.
func basicsGlossaryPage(_ glossary: Glossary, courseCode: String, ref: String?) -> GlossaryEntry? {
    let path = basicsGlossaryPath(ref)
    guard !path.isEmpty, let entry = findGlossaryEntry(glossary.forCourse(courseCode), path: path), !entry.isFolder else { return nil }
    return entry
}

func basicsGlossaryPath(_ ref: String?) -> [String] {
    (ref ?? "").split(separator: "/").map(String.init)
}

/// What the way in says once every lesson is done or skipped; it has a check then.
let basicsAllDone = "All done"

/// What the way in says under its name. Skipped lessons count as dealt with.
func basicsHint(_ lessons: [BasicsLesson], statuses: [String: BasicsStatus]) -> String {
    let done = lessons.filter { statuses[$0.key] != nil }.count
    if nextBasicsLesson(lessons, statuses: statuses) == nil { return basicsAllDone }
    return done > 0 ? "\(done) of \(lessons.count) done" : "New to the script? Start here"
}

/// Journey Basics for the Learn tab: the way in, the list, its lessons and the offer after a quit Parsle.
@MainActor
public final class BasicsModel: ObservableObject {
    @Published public private(set) var state: BasicsState

    private let services: BasicsServices?
    private let prefs: LocalPrefsStore
    private let retrySeconds: Double
    private var course: CourseRef?
    private var loading: Task<Void, Never>?
    private var player: RecordingPlaying?
    private var playing: Task<Void, Never>?

    public init(services: BasicsServices?, prefs: LocalPrefsStore = LocalPrefsStore(), retrySeconds: Double = 10, state: BasicsState = .loading) {
        self.services = services
        self.prefs = prefs
        self.retrySeconds = retrySeconds
        self.state = state
    }

    /// The pinned course, on every bootstrap: reads its lessons (trying again until they can be read) and brings the
    /// progress up to date.
    public func open(_ course: CourseRef?) {
        loading?.cancel()
        guard services != nil, let course = course else {
            self.course = nil
            state = .none
            return
        }
        if course.code != self.course?.code { state = .loading }
        self.course = course
        let pause = UInt64(retrySeconds * 1_000_000_000)
        loading = Task { [weak self] in
            while !Task.isCancelled {
                if await self?.read(course) ?? true { break }
                try? await Task.sleep(nanoseconds: pause)
            }
            guard !Task.isCancelled else { return }
            await self?.sync()
        }
    }

    /// False when it is worth trying again.
    private func read(_ wanted: CourseRef) async -> Bool {
        guard let services = services else { return true }
        do {
            let found = try await services.load(wanted)
            guard course == wanted else { return true }
            if let found = found {
                let statuses = await storedStatuses(wanted.code)
                guard course == wanted else { return true }
                state = .ready(found, statuses)
            } else {
                state = .none
            }
            return true
        } catch {
            guard course == wanted else { return true }
            if case .ready = state { return false }
            state = .failed
            return false
        }
    }

    /// Sends what is queued, then asks the server what is done (another device may have finished some).
    public func sync() async {
        guard let services = services, let course = course, let user = await services.userId() else { return }
        try? await services.repository.flush(userId: user)
        await services.repository.refresh(userId: user, courseCode: course.code)
        await reread()
    }

    private func storedStatuses(_ courseCode: String) async -> [String: BasicsStatus] {
        guard let services = services, let user = await services.userId() else { return [:] }
        let known = await services.repository.progress(userId: user, courseCode: courseCode)
        return basicsStatuses(
            completed: known.completed, skipped: known.skipped,
            pendingCompleted: known.pendingCompleted, pendingSkipped: known.pendingSkipped)
    }

    private func reread() async {
        guard case .ready(let before, _) = state else { return }
        let statuses = await storedStatuses(before.course.code)
        guard case .ready(let now, _) = state, now.course.code == before.course.code else { return }
        state = .ready(now, statuses)
    }

    /// Finishes or skips a lesson. The list shows it at once; the answer says what became of it.
    public func record(_ lessonKey: String, completed: Bool) async -> BasicsResult {
        guard let services = services, case .ready(let content, var statuses) = state else { return .refused }
        if completed || statuses[lessonKey] == nil { statuses[lessonKey] = completed ? .completed : .skipped }
        state = .ready(content, statuses)
        guard let user = await services.userId() else {
            await reread()
            return .refused
        }
        let result = await services.repository.record(
            userId: user, courseCode: content.course.code, lessonKey: lessonKey, completed: completed)
        await reread()
        return result
    }

    /// Skipped on the spot, nothing asked: the lesson stays in the list, playable.
    public func skip(_ lessonKey: String) {
        Task { _ = await record(lessonKey, completed: false) }
    }

    // MARK: The offer

    public func offers(afterQuitting skillKey: String, units: [PathUnit]) async -> Bool {
        guard case .ready(_, let statuses) = state, let user = await services?.userId() else { return false }
        return offersBasics(
            quitSkillKey: skillKey, units: units, statuses: statuses, dismissed: prefs.current(userId: user).basicsOfferDismissed)
    }

    /// "Don't ask again", on this device.
    public func dismissOffer() async {
        guard let user = await services?.userId() else { return }
        _ = prefs.update(userId: user) { $0.basicsOfferDismissed = true }
    }

    // MARK: Sound

    /// Plays `audio` in the learner's voice, or the next one that recorded it.
    public func play(_ audio: AudioMap?) {
        guard let services = services, case .ready(let content, _) = state else { return }
        stopPlaying()
        playing = Task { [weak self] in
            let course = content.course
            let choice = await services.voices(course)
            let keys = Recordings.recordingCandidates(audio, choice: choice).compactMap {
                RecordingKeys.storeKey(courseCode: course.code, version: course.version, path: $0)
            }
            guard !Task.isCancelled, !keys.isEmpty, let self = self else { return }
            if self.player == nil { self.player = services.makePlayer() }
            self.player?.play(keys: keys, rate: 1, onEnd: { _ in })
        }
    }

    public func stopPlaying() {
        playing?.cancel()
        player?.stop()
    }

    func answered(correct: Bool) async {
        let user = await services?.userId()
        FeedbackEffects.shared.play(correct ? .correct : .incorrect, prefs: user.map { prefs.current(userId: $0) } ?? LocalPrefs())
    }
}
