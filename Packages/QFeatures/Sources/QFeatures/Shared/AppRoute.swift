import Foundation

/// A screen pushed inside a tab's NavigationStack. Titles and the lists each tab offers live here so they can be tested.
public enum AppRoute: Hashable, Sendable {
    case themes
    case topic(String)
    case glossary
    /// One glossary page, opened straight from elsewhere (Journey Basics): back leaves it.
    case glossaryPage([String])
    case flashcards
    case vocabulary
    /// The Path's book buttons: one unit's words, or one lesson's when `skillKey` is set.
    case skillVocabulary(unitKey: String, skillKey: String?)
    case savedPractice
    case settings
    case friends
    case help
    case about
    case shareStreak
    /// A story skill, read on the Learn tab (its cloze lessons stay behind the reader's button).
    /// `origin` is where its cloze lessons return to (the Library's story page, or the Journey).
    case storyReader(unitKey: String, skillKey: String, practice: Bool = false, origin: LessonOrigin = .path)
    /// The Library's story page or listening page: that category's lessons by unit.
    case sideLibrary(SideLibraryKind)

    public var title: String {
        switch self {
        case .themes: return "Themes"
        case .topic: return "Topic"
        case .glossary, .glossaryPage: return "Glossary"
        case .flashcards: return "Flashcards"
        case .vocabulary, .skillVocabulary: return "Vocabulary"
        case .savedPractice: return "Practice saved words"
        case .settings: return "Settings"
        case .friends: return "Friends"
        case .help: return "Help & FAQ"
        case .about: return "About"
        case .shareStreak: return "Share your streak"
        case .storyReader: return "Story"
        case .sideLibrary(let kind): return kind.title
        }
    }

    /// The Library tab's entries.
    public static let libraryEntries: [AppRoute] = [.themes, .glossary]
    /// The Review tab's entries.
    public static let reviewEntries: [AppRoute] = [.flashcards, .vocabulary, .savedPractice]
    /// The Profile tab's links.
    public static let profileLinks: [AppRoute] = [.settings, .friends, .help, .about, .shareStreak]
}
