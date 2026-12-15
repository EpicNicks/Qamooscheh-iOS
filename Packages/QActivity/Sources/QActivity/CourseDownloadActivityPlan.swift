import Foundation

/// Where one course's download stands, as the activity needs it (the coordinator's `CourseDownloadState`, without QData).
public enum CourseDownloadActivityInput: Equatable, Sendable {
    /// A run about to start (or between runs): the activity stays as it was.
    case queued
    /// `total` is 0 until known.
    case downloading(done: Int, total: Int, bytes: Int64?, approximate: Bool)
    case waiting(offline: Bool)
    case complete
    case failed
    case cancelled
    /// Not a download of this course (a newer version awaiting approval): no activity of its own.
    case other
}

/// A course's status: which download it names and where it stands.
public struct CourseDownloadActivityStatus: Equatable, Sendable {
    public var attributes: CourseDownloadActivityAttributes
    public var input: CourseDownloadActivityInput

    public init(attributes: CourseDownloadActivityAttributes, input: CourseDownloadActivityInput) {
        self.attributes = attributes
        self.input = input
    }
}

/// What to do with the Live Activities: pure, so it is tested without ActivityKit.
public enum CourseDownloadActivityPlan {
    public enum Action: Equatable, Sendable {
        /// Request a new activity (only possible with the app in the foreground).
        case start(CourseDownloadActivityAttributes, CourseDownloadActivityContent)
        case update(CourseDownloadActivityAttributes, CourseDownloadActivityContent)
        /// End it at once, showing `content` last.
        case end(CourseDownloadActivityAttributes, CourseDownloadActivityContent)
    }

    /// Activities left by an earlier run of the app: one per course is kept (the one whose job is still recorded, else
    /// the last), the rest are returned to end. Returns (kept by course code, to end).
    public static func adopt(
        _ existing: [CourseDownloadActivityAttributes], jobs: Set<CourseDownloadActivityAttributes>
    ) -> (kept: [String: CourseDownloadActivityAttributes], ended: [CourseDownloadActivityAttributes]) {
        var kept: [String: CourseDownloadActivityAttributes] = [:]
        var ended: [CourseDownloadActivityAttributes] = []
        for attributes in existing {
            let code = attributes.courseCode
            guard let held = kept[code] else {
                kept[code] = attributes
                continue
            }
            if jobs.contains(held) && !jobs.contains(attributes) {
                ended.append(attributes)
            } else {
                ended.append(held)
                kept[code] = attributes
            }
        }
        return (kept, ended)
    }

    /// The actions that bring the `current` activities (by course code) in line with `statuses` (by course code).
    /// `jobs` names the downloads whose job is still recorded. An activity stays through queued and waiting, and ends
    /// on complete, failed or cancelled, or when its job record is gone; never on the `initial` replay, when the
    /// coordinator may not yet know about a job it is about to resume. A new activity starts only once a run downloads.
    public static func actions(
        current: [String: (attributes: CourseDownloadActivityAttributes, content: CourseDownloadActivityContent)],
        statuses: [String: CourseDownloadActivityStatus],
        jobs: Set<CourseDownloadActivityAttributes>,
        initial: Bool
    ) -> [Action] {
        var ends: [Action] = []
        var others: [Action] = []
        var held: Set<String> = []
        for code in current.keys.sorted() {
            guard let activity = current[code] else { continue }
            let attributes = activity.attributes
            let shown = activity.content
            guard let status = statuses[code], status.attributes == attributes else {
                if !initial && !jobs.contains(attributes) {
                    ends.append(.end(attributes, shown))
                } else {
                    held.insert(code)
                }
                continue
            }
            var next = shown
            switch status.input {
            case .queued:
                next.phase = .downloading
            case let .downloading(done, total, bytes, approximate):
                next = CourseDownloadActivityContent(done: done, total: total, bytes: bytes, approximate: approximate)
            case let .waiting(offline):
                next.phase = offline ? .waitingOffline : .waiting
            case .complete, .failed, .cancelled:
                next.phase = finalPhase(status.input) ?? shown.phase
                ends.append(.end(attributes, next))
                continue
            case .other:
                if !initial && !jobs.contains(attributes) {
                    ends.append(.end(attributes, shown))
                } else {
                    held.insert(code)
                }
                continue
            }
            held.insert(code)
            if next != shown { others.append(.update(attributes, next)) }
        }
        for code in statuses.keys.sorted() where !held.contains(code) {
            guard let status = statuses[code],
                  case let .downloading(done, total, bytes, approximate) = status.input else { continue }
            others.append(.start(
                status.attributes,
                CourseDownloadActivityContent(done: done, total: total, bytes: bytes, approximate: approximate)))
        }
        return ends + others
    }

    private static func finalPhase(_ input: CourseDownloadActivityInput) -> CourseDownloadActivityContent.Phase? {
        switch input {
        case .complete: return .complete
        case .failed: return .failed
        case .cancelled: return .cancelled
        case .queued, .downloading, .waiting, .other: return nil
        }
    }
}
