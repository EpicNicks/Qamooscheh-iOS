import Foundation

/// Why the Google sheet returned no token. `cancelled` is the user closing it and shows nothing.
public enum GoogleSignInError: Error, Equatable, Sendable {
    case cancelled
    case failed(String)
}

/// Gets a Google ID token. The App target implements it with the GoogleSignIn SDK so QFeatures stays free of it.
public protocol GoogleSignInProvider: Sendable {
    /// The backend's web client ID (the token's audience). Blank hides the button (Android googleEnabled).
    var serverClientID: String { get }
    /// Presents the Google sheet. Throws GoogleSignInError.cancelled when the user closes it.
    @MainActor func idToken() async throws -> String
}

/// The Google button's logic, shared by the login and register screens.
public enum GoogleSignInFlow {
    /// Android: googleEnabled = serverClientId.isNotBlank().
    public static func isEnabled(_ provider: GoogleSignInProvider?) -> Bool {
        guard let provider else { return false }
        return !provider.serverClientID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Token -> signIn; cancel -> nothing; any other failure -> report (the Google error banner).
    @MainActor
    public static func run(
        provider: GoogleSignInProvider,
        signIn: (String) async -> Void,
        report: (String) -> Void
    ) async {
        let token: String
        do {
            token = try await provider.idToken()
        } catch GoogleSignInError.cancelled {
            return
        } catch is CancellationError {
            return
        } catch GoogleSignInError.failed(let message) {
            report(message.isEmpty ? AuthRules.googleFallback : message)
            return
        } catch {
            report(AuthRules.googleFallback)
            return
        }
        await signIn(token)
    }
}

extension LoginViewModel {
    /// Runs the Google sheet and signs in with its token. No-op while a submit is in flight or after success.
    public func continueWithGoogle(_ provider: GoogleSignInProvider) async {
        guard !isSubmitting, state != .success else { return }
        await GoogleSignInFlow.run(
            provider: provider,
            signIn: { await self.signInWithGoogle(idToken: $0) },
            report: { self.reportGoogleError($0) })
    }
}

extension RegisterViewModel {
    /// Runs the Google sheet and signs in with its token. No-op while a submit is in flight or after success.
    public func continueWithGoogle(_ provider: GoogleSignInProvider) async {
        guard !isSubmitting, state != .success else { return }
        await GoogleSignInFlow.run(
            provider: provider,
            signIn: { await self.signInWithGoogle(idToken: $0) },
            report: { self.reportGoogleError($0) })
    }
}

/// A canned provider for previews and snapshot tests: shows the button, never presents a sheet.
public struct PreviewGoogleSignInProvider: GoogleSignInProvider {
    public let serverClientID: String

    public init(serverClientID: String = "preview.apps.googleusercontent.com") {
        self.serverClientID = serverClientID
    }

    @MainActor public func idToken() async throws -> String {
        throw GoogleSignInError.cancelled
    }
}
