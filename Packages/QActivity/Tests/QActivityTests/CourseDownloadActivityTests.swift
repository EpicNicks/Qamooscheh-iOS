import XCTest
@testable import QActivity

final class CourseDownloadActivityTests: XCTestCase {
    func testSizeUnderOneMegabyte() {
        XCTAssertEqual(CourseDownloadActivityText.size(bytes: 0, approximate: false), "under 1 MB")
        XCTAssertEqual(CourseDownloadActivityText.size(bytes: 999_999, approximate: false), "under 1 MB")
        XCTAssertEqual(CourseDownloadActivityText.size(bytes: 999_999, approximate: true), "under 1 MB")
    }

    func testSizeRoundsToWholeMegabytes() {
        XCTAssertEqual(CourseDownloadActivityText.size(bytes: 1_000_000, approximate: false), "1 MB")
        XCTAssertEqual(CourseDownloadActivityText.size(bytes: 12_499_999, approximate: false), "12 MB")
        XCTAssertEqual(CourseDownloadActivityText.size(bytes: 12_500_000, approximate: false), "13 MB")
    }

    func testApproximateSize() {
        XCTAssertEqual(CourseDownloadActivityText.size(bytes: 12_000_000, approximate: true), "about 12 MB")
    }

    func testFilesUnknownUntilTotalKnown() {
        XCTAssertNil(CourseDownloadActivityText.files(done: 0, total: 0))
        XCTAssertEqual(CourseDownloadActivityText.files(done: 3, total: 10), "3 of 10 files")
    }

    func testTextJoinsSizeAndFiles() {
        let content = CourseDownloadActivityContent(done: 3, total: 10, bytes: 12_000_000)
        XCTAssertEqual(content.text, "12 MB \u{00B7} 3 of 10 files")
    }

    func testTextWithOnlyOnePart() {
        XCTAssertEqual(CourseDownloadActivityContent(done: 0, total: 0, bytes: 5_000_000, approximate: true).text, "about 5 MB")
        XCTAssertEqual(CourseDownloadActivityContent(done: 1, total: 4).text, "1 of 4 files")
    }

    func testNoTextWhenNothingKnown() {
        XCTAssertNil(CourseDownloadActivityContent(done: 0, total: 0).text)
    }

    func testTitle() {
        XCTAssertEqual(CourseDownloadActivityContent(done: 0, total: 0).title, "Downloading your course")
    }

    func testIndeterminateUntilTotalKnown() {
        let unknown = CourseDownloadActivityContent(done: 0, total: 0)
        XCTAssertTrue(unknown.isIndeterminate)
        XCTAssertEqual(unknown.fraction, 0)
        let known = CourseDownloadActivityContent(done: 5, total: 20)
        XCTAssertFalse(known.isIndeterminate)
        XCTAssertEqual(known.fraction, 0.25, accuracy: 0.0001)
        XCTAssertEqual(CourseDownloadActivityContent(done: 30, total: 20).fraction, 1)
    }

    func testContentRoundTrips() throws {
        let content = CourseDownloadActivityContent(done: 2, total: 9, bytes: 3_000_000, approximate: true, phase: .cancelled)
        let decoded = try JSONDecoder().decode(CourseDownloadActivityContent.self, from: JSONEncoder().encode(content))
        XCTAssertEqual(decoded, content)
    }

    @MainActor
    func testCancelReachesHandler() {
        var got: (String, Int, String)?
        CourseDownloadCancel.handler = { code, version, sha in got = (code, version, sha) }
        defer { CourseDownloadCancel.handler = nil }
        CourseDownloadCancel.cancel(courseCode: "fa", version: 7, manifestSha256: "abc")
        XCTAssertEqual(got?.0, "fa")
        XCTAssertEqual(got?.1, 7)
        XCTAssertEqual(got?.2, "abc")
    }
}
