import Foundation
import QModel

/// Whether a download is the course's first (nothing on the device to use meanwhile) or an update of one in use.
public enum CourseDownloadKind: String, Codable, Equatable, Sendable {
    case first
    case update
}

/// What a download fetches beyond the base (Android `DownloadPlan`): the saved choice when it was asked for, around the
/// learner's current unit. Resolved to a `DownloadSelection` once the version's manifest is in.
public struct CourseDownloadPlan: Codable, Equatable, Sendable {
    public var choice: OfflineDownloadChoice?
    public var currentUnitKey: String?

    public init(choice: OfflineDownloadChoice? = nil, currentUnitKey: String? = nil) {
        self.choice = choice
        self.currentUnitKey = currentUnitKey
    }

    /// The files the plan keeps for a version whose units are `unitIds`.
    public func selection(unitIds: [String]) -> DownloadSelection {
        DownloadWindow.selection(choice: choice, unitIds: unitIds, currentUnitKey: currentUnitKey)
    }
}

/// A download under way, kept so one cut off (the app killed) or cancelled resumes on the next launch.
public struct CourseDownloadJob: Codable, Equatable, Sendable {
    public var courseCode: String
    public var version: Int
    public var manifestSha256: String
    public var plan: CourseDownloadPlan
    public var kind: CourseDownloadKind
    /// A version moved without the learner's agreement: it may only use an unmetered network (Wi-Fi).
    public var unmeteredOnly: Bool
    /// The learner cancelled it; it waits for the next launch (or for them to ask again).
    public var cancelled: Bool

    public init(
        course: CourseRef, plan: CourseDownloadPlan, kind: CourseDownloadKind,
        unmeteredOnly: Bool = false, cancelled: Bool = false
    ) {
        self.courseCode = course.code
        self.version = course.version
        self.manifestSha256 = course.manifestSha256
        self.plan = plan
        self.kind = kind
        self.unmeteredOnly = unmeteredOnly
        self.cancelled = cancelled
    }

    public var course: CourseRef { CourseRef(code: courseCode, version: version, manifestSha256: manifestSha256) }

    /// The same download: same version and the same plan under the same network rule.
    public func sameWork(as other: CourseDownloadJob) -> Bool {
        course == other.course && plan == other.plan && unmeteredOnly == other.unmeteredOnly
    }
}

/// Where download jobs are kept: one per course, on this device.
public protocol CourseDownloadJobStore: Sendable {
    func jobs() -> [CourseDownloadJob]
    func save(_ job: CourseDownloadJob)
    func remove(courseCode: String)
}

/// UserDefaults-backed jobs.
public struct UserDefaultsCourseDownloadJobStore: CourseDownloadJobStore, @unchecked Sendable {
    private let defaults: UserDefaults
    static let key = "courseDownloadJobs"

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    private func all() -> [String: CourseDownloadJob] {
        guard let data = defaults.data(forKey: Self.key),
              let decoded = try? JSONDecoder().decode([String: CourseDownloadJob].self, from: data) else { return [:] }
        return decoded
    }

    private func write(_ jobs: [String: CourseDownloadJob]) {
        guard let data = try? JSONEncoder().encode(jobs) else { return }
        defaults.set(data, forKey: Self.key)
    }

    public func jobs() -> [CourseDownloadJob] {
        all().values.sorted { $0.courseCode < $1.courseCode }
    }

    public func save(_ job: CourseDownloadJob) {
        var jobs = all()
        jobs[job.courseCode] = job
        write(jobs)
    }

    public func remove(courseCode: String) {
        var jobs = all()
        jobs[courseCode] = nil
        write(jobs)
    }
}

/// In-memory jobs for tests and previews.
public final class InMemoryCourseDownloadJobStore: CourseDownloadJobStore, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [String: CourseDownloadJob]

    public init(_ jobs: [CourseDownloadJob] = []) {
        var byCode: [String: CourseDownloadJob] = [:]
        for job in jobs { byCode[job.courseCode] = job }
        self.stored = byCode
    }

    public func jobs() -> [CourseDownloadJob] {
        lock.lock()
        defer { lock.unlock() }
        return stored.values.sorted { $0.courseCode < $1.courseCode }
    }

    public func save(_ job: CourseDownloadJob) {
        lock.lock()
        defer { lock.unlock() }
        stored[job.courseCode] = job
    }

    public func remove(courseCode: String) {
        lock.lock()
        defer { lock.unlock() }
        stored[courseCode] = nil
    }
}
