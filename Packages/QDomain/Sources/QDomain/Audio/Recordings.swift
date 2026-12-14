import Foundation
import QModel

// Picking which recording to play. Every exercise carries promptAudio and
// answerAudio and every lexeme its word-only takes, each an AudioMap of
// voice id -> takes. Which voice follows audio.json's rules: a line with a
// speaker plays one of that speaker's voices, anything else the learner's
// preferred voice, falling back to the course's default (audio.json's first
// voice). Port of web recordings.ts, shaped like Android's Recordings.kt.

public struct VoiceChoice: Equatable, Sendable {
    /// user_prefs.preferred_voice; nil means the course default.
    public var preferredVoice: String?
    /// audio.json's first voice, or nil on a course without one.
    public var defaultVoice: String?
    /// The line's speaker's voices (audio.json `speakers`), when it has a speaker. Empty means any voice.
    public var speakerVoices: [String]
    /// Who to try next when neither of those recorded the line, best first: the learner's own pick when a shuffled draw
    /// stood in for it as `preferredVoice`, then audio.json's voices in their listed order. A voice the recording lacks is
    /// skipped; after these come any other voice that has one, so a recording is never left unplayed.
    public var fallbackVoices: [String]

    public init(preferredVoice: String?, defaultVoice: String?, speakerVoices: [String] = [], fallbackVoices: [String] = []) {
        self.preferredVoice = preferredVoice
        self.defaultVoice = defaultVoice
        self.speakerVoices = speakerVoices
        self.fallbackVoices = fallbackVoices
    }
}

public enum Recordings {
    /// The slowed replay's speed (web SLOW_RATE): slow enough to hear each word, not so slow a recording smears.
    public static let slowRate: Double = 0.7

    /// FNV-1a over UTF-16 code units, finished with murmur3's fmix32, as on the web.
    public static func voiceHash(_ text: String) -> UInt32 {
        var h: UInt32 = 0x811c9dc5
        for unit in text.utf16 {
            h ^= UInt32(unit)
            h = h &* 0x01000193
        }
        h ^= h >> 16
        h = h &* 0x85ebca6b
        h ^= h >> 13
        h = h &* 0xc2b2ae35
        h ^= h >> 16
        return h
    }

    /// Sorts by UTF-16 code units, like JS and Kotlin default string order.
    private static func utf16Less(_ a: String, _ b: String) -> Bool {
        return a.utf16.lexicographicallyPrecedes(b.utf16)
    }

    /// One of `voices`, drawn by `seed` and `key`; sorted and de-duplicated first, so the draw doesn't depend on listing order. Nil when there are none.
    public static func drawVoice(_ voices: [String], seed: Int, key: String) -> String? {
        let pool = Array(Set(voices)).sorted(by: utf16Less)
        if pool.isEmpty { return nil }
        let index = Int(voiceHash("\(seed):\(key)") % UInt32(pool.count))
        return pool[index]
    }

    private static func recordedVoices(_ audio: AudioMap?) -> [String] {
        guard let audio = audio else { return [] }
        var voices: [String] = []
        for (voice, takes) in audio {
            if let first = takes.first, !first.isEmpty { voices.append(voice) }
        }
        return voices.sorted(by: utf16Less)
    }

    /// The first non-empty tier's draw.
    private static func drawFromTiers(_ tiers: [[String]], seed: Int, key: String) -> String? {
        guard let tier = tiers.first(where: { !$0.isEmpty }) else { return nil }
        return drawVoice(tier, seed: seed, key: key)
    }

    /// With voices shuffled, the voice a whole exercise plays in: drawn from the voices that recorded both its prompt and its answer, else either, else the whole `cast`; a line with a speaker draws only among `speakerVoices`.
    public static func exerciseVoice(
        prompt: String,
        answer: String?,
        promptAudio: AudioMap?,
        answerAudio: AudioMap?,
        cast: [String],
        speakerVoices: [String],
        seed: Int
    ) -> String? {
        let own: [String]? = speakerVoices.isEmpty ? nil : speakerVoices
        func allowed(_ voice: String) -> Bool {
            if let own = own { return own.contains(voice) }
            return true
        }
        let prompted = recordedVoices(promptAudio)
        let answered = recordedVoices(answerAudio)
        let both = prompted.filter { answered.contains($0) && allowed($0) }
        let either = (prompted + answered).filter { allowed($0) }
        return drawFromTiers(
            [both, either, own ?? cast],
            seed: seed,
            key: "\(prompt)\n\(answer ?? "")"
        )
    }

    /// The same outside any exercise: one recording's own draw, keyed by its takes, the speaker's voices first.
    public static func lineVoice(audio: AudioMap?, speakerVoices: [String], seed: Int) -> String? {
        let recorded = recordedVoices(audio)
        let takes = recorded.compactMap { audio?[$0]?.first }.sorted(by: utf16Less)
        let key = takes.joined(separator: "|")
        return drawFromTiers([recorded.filter { speakerVoices.contains($0) }, recorded], seed: seed, key: key)
    }

