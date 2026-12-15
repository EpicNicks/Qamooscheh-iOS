import XCTest
@testable import QDomain

/// Ported from Qamooscheh-Android StoryVinesTest.
final class StoryVinesTests: XCTestCase {
    private let config = RoadLayoutConfig(rowHeight: 190, branchSpread: 110, logicalWidth: 320, nodeHalfWidth: 50)
    private let lane = SideRoadConfig(spurRowHeight: 130, sideOffset: 110, sideHalfWidth: 42)

    private func lesson(_ key: String) -> PathPositionInput {
        PathPositionInput(skills: [PathSkillInput(skillKey: key, title: key, category: .standard)])
    }

    /// `anchor` -1: before the first lesson; nil: no recorded anchor, read as after the last lesson.
    private func story(_ key: String, anchor: Int?) -> PathSkillInput {
        PathSkillInput(skillKey: key, title: key, category: .story, afterPosition: anchor)
    }

    private func unit(_ cursor: String, done: Set<String> = [], _ stories: PathSkillInput...) -> PathUnit {
        computePathProgress(
            [PathUnitInput(unitKey: "u", title: "U", standardPositions: [lesson("a"), lesson("b")], otherSkills: stories)],
            position: PositionKey(unitKey: "u", skillKey: cursor),
            completedSkillKeys: done)[0]
    }

    private func vines(_ unit: PathUnit) -> [StoryVine] {
        let rows = buildRoadRows(unit)
        let inputs: [RoadRowInput] = rows.map { row in
            if case let .side(_, side) = row { return .side(side) }
            return .position(count: 1)
        }
        return storyVines(rows, positions: unit.standardPositions, layout: computeRowsLayout(inputs, config: config, side: lane))
    }

    func testASpurIsGrownOnceItsStoryIsReached() {
        let spurs = vines(unit("b", story("s", anchor: 0), story("t", anchor: 1))).filter { $0.kind == .spur }
        XCTAssertEqual(spurs.map { $0.storyKeys }, [["s"], ["t"]])
        XCTAssertEqual(spurs.map { $0.grown }, [true, false])
    }

    func testStoriesPastTheLastLessonGetAStretchOfRoadDownToThem() {
        let tails = vines(unit("b", story("t", anchor: 1))).filter { $0.kind == .tail }
        XCTAssertEqual(tails.count, 1)
        XCTAssertEqual(tails.first?.grown, false)
        XCTAssertEqual(tails.first?.fromX, tails.first?.toX)
    }

    func testStoriesBeforeTheFirstLessonHangFromAStretchOfRoadDownToIt() {
        let heads = vines(unit("a", story("s", anchor: -1))).filter { $0.kind == .head }
        XCTAssertEqual(heads.count, 1)
        XCTAssertEqual(heads.first?.grown, true)
    }

    func testAStoryWithNoRecordedAnchorHangsFromTheTailNotTheHead() {
        let all = vines(unit("a", story("s", anchor: nil)))
        XCTAssertTrue(all.filter { $0.kind == .head }.isEmpty)
        XCTAssertEqual(all.filter { $0.kind == .tail }.map { $0.storyKeys }, [["s"]])
    }

    func testFinishingALessonReportsTheStoriesItOpened() {
        let before = [unit("a", story("s", anchor: 0))]
        let after = [unit("b", done: ["a"], story("s", anchor: 0))]
        XCTAssertEqual(diffPathProgress(before: before, after: after, completedSkillKey: "a")?.openedStoryKeys, ["s"])
    }
}
