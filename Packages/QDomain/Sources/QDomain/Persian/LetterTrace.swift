import Foundation

// Trace-the-letter (Android LetterTrace.kt): the learner draws over a faint letter, and the drawing is scored against the
// letter's shape on a small square grid. Pure, so the thresholds can be tested.

/// The grid both the letter and the drawing are rasterized to.
public let traceGrid = 64

/// How much of the letter a trace has to cover, and how much of the trace has to stay on it.
let traceMinCoverage = 0.6
let traceMinPrecision = 0.55
/// How much of each separate piece of a letter has to be covered.
private let partMinCoverage = 0.5

/// `coverage`: the share of the letter's cells the drawing went over. `precision`: the share of the drawing that stayed on
/// (or right by) the letter. Scribbling everywhere covers the letter but fails precision.
public struct TraceScore: Equatable, Sendable {
    public let coverage: Double
    public let precision: Double
    public var passed: Bool { coverage >= traceMinCoverage && precision >= traceMinPrecision }
}

/// Both masks are `size`×`size`, row-major. The letter is widened by `tolerance` cells before the drawing's precision is
/// checked, since a finger is wider than a pen stroke.
public func scoreTrace(letter: [Bool], drawing: [Bool], size: Int = traceGrid, tolerance: Int = 3) -> TraceScore {
    precondition(letter.count == size * size && drawing.count == size * size)
    let letterCells = letter.filter { $0 }.count
    let drawnCells = drawing.filter { $0 }.count
    guard letterCells > 0, drawnCells > 0 else { return TraceScore(coverage: 0, precision: 0) }
    let near = dilate(letter, size: size, radius: tolerance)
    let drawnNearLetter = dilate(drawing, size: size, radius: tolerance)
    let covered = letter.indices.filter { letter[$0] && drawnNearLetter[$0] }.count
    let onLetter = drawing.indices.filter { drawing[$0] && near[$0] }.count
    return TraceScore(coverage: Double(covered) / Double(letterCells), precision: Double(onLetter) / Double(drawnCells))
}

public enum TraceResult: Equatable, Sendable {
    case passed
    /// The line is good but a separate piece, usually a dot, wasn't drawn: without it this is another letter.
    case partMissing
    case off
}

/// `scoreTrace`, and every separate piece of the letter drawn: be, pe and te differ only in their dots, which are too small
/// to count for much in the score.
public func checkLetterTrace(letter: [Bool], drawing: [Bool], size: Int = traceGrid, tolerance: Int = 3) -> TraceResult {
    guard scoreTrace(letter: letter, drawing: drawing, size: size, tolerance: tolerance).passed else { return .off }
    // A dot is small and near the line, so a piece is checked against the drawing itself, barely widened.
    let drawn = dilate(drawing, size: size, radius: 1)
    let whole = letterParts(letter, size: size).allSatisfy { part in
        Double(part.filter { drawn[$0] }.count) >= Double(part.count) * partMinCoverage
    }
    return whole ? .passed : .partMissing
}

/// The letter's separate pieces (its line, its dots), each as its cells. Specks from the rasterizing don't count.
func letterParts(_ letter: [Bool], size: Int) -> [[Int]] {
    var seen = [Bool](repeating: false, count: letter.count)
    var parts: [[Int]] = []
    for start in letter.indices where letter[start] && !seen[start] {
        var part = [start]
        seen[start] = true
        var next = 0
        while next < part.count {
            let cell = part[next]
            next += 1
            for y in max(0, cell / size - 1)...min(size - 1, cell / size + 1) {
                for x in max(0, cell % size - 1)...min(size - 1, cell % size + 1) {
                    let at = y * size + x
                    if letter[at] && !seen[at] {
                        seen[at] = true
                        part.append(at)
                    }
                }
            }
        }
        if part.count >= 4 { parts.append(part) }
    }
    return parts
}

/// Every cell within `radius` (square neighbourhood) of a set cell.
func dilate(_ mask: [Bool], size: Int, radius: Int) -> [Bool] {
    guard radius > 0 else { return mask }
    var out = [Bool](repeating: false, count: mask.count)
    for cell in mask.indices where mask[cell] {
        for y in max(0, cell / size - radius)...min(size - 1, cell / size + radius) {
            for x in max(0, cell % size - radius)...min(size - 1, cell % size + radius) { out[y * size + x] = true }
        }
    }
    return out
}
