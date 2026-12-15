import XCTest
import QDomain
@testable import QFeatures

@MainActor
final class RoadParsleyPlacementTests: XCTestCase {
    private func placement(compact: Bool, rtl: Bool = false, poses: JourneyRevealModel? = nil) -> RoadParsleyPlacement {
        let theme = PathTheme.standard
        return RoadParsleyPlacement(
            road: PathRoadFixtures.road(compact: compact), width: 320,
            nodeSize: theme.nodeSizeFor(compact: compact), storySize: theme.sideNodeSizeFor(compact: compact),
            rtl: rtl, poses: poses)
    }

    func testEachReachedLeafGrowsAVineOnceDoneAndOnlyTheFirstShowsASeed() {
        let vines = placement(compact: false).vines
        XCTAssertEqual(vines.map { $0.id }, ["vine:a>b1", "vine:a>b2", "vine:b1>c", "vine:b2>c", "vine:c>d1"])
        XCTAssertEqual(vines.map { $0.pose }, [.grown, .grown, .grown, .idle, .idle])
    }

    func testACollapsedForkGrowsOneVine() {
        let vines = placement(compact: true).vines
        XCTAssertEqual(vines.map { $0.id }, ["vine:a>b1,b2", "vine:b1,b2>c", "vine:c>d1,d2"])
        XCTAssertEqual(vines.map { $0.pose }, [.grown, .grown, .idle])
    }

    func testAVineRunsFromUnderOneLeafToJustUnderTheNext() {
        // Compact: 84pt nodes 100.8pt tall, rows 180 apart from 90.
        guard case let .down(x, y, length, endOffsetX) = placement(compact: true).vines[0].shape else {
            return XCTFail("a lesson's vine grows down")
        }
        XCTAssertEqual(x, 160, accuracy: 0.001)
        XCTAssertEqual(y, 90 + 50.4 + 4, accuracy: 0.001)
        XCTAssertEqual(y + length, 270 - 50.4 + 6, accuracy: 0.001)
        XCTAssertEqual(endOffsetX, 0, accuracy: 0.001)
    }

    func testLeavesOpenOnceReached() {
        let leaves = placement(compact: false).leaves
        XCTAssertEqual(leaves.count, 7)
        XCTAssertEqual(leaves.map { $0.pose }, [.open, .open, .open, .open, .closed, .closed, .closed])
        XCTAssertEqual(leaves[0].height, 120, accuracy: 0.001)
        XCTAssertFalse(leaves.contains { $0.stowed })
    }

    func testTheRoadMirrorsRightToLeft() {
        let ltr = placement(compact: false).leaves
        let rtl = placement(compact: false, rtl: true).leaves
        XCTAssertEqual(ltr[1].centreX, 105, accuracy: 0.001)
        XCTAssertEqual(rtl[1].centreX, 215, accuracy: 0.001)
        XCTAssertEqual(rtl[1].centreY, ltr[1].centreY, accuracy: 0.001)
    }

    func testAHeldTransitionKeepsItsVinesAndLeavesBack() {
        let model = JourneyRevealModel()
        model.hold(JourneyTransition(
            completedSkillKey: "a", edges: [JourneyEdge(from: "a", to: "b1"), JourneyEdge(from: "a", to: "b2")],
            unlockedSkillKeys: ["b1", "b2"], openedStoryKeys: []))
        let held = placement(compact: false, poses: model)
        // a's second vine shows no seed while held, so only its first is drawn.
        XCTAssertEqual(held.vines.filter { $0.id.hasPrefix("vine:a>") }.map { $0.pose }, [.idle])
        XCTAssertEqual(held.leaves[1].pose, .closed)
        XCTAssertEqual(held.leaves[2].pose, .closed)
        model.release()
        XCTAssertEqual(placement(compact: false, poses: model).vines, placement(compact: false).vines)
    }

    func testASideVineLeavesTheGrownRoadAndStopsUnderTheStory() {
        let std: (String) -> PathSkillInput = { PathSkillInput(skillKey: $0, title: $0, category: .standard) }
        let unit = computePathProgress(
            [PathUnitInput(
                unitKey: "u", title: "U",
                standardPositions: [PathPositionInput(skills: [std("a")]), PathPositionInput(skills: [std("b")]), PathPositionInput(skills: [std("review")])],
                otherSkills: [PathSkillInput(skillKey: "l0", title: "l0", category: .listening, afterPosition: 0)])],
            position: PositionKey(unitKey: "u", skillKey: "b"), completedSkillKeys: [])[0]
        let theme = PathTheme.standard
        let road = UnitRoad(unit: unit, config: theme.layout, collapseForks: false, sideLane: theme.sideLane)
        let placed = RoadParsleyPlacement(
            road: road, width: 320, nodeSize: theme.nodeSize, storySize: theme.sideNodeSize, rtl: false, poses: nil)
        guard let spur = placed.vines.first(where: { $0.id.hasPrefix("spur") }),
              case let .side(fromX, toX, y) = spur.shape
        else { return XCTFail("the reached story has a side vine") }
        let story = placed.leaves.first { $0.id == "story:l0" }!
        XCTAssertEqual(fromX, 160, accuracy: 0.001)
        XCTAssertEqual(y, story.centreY, accuracy: 0.001)
        XCTAssertEqual(abs(story.centreX - toX), 30, accuracy: 0.001)
        XCTAssertEqual(story.pose, .open)
    }
}
