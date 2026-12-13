import XCTest
import QNetwork
@testable import QFeatures

private actor GoogleFakeService: AuthService {
    var googleCalls: [String] = []
    var failure: Error?

    func setFailure(_ error: Error?) { failure = error }

    func registrationEnabled() async throws -> Bool { true }

    func login(email: String, password: String) async throws -> StoredSession {
        throw AuthError.invalidCredentials(message: "")
    }

    func register(email: String, password: String, confirmPassword: String) async throws -> StoredSession {
        throw AuthError.invalidCredentials(message: "")
    }

    func signInWithGoogle(idToken: String) async throws -> StoredSession {
        googleCalls.append(idToken)
        if let failure { throw failure }
        return StoredSession(
            userId: "u1", accessToken: "a", accessTokenExpiresAt: Date(timeIntervalSince1970: 0), refreshToken: "r")
    }
}

private struct FakeGoogleProvider: GoogleSignInProvider {
    var serverClientID: String = "web.apps.googleusercontent.com"
    var result: Result<String, GoogleSignInError>

    @MainActor func idToken() async throws -> String { try result.get() }
}

private struct OtherError: Error {}

private struct ThrowingGoogleProvider: GoogleSignInProvider {
    var serverClientID: String = "web.apps.googleusercontent.com"
    @MainActor func idToken() async throws -> String { throw OtherError() }
}

@MainActor
final class GoogleSignInTests: XCTestCase {
    func testLoginSuccessSignsInWithTheToken() async {
        let fake = GoogleFakeService()
        let vm = LoginViewModel(service: fake)
        await vm.continueWithGoogle(FakeGoogleProvider(result: .success("id-token-1")))
        let calls = await fake.googleCalls
        XCTAssertEqual(calls, ["id-token-1"])
        XCTAssertEqual(vm.state, .success)
    }

    func testRegisterSuccessSignsInWithTheToken() async {
        let fake = GoogleFakeService()
        let vm = RegisterViewModel(service: fake)
        await vm.continueWithGoogle(FakeGoogleProvider(result: .success("id-token-2")))
        let calls = await fake.googleCalls
        XCTAssertEqual(calls, ["id-token-2"])
        XCTAssertEqual(vm.state, .success)
    }

    func testCancelLeavesStateIdle() async {
        let fake = GoogleFakeService()
        let login = LoginViewModel(service: fake)
        await login.continueWithGoogle(FakeGoogleProvider(result: .failure(.cancelled)))
        XCTAssertEqual(login.state, .idle)
        let register = RegisterViewModel(service: fake)
        await register.continueWithGoogle(FakeGoogleProvider(result: .failure(.cancelled)))
        XCTAssertEqual(register.state, .idle)
        let calls = await fake.googleCalls
        XCTAssertTrue(calls.isEmpty)
    }

    func testProviderFailureReportsTheError() async {
        let fake = GoogleFakeService()
        let login = LoginViewModel(service: fake)
        await login.continueWithGoogle(FakeGoogleProvider(result: .failure(.failed("Network down."))))
        XCTAssertEqual(login.state, .error("Network down."))
        let register = RegisterViewModel(service: fake)
        await register.continueWithGoogle(FakeGoogleProvider(result: .failure(.failed("Network down."))))
        XCTAssertEqual(register.state, .error("Network down."))
        let calls = await fake.googleCalls
        XCTAssertTrue(calls.isEmpty)
    }

    func testUnknownProviderErrorReportsTheFallback() async {
        let vm = LoginViewModel(service: GoogleFakeService())
        await vm.continueWithGoogle(ThrowingGoogleProvider())
        XCTAssertEqual(vm.state, .error(AuthRules.googleFallback))
    }

    func testBackendRejectionShowsAnError() async {
        let fake = GoogleFakeService()
        await fake.setFailure(AuthError.invalidCredentials(message: ""))
        let vm = LoginViewModel(service: fake)
        await vm.continueWithGoogle(FakeGoogleProvider(result: .success("t")))
        if case .error = vm.state {} else { XCTFail("expected an error, got \(vm.state)") }
    }

    func testButtonHiddenWhenServerClientIDBlank() {
        XCTAssertFalse(GoogleSignInFlow.isEnabled(nil))
        XCTAssertFalse(GoogleSignInFlow.isEnabled(FakeGoogleProvider(serverClientID: "", result: .success("t"))))
        XCTAssertFalse(GoogleSignInFlow.isEnabled(FakeGoogleProvider(serverClientID: "  ", result: .success("t"))))
        XCTAssertTrue(GoogleSignInFlow.isEnabled(FakeGoogleProvider(result: .success("t"))))
    }
}
