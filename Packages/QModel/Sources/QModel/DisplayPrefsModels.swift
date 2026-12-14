import Foundation

/// GET/PUT /v1/prefs/display (backend Prefs/DisplayPrefsService.cs, API_SPEC.md §2.19): the lesson reading aids for
/// the active course. A nil value was never chosen on any device, and the app uses its own default.
/// `vowelMarksOfferAnsweredAt` is set once the one-time vowel-marks offer (Qamooscheh-Android#180) was answered.
public struct DisplayPrefsResponse: Codable, Equatable, Sendable {
    public var showFurigana: Bool?
    public var showRomanizationHints: Bool?
    public var showTranslationHints: Bool?
    public var showNativeHints: Bool?
    public var showVowelMarks: Bool?
    public var showSentenceRomanization: Bool?
    public var vowelMarksOfferAnsweredAt: String?

    public init(
        showFurigana: Bool? = nil, showRomanizationHints: Bool? = nil, showTranslationHints: Bool? = nil,
        showNativeHints: Bool? = nil, showVowelMarks: Bool? = nil, showSentenceRomanization: Bool? = nil,
        vowelMarksOfferAnsweredAt: String? = nil
    ) {
        self.showFurigana = showFurigana
        self.showRomanizationHints = showRomanizationHints
        self.showTranslationHints = showTranslationHints
        self.showNativeHints = showNativeHints
        self.showVowelMarks = showVowelMarks
        self.showSentenceRomanization = showSentenceRomanization
        self.vowelMarksOfferAnsweredAt = vowelMarksOfferAnsweredAt
    }
}

/// PUT /v1/prefs/display: only the fields set change; a nil one is left as it is (and isn't sent).
public struct UpdateDisplayPrefsRequest: Codable, Equatable, Sendable {
    public var showFurigana: Bool?
    public var showRomanizationHints: Bool?
    public var showTranslationHints: Bool?
    public var showNativeHints: Bool?
    public var showVowelMarks: Bool?
    public var showSentenceRomanization: Bool?
    /// true records the vowel-marks offer as answered (once); there is no unsetting it.
    public var vowelMarksOfferAnswered: Bool?

    public init(
        showFurigana: Bool? = nil, showRomanizationHints: Bool? = nil, showTranslationHints: Bool? = nil,
        showNativeHints: Bool? = nil, showVowelMarks: Bool? = nil, showSentenceRomanization: Bool? = nil,
        vowelMarksOfferAnswered: Bool? = nil
    ) {
        self.showFurigana = showFurigana
        self.showRomanizationHints = showRomanizationHints
        self.showTranslationHints = showTranslationHints
        self.showNativeHints = showNativeHints
        self.showVowelMarks = showVowelMarks
        self.showSentenceRomanization = showSentenceRomanization
        self.vowelMarksOfferAnswered = vowelMarksOfferAnswered
    }
}