    /// Every voice that recorded `audio`, in the order to play them (web recordingVoices): the line's speaker's voices
    /// (the preferred one first) when it has a speaker, then the voice chosen for it (`preferredVoice`: the learner's, or
    /// a shuffled draw), then `fallbackVoices`, the course default, and last any other voice the recording has, sorted (a
    /// Swift dictionary keeps no order). Empty when nothing usable is recorded (features.yaml's recording-voice-fallback).
    public static func recordingVoices(_ audio: AudioMap?, choice: VoiceChoice) -> [String] {
        guard let audio = audio else { return [] }
        func hasTake(_ voice: String?) -> Bool {
            guard let voice = voice, let first = audio[voice]?.first else { return false }
            return !first.isEmpty
        }
        var order: [String?] = []
        if !choice.speakerVoices.isEmpty {
            if let preferred = choice.preferredVoice, choice.speakerVoices.contains(preferred) { order.append(preferred) }
            order.append(contentsOf: choice.speakerVoices.map { Optional($0) })
        }
        order.append(choice.preferredVoice)
        order.append(contentsOf: choice.fallbackVoices.map { Optional($0) })
        order.append(choice.defaultVoice)
        order.append(contentsOf: audio.keys.sorted(by: utf16Less).map { Optional($0) })
        var result: [String] = []
        for case let voice? in order where hasTake(voice) && !result.contains(voice) { result.append(voice) }
        return result
    }

    /// Each voice's first take, in `recordingVoices`' order: what to play, then what to try if that file won't load.
    public static func recordingCandidates(_ audio: AudioMap?, choice: VoiceChoice) -> [String] {
        var result: [String] = []
        for voice in recordingVoices(audio, choice: choice) {
            if let take = audio?[voice]?.first, !result.contains(take) { result.append(take) }
        }
        return result
    }

    /// The path of the take to play, relative to the version root, or nil when nothing usable is recorded. Always a voice's first take.
    public static func pickRecording(_ audio: AudioMap?, choice: VoiceChoice) -> String? {
        return recordingCandidates(audio, choice: choice).first
    }

    /// The voice `pickRecording` plays, or nil when nothing usable is recorded.
    public static func pickRecordedVoice(_ audio: AudioMap?, choice: VoiceChoice) -> String? {
        return recordingVoices(audio, choice: choice).first
    }

    /// The dedicated slow take of the voice `pickRecording` would play, or nil when that voice has none (the caller then
    /// slows the normal take down). Another voice's slow take is never borrowed, so the button doesn't change who talks.
    public static func pickSlowRecording(_ audio: AudioMap?, slowAudio: SlowAudioMap?, choice: VoiceChoice) -> String? {
        guard let voice = pickRecordedVoice(audio, choice: choice), let slow = slowAudio?[voice], !slow.isEmpty else { return nil }
        return slow
    }

    /// Spelling compared without reading aids, so a vowel-marked tile still finds its lexeme.
    private static func sameWord(_ a: String, _ b: String) -> Bool {
        return a == b || PersianNormalize.stripReadingAids(a) == PersianNormalize.stripReadingAids(b)
    }

    /// The recordings of one word as written on screen (a word-bank tile, a tapped word), best first; empty when none.
    /// The exercise's own tags are tried before the rest of the course's lexemes, so a homograph resolves to the sense the
    /// exercise is about. Each matching lexeme gives its takes in `recordingVoices`' order, so a word the chosen voice
    /// didn't record plays in another voice that did. A tile with endings attached has no recording.
    public static func wordRecordings(
        text: String,
        exerciseTags: [String],
        lexemeIndex: [String: LexemeIndexEntry]?,
        choice: VoiceChoice
    ) -> [String] {
        guard let lexemeIndex = lexemeIndex else { return [] }
        let word = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if word.isEmpty { return [] }
        // Sorted so the course-wide search is deterministic (a Swift dictionary has no key order).
        var seenTags = Set<String>()
        var found: [String] = []
        for tag in exerciseTags + lexemeIndex.keys.sorted(by: utf16Less) where seenTags.insert(tag).inserted {
            guard let entry = lexemeIndex[tag], let audio = entry.audio else { continue }
            let spellings = [parseLexemeTag(tag).surface] + (entry.forms ?? [])
            if !spellings.contains(where: { sameWord($0, word) }) { continue }
            for take in recordingCandidates(audio, choice: choice) where !found.contains(take) { found.append(take) }
        }
        return found
    }

    /// The first of `wordRecordings`, or nil.
    public static func wordRecording(
        text: String,
        exerciseTags: [String],
        lexemeIndex: [String: LexemeIndexEntry]?,
        choice: VoiceChoice
    ) -> String? {
        return wordRecordings(text: text, exerciseTags: exerciseTags, lexemeIndex: lexemeIndex, choice: choice).first
    }
}
