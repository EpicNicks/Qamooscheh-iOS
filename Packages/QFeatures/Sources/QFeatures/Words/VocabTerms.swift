import Foundation
import QModel
import QDomain

/// How well a word is known, from the local mirror of its FSRS card (Android VocabStrength).
public enum VocabStrength: Equatable, Sendable {
    /// No card yet: never graded on this device.
    case new
    /// `level` 1...maxLevel; `due` once the card's review date has passed.
    case practiced(level: Int, due: Bool)

    public static let maxLevel = 4
}

/// FSRS stability (days) treated as fully known: the web's rough proxy (deepDiveRemix MASTERY_STABILITY_CAP).
private let masteryStabilityDays = 30.0

public func vocabStrength(_ card: CardState?, now: Date) -> VocabStrength {
    guard let card = card else { return .new }
    let mastery = min(max(card.stability / masteryStabilityDays, 0), 1)
    let level = min(max(Int((mastery * Double(VocabStrength.maxLevel)).rounded(.up)), 1), VocabStrength.maxLevel)
    let due = card.dueAt.map { $0 <= now } ?? false
    return .practiced(level: level, due: due)
}

/// One row of a vocabulary list (web VocabTermCard's props, resolved).
public struct VocabTerm: Equatable, Sendable {
    public var tag: String
    /// The tag's display form, its `<...>` markers dropped.
    public var surface: String
    public var gloss: String
    public var romanization: String?
    public var starred: Bool
    public var strength: VocabStrength
    /// The word is a verb's base form: saved, its practice pulls in sentences with any form of the verb.
    public var isBaseVerb: Bool
    /// The verb this form belongs to, offered to save beside the form itself; nil when it isn't a verb form.
    public var baseVerb: BaseVerbTerm?
    /// For an infinitive, its `lemma` when verbs.json has that verb (the key of its forms table); else nil.
    public var verbKey: String?
    /// The word's own register, which labels it on the word-forms sheet.
    public var register: Register?
    /// Other written forms (counterparts, spellings, half-space variants), which search matches too.
    public var forms: [String]
    /// The word in the other register, shown on the word-forms sheet.
    public var counterparts: [LexemeCounterpart]

    public init(tag: String, surface: String, gloss: String, romanization: String?, starred: Bool, strength: VocabStrength, isBaseVerb: Bool = false, baseVerb: BaseVerbTerm? = nil, verbKey: String? = nil, register: Register? = nil, forms: [String] = [], counterparts: [LexemeCounterpart] = []) {
        self.register = register
        self.forms = forms
        self.counterparts = counterparts
        self.tag = tag
        self.surface = surface
        self.gloss = gloss
        self.romanization = romanization
        self.starred = starred
        self.strength = strength
        self.isBaseVerb = isBaseVerb
        self.baseVerb = baseVerb
        self.verbKey = verbKey
    }
}

/// A verb form's infinitive, as its row offers it (API_SPEC 2.4, Qamooscheh-Backend#102).
public struct BaseVerbTerm: Equatable, Sendable {
    public var tag: String
    public var surface: String
    public var gloss: String
    public var starred: Bool
    /// The infinitive's `lemma` when verbs.json has that verb (the key of its forms table); else nil.
    public var verbKey: String?

    public init(tag: String, surface: String, gloss: String, starred: Bool, verbKey: String? = nil) {
        self.tag = tag
        self.surface = surface
        self.gloss = gloss
        self.starred = starred
        self.verbKey = verbKey
    }
}

/// An infinitive entry's `lemma` when `verbs` has it; nil for anything else.
private func infinitiveVerbKey(_ entry: LexemeIndexEntry, verbs: [String: VerbIndexEntry]) -> String? {
    guard isBaseVerb(entry), let lemma = entry.lemma, !lemma.isEmpty, verbs[lemma] != nil else { return nil }
    return lemma
}

/// `tags` in order, skipping any the lexeme index doesn't gloss (as the web does).
public func vocabTerms(
    tags: [String], lexemes: [String: LexemeIndexEntry], cards: [String: CardState], starred: Set<String>, now: Date,
    verbs: [String: VerbIndexEntry] = [:]
) -> [VocabTerm] {
    let baseIndex = baseVerbIndex(lexemes)
    var terms: [VocabTerm] = []
    for tag in tags {
        guard let entry = lexemes[tag] else { continue }
        let base = baseVerbTag(of: tag, lexemes: lexemes, index: baseIndex).flatMap { baseTag in
            lexemes[baseTag].map {
                BaseVerbTerm(
                    tag: baseTag, surface: parseLexemeTag(baseTag).surface, gloss: $0.gloss, starred: starred.contains(baseTag),
                    verbKey: infinitiveVerbKey($0, verbs: verbs))
            }
        }
        terms.append(VocabTerm(
            tag: tag, surface: parseLexemeTag(tag).surface, gloss: entry.gloss, romanization: entry.romanization,
            starred: starred.contains(tag), strength: vocabStrength(cards[tag], now: now),
            isBaseVerb: isBaseVerb(entry), baseVerb: base, verbKey: infinitiveVerbKey(entry, verbs: verbs),
            register: entry.register, forms: entry.forms ?? [], counterparts: entry.counterparts ?? []))
    }
    return terms
}

