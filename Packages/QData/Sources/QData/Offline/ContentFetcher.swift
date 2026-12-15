import Foundation
import QNetwork

/// Fetches one course file from the CDN. The seam `CourseDownloader` reads every file through, so a background
/// `URLSession` can stand in for the default one.
public protocol ContentFetcher: Sendable {
    /// The file's bytes. Throws `CdnFetchError` on a non-2xx answer, `InvalidResponseError` on a non-HTTP one, and the
    /// transport's error (a `URLError`) when nothing came back.
    func fetch(_ url: URL) async throws -> Data
}

/// Fetches with a `URLSession` (foreground).
public struct URLSessionContentFetcher: ContentFetcher {
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func fetch(_ url: URL) async throws -> Data {
        let (data, response) = try await session.data(from: url)
        guard let http = response as? HTTPURLResponse else { throw InvalidResponseError() }
        guard (200..<300).contains(http.statusCode) else {
            throw CdnFetchError(url: url.absoluteString, status: http.statusCode)
        }
        return data
    }
}

/// Tries a file again a few times before giving up on it, as Android's download does for each file: only a failure
/// worth retrying (a dropped connection, a 408, a 429 or a 5xx) is tried again, after `retryDelay` times the attempt.
public struct RetryingContentFetcher: ContentFetcher {
    public static let attempts = 3

    private let base: ContentFetcher
    private let retryDelay: TimeInterval
    private let sleep: @Sendable (TimeInterval) async throws -> Void

    public init(
        _ base: ContentFetcher, retryDelay: TimeInterval = 1,
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { seconds in
            try await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
        }
    ) {
        self.base = base
        self.retryDelay = retryDelay
        self.sleep = sleep
    }

    public func fetch(_ url: URL) async throws -> Data {
        var attempt = 1
        while attempt < Self.attempts {
            do {
                return try await base.fetch(url)
            } catch {
                try Task.checkCancellation()
                guard Self.isTransient(error) else { throw error }
                try await sleep(retryDelay * Double(attempt))
            }
            attempt += 1
        }
        return try await base.fetch(url)
    }

    /// Whether one file's failure may go away if it is fetched again.
    public static func isTransient(_ error: Error) -> Bool {
        if let fetch = error as? CdnFetchError {
            return fetch.status == 408 || fetch.status == 429 || fetch.status >= 500
        }
        return error is URLError || error is InvalidResponseError
    }
}
