import Foundation
import QModel

/// Journey Basics' progress calls (API_SPEC.md §2.21). Both writes are idempotent, so a replay is harmless.
/// Refusals stay `ApiError`s: 400 invalid_request, 404 unknown_course, 404 unknown_lesson.
public struct BasicsApi: Sendable {
    private let client: ApiClient

    public init(client: ApiClient) {
        self.client = client
    }

    /// GET /v1/basics/{courseCode}.
    public func progress(courseCode: String) async throws -> BasicsProgressResponse {
        guard !courseCode.isEmpty, courseCode.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }) else {
            throw URLError(.badURL)
        }
        return try await client.send(.get, "/v1/basics/\(courseCode)")
    }

    /// POST /v1/basics/complete.
    public func complete(_ request: CompleteBasicsRequest) async throws -> CompleteBasicsResponse {
        try await client.send(.post, "/v1/basics/complete", body: request)
    }

    /// POST /v1/basics/skip.
    public func skip(_ request: SkipBasicsRequest) async throws -> SkipBasicsResponse {
        try await client.send(.post, "/v1/basics/skip", body: request)
    }
}
