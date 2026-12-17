import XCTest
import QModel
@testable import QDomain

final class LetterTraceTests: XCTestCase {
    private let size = traceGrid

    /// Columns `x`, rows `y`.
    private func rect(_ x: Range<Int>, _ y: Range<Int>) -> [Bool] {
        (0..<(size * size)).map { x.contains($0 % size) && y.contains($0 / size) }
    }

    private var alef: [Bool] { rect(30..<34, 8..<56) }

    func testScoring() {
        XCTAssertTrue(scoreTrace(letter: alef, drawing: rect(31..<33, 10..<54)).passed)
        XCTAssertFalse(scoreTrace(letter: alef, drawing: rect(31..<33, 8..<20)).passed, "too little of it")
        let scribble = scoreTrace(letter: alef, drawing: rect(0..<size, 0..<size))
        XCTAssertEqual(scribble.coverage, 1, accuracy: 1e-9)
        XCTAssertFalse(scribble.passed)
        XCTAssertFalse(scoreTrace(letter: alef, drawing: rect(5..<9, 8..<56)).passed, "somewhere else")
        XCTAssertEqual(scoreTrace(letter: alef, drawing: rect(0..<0, 0..<0)), TraceScore(coverage: 0, precision: 0))
    }

    func testALetterWithoutItsDotIsNotThatLetter() {
        let line = rect(10..<54, 28..<32)
        let dot = rect(30..<34, 40..<44)
        let be = line.indices.map { line[$0] || dot[$0] }
        XCTAssertTrue(scoreTrace(letter: be, drawing: line).passed, "the dot is too small to fail the score")
        XCTAssertEqual(checkLetterTrace(letter: be, drawing: line), .partMissing)
        XCTAssertEqual(checkLetterTrace(letter: be, drawing: be), .passed)
        XCTAssertEqual(checkLetterTrace(letter: be, drawing: rect(0..<4, 0..<60)), .off)
        XCTAssertEqual(letterParts(be, size: size).map { $0.count }, [176, 16])
    }

    func testADrawingAsksForEachListedForm() {
        let steps = drawingSteps(BasicsDrawing(key: "draw", title: "Draw", glyphs: [
            BasicsGlyph(letter: "\u{0627}", forms: ["isolated", "final"]),
            BasicsGlyph(letter: "\u{0628}", forms: ["isolated", "initial", "medial", "final"]),
        ]))
        XCTAssertEqual(steps.map { $0.glyph }, [
            "\u{0627}", "\u{0640}\u{0627}", "\u{0628}", "\u{0628}\u{0640}", "\u{0640}\u{0628}\u{0640}", "\u{0640}\u{0628}",
        ])
        XCTAssertEqual(steps.map { $0.form }, [.isolated, .final, .isolated, .initial, .medial, .final])
    }

    func testDrawingsAreReadFromTheArtifact() throws {
        let json = #"{"lessons":[{"key":"a","title":"A","drawings":[{"key":"draw-a","title":"Draw","glyphs":[{"letter":"x","forms":["isolated"]}]}]},{"key":"b","title":"B"}]}"#
        let lessons = try JSONDecoder().decode(BasicsArtifact.self, from: Data(json.utf8)).lessons
        XCTAssertEqual(lessons[0].drawings.first?.glyphs.first?.forms, ["isolated"])
        XCTAssertEqual(lessons[1].drawings, [])
    }
}
