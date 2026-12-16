import XCTest
import QData
import QModel
@testable import QFeatures

private final class AlertCenter: ReminderCenter, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: ReminderAuthorization
    private var postedAll: [String] = []
    private var requestCount = 0

    init(_ status: ReminderAuthorization) { stored = status }

    var posted: [String] { lock.lock(); defer { lock.unlock() }; return postedAll }
    var requests: Int { lock.lock(); defer { lock.unlock() }; return requestCount }

    func authorization() async -> ReminderAuthorization { lock.lock(); defer { lock.unlock() }; return stored }
    func requestAuthorization() async -> Bool {
        lock.lock(); defer { lock.unlock() }
        requestCount += 1
        stored = .granted
        return true
    }
    func schedule(_ reminders: [PlannedReminder], calendar: Calendar) async {}
    func removeAllReminders() async {}
    func postNow(id: String, body: String) async {
        lock.lock(); defer { lock.unlock() }
        postedAll.append("\(id)|\(body)")
    }
}

private final class AlertGate: @unchecked Sendable {
    private let lock = NSLock()
    private var opened = false

    var isOpen: Bool { lock.lock(); defer { lock.unlock() }; return opened }

    func open() { lock.lock(); opened = true; lock.unlock() }

    func wait() async throws {
        while !isOpen { try await Task.sleep(nanoseconds: 1_000_000) }
    }
}

private struct Broken: Error {}

private typealias AlertStep = @Sendable (CourseDownloadJob) async throws -> Void

/// Runs scripted steps, one per run; a run past the script succeeds at once.
private final class AlertRunner: CourseDownloadRunning, @unchecked Sendable {
    private let lock = NSLock()
    private var steps: [AlertStep]
    private var count = 0

    init(_ steps: [AlertStep]) { self.steps = steps }

    func isDownloaded(_ job: CourseDownloadJob) async -> Bool { false }
    func size(_ job: CourseDownloadJob) async -> DownloadSize? { nil }
    func run(_ job: CourseDownloadJob, onProgress: @escaping @Sendable (DownloadProgress) -> Void) async throws {
        lock.lock()
        let step = count < steps.count ? steps[count] : nil
        count += 1
        lock.unlock()
        try await step?(job)
    }
}

@MainActor
final class CourseDownloadAlertsTests: XCTestCase {
    private let course = CourseRef(code: "fa", version: 3, manifestSha256: String(repeating: "0", count: 64))
    private var active = true

    private func make(
        _ runner: AlertRunner, center: AlertCenter, network: NetworkKind = .unmetered
    ) -> (CourseDownloadCoordinator, CourseDownloadAlerts) {
        let downloads = CourseDownloadCoordinator(
            runner: runner, jobs: InMemoryCourseDownloadJobStore(), choices: InMemoryDownloadChoiceStore(),
            network: { network }, sleep: { _ in try await Task.sleep(nanoseconds: 60_000_000_000) })
        let alerts = CourseDownloadAlerts(coordinator: downloads, center: center, isActive: { [unowned self] in self.active })
        return (downloads, alerts)
    }

    private func waitUntil(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        let deadline = Date().addingTimeInterval(5)
        while !condition() && Date() < deadline {
            try? await Task.sleep(nanoseconds: 2_000_000)
        }
        XCTAssertTrue(condition(), "timed out", file: file, line: line)
    }

    private func gated(_ gate: AlertGate, then error: Error? = nil) -> AlertStep {
        { _ in
            try await gate.wait()
            if let error { throw error }
        }
    }

    func testAnUpdateSaysItIsTheUpdate() async {
        let gate = AlertGate()
        let center = AlertCenter(.granted)
        let (downloads, alerts) = make(AlertRunner([gated(gate)]), center: center)
        downloads.enqueue(course, kind: .update, currentUnitKey: nil)
        await waitUntil { downloads.state(of: course)?.isDownloading == true }
        active = false
        gate.open()
        await waitUntil { downloads.state(of: course) == .complete }
        await alerts.idle()
        XCTAssertEqual(center.posted, ["course-download.fa|Your course update is downloaded."])
    }

