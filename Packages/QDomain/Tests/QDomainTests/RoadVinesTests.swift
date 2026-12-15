import XCTest
@testable import QDomain

/// Ported from Qamooscheh-Android RoadVinesTest.
final class RoadVinesTests: XCTestCase {
    private let config = RoadLayoutConfig(rowHeight: 190, branchSpread: 110, logicalWidth: 320, nodeHalfWidth: 50)
    private let lane = SideRoadConfig(spurRowHeight: 130, sideOffset: 110, sideHalfWidth: 42)

    private func skill(_ key: String, completed: Bool = false, stowed: Bool = false) -> PathSkill {
        PathSkill(
            skillKey: key, title: key, category: .standard, arc: nil, unitKey: "u",
            status: .unlocked, completed: completed, positionIndex: nil, stowed: stowed)
    }

    private func position(_ index: Int, _ status: SkillStatus, _ skills: PathSkill...) -> PathPosition {
        PathPosition(positionIndex: index, status: status, skills: skills)
    }

    private func vines(_ positions: [PathPosition], collapse: Bool = true) -> [RoadVine] {
        let rows = positions.map { RoadRowInput.position(count: collapse ? 1 : $0.skills.count) }
        return roadVines(positions, layout: computeRowsLayout(rows, config: config, side: lane))
    }

    private struct KeysGrown: Equatable {
        var keys: [String]
        var grown: Bool
    }

    func testAPassedLessonGrowsTheCurrentOneIsASeedAnUnreachedOneHasNothing() {
        let result = vines([
            position(0, .unlocked, skill("a", completed: true)),
            position(1, .current, skill("b")),
            position(2, .locked, skill("c")),
            position(3, .locked, skill("d")),
        ])
        XCTAssertEqual(result.map { KeysGrown(keys: $0.skillKeys, grown: $0.grown) },
                       [KeysGrown(keys: ["a"], grown: true), KeysGrown(keys: ["b"], grown: false)])
    }

    func testACollapsedForkHasOneVineHoweverManyOfItsLessonsAreFinished() {
        let result = vines([
            position(0, .unlocked, skill("a", completed: true), skill("b"), skill("c", completed: true)),
            position(1, .current, skill("d")),
        ])
        XCTAssertEqual(result.map { KeysGrown(keys: $0.skillKeys, grown: $0.grown) },
                       [KeysGrown(keys: ["a", "b", "c"], grown: true)])
    }

    func testACollapsedForkWithNothingFinishedIsASeed() {
        let result = vines([
            position(0, .current, skill("a"), skill("b")),
            position(1, .locked, skill("c")),
        ])
        XCTAssertEqual(result.map { $0.grown }, [false])
    }

    func testALessonPassedWhileStowedStaysASeed() {
        let result = vines([
            position(0, .unlocked, skill("a", stowed: true)),
            position(1, .current, skill("b")),
        ])
        XCTAssertEqual(result.map { $0.grown }, [false])
    }

    func testASpreadForkGetsAVineFromEachBranchAndOneSeedPerLessonTowardsSeveralTargets() {
        let result = vines([
            position(0, .current, skill("a")),
            position(1, .locked, skill("b"), skill("c")),
        ], collapse: false)
        XCTAssertEqual(result.map { $0.toSkillKeys }, [["b"], ["c"]])
        XCTAssertEqual(result.map { $0.showsSeed }, [true, false])
    }

    func testTheLastPositionOfAUnitHasNoVine() {
        XCTAssertEqual(vines([position(0, .current, skill("a"))]), [])
    }
}
