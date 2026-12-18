import Foundation

/// Voice id to that voice takes of one phrase or word, first take first.
public typealias AudioMap = [String: [String]]
/// A dedicated slow reading: voice id -> one path, only for voices that have one.
public typealias SlowAudioMap = [String: String]


/// Pointer from a parent artifact to a child JSON file. A manifest's unit entries (C# `ManifestUnitRef`) also carry
/// download sizes; a unit's skill entries never do. Both size fields are absent in versions published before them.
public struct ManifestRef: Codable, Equatable, Sendable {
    public var id: String
    public var path: String
    /// The unit's text: its unit JSON plus every skill JSON it lists, in bytes as published.
    public var bytes: Int64?
    /// Voice id to the bytes of the distinct recordings the unit's lessons play in that voice, plus the word recordings
    /// of the lexemes it introduces. A recording two units share counts in both.
    public var audioBytes: [String: Int64]?

    public init(id: String, path: String, bytes: Int64? = nil, audioBytes: [String: Int64]? = nil) {
        self.id = id
        self.path = path
        self.bytes = bytes
        self.audioBytes = audioBytes
    }
}

/// A manifest unit entry (backend `ManifestUnitRef`): a `ManifestRef` with its sizes.
public typealias ManifestUnitRef = ManifestRef

/// The manifest's `sizes` (backend `ManifestSizes`): the parts of a version no unit owns.
public struct ManifestSizes: Codable, Equatable, Sendable {
    /// lexemes.json, themes.json, audio.json and verbs.json together; every download needs them.
    public var indexBytes: Int64
    /// Every standalone (theme) lesson under `lessons/`.
    public var themeLessonBytes: Int64
    /// Voice id to the bytes of the distinct recordings those lessons use.
    public var themeLessonAudioBytes: [String: Int64]
    /// basics.json, kept with the indexes but not counted in `indexBytes`; 0 without Journey Basics.
    public var basicsBytes: Int64
    /// Voice id to the bytes of Journey Basics' recordings (already inside each voice's whole-course total).
    public var basicsAudioBytes: [String: Int64]

    public init(
        indexBytes: Int64, themeLessonBytes: Int64 = 0, themeLessonAudioBytes: [String: Int64] = [:],
        basicsBytes: Int64 = 0, basicsAudioBytes: [String: Int64] = [:]
    ) {
        self.basicsBytes = basicsBytes
        self.basicsAudioBytes = basicsAudioBytes
        self.indexBytes = indexBytes
        self.themeLessonBytes = themeLessonBytes
        self.themeLessonAudioBytes = themeLessonAudioBytes
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        indexBytes = try c.decodeIfPresent(Int64.self, forKey: .indexBytes) ?? 0
        themeLessonBytes = try c.decodeIfPresent(Int64.self, forKey: .themeLessonBytes) ?? 0
        themeLessonAudioBytes = try c.decodeIfPresent([String: Int64].self, forKey: .themeLessonAudioBytes) ?? [:]
        basicsBytes = try c.decodeIfPresent(Int64.self, forKey: .basicsBytes) ?? 0
        basicsAudioBytes = try c.decodeIfPresent([String: Int64].self, forKey: .basicsAudioBytes) ?? [:]
    }
}

/// course/{code}/v{version}/manifest.json.
public struct CourseManifest: Codable, Equatable, Sendable {
    public var courseCode: String
    public var version: Int
    public var units: [ManifestRef]
    public var lexemeIndexPath: String
    public var themeIndexPath: String?
    public var audioIndexPath: String?
    public var verbIndexPath: String?
    /// basics.json (`BasicsArtifact`). Absent on a course without Journey Basics: no way in is shown.
    public var basicsPath: String?
    /// Download sizes of the shared index files and theme lessons; nil in versions published before them.
    public var sizes: ManifestSizes?

