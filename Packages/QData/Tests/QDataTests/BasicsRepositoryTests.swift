import XCTest
import QModel
import QNetwork
@testable import QData

private final class FakeBasicsServer: BasicsCalling, @unchecked Sendable {
    private let lock = NSLock()
    private var _completed: [String] = []
    private var _skipped: [String] = []
    private var _failure: Error?
    private var _calls: [String] = []

    var failure: Error? {
        get { lock.withLock { _failure } }
        set { lock.withLock { _failure = newValue } }
    }
    var calls: [String] { lock.withLock { _calls } }
    var completed: [String] {
        get { lock.withLock { _completed } }
        set { lock.withLock { _completed = newValue } }
    }

    private func call(_ name: String) throws {
        try lock.withLock {
            if let failure = _failure { throw failure }
            _calls.append(name)
        }
    }

    func progress(courseCode: String) async throws -> BasicsProgressResponse {
        try call("progress")
        return lock.withLock { BasicsProgressResponse(courseCode: courseCode, completedKeys: _completed, skippedKeys: _skipped) }
    }

    func complete(_ request: CompleteBasicsRequest) async throws -> CompleteBasicsResponse {
        try call("complete \(request.lessonKey)")
        return lock.withLock {
            if _completed.contains(request.lessonKey) { return CompleteBasicsResponse(outcome: "AlreadyCompleted") }
            _completed.append(request.lessonKey)
            return CompleteBasicsResponse(outcome: "Recorded", xp: 10)
        }
    }

    func skip(_ request: SkipBasicsRequest) async throws -> SkipBasicsResponse {
        try call("skip \(request.lessonKey)")
        return lock.withLock {
            if _completed.contains(request.lessonKey) { return SkipBasicsResponse(outcome: "AlreadyCompleted") }
            _skipped.append(request.lessonKey)
            return SkipBasicsResponse(outcome: "Skipped")
        }
    }
}

private final class EarnedCount: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func add() { lock.withLock { count += 1 } }
    var value: Int { lock.withLock { count } }
}

final class BasicsRepositoryTests: XCTestCase {
    private let server = FakeBasicsServer()
    private let store = InMemoryContentStore()
    private let earned = EarnedCount()
    private let offline = URLError(.notConnectedToInternet)

    private func make() -> BasicsRepository {
        let earned = self.earned
        return BasicsRepository(api: server, store: store, currentUserId: { "u" }, onEarned: { earned.add() })
    }

    func testAFinishIsSentAndSaysItsXp() async {
        let repo = make()
        let result = await repo.record(userId: "u", courseCode: "fa", lessonKey: "a", completed: true)
        XCTAssertEqual(result, .sent(xp: 10))
        XCTAssertEqual(earned.value, 1)
        let progress = await repo.progress(userId: "u", courseCode: "fa")
        XCTAssertEqual(progress, BasicsProgress(completed: ["a"]))
        let again = await repo.record(userId: "u", courseCode: "fa", lessonKey: "a", completed: true)
        XCTAssertEqual(again, .sent(xp: 0))
        XCTAssertEqual(earned.value, 1, "a replay earns nothing")
    }

    func testOfflineAFinishIsKeptAcrossRunsAndSentLater() async throws {
        server.failure = offline
        let kept = await make().record(userId: "u", courseCode: "fa", lessonKey: "a", completed: true)
        XCTAssertEqual(kept, .kept)
        let next = make()
        let waiting = await next.progress(userId: "u", courseCode: "fa")
        XCTAssertEqual(waiting, BasicsProgress(pendingCompleted: ["a"]))
        server.failure = nil
        try await next.flush(userId: "u")
        let sent = await next.progress(userId: "u", courseCode: "fa")
        XCTAssertEqual(sent, BasicsProgress(completed: ["a"]))
        XCTAssertEqual(earned.value, 1)
    }

    func testAQueuedFinishReplacesASkipButNeverTheOtherWayRound() async throws {
        server.failure = offline
        let repo = make()
        _ = await repo.record(userId: "u", courseCode: "fa", lessonKey: "a", completed: false)
        _ = await repo.record(userId: "u", courseCode: "fa", lessonKey: "a", completed: true)
        _ = await repo.record(userId: "u", courseCode: "fa", lessonKey: "a", completed: false)
        server.failure = nil
        try await repo.flush(userId: "u")
        XCTAssertEqual(server.calls, ["complete a"])
    }

    func testARefusalIsDroppedAndAPassingFailureIsKept() async {
        let repo = make()
        server.failure = ApiError(status: 404, body: nil)
        let refused = await repo.record(userId: "u", courseCode: "fa", lessonKey: "gone", completed: true)
        XCTAssertEqual(refused, .refused)
        let dropped = await repo.progress(userId: "u", courseCode: "fa")
        XCTAssertEqual(dropped, BasicsProgress())
        for status in [401, 403, 408, 429, 500, 503] {
            server.failure = ApiError(status: status, body: nil)
            let result = await repo.record(userId: "u", courseCode: "fa", lessonKey: "a", completed: true)
            XCTAssertEqual(result, .kept, "\(status)")
        }
    }

    func testAnotherAccountNeverSendsThisOnesQueue() async {
        let repo = BasicsRepository(api: server, store: store, currentUserId: { "other" })
        let result = await repo.record(userId: "u", courseCode: "fa", lessonKey: "a", completed: true)
        XCTAssertEqual(result, .kept)
        XCTAssertTrue(server.calls.isEmpty)
    }

    func testRefreshTakesTheServersListsAndOfflineKeepsTheLast() async {
        let repo = make()
        server.completed = ["a", "b"]
        await repo.refresh(userId: "u", courseCode: "fa")
        server.failure = offline
        await repo.refresh(userId: "u", courseCode: "fa")
        let progress = await repo.progress(userId: "u", courseCode: "fa")
        XCTAssertEqual(progress, BasicsProgress(completed: ["a", "b"]))
    }

    func testAnExpiredSessionKeepsTheQueueAndSignOutDoesNot() async throws {
        let repo = make()
        server.completed = ["b"]
        await repo.refresh(userId: "u", courseCode: "fa")
        server.failure = offline
        _ = await repo.record(userId: "u", courseCode: "fa", lessonKey: "a", completed: true)
        try await repo.clearProgress(userId: "u")
        let expired = await repo.progress(userId: "u", courseCode: "fa")
        XCTAssertEqual(expired, BasicsProgress(pendingCompleted: ["a"]))
        try await repo.clear(userId: "u")
        XCTAssertTrue(store.keys.isEmpty)
    }

    func testFinishesMadeAtOnceAreEachSentOnce() async {
        let repo = make()
        let keys = (0..<8).map { "l\($0)" }
        await withTaskGroup(of: Void.self) { group in
            for key in keys {
                group.addTask {
                    let result = await repo.record(userId: "u", courseCode: "fa", lessonKey: key, completed: true)
                    XCTAssertEqual(result, .sent(xp: 10))
                }
            }
        }
        XCTAssertEqual(server.calls.sorted(), keys.map { "complete \($0)" }.sorted())
    }
}
