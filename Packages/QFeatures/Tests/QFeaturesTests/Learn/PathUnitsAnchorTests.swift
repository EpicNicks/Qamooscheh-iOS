import XCTest
import QModel
import QDomain
import QData
@testable import QFeatures

/// `pathUnits` anchors each side lesson to the last standard position before it, -1 before the first
/// (Android splitUnitPositions), so a side lesson before the first lesson still sits before it on the road.
final class PathUnitsAnchorTests: XCTestCase {
    private let course = CourseRef(code: "fa", version: 3, manifestSha256: "x")

    private func put<T: Encodable>(_ store: InMemoryContentStore, _ key: String, _ value: T) throws {
        try store.write(try QJSON.makeEncoder().encode(value), to: key)
    }

    private func reader() throws -> CourseContentReader {
        let store = InMemoryContentStore()
        try put(store, "course/fa/v3/manifest.json", CourseManifest(
            courseCode: "fa", version: 3, units: [ManifestRef(id: "u", path: "units/u.json")], lexemeIndexPath: "lexemes.json"))
        func ref(_ id: String) -> ManifestRef { ManifestRef(id: id, path: "skills/\(id).json") }
        try put(store, "course/fa/v3/units/u.json", UnitArtifact(
            id: "u", title: "U",
            positions: [
                UnitPosition(skills: [ref("early")]),
                UnitPosition(skills: [ref("a")]),
                UnitPosition(skills: [ref("b1"), ref("b2")]),
                UnitPosition(skills: [ref("mid")]),
                UnitPosition(skills: [ref("c"), ref("same")]),
                UnitPosition(skills: [ref("late")]),
            ]))
        for id in ["a", "b1", "b2", "c"] {
            try put(store, "course/fa/v3/skills/\(id).json", SkillArtifact(id: id, title: id))
        }
        try put(store, "course/fa/v3/skills/early.json", SkillArtifact(id: "early", title: "early", category: .story))
        try put(store, "course/fa/v3/skills/mid.json", SkillArtifact(id: "mid", title: "mid", category: .listening))
        try put(store, "course/fa/v3/skills/same.json", SkillArtifact(id: "same", title: "same", category: .story))
        try put(store, "course/fa/v3/skills/late.json", SkillArtifact(id: "late", title: "late", category: .story))
        return CourseContentReader(store: store)
    }

    func testEachSideLessonRemembersTheLastStandardPositionBeforeItAndMinusOneBeforeTheFirst() throws {
        let units = try XCTUnwrap(try reader().pathUnits(course))
        let others = units[0].otherSkills
        XCTAssertEqual(others.map { $0.skillKey }, ["early", "mid", "same", "late"])
        XCTAssertEqual(others.map { $0.afterPosition }, [-1, 1, 2, 2])
    }

    func testASideLessonBeforeTheFirstLessonStillSitsBeforeIt() throws {
        let inputs = try XCTUnwrap(try reader().pathUnits(course))
        let unit = computePathProgress(inputs, position: PositionKey(unitKey: "u", skillKey: "a"))[0]
        let summary = buildRoadRows(unit).map { row -> String in
            switch row {
            case .position(let i): return "p\(i)"
            case .side(let skill, _): return "s:\(skill.skillKey)"
            }
        }
        XCTAssertEqual(summary, ["s:early", "p0", "p1", "s:mid", "p2", "s:same", "s:late"])
    }
}
