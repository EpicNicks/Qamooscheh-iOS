#if canImport(UIKit)
import Foundation
import UIKit
import GoogleSignIn
import QFeatures

/// GoogleSignInProvider over the GoogleSignIn SDK. Client IDs come from Info.plist (GIDClientID, GIDServerClientID),
/// filled per build configuration from project.yml.
struct LiveGoogleSignInProvider: GoogleSignInProvider {
    let clientID: String
    let serverClientID: String

    /// nil when the iOS client ID is missing; a blank server client ID still hides the button.
    static func fromInfoPlist(_ bundle: Bundle = .main) -> LiveGoogleSignInProvider? {
        let clientID = (bundle.object(forInfoDictionaryKey: "GIDClientID") as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let serverClientID = (bundle.object(forInfoDictionaryKey: "GIDServerClientID") as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clientID.isEmpty else { return nil }
        return LiveGoogleSignInProvider(clientID: clientID, serverClientID: serverClientID)
    }

    /// Call once at launch.
    func configure() {
        GIDSignIn.sharedInstance.configuration = GIDConfiguration(clientID: clientID, serverClientID: serverClientID)
    }

    @MainActor func idToken() async throws -> String {
        guard let presenter = Self.topViewController() else {
            throw GoogleSignInError.failed("")
        }
        let result: GIDSignInResult
        do {
            result = try await GIDSignIn.sharedInstance.signIn(withPresenting: presenter)
        } catch let error as GIDSignInError where error.code == .canceled {
            throw GoogleSignInError.cancelled
        } catch {
            throw GoogleSignInError.failed("")
        }
        guard let token = result.user.idToken?.tokenString, !token.isEmpty else {
            throw GoogleSignInError.failed("")
        }
        return token
    }

    @MainActor private static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        let window = scene?.windows.first { $0.isKeyWindow } ?? scene?.windows.first
        var top = window?.rootViewController
        while let presented = top?.presentedViewController {
            top = presented
        }
        return top
    }
}
#endif