    public init(courseCode: String, version: Int, units: [ManifestRef], lexemeIndexPath: String, themeIndexPath: String? = nil, audioIndexPath: String? = nil, verbIndexPath: String? = nil, basicsPath: String? = nil, sizes: ManifestSizes? = nil) {
        self.courseCode = courseCode
        self.version = version
        self.units = units
        self.lexemeIndexPath = lexemeIndexPath
        self.themeIndexPath = themeIndexPath
        self.audioIndexPath = audioIndexPath
        self.verbIndexPath = verbIndexPath
        self.basicsPath = basicsPath
        self.sizes = sizes
    }
}

/// A voice in audio.json.
public struct AudioVoiceEntry: Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var recordings: Int
    public var bytes: Int64
    public var kind: String?
    public var words: Int?

    public init(id: String, name: String, recordings: Int = 0, bytes: Int64 = 0, kind: String? = nil, words: Int? = nil) {
        self.id = id
        self.name = name
        self.recordings = recordings
        self.bytes = bytes
        self.kind = kind
        self.words = words
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(String.self, forKey: .id)
        self.name = try c.decode(String.self, forKey: .name)
        self.recordings = try c.decodeIfPresent(Int.self, forKey: .recordings) ?? 0
        self.bytes = try c.decodeIfPresent(Int64.self, forKey: .bytes) ?? 0
        self.kind = try c.decodeIfPresent(String.self, forKey: .kind)
        self.words = try c.decodeIfPresent(Int.self, forKey: .words)
    }
}

/// A story character; empty voices means any voice.
public struct AudioSpeakerEntry: Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var voices: [String]

    public init(id: String, name: String, voices: [String] = []) {
        self.id = id
        self.name = name
        self.voices = voices
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(String.self, forKey: .id)
        self.name = try c.decode(String.self, forKey: .name)
        self.voices = try c.decodeIfPresent([String].self, forKey: .voices) ?? []
    }
}

/// One recorded phrase.
public struct AudioIndexEntry: Codable, Equatable, Sendable {
    public var text: String
    public var voice: String?
    public var path: String
    public var lexeme: String?
    public var take: Int?
    /// True for a voice's dedicated slow take (take 0, not in the normal take lists); nil otherwise.
    public var slow: Bool?

    public init(text: String, voice: String? = nil, path: String, lexeme: String? = nil, take: Int? = nil, slow: Bool? = nil) {
        self.slow = slow
        self.text = text
        self.voice = voice
        self.path = path
        self.lexeme = lexeme
        self.take = take
    }
}

/// audio.json; older versions lack voices and speakers.
public struct AudioIndexArtifact: Codable, Equatable, Sendable {
    public var voices: [AudioVoiceEntry]
    public var phrases: [AudioIndexEntry]
    public var speakers: [AudioSpeakerEntry]

    public init(voices: [AudioVoiceEntry] = [], phrases: [AudioIndexEntry] = [], speakers: [AudioSpeakerEntry] = []) {
        self.voices = voices
        self.phrases = phrases
        self.speakers = speakers
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.voices = try c.decodeIfPresent([AudioVoiceEntry].self, forKey: .voices) ?? []
        self.phrases = try c.decodeIfPresent([AudioIndexEntry].self, forKey: .phrases) ?? []
        self.speakers = try c.decodeIfPresent([AudioSpeakerEntry].self, forKey: .speakers) ?? []
    }
}

/// One exercise.
public struct ExerciseArtifact: Codable, Equatable, Sendable {
    public var type: ExerciseType
    public var scriptMode: ExerciseScriptMode
    public var prompt: String
    public var tiles: [String]?
    public var answer: [String]
    public var tags: [String]
    public var alternativeAnswers: [[String]]?
    public var promptRomanization: String?
    public var answerRomanization: String?
    public var promptAudio: AudioMap?
    public var answerAudio: AudioMap?
    public var speaker: String?
    public var answerVariantAudio: [AudioMap?]?
    /// Dedicated slow readings of the prompt and answer, when a voice has one.
    public var promptSlowAudio: SlowAudioMap?
    public var answerSlowAudio: SlowAudioMap?
    /// Issue #167: each answer variant's register ("formal", "informal", "literal"), by answer-variant index
    /// (the same index as answerVariantAudio); nil entries are unclassified, and the field is nil when nothing is authored.
    /// Kept as raw strings so a value this build doesn't know decodes rather than failing the lesson.
    public var answerRegisters: [String?]?
    /// The prompt's register ("formal", "informal" or "literal"); nil when unclassified or the artifact predates the field.
    /// Raw string, so an unknown value decodes rather than failing the lesson.
    public var promptRegister: String?
    /// The first formal variant's index and text (tiles joined with spaces); both nil when no variant is formal.
    public var textbookAnswerIndex: Int?
    public var textbookAnswer: String?
    /// The first informal variant's index and text; both nil when no variant is informal.
    public var informalAnswerIndex: Int?
    public var informalAnswer: String?

