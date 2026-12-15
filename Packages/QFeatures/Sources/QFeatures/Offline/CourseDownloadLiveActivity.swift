#if os(iOS) && canImport(ActivityKit)
import ActivityKit
import Combine
import Foundation
import QActivity
import QData
import QModel
import QNetwork

/// Drives the course download's Live Activity from the app-scoped `CourseDownloadCoordinator` (Android
/// `CourseDownloadNotification`): shown while a run downloads, updated from the coordinator's progress (published at
/// most once a second, background-session wakeups included), and gone as soon as the run stops, as Android's foreground
/// notification goes with its worker. Its Cancel cancels the course's download.
@MainActor
public final class CourseDownloadLiveActivity {
    /// The one observer the app keeps.
    public private(set) static var shared: CourseDownloadLiveActivity?

    private let coordinator: CourseDownloadCoordinator
    private var subscription: AnyCancellable?
    private var activities: [String: Activity<CourseDownloadActivityAttributes>] = [:]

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
        // Activities a previous run of the app left: picked up by course, and ended unless that course is downloading.
        for activity in Activity<CourseDownloadActivityAttributes>.activities {
            let code = activity.attributes.courseCode
            if let kept = activities[code] { end(kept, phase: nil) }
            activities[code] = activity
        }
        subscription = coordinator.$statuses.sink { [weak self] statuses in
            MainActor.assumeIsolated { self?.apply(statuses) }
        }
    }

    private func apply(_ statuses: [String: CourseDownloadStatus]) {
        for (code, status) in statuses {
            guard case let .downloading(done, total) = status.state else { continue }
            let content = CourseDownloadActivityContent(
                done: done, total: total, bytes: status.size?.bytes, approximate: status.size?.approximate ?? false)
            if let activity = activities[code], Self.names(activity.attributes, status.course) {
                guard activity.content.state != content else { continue }
                Task { await activity.update(ActivityContent(state: content, staleDate: nil)) }
            } else {
                if let old = activities.removeValue(forKey: code) { end(old, phase: nil) }
                start(status.course, content)
            }
        }
        for (code, activity) in activities {
            if let status = statuses[code], Self.names(activity.attributes, status.course),
               case .downloading = status.state { continue }
            activities[code] = nil
            end(activity, phase: statuses[code].flatMap { Self.names(activity.attributes, $0.course) ? Self.phase($0.state) : nil })
        }
    }

    private func start(_ course: CourseRef, _ content: CourseDownloadActivityContent) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let attributes = CourseDownloadActivityAttributes(
            courseCode: course.code, courseVersion: course.version, manifestSha256: course.manifestSha256)
        guard let activity = try? Activity<CourseDownloadActivityAttributes>.request(
            attributes: attributes, content: ActivityContent(state: content, staleDate: nil), pushType: nil) else { return }
        activities[course.code] = activity
    }

    /// Ends `activity` at once (Android's notification leaves with its worker), its last state marked with `phase`.
    private func end(_ activity: Activity<CourseDownloadActivityAttributes>, phase: CourseDownloadActivityContent.Phase?) {
        var final = activity.content.state
        if let phase { final.phase = phase }
        Task { await activity.end(ActivityContent(state: final, staleDate: nil), dismissalPolicy: .immediate) }
    }

    private static func names(_ attributes: CourseDownloadActivityAttributes, _ course: CourseRef) -> Bool {
        attributes.courseCode == course.code && attributes.courseVersion == course.version
            && attributes.manifestSha256 == course.manifestSha256
    }

    private static func phase(_ state: CourseDownloadState) -> CourseDownloadActivityContent.Phase? {
        switch state {
        case .complete: return .complete
        case .failed: return .failed
        case .cancelled: return .cancelled
        case .queued, .downloading, .waiting, .awaitingApproval: return nil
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
