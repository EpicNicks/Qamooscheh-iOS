import XCTest
import QModel
@testable import QData

final class DownloadedCoursesTests: XCTestCase {
    func testContentCourseIsThePinWhenDownloadedElseTheNewestOlderCompleteVersion() throws {
        let store = InMemoryContentStore()
        let pin = CourseRef(code: "fa", version: 5, manifestSha256: "sha5")
        XCTAssertEqual(DownloadedCourses.contentCourse(pin, store: store), pin)

        try ContentStoreKeys.markComplete(store, courseCode: "fa", version: 2, manifestSha256: "sha2")
        try ContentStoreKeys.markComplete(store, courseCode: "fa", version: 3, manifestSha256: "sha3")
        XCTAssertEqual(DownloadedCourses.contentCourse(pin, store: store), CourseRef(code: "fa", version: 3, manifestSha256: "sha3"))
        XCTAssertNil(DownloadedCourses.newest(code: "fa", below: 2, store: store))

        try ContentStoreKeys.markComplete(store, courseCode: "fa", version: 5, manifestSha256: "sha5")
        XCTAssertTrue(DownloadedCourses.isDownloaded(pin, store: store))
        XCTAssertEqual(DownloadedCourses.contentCourse(pin, store: store), pin)
    }
}