    public init(type: ExerciseType, scriptMode: ExerciseScriptMode, prompt: String, tiles: [String]? = nil, answer: [String], tags: [String] = [], alternativeAnswers: [[String]]? = nil, promptRomanization: String? = nil, answerRomanization: String? = nil, promptAudio: AudioMap? = nil, answerAudio: AudioMap? = nil, speaker: String? = nil, answerVariantAudio: [AudioMap?]? = nil, promptSlowAudio: SlowAudioMap? = nil, answerSlowAudio: SlowAudioMap? = nil, answerRegisters: [String?]? = nil, textbookAnswerIndex: Int? = nil, textbookAnswer: String? = nil, informalAnswerIndex: Int? = nil, informalAnswer: String? = nil, promptRegister: String? = nil) {
        self.promptRegister = promptRegister
        self.answerRegisters = answerRegisters
        self.textbookAnswerIndex = textbookAnswerIndex
        self.textbookAnswer = textbookAnswer
        self.informalAnswerIndex = informalAnswerIndex
        self.informalAnswer = informalAnswer
        self.promptSlowAudio = promptSlowAudio
        self.answerSlowAudio = answerSlowAudio
        self.type = type
        self.scriptMode = scriptMode
        self.prompt = prompt
        self.tiles = tiles
        self.answer = answer
        self.tags = tags
        self.alternativeAnswers = alternativeAnswers
        self.promptRomanization = promptRomanization
        self.answerRomanization = answerRomanization
        self.promptAudio = promptAudio
        self.answerAudio = answerAudio
        self.speaker = speaker
        self.answerVariantAudio = answerVariantAudio
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.type = try c.decodeIfPresent(ExerciseType.self, forKey: .type) ?? .unknown
        self.scriptMode = try c.decode(ExerciseScriptMode.self, forKey: .scriptMode)
        self.prompt = try c.decode(String.self, forKey: .prompt)
        self.tiles = try c.decodeIfPresent([String].self, forKey: .tiles)
        self.answer = try c.decode([String].self, forKey: .answer)
        self.tags = try c.decodeIfPresent([String].self, forKey: .tags) ?? []
        self.alternativeAnswers = try c.decodeIfPresent([[String]].self, forKey: .alternativeAnswers)
        self.promptRomanization = try c.decodeIfPresent(String.self, forKey: .promptRomanization)
        self.answerRomanization = try c.decodeIfPresent(String.self, forKey: .answerRomanization)
        self.promptAudio = try c.decodeIfPresent(AudioMap.self, forKey: .promptAudio)
        self.answerAudio = try c.decodeIfPresent(AudioMap.self, forKey: .answerAudio)
        self.speaker = try c.decodeIfPresent(String.self, forKey: .speaker)
        self.answerVariantAudio = try c.decodeIfPresent([AudioMap?].self, forKey: .answerVariantAudio)
        self.promptSlowAudio = try c.decodeIfPresent(SlowAudioMap.self, forKey: .promptSlowAudio)
        self.answerSlowAudio = try c.decodeIfPresent(SlowAudioMap.self, forKey: .answerSlowAudio)
        self.answerRegisters = try c.decodeIfPresent([String?].self, forKey: .answerRegisters)
        self.textbookAnswerIndex = try c.decodeIfPresent(Int.self, forKey: .textbookAnswerIndex)
        self.textbookAnswer = try c.decodeIfPresent(String.self, forKey: .textbookAnswer)
        self.informalAnswerIndex = try c.decodeIfPresent(Int.self, forKey: .informalAnswerIndex)
        self.informalAnswer = try c.decodeIfPresent(String.self, forKey: .informalAnswer)
        self.promptRegister = try c.decodeIfPresent(String.self, forKey: .promptRegister)
    }
}

