import Foundation
import QModel
import QNetwork

/// What became of a finished or skipped Journey Basics lesson.
public enum BasicsResult: Equatable, Sendable {
    /// The server has it; `xp` is what it earned, 0 for a skip or a replay.
    case sent(xp: Int)
    /// Waiting on the device for a connection.
    case kept
    /// It couldn't be saved: the server won't take it, now or later.
    case refused
}

/// A course's progress as this device knows it: the server's lists and what is still waiting to be sent.
public struct BasicsProgress: Equatable, Sendable {
    public var completed: [String]
    public var skipped: [String]
    public var pendingCompleted: [String]
    public var pendingSkipped: [String]

    public init(completed: [String] = [], skipped: [String] = [], pendingCompleted: [String] = [], pendingSkipped: [String] = []) {
        self.completed = completed
        self.skipped = skipped
        self.pendingCompleted = pendingCompleted
        self.pendingSkipped = pendingSkipped
    }
}

/// The three calls the repository makes (`BasicsApi`), so tests can stand in for the server.
public protocol BasicsCalling: Sendable {
    func progress(courseCode: String) async throws -> BasicsProgressResponse
    func complete(_ request: CompleteBasicsRequest) async throws -> CompleteBasicsResponse
    func skip(_ request: SkipBasicsRequest) async throws -> SkipBasicsResponse
}

extension BasicsApi: BasicsCalling {}

/// A lesson finished or skipped here and not yet taken by the server.
struct PendingBasicsAction: Codable, Equatable, Sendable {
    var id: UUID
    var courseCode: String
    var lessonKey: String
    var completed: Bool
    var occurredAt: String
}

