import XCTest
@testable import QDomain

/// Ported from Qamooscheh-Android RoadRowsTest (the roadStatus / storyRoadStatus tests).
final class RoadStatusTests: XCTestCase {
    private func lesson(_ key: String) -> PathSkillInput { PathSkillInput(skillKey: key, title: key, category: .standard) }

    /// `after` -1: before the first lesson; nil: no recorded anchor, read as after the last lesson.
    private func side(_ key: String, _ category: SkillCategory = .story, after: Int?) -> PathSkillInput {
        PathSkillInput(skillKey: key, title: key, category: category, afterPosition: after)
    }

    private func unitOf(_ lessons: [String], _ others: [PathSkillInput], cursor: String = "a", completed: Set<String> = []) -> PathUnit {
        computePathProgress(
            [PathUnitInput(unitKey: "u", title: "U", standardPositions: lessons.map { PathPositionInput(skills: [lesson($0)]) }, otherSkills: others)],
            position: PositionKey(unitKey: "u", skillKey: cursor),
            completedSkillKeys: completed)[0]
    }

    private func storyStatus(_ unit: PathUnit, _ key: String) -> SkillStatus? {
        unit.otherSkills.first { $0.skillKey == key }?.roadStatus
    }

    func testAStoryIsLockedOnTheRoadUntilThePositionBeforeItIsPassed() {
        let others = [side("after-b", after: 1)]
        XCTAssertEqual(storyStatus(unitOf(["a", "b", "c"], others, cursor: "b"), "after-b"), .locked)
        XCTAssertEqual(storyStatus(unitOf(["a", "b", "c"], others, cursor: "c"), "after-b"), .unlocked)
        // The library gate (status) still opens it with its unit.
        XCTAssertEqual(unitOf(["a", "b", "c"], others, cursor: "a").otherSkills.first?.status, .unlocked)
    }

    func testAStoryBeforeTheFirstLessonIsOpenFromTheStart() {
        XCTAssertEqual(storyStatus(unitOf(["a"], [side("early", after: -1)]), "early"), .unlocked)
    }

    func testAStoryWithNoRecordedAnchorOpensOnceTheLastLessonIsPassed() {
        let others = [side("loose", after: nil)]
        XCTAssertEqual(storyStatus(unitOf(["a", "b"], others, cursor: "b"), "loose"), .locked)
        XCTAssertEqual(storyStatus(unitOf(["a", "b"], others, cursor: "b", completed: ["b"]), "loose"), .unlocked)
    }

    func testAStoryOpensWhenItsAnchorIsAlreadyCompletedOrItIsDoneItself() {
        let others = [side("tail", after: 1)]
        XCTAssertEqual(storyStatus(unitOf(["a", "b"], others, cursor: "b", completed: ["b"]), "tail"), .unlocked)
        XCTAssertEqual(storyStatus(unitOf(["a", "b"], others, cursor: "a", completed: ["tail"]), "tail"), .unlocked)
        XCTAssertEqual(storyStatus(unitOf(["a", "b"], others, cursor: "b"), "tail"), .locked)
    }

    func testEarlierUnitsOpenTheirStoriesAndLaterUnitsLockThem() {
        func unit(_ id: String) -> PathUnitInput {
            PathUnitInput(unitKey: id, title: id, standardPositions: [PathPositionInput(skills: [lesson("a")])], otherSkills: [side("s", after: 0)])
        }
        let path = computePathProgress([unit("u1"), unit("u2"), unit("u3")], position: PositionKey(unitKey: "u2", skillKey: "a"))
        XCTAssertEqual(path.map { $0.otherSkills.first?.roadStatus }, [.unlocked, .locked, .locked])
    }

    func testAListeningLessonIsLockedOnTheRoadUntilThePositionBeforeItIsPassedAndNeverMovesTheCursor() {
        let others = [side("listen", .listening, after: 1)]
        XCTAssertEqual(storyStatus(unitOf(["a", "b", "c"], others, cursor: "b"), "listen"), .locked)
        XCTAssertEqual(storyStatus(unitOf(["a", "b", "c"], others, cursor: "c"), "listen"), .unlocked)
        // Unit position unlocks it for the library; it is never current and adds no standard position.
        let unit = unitOf(["a", "b", "c"], others, cursor: "a")
        XCTAssertEqual(unit.otherSkills.first?.status, .unlocked)
        XCTAssertEqual(unit.standardPositions.count, 3)
        XCTAssertEqual(unit.standardPositions.map { $0.status }, [.current, .locked, .locked])
    }

    func testAStandardSkillsRoadStatusIsItsStatus() {
        let unit = unitOf(["a", "b"], [], cursor: "b")
        XCTAssertEqual(unit.standardPositions.flatMap { $0.skills }.map { $0.roadStatus }, [.unlocked, .current])
    }

    @MainActor
    func testPlaybackUnlocksTheOpenedStoriesWithTheNewPosition() async {
        final class Spy: JourneyAnimator {
            var unlocked: [[String]] = []
            func drawEdges(_ edges: [JourneyEdge], storyKeys: [String]) async {}
            func playUnlock(_ skillKeys: [String]) async { unlocked.append(skillKeys) }
        }
        let spy = Spy()
        let transition = JourneyTransition(completedSkillKey: "a", edges: [], unlockedSkillKeys: ["b"], openedStoryKeys: ["s"])
        await playJourneyTransition(transition, animator: spy, reduceMotion: false)
        XCTAssertEqual(spy.unlocked, [["b", "s"]])
    }
}
