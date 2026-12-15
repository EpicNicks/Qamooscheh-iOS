import UIKit
import QData

/// The background-session hooks SwiftUI has no scene API for.
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        // Reconnect the course downloads' background session at once, so transfers that finished while the app was not
        // running are delivered (and moved into the store), and the ones still under way are reattached.
        let transfers = BackgroundContentDownloads.shared
        Task { await transfers.attach() }
        return true
    }

    func application(
        _ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
        completionHandler: @escaping () -> Void
    ) {
        guard identifier == BackgroundContentDownloads.sessionIdentifier else {
            completionHandler()
            return
        }
        // Stored apart from the session, before it is touched: called once urlSessionDidFinishEvents has run, whether
        // that came before this or comes after.
        BackgroundSessionEvents.shared.store(forSession: identifier, completion: completionHandler)
        _ = BackgroundContentDownloads.shared
    }
}
