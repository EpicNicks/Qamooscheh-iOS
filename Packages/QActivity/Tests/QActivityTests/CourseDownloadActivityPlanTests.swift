import XCTest
@testable import QActivity

final class CourseDownloadActivityPlanTests: XCTestCase {
    private typealias Plan = CourseDownloadActivityPlan
    private typealias Current = [String: (attributes: CourseDownloadActivityAttributes, content: CourseDownloadActivityContent)]

    private let fa1 = CourseDownloadActivityAttributes(courseCode: "fa", courseVersion: 1, manifestSha256: "a")
    private let fa2 = CourseDownloadActivityAttributes(courseCode: "fa", courseVersion: 2, manifestSha256: "b")
    private let shown = CourseDownloadActivityContent(done: 3, total: 10, bytes: 12_000_000)

    private func status(_ attributes: CourseDownloadActivityAttributes, _ input: CourseDownloadActivityInput)
        -> [String: CourseDownloadActivityStatus] {
        [attributes.courseCode: CourseDownloadActivityStatus(attributes: attributes, input: input)]
    }

    private var current: Current { ["fa": (fa1, shown)] }

    // MARK: Adopting

    func testAdoptKeepsOnePerCourse() {
        let adopted = Plan.adopt([fa1], jobs: [])
        XCTAssertEqual(adopted.kept, ["fa": fa1])
        XCTAssertEqual(adopted.ended, [])
    }

    func testAdoptPrefersTheOneWithAJob() {
        let adopted = Plan.adopt([fa1, fa2], jobs: [fa1])
        XCTAssertEqual(adopted.kept, ["fa": fa1])
        XCTAssertEqual(adopted.ended, [fa2])
    }

    func testAdoptKeepsTheLastWithoutJobs() {
        let adopted = Plan.adopt([fa1, fa2], jobs: [])
        XCTAssertEqual(adopted.kept, ["fa": fa2])
        XCTAssertEqual(adopted.ended, [fa1])
    }

    // MARK: Initial replay

    func testInitialEmptyReplayNeverEnds() {
        XCTAssertEqual(Plan.actions(current: current, statuses: [:], jobs: [], initial: true), [])
        XCTAssertEqual(Plan.actions(current: current, statuses: [:], jobs: [fa1], initial: true), [])
    }

    func testEmptyAfterInitialKeepsWhileJobRecorded() {
        XCTAssertEqual(Plan.actions(current: current, statuses: [:], jobs: [fa1], initial: false), [])
    }

    func testEndsWhenJobRecordGone() {
        XCTAssertEqual(Plan.actions(current: current, statuses: [:], jobs: [], initial: false), [.end(fa1, shown)])
    }

    // MARK: Transient states

    func testQueuedKeepsTheActivity() {
        XCTAssertEqual(Plan.actions(current: current, statuses: status(fa1, .queued), jobs: [fa1], initial: false), [])
    }

    func testQueuedAfterWaitingShowsDownloadingAgain() {
        var waiting = shown
        waiting.phase = .waiting
        let actions = Plan.actions(
            current: ["fa": (fa1, waiting)], statuses: status(fa1, .queued), jobs: [fa1], initial: false)
        XCTAssertEqual(actions, [.update(fa1, shown)])
    }

    func testWaitingUpdatesWithTheWaitingText() {
        var retry = shown
        retry.phase = .waiting
        XCTAssertEqual(
            Plan.actions(current: current, statuses: status(fa1, .waiting(offline: false)), jobs: [fa1], initial: false),
            [.update(fa1, retry)])
        var offline = shown
        offline.phase = .waitingOffline
        XCTAssertEqual(
            Plan.actions(current: current, statuses: status(fa1, .waiting(offline: true)), jobs: [fa1], initial: false),
            [.update(fa1, offline)])
        XCTAssertEqual(retry.text, CourseDownloadActivityText.waitingToRetry)
        XCTAssertEqual(offline.text, CourseDownloadActivityText.waitingOffline)
        XCTAssertFalse(retry.isIndeterminate)
    }