/// units/{unit}/skills/{skill}.json, exercises included.
public struct SkillArtifact: Codable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var category: SkillCategory
    public var arc: String?
    public var exercises: [ExerciseArtifact]
    public var themes: [String]
    public var commonUsageScore: Int?
    /// The lexeme tags this lesson uses that no earlier main-path lesson did, in order of first appearance; [] for stories, conversations, songs and listening.
    public var newLexemes: [String]

    public init(id: String, title: String, category: SkillCategory = .standard, arc: String? = nil, exercises: [ExerciseArtifact] = [], themes: [String] = [], commonUsageScore: Int? = nil, newLexemes: [String] = []) {
        self.id = id
        self.title = title
        self.category = category
        self.arc = arc
        self.exercises = exercises
        self.themes = themes
        self.commonUsageScore = commonUsageScore
        self.newLexemes = newLexemes
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(String.self, forKey: .id)
        self.title = try c.decode(String.self, forKey: .title)
        self.category = try c.decodeIfPresent(SkillCategory.self, forKey: .category) ?? .standard
        self.arc = try c.decodeIfPresent(String.self, forKey: .arc)
        self.exercises = try c.decodeIfPresent([ExerciseArtifact].self, forKey: .exercises) ?? []
        self.themes = try c.decodeIfPresent([String].self, forKey: .themes) ?? []
        self.commonUsageScore = try c.decodeIfPresent(Int.self, forKey: .commonUsageScore)
        self.newLexemes = try c.decodeIfPresent([String].self, forKey: .newLexemes) ?? []
    }
}

/// One position; several skills are side versions.
public struct UnitPosition: Codable, Equatable, Sendable {
    public var skills: [ManifestRef]

    public init(skills: [ManifestRef]) {
        self.skills = skills
    }
}

/// units/{unitKey}.json.
public struct UnitArtifact: Codable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var positions: [UnitPosition]

    public init(id: String, title: String, positions: [UnitPosition]) {
        self.id = id
        self.title = title
        self.positions = positions
    }
}

/// One entry of lexemes.json (a tag to entry map).
public struct LexemeIndexEntry: Codable, Equatable, Sendable {
    public var gloss: String
    public var register: Register?
    public var pos: String?
    public var verbForm: String?
    public var lemma: String?
    public var romanization: String?
    public var romanizationIsAuthored: Bool
    public var forms: [String]?
    public var audio: AudioMap?
    public var slowAudio: SlowAudioMap?
    /// True when no exercise teaches the word (API_SPEC 2.4): search finds it, no unit lists it. Nil in an index published before 2026-12-11.
    public var auxiliary: Bool?
    /// The word in the other register (گرون for گران), for the word-forms sheet; nil when there are none.
    public var counterparts: [LexemeCounterpart]?

    public init(gloss: String, register: Register? = nil, pos: String? = nil, verbForm: String? = nil, lemma: String? = nil, romanization: String? = nil, romanizationIsAuthored: Bool, forms: [String]? = nil, audio: AudioMap? = nil, slowAudio: SlowAudioMap? = nil, auxiliary: Bool? = nil, counterparts: [LexemeCounterpart]? = nil) {
        self.auxiliary = auxiliary
        self.counterparts = counterparts
        self.slowAudio = slowAudio
        self.gloss = gloss
        self.register = register
        self.pos = pos
        self.verbForm = verbForm
        self.lemma = lemma
        self.romanization = romanization
        self.romanizationIsAuthored = romanizationIsAuthored
        self.forms = forms
        self.audio = audio
    }
}

