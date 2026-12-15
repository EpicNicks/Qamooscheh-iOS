import Foundation
import QModel
import QNetwork

/// A newer pinned course version offered by bootstrap (`BootstrapResponse.update`).
/// Copy matches Android's `CourseUpdateBanner` (and the web banner).
public struct ContentUpdateOffer: Equatable, Sendable {
    public let version: Int
    public let manifestSha256: String
    public let eligible: Bool
    public let notes: String?

    public init(version: Int, manifestSha256: String, eligible: Bool, notes: String? = nil) {
        self.version = version
        self.manifestSha256 = manifestSha256
        self.eligible = eligible
        self.notes = notes
    }

    public init(_ update: CourseUpdateRef) {
        self.init(version: update.version, manifestSha256: update.manifestSha256, eligible: update.eligible, notes: update.notes)
    }

    /// The offer to show, or nil. Needs a pinned course and an update newer than its pin.
    /// An ineligible update is still shown, with its reason and no action.
    public static func detect(course: CourseRef?, update: CourseUpdateRef?) -> ContentUpdateOffer? {
        guard let course = course, let update = update, update.version > course.version else { return nil }
        return ContentUpdateOffer(update)
    }

    public var title: String {
        "Course update available \u{2014} version \(version)"
    }

    /// Shown instead of an Update action when the server marks the offer ineligible.
    public static let ineligibleMessage = "This update isn't available for your course."

    /// Nil when the update can be taken; otherwise why it can't.
    public var ineligibleReason: String? {
        eligible ? nil : ContentUpdateOffer.ineligibleMessage
    }

    /// Whether the banner offers an Update action. An ineligible offer never previews or applies.
    public var canUpdate: Bool { eligible }

    /// The ineligible reason when there is one (it explains the missing action), else notes, else nothing.
    public var hint: String? {
        if let reason = ineligibleReason { return reason }
        return notes
    }
}

/// The confirm step's content, built from the server's roll-forward preview
/// (Android `RollForwardDialog`): where the learner is, where they land, and a
/// warning when the new version is shorter there.
public struct RollForwardConfirmation: Equatable, Sendable {
    public static let preservedMessage = "Your progress will be preserved."

    public let toVersion: Int
    public let title: String
    public let notes: String?
    public let unchanged: Bool
    public let currentLabel: String
    public let afterLabel: String
    public let clampedWarning: String?

    public init(_ preview: RollForwardPreviewResponse) {
        toVersion = preview.toVersion
        title = "Update to version \(preview.toVersion)?"
        notes = preview.updateNotes
        if let from = preview.from, let to = preview.to {
            unchanged = from.unitKey == to.unitKey && from.skillKey == to.skillKey
        } else {
            unchanged = false
        }
        currentLabel = preview.from.map { RollForwardConfirmation.locator($0) } ?? "You'll start at the first lesson you still owe."
        afterLabel = preview.to.map { RollForwardConfirmation.locator($0) } ?? "Your position won't move."
        clampedWarning = preview.clamped
            ? "Heads up \u{2014} this version is shorter where you are, so this update moves you back a little."
            : nil
    }

    /// Indices are 0-based on the wire; display adds one.
    static func locator(_ ref: RollForwardPositionRef) -> String {
        "Unit \(ref.unitIndex + 1) Lesson \(ref.lessonIndex + 1)"
    }
}

/// What the banner shows while an accepted update is in flight.
public enum ContentUpdateState: Equatable, Sendable {
    case idle
    case downloading(DownloadProgress)
    case failed(String)

    public var isBusy: Bool {
        if case .downloading = self { return true }
        return false
    }

    /// 0...1, nil until the total is known.
    public var fraction: Double? {
        guard case .downloading(let progress) = self, progress.discovered > 0 else { return nil }
        return min(1, max(0, Double(progress.done) / Double(progress.discovered)))
    }
}

/// An ineligible offer was applied; nothing was downloaded or committed.
public struct IneligibleUpdateError: Error, Equatable, Sendable {
    public init() {}
}

/// The update's download finished without making it usable (its base alone): the pin was not moved.
public struct UpdateNotUsableError: Error, Equatable, Sendable {
    public init() {}
}

/// Downloads a newer course version, then rolls the pin forward.
///
/// Atomic by construction: the new version lives under its own `course/<code>/v<N>/` tree and becomes usable only
/// once its base and the learner's saved selection are in, and the pin (`commit`) moves only after that. A hash
/// mismatch, an interrupted download, a cancellation or a download that leaves the version unusable throws before
/// `commit` runs, so the old version stays pinned and in use. The old version is never touched.
public struct ContentUpdater: Sendable {
    private let downloader: CourseDownloader
    private let choices: DownloadChoiceStore?

    /// `choices` holds the learner's saved download choice; without one (or with none saved) the update brings the
    /// learner's unit's lessons, as a first choice would.
    public init(downloader: CourseDownloader, choices: DownloadChoiceStore? = nil) {
        self.downloader = downloader
        self.choices = choices
    }

    /// `commit` receives the new version and performs the server roll-forward. `selection` is what of the new version
    /// must be on the device first; by default the base plus the saved choice's part around `currentUnitKey` (the
    /// learner's unit in the new version; nil starts at the first unit).
    public func accept(
        courseCode: String,
        offer: ContentUpdateOffer,
        selection: DownloadSelection? = nil,
        currentUnitKey: String? = nil,
        onProgress: @escaping @Sendable (DownloadProgress) -> Void = { _ in },
        commit: @Sendable (Int) async throws -> Void
    ) async throws {
        guard offer.canUpdate else { throw IneligibleUpdateError() }
        let plan: DownloadSelection
        if let selection {
            plan = selection
        } else {
            let manifest = try await downloader.manifest(
                courseCode: courseCode, version: offer.version, manifestSha256: offer.manifestSha256)
            plan = DownloadWindow.selection(
                choice: choices?.choice(courseCode: courseCode), unitIds: manifest.units.map { $0.id },
                currentUnitKey: currentUnitKey)
        }
        try await downloader.download(
            courseCode: courseCode, version: offer.version, manifestSha256: offer.manifestSha256,
            selection: plan, currentUnitId: currentUnitKey, onProgress: onProgress)
        try Task.checkCancellation()
        guard downloader.isUsable(courseCode: courseCode, version: offer.version, manifestSha256: offer.manifestSha256) else {
            throw UpdateNotUsableError()
        }
        try await commit(offer.version)
    }

    /// A user-facing message for a failed update.
    public static func message(for error: Error) -> String {
        if error is CancellationError { return "Update cancelled." }
        if error is IneligibleUpdateError { return ContentUpdateOffer.ineligibleMessage }
        if error is ManifestHashMismatchError || error is FileHashMismatchError {
            return "The update didn't verify, so your course wasn't changed."
        }
        return "Couldn't update the course."
    }
}
