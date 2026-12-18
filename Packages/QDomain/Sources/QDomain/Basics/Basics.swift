import Foundation
import QModel

// Journey Basics rules (API_SPEC.md §2.21, ledger `journey-basics`; Android Basics.kt, web domain/basics.ts). Pure: no
// grader and no review scheduling, since an answer is an option index.

public enum BasicsStatus: Equatable, Sendable {
    case completed, skipped
}

/// Each touched lesson's status, from the server's lists plus whatever is still waiting to be sent. A completion always
/// beats a skip.
public func basicsStatuses(
    completed: [String], skipped: [String], pendingCompleted: [String] = [], pendingSkipped: [String] = []
) -> [String: BasicsStatus] {
    var result: [String: BasicsStatus] = [:]
    for key in skipped + pendingSkipped { result[key] = .skipped }
    for key in completed + pendingCompleted { result[key] = .completed }
    return result
}

/// The suggested lesson: the first neither completed nor skipped. Nothing is ever locked.
public func nextBasicsLesson(_ lessons: [BasicsLesson], statuses: [String: BasicsStatus]) -> BasicsLesson? {
    lessons.first { statuses[$0.key] == nil }
}

/// What "Next lesson" opens from `key`: the first lesson after it neither completed nor skipped, or nil for the list.
public func basicsLessonAfter(_ key: String, in lessons: [BasicsLesson], statuses: [String: BasicsStatus]) -> BasicsLesson? {
    guard let index = lessons.firstIndex(where: { $0.key == key }) else { return nil }
    return nextBasicsLesson(Array(lessons[(index + 1)...]), statuses: statuses)
}

/// Whether completing `key` finishes Basics: every lesson is then completed (a skip doesn't count) and this one wasn't
/// already, so the closing screen shows once, on the completion that finishes the set (ledger `basics-finish-screen`).
public func finishesBasics(_ lessons: [BasicsLesson], statuses: [String: BasicsStatus], key: String) -> Bool {
    statuses[key] != .completed && lessons.allSatisfy { $0.key == key || statuses[$0.key] == .completed }
}

/// Whether quitting `quitSkillKey` partway should ask about Journey Basics: only in the Journey's first unit, only for a
/// learner who hasn't finished or skipped any of it yet, and never after "Don't ask again" (`dismissed`).
public func offersBasics(quitSkillKey: String, units: [PathUnit], statuses: [String: BasicsStatus], dismissed: Bool) -> Bool {
    guard !dismissed, statuses.isEmpty, let first = units.first else { return false }
    return first.standardPositions.contains { position in position.skills.contains { $0.skillKey == quitSkillKey } }
}

/// The order to show a question's options in, as indexes into them: authored for a fixed one (a, e, o), else shuffled.
public func basicsOptionOrder(_ question: BasicsQuestion) -> [Int] {
    let order = Array(question.options.indices)
    return question.fixedOrder ? order : order.shuffled()
}

/// Where `highlight` sits in `show`, as offsets into its Unicode scalars (a vowel mark shares its letter's `Character`);
/// nil when there is nothing to pick out.
public func basicsHighlight(_ show: String, _ highlight: String?) -> Range<Int>? {
    guard let highlight = highlight, !highlight.isEmpty else { return nil }
    let text = Array(show.unicodeScalars)
    let part = Array(highlight.unicodeScalars)
    guard part.count <= text.count else { return nil }
    for start in 0...(text.count - part.count) where Array(text[start..<(start + part.count)]) == part {
        return start..<(start + part.count)
    }
    return nil
}

/// Whether an option has Latin letters (`isLatinText` wants nothing else), so it reads left to right like the rest of
/// the app; a bare Persian one is set as script.
public func hasLatinLetters(_ text: String) -> Bool {
    text.unicodeScalars.contains { scalar in
        guard scalar.properties.isAlphabetic else { return false }
        return scalar.value < 0x0250 || (0x1E00...0x1EFF).contains(scalar.value)
    }
}

/// One form of one letter to trace: `glyph` shows it with a joining stroke on each side that joins a neighbour.
public struct DrawingStep: Equatable, Sendable {
    public let name: String
    public let form: LetterForm
    public let glyph: String
}

/// Every form a drawing node asks for, in order.
public func drawingSteps(_ drawing: BasicsDrawing) -> [DrawingStep] {
    drawing.glyphs.flatMap { glyph -> [DrawingStep] in
        let forms = glyph.forms.compactMap { LetterForm(rawValue: $0) }
        let name = abjadLetters.first { $0.letter == glyph.letter }?.nameRomanized ?? glyph.letter
        return forms.map {
            DrawingStep(name: name, form: $0, glyph: letterInForm(glyph.letter, joinsNext: forms.contains(.initial), $0))
        }
    }
}

/// Where a learner is in one lesson: its cards, then its questions until each has been right once.
public struct BasicsRun: Equatable, Sendable {
    public let lesson: BasicsLesson
    public private(set) var cardIndex = 0
    /// The questions still to answer, by index. A miss goes to the back, so the lesson ends when each has been right once.
    public private(set) var queue: [Int]
    /// The options of the question on screen, in the order shown, as indexes into them.
    public private(set) var order: [Int] = []
    /// The option tapped, until the learner continues.
    public private(set) var picked: Int?
    /// Counts the cards and questions shown, so each starts at its top.
    public private(set) var step = 0

    public init(lesson: BasicsLesson) {
        self.lesson = lesson
        self.queue = Array(lesson.questions.indices)
        arrange()
    }

    public var card: BasicsCard? { lesson.cards.indices.contains(cardIndex) ? lesson.cards[cardIndex] : nil }
    public var isLastCard: Bool { cardIndex == lesson.cards.count - 1 }
    public var question: BasicsQuestion? { card == nil ? queue.first.map { lesson.questions[$0] } : nil }
    public var correct: Bool { picked != nil && picked == question?.answerIndex }
    public var finished: Bool { card == nil && queue.isEmpty }
    public var done: Int { cardIndex + lesson.questions.count - queue.count }
    public var total: Int { lesson.cards.count + lesson.questions.count }

    public mutating func nextCard() {
        guard card != nil else { return }
        cardIndex += 1
        arrange()
    }

    public mutating func pick(_ option: Int) {
        guard let question = question, picked == nil, question.options.indices.contains(option) else { return }
        picked = option
    }

    /// On from an answered question: a right one is done with, a missed one comes back at the end.
    public mutating func continueOn() {
        guard picked != nil, let first = queue.first else { return }
        let right = correct
        queue.removeFirst()
        if !right { queue.append(first) }
        arrange()
    }

    private mutating func arrange() {
        picked = nil
        order = question.map(basicsOptionOrder) ?? []
        step += 1
    }
}
