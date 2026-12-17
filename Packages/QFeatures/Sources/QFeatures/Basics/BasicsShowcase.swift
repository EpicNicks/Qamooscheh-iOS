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
    case question
    case right
    case wrong
    case finished
    case offlineFinish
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
                ])],
            questions: [BasicsQuestion(
                prompt: "Which short vowel is this?", options: ["a", "e", "o"], answerIndex: 0, fixedOrder: true,
                show: "\u{062F}\u{064E}\u{0633}\u{062A}", highlight: "\u{062F}\u{064E}", note: "The mark above the letter is a.", audio: ["v1": ["x"]])]),
        BasicsLesson(key: "letters-jim", title: "The jim family"),
        BasicsLesson(key: "short-vowels", title: "Short vowels"),
        BasicsLesson(key: "ezafe", title: "The ezafe"),
    ]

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
        case .question:
            lesson(Self.run { $0.nextCard() })
        case .right:
            lesson(Self.run { $0.nextCard(); $0.pick(0) })
        case .wrong:
            lesson(Self.run { $0.nextCard(); $0.pick(1) })
        case .finished:
            lesson(Self.run { $0.nextCard(); $0.pick(0); $0.continueOn() }, result: .sent(xp: 10))
        case .offlineFinish:
            lesson(Self.run { $0.nextCard(); $0.pick(0); $0.continueOn() }, result: .kept)
        }
    }

    private func lesson(_ run: BasicsRun, result: BasicsResult? = nil) -> some View {
        BasicsLessonContent(run: run, result: result, skippable: result == nil, hasNext: true, guideTitle: "The alphabet")
    }
}
