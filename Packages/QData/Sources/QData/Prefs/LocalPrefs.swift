import Foundation

public enum PersianInputMethod: String, Codable, Equatable, Sendable, CaseIterable {
    case layout
    case phonetic
}

public enum JapaneseInputMethod: String, Codable, Equatable, Sendable, CaseIterable {
    case kana
    case romaji
}

public enum NativeTextAlign: String, Codable, Equatable, Sendable, CaseIterable {
    case start
    case center
}

/// One script's font choice: a family name (nil = default) and a size percentage.
public struct ScriptFontPref: Codable, Equatable, Sendable {
    public var family: String?
    public var sizePct: Int

    public init(family: String? = nil, sizePct: Int = 100) {
        self.family = family
        self.sizePct = sizePct
    }
}

/// Prefs that describe this device, not the account (web localAppPrefs.ts,
/// Android LocalPrefs), stored per user. Defaults follow Android where it
/// differs from the web. Decoding tolerates missing or malformed keys (a blob
/// written by an older build keeps working): each falls back to its default.
public struct LocalPrefs: Codable, Equatable, Sendable {
    public var suppressSkipWarning = false
    public var persianInputMethod: PersianInputMethod = .phonetic
    public var japaneseInputMethod: JapaneseInputMethod = .romaji
    public var deviceInputEnabled = false
    public var showFurigana = true
    public var showRomanizationHints = true
    public var showTranslationHints = true
    public var showNativeHints = true
    public var showVowelMarks = true
    public var showSentenceRomanization = true
    public var nativeTextAlign: NativeTextAlign = .start
    /// Exercise types whose first-time overlay has been seen.
    public var seenLessonOverlay: Set<String> = []
    public var lastGoalCelebrationDay: String?
    public var goalCelebrationEnabled = true
    public var smoulderingStreak = true
    public var fontFa = ScriptFontPref()
    public var fontJa = ScriptFontPref()
    public var fontLatin = ScriptFontPref()
    /// "pahlavi" or "iri".
    public var persianFlag = "pahlavi"
    public var speakWordBankTiles = true
    public var speakAnswers = true
    public var shuffleVoices = true
    public var hapticsEnabled = true
    public var soundEffectsEnabled = true
    public var lessonsCompleted = 0
    public var reviewPromptShown = false
    public var notificationPermissionAsked = false
    /// Daily reminder switch and time (device-level, never synced).
    public var reminderEnabled = false
    public var reminderHour = 19
    public var reminderMinute = 0
    /// What the last saved-words and topics Repacks held (`RemixContents` raw values), so the next one opens on it; nil before a first choice.
    public var savedRemixContents: String?
    public var lessonRemixContents: String?
    /// Reading aids (`DisplayField` raw values) changed here and not yet sent to /v1/prefs/display, plus
    /// `DisplayField.offerMarker(courseCode:)` for an offer answer not yet sent. `DisplayPrefsSync` sends them; a pull
    /// never overwrites a pending field.
    public var displayPrefsPending: Set<String> = []
    /// This device's reading aids, set before they synced, were uploaded once (ledger display-prefs-local-migration).
    public var displayPrefsMigrated = false
    /// Courses whose one-time "turn off vowel marks?" offer (Qamooscheh-Android#180) was answered, here or (as the
    /// server said) on another device.
    public var vowelMarksOfferAnswered: Set<String> = []
    /// "Don't ask again" was ticked on the offer of Journey Basics after quitting a Parsle. This device only.
    public var basicsOfferDismissed = false

    public init() {}

    /// `self` with the sync's own bookkeeping taken from `current`: for a write of a whole snapshot (the lesson's
    /// settings) that was read before the sync last changed it.
    public func keepingSyncState(of current: LocalPrefs) -> LocalPrefs {
        var merged = self
        merged.displayPrefsPending = current.displayPrefsPending
        merged.displayPrefsMigrated = current.displayPrefsMigrated
        merged.vowelMarksOfferAnswered = current.vowelMarksOfferAnswered
        // Answered on the Journey, never in a lesson: the stored answer stands.
        merged.basicsOfferDismissed = current.basicsOfferDismissed
        return merged
    }

