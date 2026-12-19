import XCTest
import QModel
@testable import QFeatures

final class BasicsRoadPlacementTests: XCTestCase {
    private func drawing(_ key: String) -> BasicsDrawing { BasicsDrawing(key: key, title: key, glyphs: []) }

    private lazy var lessons = [
        BasicsLesson(key: "a", title: "A", drawings: [drawing("draw-a")]),
        BasicsLesson(key: "b", title: "B"),
        BasicsLesson(key: "c", title: "C", drawings: [drawing("draw-c")]),
        BasicsLesson(key: "d", title: "D"),
    ]

    func testLessonsRunStraightDownAndDrawingsAlternateInTheGaps() {
        let placement = BasicsRoadPlacement(lessons: lessons, width: 360)
        XCTAssertEqual(placement.lessonWidth, 120)
        XCTAssertEqual(placement.pitch, 150)
        XCTAssertEqual(placement.lessonY(0), 75)
        XCTAssertEqual(placement.lessonY(1), 225)
        let drawings = placement.drawings
        XCTAssertEqual(drawings.map(\.drawing.key), ["draw-a", "draw-c"])
        XCTAssertEqual(drawings.map(\.left), [true, false])
        // Halfway between its lesson and the next, beside the vine and clear of both leaves.
        XCTAssertEqual(placement.drawingY(drawings[0]), 150)
        XCTAssertLessThan(placement.drawingX(drawings[0]), placement.centre - placement.lessonWidth / 2)
        XCTAssertGreaterThan(placement.drawingX(drawings[1]), placement.centre + placement.lessonWidth / 2)
        XCTAssertEqual(placement.height, 600)
    }

    func testVinesJoinEachLessonAndReachEachDrawingDiagonally() {
        let placement = BasicsRoadPlacement(lessons: lessons, width: 360)
        let vines = placement.vines
        XCTAssertEqual(vines.map(\.id), ["basics:a", "basics:b", "basics:c", "basics:draw-a", "basics:draw-c"])
        guard case let .down(x, y, _, offset) = vines[0].shape else { return XCTFail("a vine down") }
        XCTAssertEqual(x, 180)
        XCTAssertEqual(y, 75)
        XCTAssertEqual(offset, 0)
        guard case let .down(_, _, length, sideways) = vines[3].shape else { return XCTFail("a vine down") }
        XCTAssertLessThan(sideways, 0)
        XCTAssertGreaterThan(length, 0)
        XCTAssertLessThan(length, placement.pitch / 2)
    }

    func testANarrowScreenKeepsDrawingsOnIt() {
        let placement = BasicsRoadPlacement(lessons: lessons, width: 280)
        for placed in placement.drawings {
            XCTAssertGreaterThanOrEqual(placement.drawingX(placed) - placement.drawingWidth / 2, 0)
            XCTAssertLessThanOrEqual(placement.drawingX(placed) + placement.drawingWidth / 2, 280)
        }
    }

    func testALastLessonWithADrawingLeavesRoomBelow() {
        let placement = BasicsRoadPlacement(lessons: [BasicsLesson(key: "a", title: "A", drawings: [drawing("d")])], width: 360)
        XCTAssertEqual(placement.height, 225)
    }
}