/// A lexeme's form in the other register (API_SPEC 2.4): `register` is "spoken" or "written".
public struct LexemeCounterpart: Codable, Equatable, Sendable {
    public var form: String
    public var register: String
    public var romanization: String?

    public init(form: String, register: String, romanization: String? = nil) {
        self.form = form
        self.register = register
        self.romanization = romanization
    }
}

/// A lesson inside a theme.
public struct ThemeLessonRef: Codable, Equatable, Sendable {
    public var id: String
    public var path: String
    public var commonUsageScore: Int?

    public init(id: String, path: String, commonUsageScore: Int? = nil) {
        self.id = id
        self.path = path
        self.commonUsageScore = commonUsageScore
    }
}

/// A theme.
public struct ThemeEntry: Codable, Equatable, Sendable {
    public var id: String
    public var parentId: String?
    public var lessons: [ThemeLessonRef]

    public init(id: String, parentId: String? = nil, lessons: [ThemeLessonRef]) {
        self.id = id
        self.parentId = parentId
        self.lessons = lessons
    }
}

/// themes.json.
public struct ThemeIndexArtifact: Codable, Equatable, Sendable {
    public var themes: [ThemeEntry]

    public init(themes: [ThemeEntry]) {
        self.themes = themes
    }
}

/// One conjugation cell. The four romanizations (added 2026-10-22) are nil in older files.
public struct VerbFormCell: Codable, Equatable, Sendable {
    public var written: String
    public var spoken: String?
    public var negative: String
    public var negativeSpoken: String?
    public var writtenRomanization: String?
    public var spokenRomanization: String?
    public var negativeRomanization: String?
    public var negativeSpokenRomanization: String?

    public init(
        written: String,
        spoken: String? = nil,
        negative: String,
        negativeSpoken: String? = nil,
        writtenRomanization: String? = nil,
        spokenRomanization: String? = nil,
        negativeRomanization: String? = nil,
        negativeSpokenRomanization: String? = nil
    ) {
        self.written = written
        self.spoken = spoken
        self.negative = negative
        self.negativeSpoken = negativeSpoken
        self.writtenRomanization = writtenRomanization
        self.spokenRomanization = spokenRomanization
        self.negativeRomanization = negativeRomanization
        self.negativeSpokenRomanization = negativeSpokenRomanization
    }
}

/// One verb in verbs.json.
public struct VerbIndexEntry: Codable, Equatable, Sendable {
    public var infinitive: String
    public var prefix: String?
    public var presentStem: String
    public var pastStem: String
    public var principalParts: [String]
    public var table: [String: [String: VerbFormCell]]
    /// The infinitive's English meaning ("to buy"); nil where the course authors none, or in older files.
    public var gloss: String?
    /// The infinitive, prefix, stems and principal parts in Latin letters (API_SPEC 2.4): nil together where the
    /// course authors no romanized stems, and in files published before 2026-12-11.
    public var infinitiveRomanization: String?
    public var prefixRomanization: String?
    public var presentStemRomanization: String?
    public var pastStemRomanization: String?
    public var principalPartsRomanization: [String]?

    public init(
        infinitive: String, prefix: String? = nil, presentStem: String, pastStem: String, principalParts: [String],
        table: [String: [String: VerbFormCell]], gloss: String? = nil,
        infinitiveRomanization: String? = nil, prefixRomanization: String? = nil, presentStemRomanization: String? = nil,
        pastStemRomanization: String? = nil, principalPartsRomanization: [String]? = nil
    ) {
        self.infinitiveRomanization = infinitiveRomanization
        self.prefixRomanization = prefixRomanization
        self.presentStemRomanization = presentStemRomanization
        self.pastStemRomanization = pastStemRomanization
        self.principalPartsRomanization = principalPartsRomanization
        self.infinitive = infinitive
        self.prefix = prefix
        self.presentStem = presentStem
        self.pastStem = pastStem
        self.principalParts = principalParts
        self.table = table
        self.gloss = gloss
    }
}
