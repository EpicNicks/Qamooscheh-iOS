import Foundation
import QNetwork

/// One course file to put in the store: where it is read from, the store key it lands under, and the course version it
/// is fetched for (a cancel stops only that course's transfers).
public struct StoreFileRequest: Equatable, Sendable {
    public let key: String
    public let url: URL
    public let courseCode: String?
    public let version: Int?

    public init(key: String, url: URL, courseCode: String? = nil, version: Int? = nil) {
        self.key = key
        self.url = url
        self.courseCode = courseCode
        self.version = version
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
    /// The learner cancelled `courseCode`: its transfers stop and its waiters throw `CancellationError`. Other courses'
    /// transfers and waiters are untouched, as is anything asked after this returns. Files already in are kept.
    func cancel(courseCode: String)
}

/// A transfer's `taskDescription`: `<course>|<version>|<store key>`, so a relaunch knows whose it is. A bare key (no
/// course) is read as one nobody owns.
struct TransferTag: Equatable {
    let key: String
    let courseCode: String?
    let version: Int?

    init(key: String, courseCode: String?, version: Int?) {
        self.key = key
        self.courseCode = courseCode
        self.version = version
    }

    init?(_ description: String?) {
        guard let description, !description.isEmpty else { return nil }
        let parts = description.split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false)
        if parts.count == 3, !parts[0].isEmpty, let version = Int(parts[1]), !parts[2].isEmpty {
            self.init(key: String(parts[2]), courseCode: String(parts[0]), version: version)
        } else {
            self.init(key: description, courseCode: nil, version: nil)
        }
    }

    var description: String {
        guard let courseCode else { return key }
        return "\(courseCode)|\(version ?? 0)|\(key)"
    }
}

/// Holds the system's completion handler for a background session's events (the app delegate's
/// `handleEventsForBackgroundURLSession`) apart from the session, and calls it once the session has delivered its events,
/// whichever of the two comes first.
public final class BackgroundSessionEvents: @unchecked Sendable {
    public static let shared = BackgroundSessionEvents()

    private let lock = NSLock()
    private var handlers: [String: () -> Void] = [:]
    /// Sessions that delivered their events before a handler was stored.
    private var delivered = Set<String>()

    public init() {}

    /// The system's handler for `identifier`'s events: called on the main queue once they are delivered, at once if
    /// they already are.
    public func store(forSession identifier: String, completion: @escaping () -> Void) {
        lock.lock()
        if delivered.remove(identifier) != nil {
            lock.unlock()
            DispatchQueue.main.async { completion() }
            return
        }
        let replaced = handlers.updateValue(completion, forKey: identifier)
        lock.unlock()
        if let replaced { DispatchQueue.main.async { replaced() } }
    }