/// Journey Basics' progress (API_SPEC §2.21; Android BasicsRepository): the last the server gave, and the queue of what
/// was finished or skipped, saved first and then sent. One file per user. Its own system: nothing here touches cards,
/// the cursor or the Stowage.
public actor BasicsRepository {
    private struct Known: Codable {
        var completed: [String] = []
        var skipped: [String] = []
    }

    private struct Saved: Codable {
        /// By course code.
        var progress: [String: Known] = [:]
        var pending: [PendingBasicsAction] = []
    }

    private let api: BasicsCalling
    private let store: ContentFileStore
    private let currentUserId: @Sendable () async -> String?
    private let now: @Sendable () -> Date
    private let onEarned: @Sendable () -> Void

    /// Counts what the server has taken, so progress fetched from before it never undoes it.
    private var sentCount = 0
    /// What the last flush said of the actions `record` is waiting on, whichever flush sent them.
    private var outcomes: [UUID: BasicsResult] = [:]
    private var awaited: Set<UUID> = []
    private var flushing = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    /// `onEarned` runs after a first completion paid XP, which counts for the streak, the leagues and the daily goal.
    public init(
        api: BasicsCalling, store: ContentFileStore, currentUserId: @escaping @Sendable () async -> String?,
        now: @escaping @Sendable () -> Date = { Date() }, onEarned: @escaping @Sendable () -> Void = {}
    ) {
        self.api = api
        self.store = store
        self.currentUserId = currentUserId
        self.now = now
        self.onEarned = onEarned
    }

    static func key(userId: String) -> String {
        "basics/" + userId.utf8.map { String(format: "%02x", $0) }.joined() + ".json"
    }

    public func progress(userId: String, courseCode: String) -> BasicsProgress {
        let saved = (try? load(userId)) ?? Saved()
        let known = saved.progress[courseCode] ?? Known()
        let pending = saved.pending.filter { $0.courseCode == courseCode }
        return BasicsProgress(
            completed: known.completed, skipped: known.skipped,
            pendingCompleted: pending.filter { $0.completed }.map { $0.lessonKey },
            pendingSkipped: pending.filter { !$0.completed }.map { $0.lessonKey })
    }

    /// Fetches the server's progress. Offline (or on any failure) what was last known stands.
    public func refresh(userId: String, courseCode: String) async {
        let before = sentCount
        guard let fresh = try? await api.progress(courseCode: courseCode), await currentUserId() == userId else { return }
        // Something was sent while this was being fetched: the answer may be from before it.
        guard sentCount == before else { return }
        try? update(userId) {
            $0.progress[courseCode] = Known(completed: fresh.completedKeys, skipped: fresh.skippedKeys)
        }
    }

    /// Saves a finish or a skip, then tries to send it. One action is kept per lesson, and a skip never replaces a finish.
    public func record(userId: String, courseCode: String, lessonKey: String, completed: Bool) async -> BasicsResult {
        var action = PendingBasicsAction(
            id: UUID(), courseCode: courseCode, lessonKey: lessonKey, completed: completed, occurredAt: QDates.format(now()))
        do {
            try update(userId) { saved in
                if let index = saved.pending.firstIndex(where: { $0.courseCode == courseCode && $0.lessonKey == lessonKey }) {
                    if saved.pending[index].completed {
                        action = saved.pending[index]
                    } else {
                        saved.pending[index] = action
                    }
                } else {
                    saved.pending.append(action)
                }
            }
        } catch {
            // It can't be kept (a full disk): now or never.
            guard await currentUserId() == userId, let result = try? await send(action) else { return .refused }
            if case .sent(let xp) = result.outcome, xp > 0 { onEarned() }
            return result.outcome
        }
        let id = action.id
        awaited.insert(id)
        try? await flush(userId: userId)
        awaited.remove(id)
        return outcomes.removeValue(forKey: id) ?? .kept
    }

    /// Sends everything queued for `userId`, one at a time. Throws on a failure that may pass, leaving the rest queued.
    public func flush(userId: String) async throws {
        await startFlush()
        var earned = false
        defer {
            endFlush()
            if earned { onEarned() }
        }
        for action in try load(userId).pending {
            guard await currentUserId() == userId else { throw AccountChangedError() }
            let result = try await send(action)
            var sent = false
            if case .sent(let xp) = result.outcome {
                sent = true
                sentCount += 1
                if xp > 0 { earned = true }
            }
            // One write, so the lesson is never briefly undone between leaving the queue and joining the progress.
            try update(userId) { saved in
                saved.pending.removeAll { $0.id == action.id }
                guard sent else { return }
                var known = saved.progress[action.courseCode] ?? Known()
                if result.isCompleted {
                    if !known.completed.contains(action.lessonKey) { known.completed.append(action.lessonKey) }
                } else if !known.skipped.contains(action.lessonKey) {
                    known.skipped.append(action.lessonKey)
                }
                saved.progress[action.courseCode] = known
            }
            if awaited.contains(action.id) { outcomes[action.id] = result.outcome }
        }
    }

    /// An expired session: the progress goes, and what is still to send waits for the learner to sign back in.
    public func clearProgress(userId: String) throws {
        if try load(userId).pending.isEmpty {
            try clear(userId: userId)
        } else {
            try update(userId) { $0.progress = [:] }
        }
    }

    /// Sign-out.
    public func clear(userId: String) throws {
        try store.remove(Self.key(userId: userId))
    }

    /// A refusal that retrying can't change; signing in again can change a 401 or a 403.
    static func isDefinitive(_ status: Int) -> Bool {
        (400..<500).contains(status) && ![401, 403, 408, 429].contains(status)
    }

    private func send(_ action: PendingBasicsAction) async throws -> (outcome: BasicsResult, isCompleted: Bool) {
        do {
            if action.completed {
                let response = try await api.complete(CompleteBasicsRequest(
                    courseCode: action.courseCode, lessonKey: action.lessonKey, occurredAt: action.occurredAt))
                return (.sent(xp: response.xp), true)
            }
            let response = try await api.skip(SkipBasicsRequest(courseCode: action.courseCode, lessonKey: action.lessonKey))
            return (.sent(xp: 0), response.outcome == SkipBasicsResponse.alreadyCompleted)
        } catch let error as ApiError where Self.isDefinitive(error.status) {
            return (.refused, false)
        }
    }

    // One flush at a time, so nothing is sent twice at once.
    private func startFlush() async {
        if !flushing {
            flushing = true
            return
        }
        await withCheckedContinuation { waiting.append($0) }
    }

    private func endFlush() {
        if waiting.isEmpty {
            flushing = false
        } else {
            waiting.removeFirst().resume()
        }
    }

    private func update(_ userId: String, _ change: (inout Saved) -> Void) throws {
        var saved = try load(userId)
        change(&saved)
        try store.write(try JSONEncoder().encode(saved), to: Self.key(userId: userId))
    }

    /// Nothing saved, or bytes that can't be read as it, is nothing known; a read that fails throws, so it never wipes the queue.
    private func load(_ userId: String) throws -> Saved {
        guard let data = try store.read(Self.key(userId: userId)) else { return Saved() }
        return (try? JSONDecoder().decode(Saved.self, from: data)) ?? Saved()
    }
}
