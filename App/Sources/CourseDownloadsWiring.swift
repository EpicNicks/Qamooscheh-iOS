import Foundation
import QFeatures

/// The app's one course download coordinator and what it listens to. Created once, in `QamooschehApp.init`, and handed
/// to the tabs. Its files go on the background session (`PathServices.live(storeFiles:)`); the Live Activity and the
/// finished/failed alert observe it here.
@MainActor
enum CourseDownloadsWiring {
    private static var networkObserver: NSObjectProtocol?
    /// Kept for the app's lifetime: it posts the finished/failed notification while the app is not active.
    private static var alerts: CourseDownloadAlerts?

    /// Builds the coordinator from the Learn tab's services, hooks the Live Activity and the alert to it, starts the
    /// jobs an earlier run left (cut off or cancelled), and starts jobs waiting for a connection whenever the connection
    /// changes. Nil without services.
    static func make(path: PathServices?) -> AppCourseDownloads? {
        guard let downloads = path?.makeDownloadCoordinator() else { return nil }
        if let old = networkObserver { NotificationCenter.default.removeObserver(old) }
        networkObserver = NotificationCenter.default.addObserver(
            forName: PathServices.networkKindChanged, object: nil, queue: .main
        ) { [weak downloads] _ in
            MainActor.assumeIsolated { downloads?.networkChanged() }
        }
        // Observers first, so the jobs resumed below are shown and alerted on.
        #if os(iOS) && canImport(ActivityKit)
        CourseDownloadLiveActivity.observe(downloads)
        #endif
        #if canImport(UIKit) && canImport(UserNotifications)
        alerts = CourseDownloadAlerts.live(coordinator: downloads)
        #endif
        downloads.resumeIfNeeded()
        return downloads
    }
}