/// Folds text for vocabulary search (web foldForSearch, Android foldForSearch): case, accents and Arabic
/// diacritics are ignored (Japanese dakuten are kept: か and が differ), and the Arabic-keyboard yeh and
/// kaf match their Persian forms.
public func foldForSearch(_ text: String) -> String {
    var kept = String.UnicodeScalarView()
    for scalar in text.decomposedStringWithCanonicalMapping.unicodeScalars {
        switch scalar.properties.generalCategory {
        case .nonspacingMark, .spacingMark, .enclosingMark:
            if scalar.value == 0x3099 || scalar.value == 0x309A { kept.append(scalar) }
        default:
            kept.append(scalar)
        }
    }
    let composed = String(kept).precomposedStringWithCanonicalMapping
        .replacingOccurrences(of: "\u{064A}", with: "\u{06CC}")
        .replacingOccurrences(of: "\u{0643}", with: "\u{06A9}")
        .lowercased()
    return composed.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
}

/// Rewrites folded Latin text so common ways of spelling Persian in Latin letters meet the course's scheme
/// (web persianRomanizationVariant, Android persianRomanizationVariant; ledger vocab-search
/// search-romanization-variants): apostrophes are dropped, oo and ou become u, q becomes gh and x becomes kh,
/// so "doost" finds "dūst". Applied to a copy of the query and of each romanization only, never to the search box.
public func persianRomanizationVariant(_ folded: String) -> String {
    return folded
        .replacingOccurrences(of: "['\u{2019}\u{02BC}\u{02BF}]", with: "", options: .regularExpression)
        .replacingOccurrences(of: "o[ou]", with: "u", options: .regularExpression)
        .replacingOccurrences(of: "q", with: "gh")
        .replacingOccurrences(of: "x", with: "kh")
}

/// Whether a word's written form, gloss or romanization contains the folded `needle`. On a Persian course
/// (`language` "fa") the romanization also matches common Latin spellings (persianRomanizationVariant).
func vocabFieldsMatch(
    surface: String, gloss: String, romanization: String?, needle: String, language: String?,
    forms: [String] = [], counterparts: [LexemeCounterpart] = []
) -> Bool {
    // A word's other forms and its counterparts' romanizations find it too.
    let romanizations: [String] = ([romanization] + counterparts.map { $0.romanization }).compactMap { $0 }.filter { !$0.isEmpty }
    let fields: [String] = [surface, gloss] + forms + romanizations
    if fields.contains(where: { foldForSearch($0).contains(needle) }) { return true }
    guard language == "fa" else { return false }
    let variantNeedle = persianRomanizationVariant(needle)
    return romanizations.contains(where: { persianRomanizationVariant(foldForSearch($0)).contains(variantNeedle) })
}

/// Verb forms an auxiliary word may be but search leaves out: their base verb is listed instead.
private let inflectedVerbForms: Set<String> = ["conjugated", "copula", "aux"]

/// `terms` whose written form, gloss or romanization contains `query`; a blank query keeps them all. On a
/// Persian course (`language` "fa") romanizations also match common Latin spellings.
public func filterVocabTerms(_ terms: [VocabTerm], query: String, language: String? = nil) -> [VocabTerm] {
    let needle = foldForSearch(query)
    if needle.isEmpty { return terms }
    return terms.filter { term in
        vocabFieldsMatch(
            surface: term.surface, gloss: term.gloss, romanization: term.romanization, needle: needle, language: language,
            forms: term.forms, counterparts: term.counterparts)
    }
}

/// A vocabulary search (vocab-search-verbs): the scope's taught terms that match `query`, then every course
/// infinitive (lexemes with `isBaseVerb`) whose written form, gloss or romanization matches, in tag order,
/// skipping any tag already listed, then every matching auxiliary word (taught by no exercise, a synonym like
/// درود; ledger lexeme-auxiliary search-adds-auxiliary), leaving out conjugated, copula and aux verb forms.
/// A blank query returns `taught` unchanged.
public func searchVocabTerms(
    taught: [VocabTerm], query: String, lexemes: [String: LexemeIndexEntry], verbs: [String: VerbIndexEntry],
    cards: [String: CardState], starred: Set<String>, now: Date, language: String? = nil
) -> [VocabTerm] {
    let needle = foldForSearch(query)
    if needle.isEmpty { return taught }
    let matched = filterVocabTerms(taught, query: query, language: language)
    let listed = Set(matched.map { $0.tag })
    var verbTags: [String] = []
    var auxiliaryTags: [String] = []
    for tag in lexemes.keys.sorted() where !listed.contains(tag) {
        guard let entry = lexemes[tag] else { continue }
        let verb = isBaseVerb(entry)
        let auxiliary = entry.auxiliary == true && !inflectedVerbForms.contains(entry.verbForm ?? "")
        guard verb || auxiliary else { continue }
        if vocabFieldsMatch(
            surface: parseLexemeTag(tag).surface, gloss: entry.gloss, romanization: entry.romanization,
            needle: needle, language: language, forms: entry.forms ?? [], counterparts: entry.counterparts ?? []) {
            if verb { verbTags.append(tag) } else { auxiliaryTags.append(tag) }
        }
    }
    let extras = vocabTerms(
        tags: verbTags + auxiliaryTags, lexemes: lexemes, cards: cards, starred: starred, now: now, verbs: verbs)
    return matched + extras
}

/// Lesson and unit titles share one segmented row, so a long one is shortened (Android scopeLabel).
public func scopeLabel(_ title: String) -> String {
    let max = 18
    if title.count <= max { return title }
    let head = String(title.prefix(max - 1)).trimmingCharacters(in: .whitespaces)
    return head + "\u{2026}"
}
