import Foundation
#if os(iOS) && canImport(ActivityKit)
import ActivityKit
#endif

/// The course download's Live Activity (Android `CourseDownloadNotification`): which course it is, so Cancel can name it.
public struct CourseDownloadActivityAttributes: Codable, Hashable, Sendable {
    public typealias ContentState = CourseDownloadActivityContent

    public var courseCode: String
    public var courseVersion: Int
    public var manifestSha256: String

    public init(courseCode: String, courseVersion: Int, manifestSha256: String) {
        self.courseCode = courseCode
        self.courseVersion = courseVersion
        self.manifestSha256 = manifestSha256
    }
}

/// What the activity shows: files done of those known so far, the size once known, and where the download stands.
public struct CourseDownloadActivityContent: Codable, Hashable, Sendable {
    public enum Phase: String, Codable, Hashable, Sendable {
        case downloading
        /// Sitting out the delay before a retry; the activity stays, showing why.
        case waiting
        /// Waiting for a connection.
        case waitingOffline
        case complete
        case failed
        case cancelled
    }

    public var done: Int
    /// 0 until the total is known.
    public var total: Int
    /// The size of what the run fetches; nil until known.
    public var bytes: Int64?
    public var approximate: Bool
    public var phase: Phase

    public init(done: Int, total: Int, bytes: Int64? = nil, approximate: Bool = false, phase: Phase = .downloading) {
        self.done = done
        self.total = total
        self.bytes = bytes
        self.approximate = approximate
        self.phase = phase
    }

    public var title: String { CourseDownloadActivityText.title }

    /// "<size> · <done> of <total> files", either part left out while unknown; nil when both are. While waiting, the
    /// app's waiting line instead.
    public var text: String? {
        switch phase {
        case .waiting: return CourseDownloadActivityText.waitingToRetry
        case .waitingOffline: return CourseDownloadActivityText.waitingOffline
        case .downloading, .complete, .failed, .cancelled:
            return CourseDownloadActivityText.text(bytes: bytes, approximate: approximate, done: done, total: total)
        }
    }

    /// The progress bar runs without a figure until the total is known.
    public var isIndeterminate: Bool { total <= 0 }

    /// Done over total, 0...1; 0 while indeterminate.
    public var fraction: Double {
        guard total > 0 else { return 0 }
        return min(1, max(0, Double(done) / Double(total)))
    }
}

/// The activity's copy (Android's notification, exact).
public enum CourseDownloadActivityText {
    public static let title = "Downloading your course"
    public static let cancel = "Cancel"
    /// `CourseDownloadState.waiting` labels (exact copy).
    public static let waitingOffline = "Waiting for a connection to download your course\u{2026}"
    public static let waitingToRetry = "Your course download was interrupted. It will try again shortly."

    private static let megabyte: Int64 = 1_000_000

    /// Android `DownloadSize.label`: "12 MB", "about 12 MB" or "under 1 MB".
    public static func size(bytes: Int64, approximate: Bool) -> String {
        if bytes < megabyte { return "under 1 MB" }
        // Kotlin roundToLong rounds half up; positive values only here.
        let megabytes = "\(Int64((Double(bytes) / Double(megabyte)).rounded(.toNearestOrAwayFromZero))) MB"
        return approximate ? "about \(megabytes)" : megabytes
    }

    /// "3 of 10 files"; nil until the total is known.
    public static func files(done: Int, total: Int) -> String? {
        total > 0 ? "\(done) of \(total) files" : nil
    }

    /// The size and the files joined with " · "; nil when neither is known.
    public static func text(bytes: Int64?, approximate: Bool, done: Int, total: Int) -> String? {
        let parts = [bytes.map { size(bytes: $0, approximate: approximate) }, files(done: done, total: total)]
            .compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " \u{00B7} ")
    }
}

/// Where the activity's Cancel lands: the app sets it to cancel the course's download (Android
/// `CourseDownloadCancelReceiver`). Nil in the widget extension, where the intent never runs.
@MainActor
public enum CourseDownloadCancel {
    public static var handler: ((_ courseCode: String, _ version: Int, _ manifestSha256: String) -> Void)?

    public static func cancel(courseCode: String, version: Int, manifestSha256: String) {
        handler?(courseCode, version, manifestSha256)
    }
}

#if os(iOS) && canImport(ActivityKit)
extension CourseDownloadActivityAttributes: ActivityAttributes {}
#endif
