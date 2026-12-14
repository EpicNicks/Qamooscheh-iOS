import Foundation
import QModel
import QDomain

/// What a lesson plays its recordings from (web useRecordings, Android RecordingResolver): the course's lexemes, so a
/// word-bank tile finds its own recording, and the voice order. A recording plays in the learner's voice, else in the
/// course's voices in audio.json order (a story line's speaker's voices first); with no recording nothing plays,
/// since there is no text-to-speech (features.yaml's audio-recordings-voices, recording-voice-fallback).
public struct LessonAudio: Sendable {
    public var lexemes: [String: LexemeIndexEntry]
    /// audio.json's voices in their listed order; the first is the course default.
    public var voices: [String]
    /// user_prefs.preferred_voice; nil means the course default.
    public var preferredVoice: String?
    /// audio.json's cast: whose voices a line with a speaker plays.
    public var speakers: [AudioSpeakerEntry]

    public init(
        lexemes: [String: LexemeIndexEntry] = [:],
        voices: [String] = [],
        preferredVoice: String? = nil,
        speakers: [AudioSpeakerEntry] = []
    ) {
        self.lexemes = lexemes
        self.voices = voices
        self.preferredVoice = preferredVoice
        self.speakers = speakers
    }

    /// Nothing known about the course's voices: a recording plays in its first voice, sorted.
    public static let none = LessonAudio()

    /// The voice order for a line said by `speaker` (an audio.json speaker id), or by nobody in particular.
    public func choice(speaker: String?) -> VoiceChoice {
        let speakerVoices = speaker.flatMap { id in speakers.first { $0.id == id }?.voices } ?? []
        return VoiceChoice(
            preferredVoice: preferredVoice, defaultVoice: voices.first,
            speakerVoices: speakerVoices, fallbackVoices: voices)
    }
}
