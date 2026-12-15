import XCTest
import QNetwork
@testable import QData

final class FakeTransferTask: BackgroundTransferTask {
    let taskIdentifier: Int
    var taskDescription: String?
    let url: URL
    private(set) var resumed = 0
    private(set) var cancelled = false
    var onResume: ((FakeTransferTask) -> Void)?

    init(id: Int, url: URL, description: String? = nil) {
        self.taskIdentifier = id
        self.url = url
        self.taskDescription = description
    }

    func resume() {
        resumed += 1
        onResume?(self)
    }

    func cancel() {
        cancelled = true
    }
}

/// A session that only records: the test drives each transfer's events.
final class FakeTransferSession: BackgroundTransferSession, @unchecked Sendable {
    private let lock = NSLock()
    private var made: [FakeTransferTask] = []
    private var nextId = 100
    var existing: [FakeTransferTask] = []
    var onResume: ((FakeTransferTask) -> Void)?

    var created: [FakeTransferTask] {
        lock.lock()
        defer { lock.unlock() }
        return made
    }

    func transferTasks(_ completion: @escaping ([BackgroundTransferTask]) -> Void) {
        let tasks = existing
        DispatchQueue.global().async { completion(tasks) }
    }

    func makeDownloadTask(with url: URL) -> BackgroundTransferTask {
        lock.lock()
        nextId += 1
        let task = FakeTransferTask(id: nextId, url: url)
        task.onResume = onResume
        made.append(task)
        lock.unlock()
        return task
    }
}

/// Writes `body` to a temp file, as the session hands a finished download over.
func temporaryDownload(_ body: String) throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try Data(body.utf8).write(to: url)
    return url
}

final class BackgroundContentDownloadsTests: XCTestCase {
    private let url = URL(string: "https://cdn.test/course/fa/v3/units/u1.json")!
    private let key = "course/fa/v3/units/u1.json"

    private func make(_ store: ContentFileStore, _ session: FakeTransferSession) -> BackgroundContentDownloads {
        BackgroundContentDownloads(store: store, identifier: "test") { _ in session }
    }

