import XCTest
import QModel
@testable import QNetwork

final class BasicsApiTests: XCTestCase {
    private func make() -> BasicsApi {
        BasicsApi(client: ApiClient(
            baseURL: URL(string: "https://api.test")!, clientHeader: "ios/1", session: StubURLProtocol.makeSession(),
            store: InMemorySessionStore()))
    }

    func testProgressReadsTheCoursesKeys() async throws {
        StubURLProtocol.install { _ in StubResponse(200, "{\"courseCode\":\"fa\",\"completedKeys\":[\"a\"],\"skippedKeys\":[\"b\"]}") }
        let progress = try await make().progress(courseCode: "fa")
        XCTAssertEqual(progress, BasicsProgressResponse(courseCode: "fa", completedKeys: ["a"], skippedKeys: ["b"]))
        XCTAssertEqual(StubURLProtocol.requests[0].url?.path, "/v1/basics/fa")
    }

    func testACourseCodeNeverReachesThePathUnchecked() async {
        StubURLProtocol.install { _ in StubResponse(200, "{}") }
        do {
            _ = try await make().progress(courseCode: "../me")
            XCTFail("expected a refusal")
        } catch {}
        XCTAssertTrue(StubURLProtocol.requests.isEmpty)
    }

    func testCompleteAndSkipPost() async throws {
        StubURLProtocol.install { request in
            request.url?.path == "/v1/basics/complete"
                ? StubResponse(200, "{\"outcome\":\"Recorded\",\"xp\":10}") : StubResponse(200, "{\"outcome\":\"Skipped\"}")
        }
        let done = try await make().complete(CompleteBasicsRequest(courseCode: "fa", lessonKey: "a", occurredAt: "2026-12-16T10:00:00Z"))
        let skipped = try await make().skip(SkipBasicsRequest(courseCode: "fa", lessonKey: "b"))
        XCTAssertEqual(done, CompleteBasicsResponse(outcome: "Recorded", xp: 10))
        XCTAssertEqual(skipped.outcome, "Skipped")
        XCTAssertEqual(StubURLProtocol.requests.map { $0.httpMethod }, ["POST", "POST"])
    }
}
