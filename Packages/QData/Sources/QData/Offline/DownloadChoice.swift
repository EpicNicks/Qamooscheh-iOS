import Foundation

/// How much of a course to keep on the device ahead of time (course-offline-download-choice).
public enum DownloadScope: String, Codable, Equatable, Sendable, CaseIterable {
    /// The current unit and the next 2.
    case currentAndNextTwo
    /// The current unit only.
    case currentUnit
    /// Every unit, plus the theme lessons.
    case wholeCourse

    /// The choice's label in the download modals (exact copy).
    public var label: String {
        switch self {
        case .currentAndNextTwo: return "Current unit and next 2 units"
        case .currentUnit: return "Current unit only"
        case .wholeCourse: return "Whole Course"
        }
    }

    /// The line under a unit-window choice; nil for Whole Course.
    public var subtext: String? {
        switch self {
        case .currentAndNextTwo, .currentUnit: return "updates as you complete units, removing old course data from device"
        case .wholeCourse: return nil
        }
    }

    /// How many units from the current one the window holds; nil for the whole course.
    public var windowSize: Int? {
        switch self {
        case .currentAndNextTwo: return 3
        case .currentUnit: return 1
        case .wholeCourse: return nil
        }
    }
}

/// The learner's saved choices for one course on this device. Text and audio are independent; nil means not chosen yet.
public struct OfflineDownloadChoice: Codable, Equatable, Sendable {
    public var text: DownloadScope?
    public var audio: DownloadScope?
    /// The voices whose recordings the audio choice downloads (audio.json ids).
    public var voices: [String]

    public init(text: DownloadScope? = nil, audio: DownloadScope? = nil, voices: [String] = []) {
        self.text = text
        self.audio = audio
        self.voices = voices
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        text = try? c.decodeIfPresent(DownloadScope.self, forKey: .text)
        audio = try? c.decodeIfPresent(DownloadScope.self, forKey: .audio)
        voices = (try? c.decodeIfPresent([String].self, forKey: .voices)) ?? []
    }

    enum CodingKeys: String, CodingKey {
        case text, audio, voices
    }
}

/// Where the choices are kept: per device and per course, never synced to the account.
public protocol DownloadChoiceStore: Sendable {
    func choice(courseCode: String) -> OfflineDownloadChoice?
    func save(_ choice: OfflineDownloadChoice, courseCode: String)
}

/// UserDefaults-backed choices.
public struct UserDefaultsDownloadChoiceStore: DownloadChoiceStore, @unchecked Sendable {
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    static func key(_ courseCode: String) -> String { "offlineDownloadChoice.\(courseCode)" }

    public func choice(courseCode: String) -> OfflineDownloadChoice? {
        guard let data = defaults.data(forKey: Self.key(courseCode)) else { return nil }
        return try? JSONDecoder().decode(OfflineDownloadChoice.self, from: data)
    }

    public func save(_ choice: OfflineDownloadChoice, courseCode: String) {
        guard let data = try? JSONEncoder().encode(choice) else { return }
        defaults.set(data, forKey: Self.key(courseCode))
    }
}

/// In-memory choices for tests and previews.
public final class InMemoryDownloadChoiceStore: DownloadChoiceStore, @unchecked Sendable {
    private let lock = NSLock()
    private var choices: [String: OfflineDownloadChoice]

    public init(_ choices: [String: OfflineDownloadChoice] = [:]) {
        self.choices = choices
    }

    public func choice(courseCode: String) -> OfflineDownloadChoice? {
        lock.lock()
        defer { lock.unlock() }
        return choices[courseCode]
    }

    public func save(_ choice: OfflineDownloadChoice, courseCode: String) {
        lock.lock()
        defer { lock.unlock() }
        choices[courseCode] = choice
    }
}

/// Which units a set of course files covers.
public enum UnitSelection: Codable, Equatable, Sendable {
    /// These units (by manifest id); empty means none.
    case units([String])
    /// Every unit, plus the theme lessons under `lessons/`.
    case whole

    public static let nothing = UnitSelection.units([])

    public var isEmpty: Bool { self == .units([]) }

    public func contains(_ unitId: String) -> Bool {
        switch self {
        case .whole: return true
        case .units(let ids): return ids.contains(unitId)
        }
    }
}

/// What a version's download holds beyond its base (manifest, indexes and every unit JSON, which are always kept):
/// the skill files of `text`'s units and the recordings of `audio`'s units in `voices`.
public struct DownloadSelection: Codable, Equatable, Sendable {
    public var text: UnitSelection
    public var audio: UnitSelection
    public var voices: [String]

    public init(text: UnitSelection = .nothing, audio: UnitSelection = .nothing, voices: [String] = []) {
        self.text = text
        self.audio = audio
        self.voices = voices
    }

    /// The base alone.
    public static let base = DownloadSelection()

    /// Whether any recordings are wanted.
    public var wantsAudio: Bool { !audio.isEmpty && !voices.isEmpty }
}

/// The unit window and the selection a saved choice stands for.
public enum DownloadWindow {
    /// The indices of the units `scope` keeps, from the current unit; every unit for the whole course.
    /// An unknown or out-of-range current unit counts as the first.
    public static func unitIndices(scope: DownloadScope, currentIndex: Int?, unitCount: Int) -> [Int] {
        guard unitCount > 0 else { return [] }
        guard let size = scope.windowSize else { return Array(0..<unitCount) }
        var start = currentIndex ?? 0
        if start < 0 || start >= unitCount { start = 0 }
        return Array(start..<min(unitCount, start + size))
    }

    /// The index of `unitKey` among `unitIds`, or nil.
    public static func currentIndex(unitKey: String?, unitIds: [String]) -> Int? {
        guard let unitKey else { return nil }
        return unitIds.firstIndex(of: unitKey)
    }

    private static func units(_ scope: DownloadScope, currentIndex: Int?, unitIds: [String]) -> UnitSelection {
        if scope == .wholeCourse { return .whole }
        return .units(unitIndices(scope: scope, currentIndex: currentIndex, unitCount: unitIds.count).map { unitIds[$0] })
    }

    /// The files a saved choice keeps for a version whose units are `unitIds`, with the learner in `currentUnitKey`.
    /// With no text choice yet, the current unit's text alone (what the app needs to keep working); with no audio
    /// choice, no recordings.
    public static func selection(choice: OfflineDownloadChoice?, unitIds: [String], currentUnitKey: String?) -> DownloadSelection {
        let current = currentIndex(unitKey: currentUnitKey, unitIds: unitIds)
        let text = units(choice?.text ?? .currentUnit, currentIndex: current, unitIds: unitIds)
        var audio = UnitSelection.nothing
        var voices: [String] = []
        if let scope = choice?.audio, let picked = choice?.voices, !picked.isEmpty {
            audio = units(scope, currentIndex: current, unitIds: unitIds)
            voices = picked
        }
        return DownloadSelection(text: text, audio: audio, voices: voices)
    }
}