    enum CodingKeys: String, CodingKey {
        case suppressSkipWarning, persianInputMethod, japaneseInputMethod, deviceInputEnabled
        case showFurigana, showRomanizationHints, showTranslationHints, showNativeHints
        case showVowelMarks, showSentenceRomanization, nativeTextAlign, seenLessonOverlay
        case lastGoalCelebrationDay, goalCelebrationEnabled, smoulderingStreak
        case fontFa, fontJa, fontLatin, persianFlag, speakWordBankTiles, speakAnswers
        case shuffleVoices, hapticsEnabled, soundEffectsEnabled, lessonsCompleted
        case reviewPromptShown, notificationPermissionAsked
        case reminderEnabled, reminderHour, reminderMinute
        case savedRemixContents, lessonRemixContents
        case displayPrefsPending, displayPrefsMigrated, vowelMarksOfferAnswered
        case basicsOfferDismissed
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func value<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T {
            ((try? c.decodeIfPresent(T.self, forKey: key)) ?? nil) ?? fallback
        }
        let d = LocalPrefs()
        suppressSkipWarning = value(.suppressSkipWarning, d.suppressSkipWarning)
        persianInputMethod = value(.persianInputMethod, d.persianInputMethod)
        japaneseInputMethod = value(.japaneseInputMethod, d.japaneseInputMethod)
        deviceInputEnabled = value(.deviceInputEnabled, d.deviceInputEnabled)
        showFurigana = value(.showFurigana, d.showFurigana)
        showRomanizationHints = value(.showRomanizationHints, d.showRomanizationHints)
        showTranslationHints = value(.showTranslationHints, d.showTranslationHints)
        showNativeHints = value(.showNativeHints, d.showNativeHints)
        showVowelMarks = value(.showVowelMarks, d.showVowelMarks)
        showSentenceRomanization = value(.showSentenceRomanization, d.showSentenceRomanization)
        nativeTextAlign = value(.nativeTextAlign, d.nativeTextAlign)
        seenLessonOverlay = value(.seenLessonOverlay, d.seenLessonOverlay)
        lastGoalCelebrationDay = value(.lastGoalCelebrationDay, d.lastGoalCelebrationDay)
        goalCelebrationEnabled = value(.goalCelebrationEnabled, d.goalCelebrationEnabled)
        smoulderingStreak = value(.smoulderingStreak, d.smoulderingStreak)
        fontFa = value(.fontFa, d.fontFa)
        fontJa = value(.fontJa, d.fontJa)
        fontLatin = value(.fontLatin, d.fontLatin)
        persianFlag = value(.persianFlag, d.persianFlag)
        speakWordBankTiles = value(.speakWordBankTiles, d.speakWordBankTiles)
        speakAnswers = value(.speakAnswers, d.speakAnswers)
        shuffleVoices = value(.shuffleVoices, d.shuffleVoices)
        hapticsEnabled = value(.hapticsEnabled, d.hapticsEnabled)
        soundEffectsEnabled = value(.soundEffectsEnabled, d.soundEffectsEnabled)
        lessonsCompleted = value(.lessonsCompleted, d.lessonsCompleted)
        reviewPromptShown = value(.reviewPromptShown, d.reviewPromptShown)
        notificationPermissionAsked = value(.notificationPermissionAsked, d.notificationPermissionAsked)
        reminderEnabled = value(.reminderEnabled, d.reminderEnabled)
        reminderHour = min(23, max(0, value(.reminderHour, d.reminderHour)))
        reminderMinute = min(59, max(0, value(.reminderMinute, d.reminderMinute)))
        savedRemixContents = value(.savedRemixContents, d.savedRemixContents)
        lessonRemixContents = value(.lessonRemixContents, d.lessonRemixContents)
        displayPrefsPending = value(.displayPrefsPending, d.displayPrefsPending)
        displayPrefsMigrated = value(.displayPrefsMigrated, d.displayPrefsMigrated)
        vowelMarksOfferAnswered = value(.vowelMarksOfferAnswered, d.vowelMarksOfferAnswered)
        basicsOfferDismissed = value(.basicsOfferDismissed, d.basicsOfferDismissed)
    }
}

