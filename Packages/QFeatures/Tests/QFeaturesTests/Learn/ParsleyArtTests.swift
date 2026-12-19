import XCTest
@testable import QFeatures

final class ParsleyArtTests: XCTestCase {
    func testLeafArtboardMatchesAndroid() {
        XCTAssertEqual(LeafArtboard.size, 400)
        XCTAssertEqual(LeafArtboard.stemX, 200)
        XCTAssertEqual(LeafArtboard.height, 243)
        XCTAssertEqual(LeafArtboard.leafCentreY, 233)
        XCTAssertEqual(LeafArtboard.budCentreY, 135)
    }

    func testBabyLeafIsWiderAndCentred() {
        XCTAssertEqual(LeafKind.parsle.height, 243)
        XCTAssertEqual(LeafKind.parsle.leafCentreY, 233)
        XCTAssertEqual(LeafKind.basics.height, 272)
        XCTAssertEqual(LeafKind.basics.leafCentreY, 200)
        XCTAssertEqual(LeafKind.basics.leafTopY, 108)
        // Open, the baby leaf sits on the node's centre; closed, both share the bud.
        XCTAssertEqual(LeafFocus.focus(0, kind: .basics), 200)
        XCTAssertEqual(LeafFocus.focus(1, kind: .basics), 135)
    }

    func testVineNumbersAreArtboardUnits() {
        let numbers = ParsleyRive.vineNumbers(VineShape(startX: 22, startY: 11, length: 44, endOffsetX: -8.8))
        XCTAssertEqual(numbers.map(\.name), ["startX", "startY", "length", "endOffsetX", "amplitude"])
        let values = numbers.map(\.value)
        XCTAssertEqual(values[0], 100, accuracy: 0.001)
        XCTAssertEqual(values[1], 50, accuracy: 0.001)
        XCTAssertEqual(values[2], 200, accuracy: 0.001)
        XCTAssertEqual(values[3], -40, accuracy: 0.001)
        XCTAssertEqual(values[4], 28)
    }

    func testVineScaleIsPixelsPerUnit() {
        XCTAssertEqual(ParsleyRive.vineScaleFactor(displayScale: 3), 0.66, accuracy: 0.0001)
    }

    func testNearScreenWithinFifteenPercent() {
        // 1000pt screen: 150pt margin either side.
        XCTAssertTrue(ParsleyRive.isNearScreen(top: 0, height: 100, screenHeight: 1000))
        XCTAssertTrue(ParsleyRive.isNearScreen(top: 1149, height: 100, screenHeight: 1000))
        XCTAssertFalse(ParsleyRive.isNearScreen(top: 1150, height: 100, screenHeight: 1000))
        XCTAssertTrue(ParsleyRive.isNearScreen(top: -249, height: 100, screenHeight: 1000))
        XCTAssertFalse(ParsleyRive.isNearScreen(top: -250, height: 100, screenHeight: 1000))
    }

    func testSteps() {
        // Resting: nothing until it has fired, then a fresh instance.
        XCTAssertEqual(ParsleyRive.step(resting: true, finished: false, fired: false), .none)
        XCTAssertEqual(ParsleyRive.step(resting: true, finished: false, fired: true), .startOver)
        // Playing: fire once.
        XCTAssertEqual(ParsleyRive.step(resting: false, finished: false, fired: false), .play)
        XCTAssertEqual(ParsleyRive.step(resting: false, finished: false, fired: true), .none)
        // Finished before the view existed: skip to the end once.
        XCTAssertEqual(ParsleyRive.step(resting: false, finished: true, fired: false), .skipToEnd)
        XCTAssertEqual(ParsleyRive.step(resting: false, finished: true, fired: true), .none)
    }

    func testSkipAdvancesZeroThenThreeTimesFiveSeconds() {
        XCTAssertEqual(ParsleyRive.skipAdvances, [0, 5, 5, 5])
    }

    func testRiveFilesAreBundled() throws {
        let leaf = try XCTUnwrap(ParsleyRive.url(ParsleyRive.leafFile, in: ParsleyRive.bundle))
        let vine = try XCTUnwrap(ParsleyRive.url(ParsleyRive.vineFile, in: ParsleyRive.bundle))
        let baby = try XCTUnwrap(ParsleyRive.url(ParsleyRive.babyLeafFile, in: ParsleyRive.bundle))
        XCTAssertEqual(try Data(contentsOf: baby).count, 90105)
        XCTAssertEqual(try Data(contentsOf: leaf).count, 72285)
        XCTAssertEqual(try Data(contentsOf: vine).count, 18036)
    }
}
