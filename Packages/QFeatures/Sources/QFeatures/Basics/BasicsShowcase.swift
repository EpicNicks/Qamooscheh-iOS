import SwiftUI
import QModel
import QDomain
import QDesign
import QData

public enum BasicsShowcasePage: Sendable, CaseIterable {
    /// The Journey with the way in at its start.
    case entrance
    case list
    case offer
    case card
    case learnMore
    case question
    case right
    case wrong
    case finished
    case finishedAll
    case offlineFinish
    case drawing
    case drawingTraced
}

/// Journey Basics' screens over fixture lessons, for the app's snapshot tests.
public struct BasicsShowcase: View {
    private let page: BasicsShowcasePage

    public init(page: BasicsShowcasePage) {
        self.page = page
    }

    static let lessons = [
        BasicsLesson(
            key: "letters-be", title: "The be family", glossaryRef: "abjad",
            cards: [BasicsCard(
                text: "Be, pe, te and se share one shape. Only the dots change.",
                examples: [
                    BasicsExample(show: "\u{0628}\u{0627}\u{0628}\u{0627}", romanization: "bâbâ", meaning: "dad", highlight: "\u{0628}", audio: ["v1": ["x"]]),
                    BasicsExample(show: "\u{062F}\u{064E}\u{0633}\u{062A}", romanization: "dast", meaning: "hand", highlight: "\u{062F}\u{064E}"),
                ],
                more: "Books and signs usually leave the vowel marks out, so you learn each word with its vowels.")],
            questions: [BasicsQuestion(
                prompt: "Which short vowel is this?", options: ["a", "e", "o"], answerIndex: 0, fixedOrder: true,
                show: "\u{062F}\u{064E}\u{0633}\u{062A}", highlight: "\u{062F}\u{064E}", note: "The mark above the letter is a.", audio: ["v1": ["x"]])]),
        BasicsLesson(key: "letters-jim", title: "The jim family", drawings: [drawing]),
        BasicsLesson(key: "short-vowels", title: "Short vowels"),
        BasicsLesson(key: "ezafe", title: "The ezafe"),
    ]

    static let drawing = BasicsDrawing(key: "draw-jim", title: "Draw \u{062C}", glyphs: [
        BasicsGlyph(letter: "\u{062C}", forms: ["isolated", "initial", "medial", "final"]),
    ])

    private func drawing(passed: Int, strokes: [TraceStroke] = []) -> some View {
        BasicsDrawingContent(title: Self.drawing.title, steps: drawingSteps(Self.drawing), passed: passed, result: nil, strokes: strokes)
    }

    private static func run(_ steps: (inout BasicsRun) -> Void) -> BasicsRun {
        var run = BasicsRun(lesson: lessons[0])
        steps(&run)
        return run
    }

    public var body: some View {
        switch page {
        case .entrance:
            PathScreenView(
                state: PathScreenFixtures.readyState(), header: PathScreenFixtures.header,
                basics: PathBasicsEntrance(hint: "New to the script? Start here"))
        case .list:
            BasicsListView(state: .ready(
                BasicsCourse(course: CourseRef(code: "fa", version: 1, manifestSha256: "x"), lessons: Self.lessons),
                ["letters-be": .completed, "letters-jim": .skipped]))
        case .offer:
            BasicsOfferDialog(onYes: { _ in }, onNo: { _ in })
        case .card:
            lesson(BasicsRun(lesson: Self.lessons[0]))
        case .learnMore:
            BasicsLessonContent(run: BasicsRun(lesson: Self.lessons[0]), result: nil, skippable: true, hasNext: true, guideTitle: nil, moreOpen: true)
        case .question:
            lesson(Self.run { $0.nextCard() })
        case .right:
            lesson(Self.run { $0.nextCard(); $0.pick(0) })
        case .wrong:
            lesson(Self.run { $0.nextCard(); $0.pick(1) })
        case .finished:
            lesson(Self.run { $0.nextCard(); $0.pick(0); $0.continueOn() }, result: .sent(xp: 10))
        case .finishedAll:
            BasicsLessonContent(
                run: Self.run { $0.nextCard(); $0.pick(0); $0.continueOn() }, result: .sent(xp: 10), skippable: false, hasNext: false,
                guideTitle: nil, endsBasics: true)
        case .offlineFinish:
            lesson(Self.run { $0.nextCard(); $0.pick(0); $0.continueOn() }, result: .kept)
        case .drawing:
            drawing(passed: 0)
        case .drawingTraced:
            drawing(passed: 2, strokes: [(0...20).map { CGPoint(x: 0.1 + Double($0) * 0.04, y: 0.5) }, [CGPoint(x: 0.5, y: 0.7)]])
        }
    }

    private func lesson(_ run: BasicsRun, result: BasicsResult? = nil) -> some View {
        BasicsLessonContent(run: run, result: result, skippable: result == nil, hasNext: true, guideTitle: "The alphabet")
    }
}