/// The lesson reading aids that sync across devices (/v1/prefs/display, API_SPEC.md §2.19). A value the server holds
/// as nil was never chosen, and `defaultValue` (what a fresh `LocalPrefs` holds) applies.
public enum DisplayField: String, CaseIterable, Sendable {
    case showFurigana, showRomanizationHints, showTranslationHints, showNativeHints, showVowelMarks, showSentenceRomanization

    public var keyPath: WritableKeyPath<LocalPrefs, Bool> {
        switch self {
        case .showFurigana: return \.showFurigana
        case .showRomanizationHints: return \.showRomanizationHints
        case .showTranslationHints: return \.showTranslationHints
        case .showNativeHints: return \.showNativeHints
        case .showVowelMarks: return \.showVowelMarks
        case .showSentenceRomanization: return \.showSentenceRomanization
        }
    }

    public var defaultValue: Bool { LocalPrefs()[keyPath: keyPath] }

    /// The pending marker for `courseCode`'s offer answer not yet sent.
    public static func offerMarker(courseCode: String) -> String { "vowelMarksOffer:\(courseCode)" }
}

/// Per-user prefs in UserDefaults (inject a suite for tests). The reading aids (`DisplayField`) are also synced by
/// `DisplayPrefsSync`; everything else never leaves the device.
public final class LocalPrefsStore: @unchecked Sendable {
    /// Posted (userInfo "userId") after `update` changes a reading aid, so `DisplayPrefsSync` sends it.
    public static let displayPrefsChanged = Notification.Name("QamooschehDisplayPrefsChanged")

    private let defaults: UserDefaults
    private let lock = NSLock()

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// The user's prefs; defaults when never set or the stored blob is unreadable.
    public func current(userId: String) -> LocalPrefs {
        lock.lock()
        defer { lock.unlock() }
        return read(userId)
    }

    /// Applies the learner's `change` to the stored prefs atomically and returns the result. A reading aid it changes
    /// is marked pending and `displayPrefsChanged` is posted.
    @discardableResult
    public func update(userId: String, _ change: (inout LocalPrefs) -> Void) -> LocalPrefs {
        var displayChanged = false
        let prefs = write(userId) { prefs in
            let before = prefs
            change(&prefs)
            let changed = DisplayField.allCases.filter { before[keyPath: $0.keyPath] != prefs[keyPath: $0.keyPath] }
            prefs.displayPrefsPending.formUnion(changed.map { $0.rawValue })
            displayChanged = !changed.isEmpty
        }
        if displayChanged {
            NotificationCenter.default.post(name: Self.displayPrefsChanged, object: nil, userInfo: ["userId": userId])
        }
        return prefs
    }

    /// A change that isn't the learner's own (the server's values landing): nothing is marked to send back.
    @discardableResult
    public func updateFromSync(userId: String, _ change: (inout LocalPrefs) -> Void) -> LocalPrefs {
        write(userId, change)
    }

    private func write(_ userId: String, _ change: (inout LocalPrefs) -> Void) -> LocalPrefs {
        lock.lock()
        defer { lock.unlock() }
        var prefs = read(userId)
        change(&prefs)
        if let data = try? JSONEncoder().encode(prefs) {
            defaults.set(data, forKey: key(userId))
        }
        return prefs
    }

    /// Sign-out cleanup.
    public func clear(userId: String) {
        lock.lock()
        defer { lock.unlock() }
        defaults.removeObject(forKey: key(userId))
    }

    private func read(_ userId: String) -> LocalPrefs {
        guard let data = defaults.data(forKey: key(userId)),
              let prefs = try? JSONDecoder().decode(LocalPrefs.self, from: data) else { return LocalPrefs() }
        return prefs
    }

    private func key(_ userId: String) -> String { "qamooscheh.localPrefs.\(userId)" }
}
