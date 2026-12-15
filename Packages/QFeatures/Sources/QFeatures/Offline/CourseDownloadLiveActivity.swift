#if os(iOS) && canImport(ActivityKit)
import ActivityKit
import Combine
import Foundation
import QActivity
import QData
import QModel
import QNetwork

/// Drives the course download's Live Activity from the app-scoped `CourseDownloadCoordinator` (Android
/// `CourseDownloadNotification`): started once a run downloads, updated from the coordinator's progress (published at
/// most once a second, background-session wakeups included), kept through queued and waiting (iOS cannot start one again
/// from the background), and ended on complete, failed or cancelled, or when the job record is gone. Activities a
/// previous run of the app left are adopted, not ended. The decisions are `CourseDownloadActivityPlan`'s. Its Cancel
/// cancels the course's download.
@MainActor
public final class CourseDownloadLiveActivity {
    /// The one observer the app keeps.
    public private(set) static var shared: CourseDownloadLiveActivity?

    private let coordinator: CourseDownloadCoordinator
    private var subscription: AnyCancellable?
    private var activities: [String: Activity<CourseDownloadActivityAttributes>] = [:]
    private var initial = true

    /// Starts showing `coordinator`'s downloads and routes the activity's Cancel to it.
    @discardableResult
    public static func observe(_ coordinator: CourseDownloadCoordinator) -> CourseDownloadLiveActivity {
        let observer = CourseDownloadLiveActivity(coordinator: coordinator)
        shared = observer
        CourseDownloadCancel.handler = { [weak coordinator] code, version, sha in
            coordinator?.cancel(CourseRef(code: code, version: version, manifestSha256: sha))
        }
        return observer
    }

    private init(coordinator: CourseDownloadCoordinator) {
        self.coordinator = coordinator
        let existing = Activity<CourseDownloadActivityAttributes>.activities
        let adopted = CourseDownloadActivityPlan.adopt(existing.map { $0.attributes }, jobs: recordedJobs())
        for activity in existing {
            let attributes = activity.attributes
            if adopted.kept[attributes.courseCode] == attributes, activities[attributes.courseCode] == nil {
                activities[attributes.courseCode] = activity
            } else {
                end(activity, activity.content.state)
            }
        }
        subscription = coordinator.$statuses.sink { [weak self] statuses in
            MainActor.assumeIsolated { self?.apply(statuses) }
        }
    }

    private func apply(_ statuses: [String: CourseDownloadStatus]) {
        let isInitial = initial
        initial = false
        var current: [String: (attributes: CourseDownloadActivityAttributes, content: CourseDownloadActivityContent)] = [:]
        for (code, activity) in activities {
            current[code] = (activity.attributes, activity.content.state)
        }
        var inputs: [String: CourseDownloadActivityStatus] = [:]
        for (code, status) in statuses {
            inputs[code] = CourseDownloadActivityStatus(attributes: Self.attributes(status.course), input: Self.input(status))
        }
        let actions = CourseDownloadActivityPlan.actions(
            current: current, statuses: inputs, jobs: recordedJobs(), initial: isInitial)
        for action in actions {
            switch action {
            case let .start(attributes, content):
                start(attributes, content)
            case let .update(attributes, content):
                guard let activity = activities[attributes.courseCode] else { continue }
                Task { await activity.update(ActivityContent(state: content, staleDate: nil)) }
            case let .end(attributes, content):
                guard let activity = activities.removeValue(forKey: attributes.courseCode) else { continue }
                end(activity, content)
            }
        }
    }

    /// The downloads whose job is still kept.
    private func recordedJobs() -> Set<CourseDownloadActivityAttributes> {
        var codes = Set<String>()
        for status in coordinator.statuses.values { codes.insert(status.course.code) }
        for activity in Activity<CourseDownloadActivityAttributes>.activities { codes.insert(activity.attributes.courseCode) }
        var recorded = Set<CourseDownloadActivityAttributes>()
        for code in codes {
            if let job = coordinator.job(courseCode: code) { recorded.insert(Self.attributes(job.course)) }
        }
        return recorded
    }

    private func start(_ attributes: CourseDownloadActivityAttributes, _ content: CourseDownloadActivityContent) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        guard let activity = try? Activity<CourseDownloadActivityAttributes>.request(
            attributes: attributes, content: ActivityContent(state: content, staleDate: nil), pushType: nil) else { return }
        activities[attributes.courseCode] = activity
    }

    /// Ends `activity` at once (Android's notification leaves with its worker), showing `final` last.
    private func end(_ activity: Activity<CourseDownloadActivityAttributes>, _ final: CourseDownloadActivityContent) {
        Task { await activity.end(ActivityContent(state: final, staleDate: nil), dismissalPolicy: .immediate) }
    }

    private static func attributes(_ course: CourseRef) -> CourseDownloadActivityAttributes {
        CourseDownloadActivityAttributes(
            courseCode: course.code, courseVersion: course.version, manifestSha256: course.manifestSha256)
    }

    private static func input(_ status: CourseDownloadStatus) -> CourseDownloadActivityInput {
        switch status.state {
        case .queued: return .queued
        case let .downloading(done, total):
            return .downloading(
                done: done, total: total, bytes: status.size?.bytes, approximate: status.size?.approximate ?? false)
        case let .waiting(offline): return .waiting(offline: offline)
        case .complete: return .complete
        case .failed: return .failed
        case .cancelled: return .cancelled
        case .awaitingApproval: return .other
        }
    }

    // w4-live-activity STAND-IN: the app had no app-scoped coordinator on this branch's base. w2 creates the real one in
    // QamooschehApp; its merge passes that to `observe` and deletes this.
    public static func standInCoordinator() -> CourseDownloadCoordinator {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let downloader = CourseDownloader(
            cdn: CdnClient(baseURL: ContentCdn.defaultBaseURL),
            store: FileContentStore(root: support.appendingPathComponent("content", isDirectory: true)))
        return CourseDownloadCoordinator(
            runner: CourseDownloaderRunner(downloader: downloader),
            jobs: UserDefaultsCourseDownloadJobStore(),
            choices: UserDefaultsDownloadChoiceStore(),
            network: { currentNetworkKind() })
    }
}
#endif