    func testPostsWhenADownloadCompletesInTheBackground() async {
        let gate = AlertGate()
        let center = AlertCenter(.granted)
        let (downloads, alerts) = make(AlertRunner([gated(gate)]), center: center)
        downloads.enqueue(course, kind: .first, currentUnitKey: nil)
        await waitUntil { downloads.state(of: course)?.isDownloading == true }
        active = false
        gate.open()
        await waitUntil { downloads.state(of: course) == .complete }
        await alerts.idle()
        XCTAssertEqual(center.posted, ["course-download.fa|Your course is downloaded."])
    }

    func testPostsWhenADownloadFailsForGoodInTheBackground() async {
        let gate = AlertGate()
        let center = AlertCenter(.granted)
        let (downloads, alerts) = make(AlertRunner([gated(gate, then: Broken())]), center: center)
        downloads.enqueue(course, kind: .first, currentUnitKey: nil)
        await waitUntil { downloads.state(of: course)?.isDownloading == true }
        active = false
        gate.open()
        await waitUntil { downloads.state(of: course) == .failed }
        await alerts.idle()
        XCTAssertEqual(center.posted, ["course-download.fa|Couldn't download this course."])
    }

    func testNothingWhileTheAppIsActive() async {
        let center = AlertCenter(.granted)
        let failing = AlertCenter(.granted)
        let (downloads, alerts) = make(AlertRunner([]), center: center)
        let (failingDownloads, failingAlerts) = make(AlertRunner([{ _ in throw Broken() }]), center: failing)
        downloads.enqueue(course, kind: .first, currentUnitKey: nil)
        failingDownloads.enqueue(course, kind: .first, currentUnitKey: nil)
        await waitUntil { downloads.state(of: course) == .complete && failingDownloads.state(of: course) == .failed }
        await alerts.idle()
        await failingAlerts.idle()
        XCTAssertEqual(center.posted, [])
        XCTAssertEqual(failing.posted, [])
    }

    func testNothingForARetryWaitOrACancel() async {
        let gate = AlertGate()
        let center = AlertCenter(.granted)
        let (downloads, alerts) = make(AlertRunner([gated(gate, then: URLError(.timedOut))]), center: center)
        downloads.enqueue(course, kind: .first, currentUnitKey: nil)
        await waitUntil { downloads.state(of: course)?.isDownloading == true }
        active = false
        gate.open()
        await waitUntil { downloads.state(of: course) == .waiting(offline: false) }
        downloads.cancel(course)
        XCTAssertEqual(downloads.state(of: course), .cancelled)
        await alerts.idle()
        XCTAssertEqual(center.posted, [])
    }

    func testNothingWhenNotificationsAreDenied() async {
        let gate = AlertGate()
        let center = AlertCenter(.denied)
        let (downloads, alerts) = make(AlertRunner([gated(gate)]), center: center)
        downloads.enqueue(course, kind: .first, currentUnitKey: nil)
        await waitUntil { downloads.state(of: course)?.isDownloading == true }
        active = false
        gate.open()
        await waitUntil { downloads.state(of: course) == .complete }
        await alerts.idle()
        XCTAssertEqual(center.posted, [])
        XCTAssertEqual(center.requests, 0, "a denied permission is not asked again")
    }

    func testAsksOnceWhenADownloadStartsWhileActiveAndPermissionWasNeverAsked() async {
        let gate = AlertGate()
        let center = AlertCenter(.notDetermined)
        let (downloads, alerts) = make(AlertRunner([gated(gate)]), center: center)
        downloads.enqueue(course, kind: .first, currentUnitKey: nil)
        await waitUntil { downloads.state(of: course)?.isDownloading == true }
        await alerts.idle()
        XCTAssertEqual(center.requests, 1)
        active = false
        gate.open()
        await waitUntil { downloads.state(of: course) == .complete }
        await alerts.idle()
        XCTAssertEqual(center.requests, 1)
        XCTAssertEqual(center.posted, ["course-download.fa|Your course is downloaded."])
    }

    func testDoesNotAskWhenADownloadStartsInTheBackground() async {
        let center = AlertCenter(.notDetermined)
        active = false
        let (downloads, alerts) = make(AlertRunner([]), center: center)
        downloads.enqueue(course, kind: .first, currentUnitKey: nil)
        await waitUntil { downloads.state(of: course) == .complete }
        await alerts.idle()
        XCTAssertEqual(center.requests, 0)
        XCTAssertEqual(center.posted, [], "not asked yet: nothing is posted")
    }
}
