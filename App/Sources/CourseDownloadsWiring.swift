import Foundation
import QFeatures

/// The app's one course download coordinator and what it listens to. Created once, in `QamooschehApp.init`, and handed
/// to the tabs. The course download items (background session, Live Activity, finished/failed alert) hook in here.
@MainActor
enum CourseDownloadsWiring {
    private static var networkObserver: NSObjectProtocol?

    /// Builds the coordinator from the Learn tab's services, starts the jobs an earlier run left (cut off or
    /// cancelled), and starts jobs waiting for a connection whenever the connection changes. Nil without services.
    static func make(path: PathServices?) -> AppCourseDownloads? {
        guard let downloads = path?.makeDownloadCoordinator() else { return nil }
        if let old = networkObserver { NotificationCenter.default.removeObserver(old) }
        networkObserver = NotificationCenter.default.addObserver(
            forName: PathServices.networkKindChanged, object: nil, queue: .main
        ) { [weak downloads] _ in
            MainActor.assumeIsolated { downloads?.networkChanged() }
        }
        downloads.resumeIfNeeded()
        return downloads
    }
}
