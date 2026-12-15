import Foundation
import QModel

/// What the download modals size their choices from, for one version.
public struct DownloadSizingInfo: Equatable, Sendable {
    public var manifest: CourseManifest
    /// audio.json's voices (names and whole-voice bytes), default first.
    public var voices: [AudioVoiceEntry]
    public var onDevice: OnDeviceContent
    /// The learner's unit in `manifest.units`, or nil when unknown (counts as the first).
    public var currentIndex: Int?

    public init(manifest: CourseManifest, voices: [AudioVoiceEntry], onDevice: OnDeviceContent = .nothing, currentIndex: Int? = nil) {
        self.manifest = manifest
        self.voices = voices
        self.onDevice = onDevice
        self.currentIndex = currentIndex
    }
}

/// One choice in a download modal: its label, the line under it and its size ("12.3 MB", "about 12 MB", or nil).
public struct DownloadChoiceOption: Equatable, Sendable, Identifiable {
    public var scope: DownloadScope
    public var size: String?

    public init(scope: DownloadScope, size: String?) {
        self.scope = scope
        self.size = size
    }

    public var id: String { scope.rawValue }
    public var label: String { scope.label }
    public var subtext: String? { scope.subtext }
}

/// The modals' copy and choices (course-offline-download-choice).
public enum DownloadChoiceOptions {
    public static let contentTitle = "Download Course Content?"
    public static let contentBody = "Downloading course content will allow you to do lessons offline but will take up some additional storage space on your device"
    public static let audioTitle = "Download Course Audio?"
    public static let audioBody = "Downloading course audio will allow you to hear lessons offline but will take up some additional storage space on your device"
    public static let audioNote = "Listening lessons require course audio"
    public static let selectAll = "Select all"
    public static let notNow = "Not now"
    public static let offlineUnit = "Go online to open this unit"

    /// The content modal's three choices, each with its text size.
    public static func content(_ info: DownloadSizingInfo?) -> [DownloadChoiceOption] {
        DownloadScope.allCases.map { scope in
            let size = info.flatMap {
                DownloadSizes.text(manifest: $0.manifest, scope: scope, currentIndex: $0.currentIndex, onDevice: $0.onDevice)
            }
            return DownloadChoiceOption(scope: scope, size: DownloadSizes.format(size))
        }
    }

    /// The audio modal's three choices, each sized for the ticked voices only.
    public static func audio(_ info: DownloadSizingInfo?, ticked: [String]) -> [DownloadChoiceOption] {
        DownloadScope.allCases.map { scope in
            let size = info.flatMap {
                DownloadSizes.audio(
                    manifest: $0.manifest, voices: $0.voices, ticked: ticked, scope: scope,
                    currentIndex: $0.currentIndex, onDevice: $0.onDevice)
            }
            return DownloadChoiceOption(scope: scope, size: DownloadSizes.format(size))
        }
    }

    /// The voices ticked when the audio modal opens: the saved ones, else the learner's preferred voice, else the
    /// course default (audio.json's first voice). Only voices the course has.
    public static func initialVoices(saved: [String]?, preferred: String?, voices: [AudioVoiceEntry]) -> [String] {
        let ids = voices.map { $0.id }
        if let saved, !saved.isEmpty {
            let kept = saved.filter { ids.contains($0) }
            if !kept.isEmpty { return kept }
        }
        if let preferred, ids.contains(preferred) { return [preferred] }
        return ids.first.map { [$0] } ?? []
    }

    /// The size of downloading a new version under the saved choice: its text (indexes and the window's units, or the
    /// whole course) plus the chosen recordings. Recordings already on the device can't be told apart before the new
    /// version's lessons are read. With `recordings` (counted from the new version's lessons) the window's audio leaves
    /// out what is on the device; without them it is an overstatement, marked approximate when `estimated`. Nil when the
    /// version has no sizes.
    public static func updateSize(
        _ info: DownloadSizingInfo, choice: OfflineDownloadChoice?, recordings: [UnitRecordingCount]? = nil, estimated: Bool = false
    ) -> DownloadSize? {
        let text = DownloadSizes.text(
            manifest: info.manifest, scope: choice?.text ?? .currentUnit, currentIndex: info.currentIndex, onDevice: info.onDevice)
        var audio: DownloadSize? = DownloadSize(bytes: 0)
        if let scope = choice?.audio, let voices = choice?.voices, !voices.isEmpty {
            audio = DownloadSizes.audio(
                manifest: info.manifest, voices: info.voices, ticked: voices, scope: scope,
                currentIndex: info.currentIndex, onDevice: info.onDevice, recordings: recordings)
            if estimated, recordings == nil, scope != .wholeCourse, var size = audio, size.bytes > 0 {
                size.approximate = true
                audio = size
            }
        }
        return DownloadSizes.sum(text, audio)
    }

    /// The confirm line for an update download ("Download size: 31.2 MB"), or nil without a figure.
    public static func updateSizeLine(_ size: DownloadSize?) -> String? {
        guard let size, size.bytes > 0, let text = DownloadSizes.format(size) else { return nil }
        return "Download size: \(text)"
    }

    /// Settings' summary of a saved choice.
    public static func summary(_ scope: DownloadScope?) -> String {
        scope?.label ?? "Not chosen"
    }
}