    /// Waits until `session` has made `count` tasks.
    private func waitForTasks(_ session: FakeTransferSession, _ count: Int) async throws {
        for _ in 0..<400 {
            if session.created.count >= count { return }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTFail("expected \(count) tasks, got \(session.created.count)")
    }

    private func start(_ downloads: BackgroundContentDownloads, _ request: StoreFileRequest) -> Task<Void, Error> {
        Task { try await downloads.download(request) }
    }

    func testFinishedFileIsMovedIntoTheStoreAndTheWaiterReturns() async throws {
        let store = InMemoryContentStore()
        let session = FakeTransferSession()
        let downloads = make(store, session)
        let waiting = start(downloads, StoreFileRequest(key: key, url: url))
        try await waitForTasks(session, 1)
        let task = session.created[0]
        XCTAssertEqual(task.taskDescription, key)
        XCTAssertEqual(task.url, url)
        XCTAssertEqual(task.resumed, 1)

        let location = try temporaryDownload("{}")
        downloads.finished(taskIdentifier: task.taskIdentifier, key: key, url: url, status: 200, location: location)
        // Moved before the delegate returns, not when the transfer completes.
        XCTAssertEqual(try store.read(key), Data("{}".utf8))
        downloads.completed(taskIdentifier: task.taskIdentifier, key: key, error: nil)
        try await waiting.value
    }

    func testNon2xxIsNotStoredAndFailsAsTheForegroundFetchWould() async throws {
        for (status, transient) in [(404, false), (503, true), (429, true)] {
            let store = InMemoryContentStore()
            let session = FakeTransferSession()
            let downloads = make(store, session)
            let waiting = start(downloads, StoreFileRequest(key: key, url: url))
            try await waitForTasks(session, 1)
            let task = session.created[0]
            downloads.finished(
                taskIdentifier: task.taskIdentifier, key: key, url: url, status: status, location: try temporaryDownload("oops"))
            downloads.completed(taskIdentifier: task.taskIdentifier, key: key, error: nil)
            do {
                try await waiting.value
                XCTFail("expected a failure for \(status)")
            } catch let error as CdnFetchError {
                XCTAssertEqual(error.status, status)
                XCTAssertEqual(RetryingContentFetcher.isTransient(error), transient)
            }
            XCTAssertNil(try store.read(key))
        }
    }

    func testContentAddressedFileThatDoesNotHashToItsNameIsNotKept() async throws {
        let body = "audio-one"
        let sha = Sha256.hex(Data(body.utf8))
        let audioKey = "audio/\(sha).mp3"
        let store = InMemoryContentStore()
        let session = FakeTransferSession()
        let downloads = make(store, session)
        let waiting = start(downloads, StoreFileRequest(key: audioKey, url: URL(string: "https://cdn.test/audio/\(sha).mp3")!))
        try await waitForTasks(session, 1)
        let task = session.created[0]
        downloads.finished(
            taskIdentifier: task.taskIdentifier, key: audioKey, url: nil, status: 200, location: try temporaryDownload("tampered"))
        downloads.completed(taskIdentifier: task.taskIdentifier, key: audioKey, error: nil)
        do {
            try await waiting.value
            XCTFail("expected hash mismatch")
        } catch let error as FileHashMismatchError {
            XCTAssertEqual(error.path, audioKey)
            XCTAssertEqual(error.expected, sha)
            XCTAssertFalse(RetryingContentFetcher.isTransient(error))
        }
        XCTAssertNil(try store.read(audioKey))
    }

    func testTransportFailureIsWorthRetrying() async throws {
        let session = FakeTransferSession()
        let downloads = make(InMemoryContentStore(), session)
        let waiting = start(downloads, StoreFileRequest(key: key, url: url))
        try await waitForTasks(session, 1)
        let task = session.created[0]
        downloads.completed(taskIdentifier: task.taskIdentifier, key: key, error: URLError(.networkConnectionLost))
        do {
            try await waiting.value
            XCTFail("expected a transport failure")
        } catch let error as URLError {
            XCTAssertEqual(error.code, .networkConnectionLost)
            XCTAssertTrue(RetryingContentFetcher.isTransient(error))
        }
    }

    func testRelaunchReattachesToATransferStillUnderWayInsteadOfEnqueuingItAgain() async throws {
        let store = InMemoryContentStore()
        let session = FakeTransferSession()
        let left = FakeTransferTask(id: 7, url: url, description: key)
        session.existing = [left]
        let downloads = make(store, session)
        let waiting = start(downloads, StoreFileRequest(key: key, url: url))
        // Give the download time to attach and register.
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertTrue(session.created.isEmpty)
        downloads.finished(taskIdentifier: 7, key: key, url: url, status: 200, location: try temporaryDownload("{}"))
        downloads.completed(taskIdentifier: 7, key: key, error: nil)
        try await waiting.value
        XCTAssertEqual(try store.read(key), Data("{}".utf8))
        XCTAssertTrue(session.created.isEmpty)
    }

    func testFileFinishedWithNobodyWaitingStillLandsInTheStore() throws {
        let store = InMemoryContentStore()
        let downloads = make(store, FakeTransferSession())
        // The app was relaunched for the session's events; no download is waiting yet.
        downloads.finished(taskIdentifier: 3, key: key, url: url, status: 200, location: try temporaryDownload("{}"))
        downloads.completed(taskIdentifier: 3, key: key, error: nil)
        XCTAssertEqual(try store.read(key), Data("{}".utf8))
    }

    func testTwoWaitersForOneKeyShareOneTransfer() async throws {
        let store = InMemoryContentStore()
        let session = FakeTransferSession()
        let downloads = make(store, session)
        let first = start(downloads, StoreFileRequest(key: key, url: url))
        try await waitForTasks(session, 1)
        let second = start(downloads, StoreFileRequest(key: key, url: url))
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(session.created.count, 1)
        let task = session.created[0]
        downloads.finished(taskIdentifier: task.taskIdentifier, key: key, url: url, status: 200, location: try temporaryDownload("{}"))
        downloads.completed(taskIdentifier: task.taskIdentifier, key: key, error: nil)
        try await first.value
        try await second.value
    }

    func testACancelledCallerStopsWaitingAndTheTransferGoesOnForTheNextOne() async throws {
        let store = InMemoryContentStore()
        let session = FakeTransferSession()
        let downloads = make(store, session)
        let first = start(downloads, StoreFileRequest(key: key, url: url))
        try await waitForTasks(session, 1)
        first.cancel()
        do {
            try await first.value
            XCTFail("expected cancellation")
        } catch is CancellationError {}
        let task = session.created[0]
        XCTAssertFalse(task.cancelled)

        let next = start(downloads, StoreFileRequest(key: key, url: url))
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(session.created.count, 1)
        downloads.finished(taskIdentifier: task.taskIdentifier, key: key, url: url, status: 200, location: try temporaryDownload("{}"))
        downloads.completed(taskIdentifier: task.taskIdentifier, key: key, error: nil)
        try await next.value
    }

    func testCancelAllStopsTheTransfersAndTheirWaiters() async throws {
        let session = FakeTransferSession()
        let downloads = make(InMemoryContentStore(), session)
        let waiting = start(downloads, StoreFileRequest(key: key, url: url))
        try await waitForTasks(session, 1)
        downloads.cancelAll()
        do {
            try await waiting.value
            XCTFail("expected cancellation")
        } catch is CancellationError {}
        XCTAssertTrue(session.created[0].cancelled)
        // The cancelled transfer's late completion touches nothing asked since.
        let again = start(downloads, StoreFileRequest(key: key, url: url))
        try await waitForTasks(session, 2)
        downloads.completed(taskIdentifier: session.created[0].taskIdentifier, key: key, error: URLError(.cancelled))
        let task = session.created[1]
        downloads.finished(taskIdentifier: task.taskIdentifier, key: key, url: url, status: 200, location: try temporaryDownload("{}"))
        downloads.completed(taskIdentifier: task.taskIdentifier, key: key, error: nil)
        try await again.value
    }

    func testEventsCompletionIsCalledOnceEveryEventIsDelivered() {
        let downloads = make(InMemoryContentStore(), FakeTransferSession())
        XCTAssertFalse(downloads.handleEvents(forSession: "other") {})
        let called = expectation(description: "completion")
        XCTAssertTrue(downloads.handleEvents(forSession: "test") { called.fulfill() })
        downloads.finishedEvents()
        wait(for: [called], timeout: 2)
    }
}
