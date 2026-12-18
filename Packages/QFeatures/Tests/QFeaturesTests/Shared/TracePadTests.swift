import XCTest
import CoreText
import QDomain
@testable import QFeatures

/// Letters rendered in the app's own Persian face.
final class TracePadTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        var root = URL(fileURLWithPath: #filePath)
        while root.path != "/", !FileManager.default.fileExists(atPath: root.appendingPathComponent("App/Resources/Fonts").path) {
            root.deleteLastPathComponent()
        }
        CTFontManagerRegisterFontsForURL(root.appendingPathComponent("App/Resources/Fonts/Vazirmatn[wght].ttf") as CFURL, .process, nil)
    }

    private func moved(_ mask: [Bool], _ dx: Int, _ dy: Int) -> [Bool] {
        mask.indices.map { i in
            let x = i % traceGrid - dx, y = i / traceGrid - dy
            return (0..<traceGrid).contains(x) && (0..<traceGrid).contains(y) && mask[y * traceGrid + x]
        }
    }

    func testEveryFormPassesWhenDrawnTwoCellsOff() {
        var failed: [String] = []
        for letter in abjadLetters {
            for form in LetterForm.allCases {
                let mask = traceMasks(glyph: letterInForm(letter, form), strokes: []).letter
                XCTAssertGreaterThan(mask.filter { $0 }.count, 40, "\(letter.nameRomanized) \(form) is drawn")
                for (dx, dy) in [(0, 0), (2, 0), (-2, 0), (0, 2), (0, -2)]
                where checkLetterTrace(letter: mask, drawing: moved(mask, dx, dy)) != .passed {
                    failed.append("\(letter.nameRomanized) \(form) \(dx),\(dy)")
                }
            }
        }
        XCTAssertEqual(failed, [])
    }

    private func check(_ glyph: String, _ strokes: [TraceStroke]) -> TraceResult {
        let masks = traceMasks(glyph: glyph, strokes: strokes)
        return checkLetterTrace(letter: masks.letter, drawing: masks.drawing)
    }

    func testAStrokeDownTheMiddleTracesAlef() {
        let down = { (x: Double) in (0...20).map { CGPoint(x: x, y: 0.25 + Double($0) * 0.025) } }
        XCTAssertEqual(check("\u{0627}", [down(0.5)]), .passed)
        XCTAssertEqual(check("\u{0627}", [down(0.1)]), .off)
        XCTAssertEqual(check("\u{0627}", []), .off)
    }

    /// The dot of be is below its line: a letter drawn upside down would have it above.
    func testLettersAreTheRightWayUp() {
        let mask = traceMasks(glyph: "\u{0628}", strokes: []).letter
        let rows = (0..<traceGrid).filter { y in (0..<traceGrid).contains { mask[y * traceGrid + $0] } }
        let low = mask[(rows.last! * traceGrid)..<((rows.last! + 1) * traceGrid)].filter { $0 }.count
        XCTAssertLessThan(low, 8, "the last row is the tip of the dot")
        XCTAssertFalse(rows.isEmpty)
    }
}
