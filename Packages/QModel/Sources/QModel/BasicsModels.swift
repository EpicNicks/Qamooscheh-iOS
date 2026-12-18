import Foundation

// Journey Basics (API_SPEC.md §2.21): the script lessons beside the Journey. Their own system: no cards, no plan, no grader.

/// basics.json, at `CourseManifest.basicsPath`: the lessons in order.
public struct BasicsArtifact: Codable, Equatable, Sendable {
    public var lessons: [BasicsLesson]

    public init(lessons: [BasicsLesson] = []) {
        self.lessons = lessons
    }
}

public struct BasicsLesson: Codable, Equatable, Sendable {
    public var key: String
    public var title: String
    /// The glossary page that says more, as a path of ids.
    public var glossaryRef: String?
    public var cards: [BasicsCard]
    public var questions: [BasicsQuestion]
    /// Optional drawing nodes for the letters this lesson teaches. No lesson needs one.
    public var drawings: [BasicsDrawing]

    public init(
        key: String, title: String, glossaryRef: String? = nil, cards: [BasicsCard] = [], questions: [BasicsQuestion] = [],
        drawings: [BasicsDrawing] = []
    ) {
        self.key = key
        self.title = title
        self.glossaryRef = glossaryRef
        self.cards = cards
        self.questions = questions
        self.drawings = drawings
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = try c.decode(String.self, forKey: .key)
        title = try c.decode(String.self, forKey: .title)
        glossaryRef = try c.decodeIfPresent(String.self, forKey: .glossaryRef)
        cards = try c.decodeIfPresent([BasicsCard].self, forKey: .cards) ?? []
        questions = try c.decodeIfPresent([BasicsQuestion].self, forKey: .questions) ?? []
        drawings = try c.decodeIfPresent([BasicsDrawing].self, forKey: .drawings) ?? []
    }
}

/// `key` is finished like a lesson's. `glyphs` are traced in order, each in every form it lists.
public struct BasicsDrawing: Codable, Equatable, Sendable {
    public var key: String
    public var title: String
    public var glyphs: [BasicsGlyph]

    public init(key: String, title: String, glyphs: [BasicsGlyph]) {
        self.key = key
        self.title = title
        self.glyphs = glyphs
    }
}

/// `forms` are isolated, initial, medial and final; a letter that never joins the next lists only isolated and final.
public struct BasicsGlyph: Codable, Equatable, Sendable {
    public var letter: String
    public var forms: [String]

    public init(letter: String, forms: [String]) {
        self.letter = letter
        self.forms = forms
    }
}

public struct BasicsCard: Codable, Equatable, Sendable {
    public var text: String
    public var examples: [BasicsExample]
    /// The longer text behind the card's "Learn more" button; no button without it.
    public var more: String?

    public init(text: String, examples: [BasicsExample] = [], more: String? = nil) {
        self.text = text
        self.examples = examples
        self.more = more
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        text = try c.decode(String.self, forKey: .text)
        examples = try c.decodeIfPresent([BasicsExample].self, forKey: .examples) ?? []
        more = try c.decodeIfPresent(String.self, forKey: .more)
    }
}

/// `show` is the script exactly as authored, vowel marks included; `highlight` is the part of it being taught.
public struct BasicsExample: Codable, Equatable, Sendable {
    public var show: String
    public var romanization: String?
    public var meaning: String?
    public var highlight: String?
    public var audio: AudioMap?

    public init(show: String, romanization: String? = nil, meaning: String? = nil, highlight: String? = nil, audio: AudioMap? = nil) {
        self.show = show
        self.romanization = romanization
        self.meaning = meaning
        self.highlight = highlight
        self.audio = audio
    }
}

public struct BasicsQuestion: Codable, Equatable, Sendable {
    public var prompt: String
    public var options: [String]
    public var answerIndex: Int
    /// The options keep their authored order (the vowels are always a, e, o); otherwise they are shuffled.
    public var fixedOrder: Bool
    public var show: String?
    public var highlight: String?
    /// Shown with a right answer.
    public var note: String?
    public var audio: AudioMap?

    public init(
        prompt: String, options: [String], answerIndex: Int, fixedOrder: Bool = false, show: String? = nil,
        highlight: String? = nil, note: String? = nil, audio: AudioMap? = nil
    ) {
        self.prompt = prompt
        self.options = options
        self.answerIndex = answerIndex
        self.fixedOrder = fixedOrder
        self.show = show
        self.highlight = highlight
        self.note = note
        self.audio = audio
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        prompt = try c.decode(String.self, forKey: .prompt)
        options = try c.decode([String].self, forKey: .options)
        answerIndex = try c.decode(Int.self, forKey: .answerIndex)
        fixedOrder = try c.decodeIfPresent(Bool.self, forKey: .fixedOrder) ?? false
        show = try c.decodeIfPresent(String.self, forKey: .show)
        highlight = try c.decodeIfPresent(String.self, forKey: .highlight)
        note = try c.decodeIfPresent(String.self, forKey: .note)
        audio = try c.decodeIfPresent(AudioMap.self, forKey: .audio)
    }
}

/// GET /v1/basics/{courseCode}: the lessons (and drawings) finished, and those skipped and not finished since.
public struct BasicsProgressResponse: Codable, Equatable, Sendable {
    public var courseCode: String
    public var completedKeys: [String]
    public var skippedKeys: [String]

    public init(courseCode: String, completedKeys: [String] = [], skippedKeys: [String] = []) {
        self.courseCode = courseCode
        self.completedKeys = completedKeys
        self.skippedKeys = skippedKeys
    }
}

public struct CompleteBasicsRequest: Codable, Equatable, Sendable {
    public var courseCode: String
    public var lessonKey: String
    /// ISO-8601 with an offset.
    public var occurredAt: String

    public init(courseCode: String, lessonKey: String, occurredAt: String) {
        self.courseCode = courseCode
        self.lessonKey = lessonKey
        self.occurredAt = occurredAt
    }
}

/// `outcome` is Recorded or AlreadyCompleted; `xp` is what this call earned: 0 unless it was the first completion.
public struct CompleteBasicsResponse: Codable, Equatable, Sendable {
    public var outcome: String
    public var xp: Int

    public init(outcome: String, xp: Int = 0) {
        self.outcome = outcome
        self.xp = xp
    }
}

public struct SkipBasicsRequest: Codable, Equatable, Sendable {
    public var courseCode: String
    public var lessonKey: String

    public init(courseCode: String, lessonKey: String) {
        self.courseCode = courseCode
        self.lessonKey = lessonKey
    }
}

/// `outcome` is Skipped, AlreadySkipped or AlreadyCompleted.
public struct SkipBasicsResponse: Codable, Equatable, Sendable {
    public static let alreadyCompleted = "AlreadyCompleted"

    public var outcome: String

    public init(outcome: String) {
        self.outcome = outcome
    }
}
