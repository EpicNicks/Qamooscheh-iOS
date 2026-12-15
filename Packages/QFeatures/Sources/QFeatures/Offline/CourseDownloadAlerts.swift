import Combine
import Foundation
import QData
import QModel
import QNetwork
#if canImport(UIKit)
import UIKit
#endif

/// A course download's ending, as a local notification says it (owner-approved addition; Android has none).
public enum CourseDownloadAlert: Equatable, Sendable {
    case complete
    case failed

    /// The notification's line. `complete` is proposed copy; `failed` is the banner's wording.
    public var body: String {
        switch self {
        case .complete: return "Your course is downloaded."
        case .failed: return CourseDownloadState.failed.label
        }
    }

    /// The notification's identifier: one per course, so a later one replaces an earlier one.
    public static func identifier(courseCode: String) -> String {
        "course-download.\(courseCode)"
    }
}

/// Posts one notification when a course download completes or fails for good while the app is not active (the banner
/// covers it while active). Never for a retry wait or a cancel; nothing when notifications are denied. Asks for
/// permission when a download starts while the app is active and permission was never asked. Uses the reminders'
/// notification seam (`ReminderCenter`), whose delegate already handles taps (they open the app).
@MainActor
public final class CourseDownloadAlerts {
    private let center: ReminderCenter
    private let isActive: @MainActor () -> Bool
    private var previous: [String: CourseDownloadState] = [:]
    private var asked = false
    private var subscription: AnyCancellable?
    /// The last queued notification work; each waits for the one before, so they run in order.
    private var last: Task<Void, Never>?

    public init(coordinator: CourseDownloadCoordinator, center: ReminderCenter, isActive: @escaping @MainActor () -> Bool) {
        self.center = center
        self.isActive = isActive
        previous = coordinator.statuses.mapValues { $0.state }
        subscription = coordinator.$statuses.sink { [weak self] statuses in
            MainActor.assumeIsolated { self?.receive(statuses) }
        }
    }

    /// Lets the queued notification work finish (tests).
    func idle() async {
        await last?.value
    }

    func receive(_ statuses: [String: CourseDownloadStatus]) {
        let active = isActive()
        var alerts: [(String, CourseDownloadAlert)] = []
        var started = false
        for (code, status) in statuses {
            let before = previous[code]
            guard before != status.state else { continue }
            let wasRunning = before.map(Self.isRunning) ?? false
            switch status.state {
            case .complete where wasRunning && !active:
                alerts.append((code, .complete))
            case .failed where wasRunning && !active:
                alerts.append((code, .failed))
            case .queued, .downloading:
                if !wasRunning && active { started = true }
            default:
                break
            }
        }
        previous = statuses.mapValues { $0.state }
        guard started || !alerts.isEmpty else { return }
        let ask = started && !asked
        if ask { asked = true }
        let center = self.center
        let before = last
        last = Task {
            await before?.value
            let authorization = await center.authorization()
            if ask && authorization == .notDetermined {
                _ = await center.requestAuthorization()
            }
            guard !alerts.isEmpty, authorization == .granted else { return }
            for (code, alert) in alerts.sorted(by: { $0.0 < $1.0 }) {
                await center.postNow(id: CourseDownloadAlert.identifier(courseCode: code), body: alert.body)
            }
        }
    }

    /// Queued, downloading or waiting to retry: a download that has not ended.
    private static func isRunning(_ state: CourseDownloadState) -> Bool {
        switch state {
        case .queued, .downloading, .waiting: return true
        case .complete, .failed, .cancelled, .awaitingApproval: return false
        }
    }
}

#if canImport(UIKit) && canImport(UserNotifications)
extension CourseDownloadAlerts {
    /// The app's alerts: the system notification center, "active" being the app in the foreground.
    public static func live(coordinator: CourseDownloadCoordinator) -> CourseDownloadAlerts {
        CourseDownloadAlerts(
            coordinator: coordinator, center: SystemReminderCenter(),
            isActive: { UIApplication.shared.applicationState == .active })
    }

    /// PLACEHOLDER until w2 lands the app-scoped coordinator: the app's coordinator on the device's course files.
    public static func placeholderCoordinator() -> CourseDownloadCoordinator {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let disk = FileContentStore(root: support.appendingPathComponent("content", isDirectory: true))
        let downloader = CourseDownloader(cdn: CdnClient(baseURL: ContentCdn.defaultBaseURL), store: disk)
        return CourseDownloadCoordinator(
            runner: CourseDownloaderRunner(downloader: downloader),
            jobs: UserDefaultsCourseDownloadJobStore(), choices: UserDefaultsDownloadChoiceStore(),
            network: { currentNetworkKind() })
    }
}
#endif