    func testWaitingDoesNotStartOne() {
        XCTAssertEqual(
            Plan.actions(current: [:], statuses: status(fa1, .waiting(offline: true)), jobs: [fa1], initial: false), [])
        XCTAssertEqual(Plan.actions(current: [:], statuses: status(fa1, .queued), jobs: [fa1], initial: false), [])
    }

    // MARK: Downloading

    func testDownloadingUpdates() {
        let input = CourseDownloadActivityInput.downloading(done: 4, total: 10, bytes: 12_000_000, approximate: false)
        let next = CourseDownloadActivityContent(done: 4, total: 10, bytes: 12_000_000)
        XCTAssertEqual(
            Plan.actions(current: current, statuses: status(fa1, input), jobs: [fa1], initial: true), [.update(fa1, next)])
    }

    func testSameProgressSendsNothing() {
        let input = CourseDownloadActivityInput.downloading(done: 3, total: 10, bytes: 12_000_000, approximate: false)
        XCTAssertEqual(Plan.actions(current: current, statuses: status(fa1, input), jobs: [fa1], initial: false), [])
    }

    func testDownloadingStartsIndeterminateUntilTotalKnown() {
        let input = CourseDownloadActivityInput.downloading(done: 0, total: 0, bytes: nil, approximate: false)
        let actions = Plan.actions(current: [:], statuses: status(fa1, input), jobs: [fa1], initial: false)
        XCTAssertEqual(actions, [.start(fa1, CourseDownloadActivityContent(done: 0, total: 0))])
        XCTAssertTrue(CourseDownloadActivityContent(done: 0, total: 0).isIndeterminate)
    }

    func testAnotherVersionReplacesOnceItsJobIsGone() {
        let input = CourseDownloadActivityInput.downloading(done: 0, total: 0, bytes: nil, approximate: false)
        let actions = Plan.actions(current: current, statuses: status(fa2, input), jobs: [fa2], initial: false)
        XCTAssertEqual(actions, [.end(fa1, shown), .start(fa2, CourseDownloadActivityContent(done: 0, total: 0))])
    }

    func testAnotherVersionAwaitingApprovalKeepsTheRunningOne() {
        XCTAssertEqual(Plan.actions(current: current, statuses: status(fa2, .other), jobs: [fa1], initial: false), [])
    }

    // MARK: Ending

    func testEndsOnFinalStates() {
        for (input, phase) in [
            (CourseDownloadActivityInput.complete, CourseDownloadActivityContent.Phase.complete),
            (.failed, .failed), (.cancelled, .cancelled),
        ] {
            var final = shown
            final.phase = phase
            XCTAssertEqual(
                Plan.actions(current: current, statuses: status(fa1, input), jobs: [fa1], initial: false),
                [.end(fa1, final)])
        }
    }

    func testCompleteDoesNotStartOne() {
        XCTAssertEqual(Plan.actions(current: [:], statuses: status(fa1, .complete), jobs: [], initial: false), [])
    }

    // MARK: Relaunch

    /// A background wakeup after a kill: empty replay, then resume's queued, then downloading; the adopted activity is
    /// kept and updated, never ended or requested again.
    func testRelaunchKeepsTheAdoptedActivity() {
        XCTAssertEqual(Plan.actions(current: current, statuses: [:], jobs: [fa1], initial: true), [])
        XCTAssertEqual(Plan.actions(current: current, statuses: status(fa1, .queued), jobs: [fa1], initial: false), [])
        let input = CourseDownloadActivityInput.downloading(done: 0, total: 0, bytes: nil, approximate: false)
        XCTAssertEqual(
            Plan.actions(current: current, statuses: status(fa1, input), jobs: [fa1], initial: false),
            [.update(fa1, CourseDownloadActivityContent(done: 0, total: 0))])
    }
}