/// Keeps a course's files on the device in line with the learner's saved choices: the base of each version in use,
/// the unit window (moving it as units are completed, removing what fell out), the whole course, and the ticked voices.
/// Runs in the background; a request made while one runs is coalesced into the next run.
public actor OfflineDownloads {
    private let downloader: CourseDownloader
    private let choices: DownloadChoiceStore
    private var running = false
    private var queued: (course: CourseRef, unitKey: String?)?

    public init(downloader: CourseDownloader, choices: DownloadChoiceStore) {
        self.downloader = downloader
        self.choices = choices
    }

    /// Where the learner's choices are saved.
    public nonisolated var choiceStore: DownloadChoiceStore { choices }

    /// True when the version's base is on the device.
    public nonisolated func isOnDevice(_ course: CourseRef) -> Bool {
        downloader.isComplete(courseCode: course.code, version: course.version, manifestSha256: course.manifestSha256)
    }

    /// Brings a version whose base is on the device in line with the saved choice and the learner's unit. Errors (offline)
    /// leave it as it was, to be retried on the next call. Returns once the request (or a later one) has run.
    public func sync(course: CourseRef, currentUnitKey: String?) async {
        if running {
            queued = (course, currentUnitKey)
            return
        }
        running = true
        var next: (course: CourseRef, unitKey: String?)? = (course, currentUnitKey)
        while let request = next {
            queued = nil
            try? await apply(course: request.course, currentUnitKey: request.unitKey)
            next = queued
        }
        running = false
    }

    private func apply(course: CourseRef, currentUnitKey: String?) async throws {
        guard isOnDevice(course) else { return }
        try await fetch(course: course, currentUnitKey: currentUnitKey, onProgress: { _ in })
    }

    /// The version's base and the saved choice's part around the learner's unit, unit by unit from theirs. A version in
    /// use first loses what left the window; an update still coming in is never pruned.
    private func fetch(
        course: CourseRef, currentUnitKey: String?, onProgress: @escaping @Sendable (DownloadProgress) -> Void
    ) async throws {
        let manifest = try await downloader.manifest(courseCode: course.code, version: course.version, manifestSha256: course.manifestSha256)
        let selection = DownloadWindow.selection(
            choice: choices.choice(courseCode: course.code), unitIds: manifest.units.map { $0.id }, currentUnitKey: currentUnitKey)
        if downloader.isUsable(courseCode: course.code, version: course.version, manifestSha256: course.manifestSha256),
           let old = downloader.appliedSelection(courseCode: course.code, version: course.version), old != selection {
            // Units that left the window: their lessons and the recordings nothing in the window still plays.
            _ = try? await downloader.prune(
                courseCode: course.code, version: course.version, manifestSha256: course.manifestSha256, from: old, to: selection)
        }
        try await downloader.download(
            courseCode: course.code, version: course.version, manifestSha256: course.manifestSha256,
            selection: selection, currentUnitId: currentUnitKey, onProgress: onProgress)
    }

    /// Downloads a version that isn't on the device: its base, then the saved choice's part, in one go. A first
    /// download can be opened once its base is in; an update replaces the version in use only once both are in.
    /// Throws when either can't be fetched; files already in are kept for the next try.
    public func downloadVersion(
        course: CourseRef, currentUnitKey: String?,
        onProgress: @escaping @Sendable (DownloadProgress) -> Void = { _ in }
    ) async throws {
        try await fetch(course: course, currentUnitKey: currentUnitKey, onProgress: onProgress)
    }

    /// What the modals size their choices from: the version's manifest and voices, and what is on the device.
    public func sizing(course: CourseRef, currentUnitKey: String?) async -> DownloadSizingInfo? {
        guard let manifest = try? await downloader.manifest(
            courseCode: course.code, version: course.version, manifestSha256: course.manifestSha256) else { return nil }
        let voices = downloader.storedAudioIndex(courseCode: course.code, version: course.version, manifest: manifest)?.voices ?? []
        let onDevice = downloader.onDevice(courseCode: course.code, version: course.version, manifest: manifest, voices: voices.map { $0.id })
        let index = DownloadWindow.currentIndex(unitKey: currentUnitKey, unitIds: manifest.units.map { $0.id })
        return DownloadSizingInfo(manifest: manifest, voices: voices, onDevice: onDevice, currentIndex: index)
    }

    /// The size of downloading `course` (not yet on the device) under the saved choice. Voices' totals come from the
    /// version in use (`current`) when the new one's audio.json isn't on the device. Nil without a figure.
    public func updateSize(course: CourseRef, current: CourseRef?, currentUnitKey: String?) async -> DownloadSize? {
        guard let manifest = try? await downloader.manifest(
            courseCode: course.code, version: course.version, manifestSha256: course.manifestSha256) else { return nil }
        var voices = downloader.storedAudioIndex(courseCode: course.code, version: course.version, manifest: manifest)?.voices
        if voices == nil, let current, let old = try? await downloader.manifest(
            courseCode: current.code, version: current.version, manifestSha256: current.manifestSha256) {
            voices = downloader.storedAudioIndex(courseCode: current.code, version: current.version, manifest: old)?.voices
        }
        let index = DownloadWindow.currentIndex(unitKey: currentUnitKey, unitIds: manifest.units.map { $0.id })
        let info = DownloadSizingInfo(manifest: manifest, voices: voices ?? [], currentIndex: index)
        let choice = choices.choice(courseCode: course.code)
        var recordings: [UnitRecordingCount]?
        var estimated = false
        if let scope = choice?.audio, scope != .wholeCourse, let picked = choice?.voices, !picked.isEmpty {
            // The new version's lessons name the recordings, so the ones already on the device can be left out.
            let window = DownloadWindow.unitIndices(scope: scope, currentIndex: index, unitCount: manifest.units.count)
            do {
                recordings = try await downloader.recordingCounts(
                    courseCode: course.code, version: course.version, manifest: manifest,
                    units: window.map { manifest.units[$0].id }, voices: picked, courseHasVoices: !(voices ?? []).isEmpty)
            } catch {
                estimated = true
            }
        }
        return DownloadChoiceOptions.updateSize(info, choice: choice, recordings: recordings, estimated: estimated)
    }
}
