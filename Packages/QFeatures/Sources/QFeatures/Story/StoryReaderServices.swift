import Foundation
import QModel
import QDomain
import QData

/// What the reader shows once a chapter is loaded from the downloaded course.
public struct StoryReaderContent: Equatable, Sendable {
    public var title: String
    public var courseCode: String
    public var courseVersion: Int
    public var lines: [StoryReaderLine]
    public var lexemes: [String: LexemeIndexEntry]

    public init(title: String, courseCode: String, courseVersion: Int, lines: [StoryReaderLine], lexemes: [String: LexemeIndexEntry]) {
        self.title = title
        self.courseCode = courseCode
        self.courseVersion = courseVersion
        self.lines = lines
        self.lexemes = lexemes
    }
}

/// Everything the reader needs from outside: the chapter, a clip player and where a completion goes. Closures so tests stub each.
public struct StoryReaderServices: @unchecked Sendable {
    /// nil when the course or the chapter is not on this device.
    public var load: @Sendable (_ unitKey: String, _ skillKey: String) async -> StoryReaderContent?
    public var makePlayer: @Sendable (_ courseCode: String, _ version: Int) -> StoryClipPlayer?
    public var submitter: StoryReaderCompletionSubmitting
    /// Speaks a tapped word (course code, word as written); a no-op where there is no speech.
    public var speakWord: @Sendable (_ courseCode: String, _ text: String) -> Void

    public init(
        load: @escaping @Sendable (String, String) async -> StoryReaderContent?,
        makePlayer: @escaping @Sendable (String, Int) -> StoryClipPlayer? = { _, _ in nil },
        submitter: StoryReaderCompletionSubmitting = RecordingStoryReaderCompletionSubmitter(),
        speakWord: @escaping @Sendable (String, String) -> Void = { _, _ in }
    ) {
        self.load = load
        self.makePlayer = makePlayer
        self.submitter = submitter
        self.speakWord = speakWord
    }

    /// Production wiring: the chapter from the pinned course on disk, takes chosen by the learner's voice, clips from the content store.
    /// A tapped word plays its own recording (the learner's voice, else the next of the course's voices that recorded it)
    /// and falls back to text-to-speech only when no voice has one or none will load.
    public static func live(
        reader: CourseContentReader,
        course: @escaping @Sendable () async throws -> CourseRef?,
        preferredVoice: @escaping @Sendable (_ courseCode: String) async -> String?,
        files: ContentFileStore,
        speech: SpeechService? = nil,
        submitter: StoryReaderCompletionSubmitting = RecordingStoryReaderCompletionSubmitter()
    ) -> StoryReaderServices {
        let words = StoryWordRecordings(makePlayer: {
            #if canImport(AVFoundation)
            return StoreRecordingPlayer(read: { key in try? files.read(key) })
            #else
            return nil
            #endif
        })
        return StoryReaderServices(
            load: { unitKey, skillKey in
                guard let found = try? await course(),
                      let skill = try? reader.skill(found, unitKey: unitKey, skillKey: skillKey) else { return nil }
                let audio = try? reader.audioIndex(found)
                let lexemes = (try? reader.lexemeIndex(found)) ?? [:]
                let voice = await preferredVoice(found.code)
                let voices = audio?.voices.map { $0.id } ?? []
                let lines = StoryReaderLines.lines(
                    skill.exercises, courseCode: found.code, preferredVoice: voice,
                    defaultVoice: voices.first, speakers: audio?.speakers ?? [], voices: voices)
                words.remember(
                    courseCode: found.code, version: found.version, lexemes: lexemes,
                    choice: VoiceChoice(preferredVoice: voice, defaultVoice: voices.first, fallbackVoices: voices))
                return StoryReaderContent(
                    title: skill.title, courseCode: found.code, courseVersion: found.version, lines: lines, lexemes: lexemes)
            },
            makePlayer: { code, version in
                #if canImport(AVFoundation)
                let player = StoreRecordingPlayer(read: { key in try? files.read(key) })
                return RecordingStoryClipPlayer(recordings: player, courseCode: code, version: version)
                #else
                return nil
                #endif
            },
            submitter: submitter,
            speakWord: { code, text in
                let say = {
                    guard let speech = speech, let tag = LessonScreenLogic.speechTag(courseCode: code, text: text) else { return }
                    _ = speech.speak(text, languageTag: tag, rate: 1)
                }
                words.play(courseCode: code, text: text) { played in if !played { say() } }
            })
    }
}

