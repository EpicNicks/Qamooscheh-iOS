import XCTest
import QModel
import QData
@testable import QFeatures

final class CourseDownloadBannerTests: XCTestCase {
    private let v3 = CourseRef(code: "fa", version: 3, manifestSha256: "a")
    private let v4 = CourseRef(code: "fa", version: 4, manifestSha256: "b")
    private let other = CourseRef(code: "ja", version: 1, manifestSha256: "c")

    // MARK: Which download shows

    func testTheBannerShowsTheActiveCoursesDownloadOfAnyVersion() {
        let statuses = [
            "fa": CourseDownloadStatus(course: v4, kind: .update, state: .downloading(done: 2, total: 9)),
            "ja": CourseDownloadStatus(course: other, kind: .first, state: .failed),
        ]
        XCTAssertEqual(courseDownloadBannerStatus(statuses, course: v3)?.course, v4, "an update of the version in use")
        XCTAssertEqual(courseDownloadBannerStatus(statuses, course: other)?.state, .failed)
        XCTAssertNil(courseDownloadBannerStatus(statuses, course: nil))
        XCTAssertNil(courseDownloadBannerStatus([:], course: v3))
    }

    // MARK: Progress bar

    func testProgressIsIndeterminateUntilTheTotalIsKnown() {
        XCTAssertEqual(CourseDownloadBannerProgress(.queued), .indeterminate)
        XCTAssertEqual(CourseDownloadBannerProgress(.downloading(done: 0, total: 0)), .indeterminate)
        XCTAssertEqual(CourseDownloadBannerProgress(.downloading(done: 10, total: 40)), .fraction(0.25))
        XCTAssertEqual(CourseDownloadBannerProgress(.downloading(done: 50, total: 40)), .fraction(1))
    }

    func testOnlyADownloadHasAProgressBar() {
        let still: [CourseDownloadState] = [.complete, .waiting(offline: true), .waiting(offline: false), .failed, .cancelled, .awaitingApproval(v4)]
        for state in still {
            XCTAssertEqual(CourseDownloadBannerProgress(state), CourseDownloadBannerProgress.none, "\(state)")
        }
    }

    // MARK: Buttons

    func testEachStateOffersAndroidsButton() {
        XCTAssertEqual(CourseDownloadState.waiting(offline: true).action?.label, "Try now")
        XCTAssertEqual(CourseDownloadState.failed.action?.label, "Try again")
        XCTAssertEqual(CourseDownloadState.awaitingApproval(v4).action?.label, "Download")
        XCTAssertNil(CourseDownloadState.downloading(done: 1, total: 2).action)
    }

    // MARK: VoiceOver

    func testAnAnnouncementOnEachChangeOfStateNotOnProgressTicks() {
        XCTAssertEqual(courseDownloadAnnouncement(from: nil, to: .queued), "Downloading your course\u{2026}")
        XCTAssertNil(courseDownloadAnnouncement(from: .queued, to: .downloading(done: 0, total: 0)))
        XCTAssertNil(courseDownloadAnnouncement(from: .downloading(done: 0, total: 0), to: .downloading(done: 3, total: 40)))
        XCTAssertNil(courseDownloadAnnouncement(from: .downloading(done: 3, total: 40), to: .downloading(done: 4, total: 40)))
        XCTAssertEqual(
            courseDownloadAnnouncement(from: .downloading(done: 4, total: 40), to: .waiting(offline: true)),
            "Waiting for a connection to download your course\u{2026}")
        XCTAssertEqual(courseDownloadAnnouncement(from: .waiting(offline: true), to: .failed), "Couldn't download this course.")
        XCTAssertNotNil(courseDownloadAnnouncement(from: .waiting(offline: true), to: .waiting(offline: false)))
        XCTAssertNil(courseDownloadAnnouncement(from: .failed, to: nil), "the banner going away says nothing")
    }

    func testTheShellsAnnouncerSaysEachChangeOnceAndNothingUnderALesson() {
        var announcer = CourseDownloadAnnouncer()
        XCTAssertNil(announcer.next(.downloading(done: 1, total: 9), covered: false), "where it starts is not a change")
        XCTAssertNil(announcer.next(.downloading(done: 2, total: 9), covered: false), "a progress tick")
        XCTAssertEqual(announcer.next(.waiting(offline: true), covered: false), "Waiting for a connection to download your course\u{2026}")
        XCTAssertNil(announcer.next(.waiting(offline: true), covered: false), "the same state again")
        XCTAssertNil(announcer.next(.failed, covered: true), "a lesson covers the tabs")
        XCTAssertNil(announcer.next(.failed, covered: false), "not said late once the lesson goes")
        XCTAssertEqual(announcer.next(.queued, covered: false), "Downloading your course\u{2026}")
    }

    func testTheShowcaseCoversEveryState() {
        let shown = CourseDownloadBannerShowcase.states
        XCTAssertTrue(shown.contains(.queued))
        XCTAssertTrue(shown.contains(.complete))
        XCTAssertTrue(shown.contains(.failed))
        XCTAssertTrue(shown.contains(.cancelled))
        XCTAssertTrue(shown.contains(.waiting(offline: true)))
        XCTAssertTrue(shown.contains(.waiting(offline: false)))
        XCTAssertTrue(shown.contains { if case .awaitingApproval = $0 { return true } else { return false } })
        XCTAssertTrue(shown.contains { if case .downloading(_, let total) = $0 { return total > 0 } else { return false } })
        XCTAssertTrue(shown.contains(.downloading(done: 0, total: 0)))
    }
}
