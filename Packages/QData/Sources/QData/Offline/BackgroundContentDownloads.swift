import Foundation
import QNetwork

/// One course file to put in the store: where it is read from and the store key it lands under.
public struct StoreFileRequest: Equatable, Sendable {
    public let key: String
    public let url: URL

    public init(key: String, url: URL) {
        self.key = key
        self.url = url
    }
}

/// Puts course files straight into the store, so a download carries on while the app is suspended or terminated (a
/// background `URLSession`). `CourseDownloader` reads the base and what it needs to discover the files through its
/// `ContentFetcher`, and hands every file it keeps to this.
public protocol StoreFileDownloading: Sendable {
    /// Returns once the file is in the store. Throws `CdnFetchError` on a non-2xx answer, `InvalidResponseError` on a
    /// non-HTTP one, `FileHashMismatchError` when a content-addressed file doesn't hash to its name, and the transport's
    /// error (a `URLError`) when nothing came back. A caller cancelled stops waiting; the transfer goes on.
    func download(_ request: StoreFileRequest) async throws
    /// Stops every transfer (the learner cancelled). Files already in are kept.
    func cancelAll()
}

/// `audio/<sha256>.<ext>` names its own hash; nil for any other key.
func contentAddressedSha256(_ key: String) -> String? {
    let parts = key.split(separator: "/")
    guard parts.count == 2, parts[0] == "audio" else { return nil }
    let stem = String(parts[1].split(separator: ".", maxSplits: 1)[0]).lowercased()
    let isHex = stem.count == 64 && stem.allSatisfy { $0.isHexDigit }
    return isHex ? stem : nil
}

/// A transfer on the session, as `BackgroundContentDownloads` sees it (a `URLSessionTask`, or a fake in tests).
public protocol BackgroundTransferTask: AnyObject {
    var taskIdentifier: Int { get }
    var taskDescription: String? { get set }
    func resume()
    func cancel()
}

extension URLSessionTask: BackgroundTransferTask {}

/// The session `BackgroundContentDownloads` enqueues on.
public protocol BackgroundTransferSession: AnyObject {
    /// The transfers the session still has, those left from an earlier launch included.
    func transferTasks(_ completion: @escaping ([BackgroundTransferTask]) -> Void)
    /// A new download task, not yet resumed.
    func makeDownloadTask(with url: URL) -> BackgroundTransferTask
}

/// A real `URLSession`.
final class URLSessionTransferSession: BackgroundTransferSession {
    let session: URLSession

    init(_ session: URLSession) {
        self.session = session
    }

    func transferTasks(_ completion: @escaping ([BackgroundTransferTask]) -> Void) {
        session.getAllTasks { tasks in completion(tasks) }
    }

    func makeDownloadTask(with url: URL) -> BackgroundTransferTask {
        session.downloadTask(with: url)
    }
}

/// Course files on a background `URLSession` (Android's `CourseDownloadWorker` keeps going under WorkManager): every
/// file is a download task tagged with its store key (`taskDescription`), so iOS carries on with it while the app is
/// suspended or terminated, and a relaunch reattaches to the transfers still under way instead of enqueuing them twice.
/// Each finished file is checked (an HTTP 2xx, and the sha256 in a content-addressed audio file's name) and moved into
/// the store before the delegate returns, whether or not anyone in this launch is waiting for it.
public final class BackgroundContentDownloads: NSObject, StoreFileDownloading, @unchecked Sendable {
    /// The app's background session identifier.
    public static let sessionIdentifier = "com.parsling.course-downloads"

    /// The app's transfers, into the course files under Application Support/content. Created at launch (the app
    /// delegate), so events for transfers finished while the app was not running are delivered.
    public static let shared = BackgroundContentDownloads(store: appContentStore(), identifier: sessionIdentifier)

    /// Where the app keeps downloaded course files.
    public static func appContentStore() -> FileContentStore {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return FileContentStore(root: support.appendingPathComponent("content", isDirectory: true))
    }

