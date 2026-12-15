import XCTest
import QModel
import QDomain
import QData
@testable import QFeatures

/// A course downloaded in part: every unit file is on the device, unit 1's lesson is, unit 2's isn't.
final class PartialCourseReadTests: XCTestCase {
    private let course = CourseRef(code: "fa", version: 3, manifestSha256: "x")

    private func put<T: Encodable>(_ store: InMemoryContentStore, _ key: String, _ value: T) throws {
        try store.write(try QJSON.makeEncoder().encode(value), to: key)
    }

    private func partial() throws -> InMemoryContentStore {
        let store = InMemoryContentStore()
        try put(store, "course/fa/v3/manifest.json", CourseManifest(
            courseCode: "fa", version: 3,
            units: [ManifestRef(id: "u1", path: "units/u1.json"), ManifestRef(id: "u2", path: "units/u2.json")],
            lexemeIndexPath: "lexemes.json"))
        try put(store, "course/fa/v3/units/u1.json", UnitArtifact(
            id: "u1", title: "One", positions: [UnitPosition(skills: [ManifestRef(id: "s1", path: "skills/s1.json")])]))
        try put(store, "course/fa/v3/units/u2.json", UnitArtifact(
            id: "u2", title: "Two", positions: [UnitPosition(skills: [ManifestRef(id: "s2", path: "skills/s2.json")])]))
        try put(store, "course/fa/v3/skills/s1.json", SkillArtifact(id: "s1", title: "Hello"))
        return store
    }

    /// Offline: the CDN can't be reached, so nothing is fetched.
    private func offlineSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 2
        config.timeoutIntervalForResource = 2
        return URLSession(configuration: config)
    }

    func testOfflineAUnitOutsideTheDownloadShowsOnlyItsHeader() async throws {
        let disk = try partial()
        let remote = RemoteContentStore(
            disk: disk, cdnBaseURL: URL(string: "https://cdn.invalid")!, session: offlineSession(), cache: ContentMemoryCache())
        let reader = CourseContentReader(store: remote)
        await reader.prefetchSkills(course)
        let units = try XCTUnwrap(try reader.pathUnits(course))
        XCTAssertEqual(units.map { $0.unitKey }, ["u1", "u2"])
        XCTAssertFalse(units[0].unavailableOffline)
        XCTAssertEqual(units[0].standardPositions.first?.skills.first?.title, "Hello")
        XCTAssertTrue(units[1].unavailableOffline)
        XCTAssertEqual(units[1].title, "Two")
        XCTAssertTrue(units[1].standardPositions.isEmpty)
        // The unit's lessons are still found from its unit file, for a lesson opened by key.
        XCTAssertEqual(try reader.unitKey(course, containing: "s2"), "u2")
        XCTAssertEqual(DownloadChoiceOptions.offlineUnit, "Go online to open this unit")
    }

    func testAFileFetchedThisSessionReadsLikeADownloadedOne() async throws {
        let disk = try partial()
        let cache = ContentMemoryCache()
        let skill = try QJSON.makeEncoder().encode(SkillArtifact(id: "s2", title: "Bye"))
        cache.put(skill, for: "course/fa/v3/skills/s2.json")
        let remote = RemoteContentStore(
            disk: disk, cdnBaseURL: URL(string: "https://cdn.invalid")!, session: offlineSession(), cache: cache)
        let reader = CourseContentReader(store: remote)
        let units = try XCTUnwrap(try reader.pathUnits(course))
        XCTAssertFalse(units[1].unavailableOffline)
        XCTAssertEqual(units[1].standardPositions.first?.skills.first?.title, "Bye")
        // Not written to the device: it doesn't count as downloaded.
        XCTAssertFalse(remote.isOnDisk("course/fa/v3/skills/s2.json"))
    }

    func testWithoutACdnAMissingLessonKeepsItsOldMeaning() throws {
        let reader = CourseContentReader(store: try partial())
        let units = try XCTUnwrap(try reader.pathUnits(course))
        XCTAssertFalse(units[1].unavailableOffline)
        XCTAssertEqual(units[1].standardPositions.first?.skills.first?.title, "s2")
    }
}
