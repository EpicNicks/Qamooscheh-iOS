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
        // Called back from urlSessionDidFinishEvents once every event is delivered.
        if !BackgroundContentDownloads.shared.handleEvents(forSession: identifier, completion: completionHandler) {
            completionHandler()
        }
    }
}