    private struct Waiter {
        let id: Int
        let continuation: CheckedContinuation<Void, Error>
    }

    private enum Finish {
        case placed
        case failed(Error)
    }

    private let store: ContentFileStore
    private let identifier: String
    private var session: BackgroundTransferSession!

    private let lock = NSLock()
    /// The transfer under way for each store key.
    private var inFlight: [String: BackgroundTransferTask] = [:]
    private var waiters: [String: [Waiter]] = [:]
    /// What `didFinishDownloadingTo` made of each transfer, until it completes.
    private var finishes: [Int: Finish] = [:]
    private var nextWaiterId = 0
    /// Waiters cancelled before they were registered.
    private var cancelledWaiters = Set<Int>()
    private var attached = false
    private var attaching = false
    private var attachWaiters: [CheckedContinuation<Void, Never>] = []
    /// Transfers that completed while the session's tasks were being read, so they aren't taken as still running.
    private var completedWhileAttaching = Set<Int>()
    private var eventsCompletion: (() -> Void)?

    /// On a background `URLSession` with `identifier`.
    public convenience init(store: ContentFileStore, identifier: String) {
        self.init(store: store, identifier: identifier) { delegate in
            let configuration = URLSessionConfiguration.background(withIdentifier: identifier)
            configuration.isDiscretionary = false
            #if os(iOS)
            configuration.sessionSendsLaunchEvents = true
            #endif
            return URLSessionTransferSession(URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil))
        }
    }

    /// On the session `makeSession` builds for this delegate (a fake in tests).
    public init(
        store: ContentFileStore, identifier: String = BackgroundContentDownloads.sessionIdentifier,
        makeSession: (BackgroundContentDownloads) -> BackgroundTransferSession
    ) {
        self.store = store
        self.identifier = identifier
        super.init()
        self.session = makeSession(self)
    }

    // MARK: Downloading

    public func download(_ request: StoreFileRequest) async throws {
        await attach()
        try Task.checkCancellation()
        let id = makeWaiterId()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                var started: BackgroundTransferTask?
                lock.lock()
                if cancelledWaiters.remove(id) != nil {
                    lock.unlock()
                    continuation.resume(throwing: CancellationError())
                    return
                }
                waiters[request.key, default: []].append(Waiter(id: id, continuation: continuation))
                if inFlight[request.key] == nil {
                    let task = session.makeDownloadTask(with: request.url)
                    task.taskDescription = request.key
                    inFlight[request.key] = task
                    started = task
                }
                lock.unlock()
                started?.resume()
            }
        } onCancel: {
            self.dropWaiter(id)
        }
    }

    public func cancelAll() {
        lock.lock()
        let tasks = Array(inFlight.values)
        inFlight = [:]
        let dropped = waiters.values.flatMap { $0 }
        waiters = [:]
        lock.unlock()
        for task in tasks { task.cancel() }
        // Transfers no waiter knew of (left from an earlier launch, not yet reattached).
        session.transferTasks { tasks in
            for task in tasks { task.cancel() }
        }
        for waiter in dropped { waiter.continuation.resume(throwing: CancellationError()) }
    }

    /// Reads the session's transfers once, so a file already on its way is waited for, not enqueued again.
    public func attach() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            lock.lock()
            if attached {
                lock.unlock()
                continuation.resume()
                return
            }
            attachWaiters.append(continuation)
            let first = !attaching
            attaching = true
            lock.unlock()
            guard first else { return }
            session.transferTasks { [weak self] tasks in self?.reattached(tasks) }
        }
    }

    private func reattached(_ tasks: [BackgroundTransferTask]) {
        lock.lock()
        for task in tasks {
            guard let key = task.taskDescription, inFlight[key] == nil,
                  !completedWhileAttaching.contains(task.taskIdentifier) else { continue }
            inFlight[key] = task
        }
        completedWhileAttaching = []
        attached = true
        let resumed = attachWaiters
        attachWaiters = []
        lock.unlock()
        // A transfer created and never started is started now.
        for task in tasks where task.taskDescription != nil { task.resume() }
        for continuation in resumed { continuation.resume() }
    }

    private func makeWaiterId() -> Int {
        lock.lock()
        defer { lock.unlock() }
        nextWaiterId += 1
        return nextWaiterId
    }

    /// A caller cancelled: it stops waiting, and the transfer carries on for whoever asks next.
    private func dropWaiter(_ id: Int) {
        lock.lock()
        var dropped: Waiter?
        for (key, list) in waiters {
            guard let index = list.firstIndex(where: { $0.id == id }) else { continue }
            dropped = list[index]
            var rest = list
            rest.remove(at: index)
            waiters[key] = rest.isEmpty ? nil : rest
            break
        }
        if dropped == nil { cancelledWaiters.insert(id) }
        lock.unlock()
        dropped?.continuation.resume(throwing: CancellationError())
    }

    // MARK: Per-file handling (the delegate's)

    /// A transfer's file came in at `location` (gone once this returns): checked and moved into the store now.
    func finished(taskIdentifier: Int, key: String?, url: URL?, status: Int?, location: URL) {
        let outcome = place(key: key, url: url, status: status, location: location)
        lock.lock()
        finishes[taskIdentifier] = outcome
        lock.unlock()
    }

    private func place(key: String?, url: URL?, status: Int?, location: URL) -> Finish {
        guard let key else { return .failed(InvalidResponseError()) }
        guard let status else { return .failed(InvalidResponseError()) }
        guard (200..<300).contains(status) else {
            return .failed(CdnFetchError(url: url?.absoluteString ?? key, status: status))
        }
        do {
            let data = try Data(contentsOf: location)
            if let expected = contentAddressedSha256(key) {
                let actual = Sha256.hex(data)
                guard actual == expected else {
                    return .failed(FileHashMismatchError(path: key, expected: expected, actual: actual))
                }
            }
            try store.write(data, to: key)
            return .placed
        } catch {
            return .failed(error)
        }
    }

    /// A transfer ended: whoever waits for its key hears how.
    func completed(taskIdentifier: Int, key: String?, error: Error?) {
        lock.lock()
        let finish = finishes.removeValue(forKey: taskIdentifier)
        if !attached { completedWhileAttaching.insert(taskIdentifier) }
        var resumed: [Waiter] = []
        if let key, let current = inFlight[key], current.taskIdentifier == taskIdentifier {
            inFlight[key] = nil
            resumed = waiters.removeValue(forKey: key) ?? []
        }
        lock.unlock()
        let failure: Error?
        if let error {
            failure = error
        } else if let finish {
            if case .failed(let reason) = finish { failure = reason } else { failure = nil }
        } else {
            failure = InvalidResponseError()
        }
        for waiter in resumed {
            if let failure {
                waiter.continuation.resume(throwing: failure)
            } else {
                waiter.continuation.resume()
            }
        }
    }

    // MARK: Background events

    /// The system relaunched the app for this session's events: `completion` is called once they are all delivered.
    /// False when `identifier` is not this session's.
    @discardableResult
    public func handleEvents(forSession identifier: String, completion: @escaping () -> Void) -> Bool {
        guard identifier == self.identifier else { return false }
        lock.lock()
        eventsCompletion = completion
        lock.unlock()
        return true
    }

    func finishedEvents() {
        lock.lock()
        let completion = eventsCompletion
        eventsCompletion = nil
        lock.unlock()
        guard let completion else { return }
        DispatchQueue.main.async { completion() }
    }
}

extension BackgroundContentDownloads: URLSessionDownloadDelegate {
    public func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        finished(
            taskIdentifier: downloadTask.taskIdentifier, key: downloadTask.taskDescription,
            url: downloadTask.originalRequest?.url, status: (downloadTask.response as? HTTPURLResponse)?.statusCode,
            location: location)
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        completed(taskIdentifier: task.taskIdentifier, key: task.taskDescription, error: error)
    }

    public func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        finishedEvents()
    }
}
