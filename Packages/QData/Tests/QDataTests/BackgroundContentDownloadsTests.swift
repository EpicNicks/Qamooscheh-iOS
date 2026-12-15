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

    private func make(
        _ store: ContentFileStore, _ session: FakeTransferSession, events: BackgroundSessionEvents = BackgroundSessionEvents()
    ) -> BackgroundContentDownloads {
        BackgroundContentDownloads(store: store, identifier: "test", events: events) { _ in session }
    }

    private func expectCancelled(_ task: Task<Void, Error>, file: StaticString = #filePath, line: UInt = #line) async {
        do {
            try await task.value
            XCTFail("expected cancellation", file: file, line: line)
        } catch is CancellationError {
        } catch {
            XCTFail("expected cancellation, got \(error)", file: file, line: line)
        }
    }

    private func land(_ downloads: BackgroundContentDownloads, _ task: FakeTransferTask, key: String) throws {
        downloads.finished(taskIdentifier: task.taskIdentifier, key: key, url: task.url, status: 200, location: try temporaryDownload("{}"))
        downloads.completed(taskIdentifier: task.taskIdentifier, key: key, error: nil)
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

    func testCancelStopsTheCourseTransfersAndTheirWaiters() async throws {
        let session = FakeTransferSession()
        let downloads = make(InMemoryContentStore(), session)
        let waiting = start(downloads, StoreFileRequest(key: key, url: url, courseCode: "fa", version: 3))
        try await waitForTasks(session, 1)
        downloads.cancel(courseCode: "fa")
        do {
            try await waiting.value
            XCTFail("expected cancellation")
        } catch is CancellationError {}
        XCTAssertTrue(session.created[0].cancelled)
        // The cancelled transfer's late completion touches nothing asked since.
        let again = start(downloads, StoreFileRequest(key: key, url: url, courseCode: "fa", version: 3))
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

    func testEventsDeliveredBeforeTheHandlerIsStoredStillCallIt() {
        let events = BackgroundSessionEvents()
        let downloads = make(InMemoryContentStore(), FakeTransferSession(), events: events)
        // The reconnected session delivered everything before the app delegate's handleEvents ran.
        downloads.finishedEvents()
        let called = expectation(description: "completion")
        events.store(forSession: "test") { called.fulfill() }
        wait(for: [called], timeout: 2)
    }

    func testHandlerStoredBeforeTheSessionExistsIsCalledWhenItsEventsAreDelivered() {
        let events = BackgroundSessionEvents()
        let called = expectation(description: "completion")
        events.store(forSession: "test") { called.fulfill() }
        let downloads = make(InMemoryContentStore(), FakeTransferSession(), events: events)
        downloads.finishedEvents()
        wait(for: [called], timeout: 2)
    }

    func testTransfersAreTaggedWithTheirCourseVersion() async throws {
        let session = FakeTransferSession()
        let downloads = make(InMemoryContentStore(), session)
        let waiting = start(downloads, StoreFileRequest(key: key, url: url, courseCode: "fa", version: 3))
        try await waitForTasks(session, 1)
        XCTAssertEqual(session.created[0].taskDescription, "fa|3|\(key)")
        XCTAssertEqual(TransferTag("fa|3|\(key)"), TransferTag(key: key, courseCode: "fa", version: 3))
        // A bare key (no course) is one nobody owns.
        XCTAssertEqual(TransferTag(key), TransferTag(key: key, courseCode: nil, version: nil))
        try land(downloads, session.created[0], key: key)
        try await waiting.value
    }

    func testCancellingOneCourseLeavesAnotherCoursesTransfersAndWaiters() async throws {
        let session = FakeTransferSession()
        let downloads = make(InMemoryContentStore(), session)
        let esKey = "course/es/v2/units/u1.json"
        let esURL = URL(string: "https://cdn.test/course/es/v2/units/u1.json")!
        let fa = start(downloads, StoreFileRequest(key: key, url: url, courseCode: "fa", version: 3))
        try await waitForTasks(session, 1)
        let es = start(downloads, StoreFileRequest(key: esKey, url: esURL, courseCode: "es", version: 2))
        try await waitForTasks(session, 2)

        downloads.cancel(courseCode: "fa")
        await expectCancelled(fa)
        XCTAssertTrue(session.created[0].cancelled)
        XCTAssertFalse(session.created[1].cancelled)
        try land(downloads, session.created[1], key: esKey)
        try await es.value
    }

    func testARecordingTwoCoursesShareGoesOnForTheOneNotCancelled() async throws {
        let session = FakeTransferSession()
        let downloads = make(InMemoryContentStore(), session)
        let shared = "audio/shared.mp3"
        let sharedURL = URL(string: "https://cdn.test/audio/shared.mp3")!
        let fa = start(downloads, StoreFileRequest(key: shared, url: sharedURL, courseCode: "fa", version: 3))
        try await waitForTasks(session, 1)
        let es = start(downloads, StoreFileRequest(key: shared, url: sharedURL, courseCode: "es", version: 2))
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(session.created.count, 1)

        downloads.cancel(courseCode: "fa")
        await expectCancelled(fa)
        XCTAssertFalse(session.created[0].cancelled)
        try land(downloads, session.created[0], key: shared)
        try await es.value
    }

    func testATransferEnqueuedRightAfterACancelIsUntouched() async throws {
        let session = FakeTransferSession()
        let downloads = make(InMemoryContentStore(), session)
        let first = start(downloads, StoreFileRequest(key: key, url: url, courseCode: "fa", version: 3))
        try await waitForTasks(session, 1)
        downloads.cancel(courseCode: "fa")
        // The learner tapped Download again at once.
        let again = start(downloads, StoreFileRequest(key: key, url: url, courseCode: "fa", version: 3))
        try await waitForTasks(session, 2)
        await expectCancelled(first)
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertTrue(session.created[0].cancelled)
        XCTAssertFalse(session.created[1].cancelled)
        try land(downloads, session.created[1], key: key)
        try await again.value
    }

    func testACancelBeforeRelaunchReattachStopsOnlyThatCoursesEarlierTransfers() async throws {
        let session = FakeTransferSession()
        let esKey = "course/es/v2/units/u1.json"
        let esURL = URL(string: "https://cdn.test/course/es/v2/units/u1.json")!
        let faLeft = FakeTransferTask(id: 7, url: url, description: "fa|3|\(key)")
        let esLeft = FakeTransferTask(id: 8, url: esURL, description: "es|2|\(esKey)")
        session.existing = [faLeft, esLeft]
        let downloads = make(InMemoryContentStore(), session)
        downloads.cancel(courseCode: "fa")
        let es = start(downloads, StoreFileRequest(key: esKey, url: esURL, courseCode: "es", version: 2))
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertTrue(faLeft.cancelled)
        XCTAssertFalse(esLeft.cancelled)
        XCTAssertTrue(session.created.isEmpty)
        try land(downloads, esLeft, key: esKey)
        try await es.value
    }

    func testAWaiterDroppedAfterItFinishedLeavesNoIdBehind() async throws {
        let session = FakeTransferSession()
        let downloads = make(InMemoryContentStore(), session)
        let waiting = start(downloads, StoreFileRequest(key: key, url: url))
        try await waitForTasks(session, 1)
        try land(downloads, session.created[0], key: key)
        try await waiting.value
        // Its cancel raced its own completion: the first waiter's id is 1.
        downloads.dropWaiter(1)
        XCTAssertEqual(downloads.heldWaiterIds, 0)
    }
}
