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

    func testAVineRunsFromUnderTheMiddleOfOneLeafToJustUnderTheNext() {
        // Compact: 126pt nodes 151.2pt tall, rows 230 apart from 115.
        guard case let .down(x, y, length, endOffsetX) = placement(compact: true).vines[0].shape else {
            return XCTFail("a lesson's vine grows down")
        }
        XCTAssertEqual(x, 160, accuracy: 0.001)
        XCTAssertEqual(y, 115, accuracy: 0.001)
        XCTAssertEqual(y + length, 345 - 75.6 + 6, accuracy: 0.001)
        XCTAssertEqual(endOffsetX, 0, accuracy: 0.001)
    }

    func testLeavesOpenOnceReached() {
        let leaves = placement(compact: false).leaves
        XCTAssertEqual(leaves.count, 7)
        XCTAssertEqual(leaves.map { $0.pose }, [.open, .open, .open, .open, .closed, .closed, .closed])
        XCTAssertEqual(leaves[0].height, 180, accuracy: 0.001)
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
        XCTAssertEqual(abs(story.centreX - toX), 45, accuracy: 0.001)
        XCTAssertEqual(story.pose, .open)
    }

    func testRightToLeftEveryLeafVineAndNodeBoxSharesItsNodesCentre() {
        // Leaves are wider than nodes: each must still centre on its node, whatever its own width.
        for compact in [true, false] {
            for rtl in [false, true] {
                let placed = placement(compact: compact, rtl: rtl)
                let leaves = placed.leaves
                for (index, node) in placed.road.layout.nodes.enumerated() {
                    let centre = placed.nodeOrigin(node.x, y: node.y, size: placed.nodeSize).x + placed.nodeSize / 2
                    let mirrored = rtl ? 320 - CGFloat(node.x) : CGFloat(node.x)
                    XCTAssertEqual(centre, min(max(mirrored, placed.nodeSize / 2), 320 - placed.nodeSize / 2), accuracy: 0.001)
                    XCTAssertEqual(leaves[index].centreX, centre, accuracy: 0.001)
                    XCTAssertEqual(placed.nodeOrigin(node.x, y: node.y, size: placed.nodeSize).y + placed.nodeHeight / 2, leaves[index].centreY, accuracy: 0.001)
                }
                for vine in placed.vines where vine.id.hasPrefix("vine:") {
                    guard case let .down(x, y, _, endOffsetX) = vine.shape else { continue }
                    let from = placed.road.layout.nodes.first { abs($0.y - Double(y)) < 0.001 && abs(placed.nodeCentreX($0.x, size: placed.nodeSize) - x) < 0.001 }
                    XCTAssertNotNil(from, "\(vine.id) starts on a node's centre (rtl \(rtl))")
                    let endX = x + endOffsetX
                    XCTAssertTrue(leaves.contains { abs($0.centreX - endX) < 0.001 }, "\(vine.id) ends under a leaf's centre (rtl \(rtl))")
                }
            }
        }
    }

    func testANodesLabelRisesOntoItsLeafOnlyOnceOpen() {
        XCTAssertEqual(leafLabelOffset(open: false, nodeHeight: 180), 0, accuracy: 0.001)
        XCTAssertEqual(leafLabelOffset(open: true, nodeHeight: 180), 36, accuracy: 0.001)
        let model = JourneyRevealModel()
        model.hold(JourneyTransition(
            completedSkillKey: "a", edges: [JourneyEdge(from: "a", to: "b1"), JourneyEdge(from: "a", to: "b2")],
            unlockedSkillKeys: ["b1", "b2"], openedStoryKeys: []))
        let held = placement(compact: false, poses: model)
        let nodes = held.road.layout.nodes
        // The node's label follows its leaf's pose: b1 is held closed, a stays open.
        XCTAssertEqual(held.skillLeafPose(nodes[0]), .open)
        XCTAssertEqual(held.skillLeafPose(nodes[1]), .closed)
        XCTAssertEqual(held.leaves.map { $0.pose }, nodes.map { held.skillLeafPose($0) })
    }
}