    /// `identifier`'s session delivered every event (`urlSessionDidFinishEvents`).
    public func finished(session identifier: String) {
        lock.lock()
        guard let completion = handlers.removeValue(forKey: identifier) else {
            delivered.insert(identifier)
            lock.unlock()
            return
        }
        lock.unlock()
        DispatchQueue.main.async { completion() }
    }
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
        let courseCode: String?
        let continuation: CheckedContinuation<Void, Error>
    }

    /// A transfer this launch knows of: created here, or reattached from an earlier launch.
    private struct Transfer {
        let task: BackgroundTransferTask
        let tag: TransferTag
    }

    private enum Finish {
        case placed
        case failed(Error)
    }

    private let store: ContentFileStore
    private let identifier: String
    private let events: BackgroundSessionEvents
    private var session: BackgroundTransferSession!

    private let lock = NSLock()
    /// The transfer under way for each store key.
    private var inFlight: [String: Transfer] = [:]
    private var waiters: [String: [Waiter]] = [:]
    /// What `didFinishDownloadingTo` made of each transfer, until it completes.
    private var finishes: [Int: Finish] = [:]
    private var nextWaiterId = 0
    /// Waiters given an id and not registered yet.
    private var pendingWaiters = Set<Int>()
    /// Pending waiters cancelled before they were registered.
    private var cancelledWaiters = Set<Int>()
    private var attached = false
    private var attaching = false
    private var attachWaiters: [CheckedContinuation<Void, Never>] = []
    /// Transfers that completed while the session's tasks were being read, so they aren't taken as still running.
    private var completedWhileAttaching = Set<Int>()
    /// Courses cancelled before the session's tasks were read: their transfers from an earlier launch stop once read.
    private var cancelledBeforeAttach = Set<String>()

    /// On a background `URLSession` with `identifier`.
    public convenience init(store: ContentFileStore, identifier: String, events: BackgroundSessionEvents = .shared) {
        self.init(store: store, identifier: identifier, events: events) { delegate in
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
        events: BackgroundSessionEvents = .shared,
        makeSession: (BackgroundContentDownloads) -> BackgroundTransferSession
    ) {
        self.store = store
        self.identifier = identifier
        self.events = events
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
                pendingWaiters.remove(id)
                if cancelledWaiters.remove(id) != nil {
                    lock.unlock()
                    continuation.resume(throwing: CancellationError())
                    return
                }
                waiters[request.key, default: []].append(
                    Waiter(id: id, courseCode: request.courseCode, continuation: continuation))
                if inFlight[request.key] == nil {
                    let tag = TransferTag(key: request.key, courseCode: request.courseCode, version: request.version)
                    let task = session.makeDownloadTask(with: request.url)
                    task.taskDescription = tag.description
                    inFlight[request.key] = Transfer(task: task, tag: tag)
                    started = task
                }
                lock.unlock()
                started?.resume()
            }
        } onCancel: {
            self.dropWaiter(id)
        }
    }

    /// Settled under the lock against the transfers this launch tracks, so a transfer or waiter added after it returns
    /// is never touched. A transfer another course is still waiting for goes on (a recording two courses share).
    public func cancel(courseCode: String) {
        lock.lock()
        var dropped: [Waiter] = []
        var droppedKeys = Set<String>()
        for key in Array(waiters.keys) {
            let list = waiters[key] ?? []
            let mine = list.filter { $0.courseCode == courseCode }
            guard !mine.isEmpty else { continue }
            let rest = list.filter { $0.courseCode != courseCode }
            dropped += mine
            droppedKeys.insert(key)
            waiters[key] = rest.isEmpty ? nil : rest
        }
        // Stopped: nobody else waits for it, and it is this course's (tagged so, or only this course waited for it).
        let stoppedKeys = inFlight.filter { key, transfer in
            waiters[key] == nil && (transfer.tag.courseCode == courseCode || droppedKeys.contains(key))
        }.map { $0.key }
        var stopped: [BackgroundTransferTask] = []
        for key in stoppedKeys {
            if let transfer = inFlight.removeValue(forKey: key) { stopped.append(transfer.task) }
        }
        if !attached { cancelledBeforeAttach.insert(courseCode) }
        lock.unlock()
        for task in stopped { task.cancel() }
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

    /// Every transfer here is from an earlier launch: nothing is enqueued before this has run.
    private func reattached(_ tasks: [BackgroundTransferTask]) {
        lock.lock()
        var stopped: [BackgroundTransferTask] = []
        var kept: [BackgroundTransferTask] = []
        for task in tasks {
            guard let tag = TransferTag(task.taskDescription) else { continue }
            if let code = tag.courseCode, cancelledBeforeAttach.contains(code) {
                stopped.append(task)
                continue
            }
            guard inFlight[tag.key] == nil, !completedWhileAttaching.contains(task.taskIdentifier) else { continue }
            inFlight[tag.key] = Transfer(task: task, tag: tag)
            kept.append(task)
        }
        completedWhileAttaching = []
        cancelledBeforeAttach = []
        attached = true
        let resumed = attachWaiters
        attachWaiters = []
        lock.unlock()
        for task in stopped { task.cancel() }
        // A transfer created and never started is started now.
        for task in kept { task.resume() }
        for continuation in resumed { continuation.resume() }
    }

    private func makeWaiterId() -> Int {
        lock.lock()
        defer { lock.unlock() }
        nextWaiterId += 1
        pendingWaiters.insert(nextWaiterId)
        return nextWaiterId
    }

    /// A caller cancelled: it stops waiting, and the transfer carries on for whoever asks next.
    func dropWaiter(_ id: Int) {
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
        // Not registered yet: it is turned away when it is. Already resumed: nothing to do.
        if dropped == nil, pendingWaiters.contains(id) { cancelledWaiters.insert(id) }
        lock.unlock()
        dropped?.continuation.resume(throwing: CancellationError())
    }

    /// How many ids are held for waiters not yet registered or cancelled before registering (tests).
    var heldWaiterIds: Int {
        lock.lock()
        defer { lock.unlock() }
        return pendingWaiters.count + cancelledWaiters.count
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
        if let key, let current = inFlight[key], current.task.taskIdentifier == taskIdentifier {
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

    /// The system relaunched the app for this session's events: `completion` is called once they are all delivered,
    /// at once if they already are. False when `identifier` is not this session's.
    @discardableResult
    public func handleEvents(forSession identifier: String, completion: @escaping () -> Void) -> Bool {
        guard identifier == self.identifier else { return false }
        events.store(forSession: identifier, completion: completion)
        return true
    }

    func finishedEvents() {
        events.finished(session: identifier)
    }
}

extension BackgroundContentDownloads: URLSessionDownloadDelegate {
    public func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        finished(
            taskIdentifier: downloadTask.taskIdentifier, key: TransferTag(downloadTask.taskDescription)?.key,
            url: downloadTask.originalRequest?.url, status: (downloadTask.response as? HTTPURLResponse)?.statusCode,
            location: location)
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        completed(taskIdentifier: task.taskIdentifier, key: TransferTag(task.taskDescription)?.key, error: error)
    }

    public func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        finishedEvents()
    }
}
