import XCTest
import QModel
@testable import QDomain

final class BasicsTests: XCTestCase {
    private let lessons = ["a", "b", "c"].map { BasicsLesson(key: $0, title: $0) }

    func testACompletionBeatsASkip() {
        XCTAssertEqual(
            basicsStatuses(completed: ["a"], skipped: ["b"], pendingCompleted: ["b"], pendingSkipped: ["a", "c"]),
            ["a": .completed, "b": .completed, "c": .skipped])
    }

    func testTheNextLessonIsTheFirstUntouchedOne() {
        XCTAssertEqual(nextBasicsLesson(lessons, statuses: ["a": .skipped])?.key, "b")
        XCTAssertNil(nextBasicsLesson(lessons, statuses: ["a": .skipped, "b": .completed, "c": .completed]))
        XCTAssertEqual(basicsLessonAfter("a", in: lessons, statuses: ["b": .completed])?.key, "c")
        XCTAssertNil(basicsLessonAfter("c", in: lessons, statuses: [:]), "never back to an earlier lesson")
    }

    func testBasicsIsFinishedByTheCompletionThatLeavesEveryLessonCompletedOnce() {
        XCTAssertTrue(finishesBasics(lessons, statuses: ["a": .completed, "b": .completed], key: "c"))
        XCTAssertFalse(finishesBasics(lessons, statuses: ["a": .completed], key: "c"), "one still to do")
        XCTAssertFalse(finishesBasics(lessons, statuses: ["a": .completed, "b": .skipped], key: "c"), "a skip doesn't count")
        XCTAssertTrue(finishesBasics(lessons, statuses: ["a": .completed, "b": .completed, "c": .skipped], key: "c"), "completing a skipped one can finish")
        XCTAssertFalse(finishesBasics(lessons, statuses: ["a": .completed, "b": .completed, "c": .completed], key: "b"), "a replay after finishing doesn't")
    }

    func testACardsLearnMoreTextIsDecodedAndOptional() throws {
        let with = try JSONDecoder().decode(BasicsCard.self, from: Data(#"{"text":"t","examples":[],"more":"Why?"}"#.utf8))
        XCTAssertEqual(with.more, "Why?")
        let without = try JSONDecoder().decode(BasicsCard.self, from: Data(#"{"text":"t"}"#.utf8))
        XCTAssertNil(without.more)
    }

    private func unit(_ key: String, _ skills: [String]) -> PathUnitInput {
        PathUnitInput(
            unitKey: key, title: key,
            standardPositions: skills.map { PathPositionInput(skills: [PathSkillInput(skillKey: $0, title: $0, category: .standard)]) },
            otherSkills: [])
    }

    func testTheOfferIsForTheFirstUnitOfAnUntouchedLearner() {
        let units = computePathProgress([unit("u1", ["s1", "s2"]), unit("u2", ["s3"])], position: nil)
        XCTAssertTrue(offersBasics(quitSkillKey: "s2", units: units, statuses: [:], dismissed: false))
        XCTAssertFalse(offersBasics(quitSkillKey: "s3", units: units, statuses: [:], dismissed: false))
        XCTAssertFalse(offersBasics(quitSkillKey: "s1", units: units, statuses: ["a": .skipped], dismissed: false))
        XCTAssertFalse(offersBasics(quitSkillKey: "s1", units: units, statuses: [:], dismissed: true))
        XCTAssertFalse(offersBasics(quitSkillKey: "s1", units: [], statuses: [:], dismissed: false))
    }

    func testAFixedOrderStaysAndAShuffleKeepsEveryOption() {
        XCTAssertEqual(basicsOptionOrder(BasicsQuestion(prompt: "", options: ["a", "e", "o"], answerIndex: 0, fixedOrder: true)), [0, 1, 2])
        XCTAssertEqual(basicsOptionOrder(BasicsQuestion(prompt: "", options: ["a", "b", "c", "d"], answerIndex: 0)).sorted(), [0, 1, 2, 3])
    }

    func testTheHighlightCountsMarksApart() {
        // dal, fatha, sin, te: the mark shares dal's Character but not its scalar.
        XCTAssertEqual(basicsHighlight("\u{062F}\u{064E}\u{0633}\u{062A}", "\u{062F}\u{064E}"), 0..<2)
        XCTAssertEqual(basicsHighlight("\u{062F}\u{064E}\u{0633}\u{062A}", "\u{0633}"), 2..<3)
        XCTAssertNil(basicsHighlight("\u{062F}", "\u{0633}"))
        XCTAssertNil(basicsHighlight("\u{062F}", "\u{062F}\u{064E}"))
        XCTAssertNil(basicsHighlight("\u{062F}", nil))
    }

    func testLatinOptionsReadAsText() {
        XCTAssertTrue(hasLatinLetters("\u{00E2}"))
        XCTAssertTrue(hasLatinLetters("be (\u{0628})"))
        XCTAssertFalse(hasLatinLetters("\u{0628}"))
    }

    func testAMissComesBackAtTheEnd() {
        let question = { (prompt: String) in BasicsQuestion(prompt: prompt, options: ["x", "y"], answerIndex: 0, fixedOrder: true) }
        var run = BasicsRun(lesson: BasicsLesson(
            key: "a", title: "a", cards: [BasicsCard(text: "one"), BasicsCard(text: "two")], questions: [question("q1"), question("q2")]))
        XCTAssertEqual(run.total, 4)
        XCTAssertFalse(run.isLastCard)
        run.pick(0)
        XCTAssertNil(run.picked, "nothing to answer on a card")
        run.nextCard()
        XCTAssertTrue(run.isLastCard)
        run.nextCard()
        run.pick(1)
        run.pick(0)
        XCTAssertEqual(run.picked, 1, "the first tap stands")
        XCTAssertFalse(run.correct)
        run.continueOn()
        XCTAssertEqual(run.question?.prompt, "q2")
        XCTAssertEqual(run.done, 2)
        run.pick(0)
        run.continueOn()
        XCTAssertEqual(run.question?.prompt, "q1")
        XCTAssertFalse(run.finished)
        run.pick(0)
        run.continueOn()
        XCTAssertTrue(run.finished)
        XCTAssertEqual(run.done, run.total)
    }
}
