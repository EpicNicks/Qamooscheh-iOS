import Foundation
import QModel

/// A download's size in bytes; `approximate` when it is an estimate (a version published without sizes, or a voice
/// partly on the device).
public struct DownloadSize: Equatable, Sendable {
    public var bytes: Int64
    public var approximate: Bool

    public init(bytes: Int64, approximate: Bool = false) {
        self.bytes = bytes
        self.approximate = approximate
    }
}

/// What of one version is already on the device, as far as the client can tell. Anything it can't tell counts as missing.
public struct OnDeviceContent: Equatable, Sendable {
    /// lexemes.json, themes.json, audio.json, verbs.json and basics.json are all there.
    public var indexes: Bool
    /// Units (manifest ids) whose skill files are all there.
    public var unitText: Set<String>
    /// Every theme lesson under `lessons/` is there.
    public var themeLessons: Bool
    /// Voice id to the units whose recordings in that voice are all there.
    public var unitAudio: [String: Set<String>]
    /// Voice id to the share (0...1) of that voice's recordings in audio.json that are there.
    public var voiceShare: [String: Double]
    /// Voice id to the share (0...1) of Journey Basics' recordings in that voice that are there.
    public var basicsAudioShare: [String: Double]

    public init(
        indexes: Bool = false, unitText: Set<String> = [], themeLessons: Bool = false,
        unitAudio: [String: Set<String>] = [:], voiceShare: [String: Double] = [:], basicsAudioShare: [String: Double] = [:]
    ) {
        self.basicsAudioShare = basicsAudioShare
        self.indexes = indexes
        self.unitText = unitText
        self.themeLessons = themeLessons
        self.unitAudio = unitAudio
        self.voiceShare = voiceShare
    }

    public static let nothing = OnDeviceContent()
}

/// How many distinct recordings a unit's lessons play in one voice, and how many of them are not on the device.
public struct UnitRecordingCount: Equatable, Sendable {
    /// Stands in for a unit id in the count of Journey Basics' recordings, which belong to no unit.
    public static let basics = "\u{0}basics"

    public var unitId: String
    public var voice: String
    public var total: Int
    public var missing: Int

    public init(unitId: String, voice: String, total: Int, missing: Int) {
        self.unitId = unitId
        self.voice = voice
        self.total = total
        self.missing = missing
    }
}

/// The size beside each download choice (API_SPEC "Download sizes in the manifest"). Pure: never throws, and gives
/// nil where a version has no sizes to go on.
public enum DownloadSizes {
    /// Course text for `scope`: indexBytes and basicsBytes plus the window's units' bytes; Whole Course adds every unit and
    /// themeLessonBytes. Parts already on the device are left out. Nil when the manifest has no sizes.
    public static func text(
        manifest: CourseManifest, scope: DownloadScope, currentIndex: Int?, onDevice: OnDeviceContent = .nothing
    ) -> DownloadSize? {
        guard let sizes = manifest.sizes else { return nil }
        var total: Int64 = onDevice.indexes ? 0 : sizes.indexBytes + sizes.basicsBytes
        let indices = DownloadWindow.unitIndices(scope: scope, currentIndex: currentIndex, unitCount: manifest.units.count)
        for index in indices {
            let unit = manifest.units[index]
            if onDevice.unitText.contains(unit.id) { continue }
            guard let bytes = unit.bytes else { return nil }
            total += bytes
        }
        if scope == .wholeCourse && !onDevice.themeLessons { total += sizes.themeLessonBytes }
        return DownloadSize(bytes: total)
    }