/// What a tapped story word plays: its own recordings, found by spelling in the chapter's lexemes, in the reader's voice
/// order (Recordings.wordRecordings). Remembers the last chapter loaded, as the reader shows one chapter at a time.
public final class StoryWordRecordings: @unchecked Sendable {
    private let lock = NSLock()
    private let makePlayer: () -> RecordingPlaying?
    private var player: RecordingPlaying?
    private var courseCode = ""
    private var version = 0
    private var lexemes: [String: LexemeIndexEntry] = [:]
    private var choice = VoiceChoice(preferredVoice: nil, defaultVoice: nil)

    public init(makePlayer: @escaping () -> RecordingPlaying?) {
        self.makePlayer = makePlayer
    }

    public func remember(courseCode: String, version: Int, lexemes: [String: LexemeIndexEntry], choice: VoiceChoice) {
        lock.lock()
        defer { lock.unlock() }
        self.courseCode = courseCode
        self.version = version
        self.lexemes = lexemes
        self.choice = choice
    }

    /// The store keys of `text`'s takes, best first; empty when no voice recorded it (or it is another course's word).
    public func keys(courseCode: String, text: String) -> [String] {
        lock.lock()
        defer { lock.unlock() }
        guard courseCode == self.courseCode else { return [] }
        return Recordings.wordRecordings(text: text, exerciseTags: [], lexemeIndex: lexemes, choice: choice)
            .compactMap { RecordingKeys.storeKey(courseCode: courseCode, version: version, path: $0) }
    }

    /// Plays the first of the word's takes the store holds; `done(false)` when there is none, or none would load.
    public func play(courseCode: String, text: String, done: @escaping (Bool) -> Void) {
        let keys = keys(courseCode: courseCode, text: text)
        lock.lock()
        if player == nil { player = makePlayer() }
        let current = player
        lock.unlock()
        guard !keys.isEmpty, let current = current else {
            done(false)
            return
        }
        current.play(keys: keys, rate: 1) { end in done(end != .failed) }
    }
}

/// Plays a story clip through the recording player: the clip path is relative to the course version root.
public final class RecordingStoryClipPlayer: StoryClipPlayer {
    private let recordings: RecordingPlaying
    private let courseCode: String
    private let version: Int

    public init(recordings: RecordingPlaying, courseCode: String, version: Int) {
        self.recordings = recordings
        self.courseCode = courseCode
        self.version = version
    }

    public func play(clip: String, onEnd: @escaping (PlayEnd) -> Void) {
        guard let key = RecordingKeys.storeKey(courseCode: courseCode, version: version, path: clip) else {
            onEnd(.failed)
            return
        }
        recordings.play(keys: [key], rate: 1, onEnd: onEnd)
    }

    public func stop() {
        recordings.stop()
    }
}

/// Tells the screen's model to re-read the playback after every play, stop and end, since the playback itself is not observable.
final class ObservedStoryClipPlayer: StoryClipPlayer {
    private let base: StoryClipPlayer
    private let changed: () -> Void

    init(base: StoryClipPlayer, changed: @escaping () -> Void) {
        self.base = base
        self.changed = changed
    }

    func play(clip: String, onEnd: @escaping (PlayEnd) -> Void) {
        base.play(clip: clip, onEnd: { [changed] end in
            onEnd(end)
            changed()
        })
        changed()
    }

    func stop() {
        base.stop()
        changed()
    }
}

/// Stands in when no audio is available (previews, tests): every clip fails at once.
final class SilentStoryClipPlayer: StoryClipPlayer {
    func play(clip: String, onEnd: @escaping (PlayEnd) -> Void) { onEnd(.failed) }
    func stop() {}
}
