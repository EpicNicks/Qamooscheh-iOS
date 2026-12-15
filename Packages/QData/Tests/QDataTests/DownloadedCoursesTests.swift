import XCTest
import QModel
@testable import QData

final class DownloadedCoursesTests: XCTestCase {
    func testContentCourseIsThePinWhenUsableElseTheNewestUsableOlderVersion() throws {
        let store = InMemoryContentStore()
        let pin = CourseRef(code: "fa", version: 5, manifestSha256: "sha5")
        XCTAssertEqual(DownloadedCourses.contentCourse(pin, store: store), pin)

        try ContentStoreKeys.markComplete(store, courseCode: "fa", version: 2, manifestSha256: "sha2")
        try ContentStoreKeys.markComplete(store, courseCode: "fa", version: 3, manifestSha256: "sha3")
        // v3 is an update of v2 whose selection isn't in: v2 stays in use.
        XCTAssertEqual(DownloadedCourses.contentCourse(pin, store: store), CourseRef(code: "fa", version: 2, manifestSha256: "sha2"))
        try ContentStoreKeys.markUsable(store, courseCode: "fa", version: 3, manifestSha256: "sha3")
        XCTAssertEqual(DownloadedCourses.contentCourse(pin, store: store), CourseRef(code: "fa", version: 3, manifestSha256: "sha3"))
        XCTAssertNil(DownloadedCourses.newest(code: "fa", below: 2, store: store))

        try ContentStoreKeys.markComplete(store, courseCode: "fa", version: 5, manifestSha256: "sha5")
        XCTAssertFalse(DownloadedCourses.isDownloaded(pin, store: store))
        try ContentStoreKeys.markUsable(store, courseCode: "fa", version: 5, manifestSha256: "sha5")
        XCTAssertTrue(DownloadedCourses.isDownloaded(pin, store: store))
        XCTAssertEqual(DownloadedCourses.contentCourse(pin, store: store), pin)
    }

    func testAFirstDownloadIsUsableOnceItsBaseIsIn() throws {
        let store = InMemoryContentStore()
        let pin = CourseRef(code: "fa", version: 3, manifestSha256: "sha3")
        XCTAssertFalse(DownloadedCourses.isDownloaded(pin, store: store))
        try ContentStoreKeys.markComplete(store, courseCode: "fa", version: 3, manifestSha256: "sha3")
        XCTAssertTrue(DownloadedCourses.isDownloaded(pin, store: store))
        XCTAssertEqual(DownloadedCourses.contentCourse(pin, store: store), pin)
    }

    func testAUsableMarkerForAnotherManifestDoesNotCount() throws {
        let store = InMemoryContentStore()
        try ContentStoreKeys.markComplete(store, courseCode: "fa", version: 2, manifestSha256: "sha2")
        try ContentStoreKeys.markComplete(store, courseCode: "fa", version: 3, manifestSha256: "sha3")
        try ContentStoreKeys.markUsable(store, courseCode: "fa", version: 3, manifestSha256: "other")
        XCTAssertFalse(DownloadedCourses.isDownloaded(CourseRef(code: "fa", version: 3, manifestSha256: "sha3"), store: store))
    }
    func testAVersionMadeWholeBeforeTheUsableMarkerStaysInUse() throws {
        let store = InMemoryContentStore()
        try ContentStoreKeys.markComplete(store, courseCode: "fa", version: 1, manifestSha256: "sha1")
        try ContentStoreKeys.markComplete(store, courseCode: "fa", version: 2, manifestSha256: "sha2")
        // An older app recorded v2's selection but knew no `.usable`.
        let selection = DownloadSelection(text: .units(["u1"]))
        try store.write(try JSONEncoder().encode(selection), to: ContentStoreKeys.selectionMarker(courseCode: "fa", version: 2))
        let pin = CourseRef(code: "fa", version: 2, manifestSha256: "sha2")
        XCTAssertTrue(DownloadedCourses.isDownloaded(pin, store: store))
        XCTAssertEqual(DownloadedCourses.contentCourse(pin, store: store), pin)
        let next = CourseRef(code: "fa", version: 3, manifestSha256: "sha3")
        XCTAssertEqual(DownloadedCourses.contentCourse(next, store: store), pin)
    }
}