    /// Course audio for `scope` in the ticked voices only: the window's units' audioBytes plus Journey Basics', or for Whole Course each
    /// ticked voice's audio.json total. Recordings already on the device are left out where that is known. A version
    /// without per-unit sizes gets an estimate: the voice's total times the window's share of units. Nil when there is
    /// nothing to go on.
    public static func audio(
        manifest: CourseManifest, voices: [AudioVoiceEntry], ticked: [String], scope: DownloadScope,
        currentIndex: Int?, onDevice: OnDeviceContent = .nothing, recordings: [UnitRecordingCount]? = nil
    ) -> DownloadSize? {
        let picked = unique(ticked)
        if picked.isEmpty { return DownloadSize(bytes: 0) }
        let totals = Dictionary(voices.map { ($0.id, $0.bytes) }, uniquingKeysWith: { first, _ in first })
        let unitCount = manifest.units.count

        if scope == .wholeCourse {
            var total: Int64 = 0
            var approximate = false
            var known = false
            for voice in picked {
                guard let bytes = totals[voice], bytes > 0 else { continue }
                known = true
                let share = min(1, max(0, onDevice.voiceShare[voice] ?? 0))
                if share > 0 && share < 1 { approximate = true }
                total += Int64((Double(bytes) * (1 - share)).rounded())
            }
            return known ? DownloadSize(bytes: total, approximate: approximate) : nil
        }

        let indices = DownloadWindow.unitIndices(scope: scope, currentIndex: currentIndex, unitCount: unitCount)
        if indices.isEmpty { return DownloadSize(bytes: 0) }
        let units = indices.map { manifest.units[$0] }
        if units.allSatisfy({ $0.audioBytes != nil }) {
            var total: Int64 = 0
            var approximate = false
            let counts = Dictionary(
                (recordings ?? []).map { ("\($0.unitId)\u{0}\($0.voice)", $0) }, uniquingKeysWith: { first, _ in first })
            for voice in picked {
                let present = onDevice.unitAudio[voice] ?? []
                for unit in units where !present.contains(unit.id) {
                    let bytes = unit.audioBytes?[voice] ?? 0
                    // Counted recordings: none missing is nothing to download; some missing is the unit's bytes
                    // scaled by the missing share (the manifest has no per-recording sizes).
                    if let count = counts["\(unit.id)\u{0}\(voice)"], count.total > 0 {
                        if count.missing <= 0 { continue }
                        if count.missing < count.total {
                            approximate = true
                            total += Int64((Double(bytes) * Double(count.missing) / Double(count.total)).rounded())
                            continue
                        }
                    }
                    total += bytes
                }
                // Journey Basics' recordings come whatever the window.
                let basics = manifest.sizes?.basicsAudioBytes[voice] ?? 0
                var missing = 1 - min(1, max(0, onDevice.basicsAudioShare[voice] ?? 0))
                if let count = counts["\(UnitRecordingCount.basics)\u{0}\(voice)"], count.total > 0 {
                    missing = Double(count.missing) / Double(count.total)
                }
                if basics > 0 && missing > 0 && missing < 1 { approximate = true }
                total += Int64((Double(basics) * missing).rounded())
            }
            return DownloadSize(bytes: total, approximate: approximate)
        }
        // No per-unit sizes: the window's share of each ticked voice.
        var total: Int64 = 0
        var known = false
        for voice in picked {
            guard let bytes = totals[voice], bytes > 0 else { continue }
            known = true
            let present = onDevice.unitAudio[voice] ?? []
            let missing = units.filter { !present.contains($0.id) }.count
            total += Int64((Double(bytes) * Double(missing) / Double(max(1, unitCount))).rounded())
        }
        return known ? DownloadSize(bytes: total, approximate: true) : nil
    }

    /// "12.3 MB", "about 12 MB", "Already on this device"; nil when there is no figure.
    public static func format(_ size: DownloadSize?) -> String? {
        guard let size else { return nil }
        if size.bytes <= 0 { return alreadyDownloaded }
        let text: String
        if size.bytes < 1_000_000 {
            text = "\(max(1, Int((Double(size.bytes) / 1000).rounded()))) KB"
        } else {
            let mb = Double(size.bytes) / 1_000_000
            if size.approximate || mb >= 100 {
                text = "\(Int(mb.rounded())) MB"
            } else {
                text = String(format: "%.1f MB", mb)
            }
        }
        return size.approximate ? "about \(text)" : text
    }

    public static let alreadyDownloaded = "Already on this device"

    /// The sum of two sizes; nil when either is unknown.
    public static func sum(_ a: DownloadSize?, _ b: DownloadSize?) -> DownloadSize? {
        guard let a, let b else { return nil }
        return DownloadSize(bytes: a.bytes + b.bytes, approximate: a.approximate || b.approximate)
    }

    private static func unique(_ values: [String]) -> [String] {
        var seen = Set<String>()
        return values.filter { seen.insert($0).inserted }
    }
}
