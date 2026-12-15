import Foundation
import QModel
import QNetwork

/// Where a course download stands (Android `CourseDownloadState`): what the download screen, the banner and the system
/// progress all say.
public enum CourseDownloadState: Equatable, Sendable {
    /// On the device; the app is moving onto it.
    case complete
    case queued
    /// `total` is 0 until it is known.
    case downloading(done: Int, total: Int)
    /// Not running: `offline`, or sitting out the delay before a retry. It resumes by itself.
    case waiting(offline: Bool)
    case failed
    /// The learner cancelled it: it resumes when the app is next opened.
    case cancelled
    /// A newer version the learner hasn't agreed to download: the older one stays in use.
    case awaitingApproval(CourseRef)

    /// The state in words (exact copy).
    public var label: String {
        switch self {
        case .complete: return "Finishing your course update\u{2026}"
        case .queued: return "Downloading your course\u{2026}"
        case let .downloading(done, total):
            return total > 0 ? "Downloading your course\u{2026} \(done) of \(total)" : "Downloading your course\u{2026}"
        case let .waiting(offline):
            return offline
                ? "Waiting for a connection to download your course\u{2026}"
                : "Your course download was interrupted. It will try again shortly."
        case .failed: return "Couldn't download this course."
        case .cancelled: return "Download cancelled. It resumes the next time you open the app."
        case .awaitingApproval: return "A course update is available."
        }
    }

    /// The button offered with the state, if any.
    public var action: CourseDownloadAction? {
        switch self {
        case .waiting: return .tryNow
        case .failed: return .tryAgain
        case .awaitingApproval: return .download
        case .complete, .queued, .downloading, .cancelled: return nil
        }
    }

    /// Whether a progress bar goes with it.
    public var isDownloading: Bool {
        switch self {
        case .queued, .downloading: return true
        default: return false
        }
    }
}

/// The button a download state offers.
public enum CourseDownloadAction: String, Equatable, Sendable, CaseIterable {
    /// Starts a waiting download at once.
    case tryNow
    /// Starts a failed download again.
    case tryAgain
    /// Agrees to download an update.
    case download

    /// The button's label (exact copy).
    public var label: String {
        switch self {
        case .tryNow: return "Try now"
        case .tryAgain: return "Try again"
        case .download: return "Download"
        }
    }
}

/// What a failed run of a download leads to.
public enum CourseDownloadOutcome: Equatable, Sendable {
    /// Worth trying again after the retry delay.
    case retry
    /// Won't fix itself: the download fails for good (until the learner or the next app open asks again).
    case fail
}

/// The retry rules of Android's `CourseDownloadWorker`.
public enum CourseDownloadRetry {
    /// The first retry delay (WorkManager exponential backoff, 30 s).
    public static let initialDelay: TimeInterval = 30
    /// WorkManager's longest backoff, 5 hours.
    public static let maxDelay: TimeInterval = 5 * 60 * 60

    /// A 404 won't fix itself and content this build can't decode stays so; anything else (a dropped connection, a
    /// 5xx, any other HTTP status, a file that didn't verify, a disk error) is worth retrying.
    public static func outcome(of error: Error) -> CourseDownloadOutcome {
        if let fetch = error as? CdnFetchError { return fetch.status == 404 ? .fail : .retry }
        if error is DecodingError { return .fail }
        if error is InvalidContentPathError || error is InvalidStoreKeyError { return .fail }
        if error is URLError || error is InvalidResponseError { return .retry }
        // Android's hash checks fail with an IOException, which the worker retries.
        if error is FileHashMismatchError || error is ManifestHashMismatchError { return .retry }
        if error is CocoaError || error is POSIXError { return .retry }
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain || ns.domain == NSPOSIXErrorDomain || ns.domain == NSURLErrorDomain { return .retry }
        return .fail
    }

    /// The delay before retry number `attempt` (1 after the first failure): 30 s, doubling, at most 5 hours.
    public static func delay(attempt: Int) -> TimeInterval {
        let exponent = max(0, attempt - 1)
        if exponent >= 20 { return maxDelay }
        return min(maxDelay, initialDelay * pow(2, Double(exponent)))
    }
}
