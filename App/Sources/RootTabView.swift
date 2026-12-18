import SwiftUI
import QDesign
import QFeatures

enum AppTab: String, CaseIterable, Identifiable {
    case learn
    case library
    case review
    case leagues
    case profile

    var id: String { rawValue }

    var title: String {
        switch self {
        case .learn: return "Learn"
        case .library: return "Library"
        case .review: return "Review"
        case .leagues: return "Leagues"
        case .profile: return "Profile"
        }
    }

    var systemImage: String {
        switch self {
        case .learn: return "map"
        case .library: return "books.vertical"
        case .review: return "arrow.triangle.2.circlepath"
        case .leagues: return "trophy"
        case .profile: return "person"
        }
    }
}

struct RootTabView: View {
    private let lessons: LessonEnvironment?
    private let app: AppEnvironment?
    @StateObject private var shell: SignedInShell
    @StateObject private var rejections: RejectionBannerModel
    @StateObject private var connectivity = ConnectivityModel(source: NetworkPathSource())
    @State private var selection: AppTab
    @State private var lessonRoute: LessonRoute?
    @Environment(\.scenePhase) private var scenePhase

    /// - Parameters:
    ///   - app: the production services; nil renders every tab's empty state (previews, snapshot tests).
    ///   - onboarding: the service behind the Learn tab's course switcher.
    ///   - downloads: the app's one course download coordinator (the tabs' banner and the Learn tab use it).
    ///   - onSignedOut: called after sign-out or an expired session, so the app can show login again.
    init(
        lessons: LessonEnvironment? = nil,
        app: AppEnvironment? = nil,
        onboarding: OnboardingService? = nil,
        downloads: AppCourseDownloads? = nil,
        onSignedOut: @escaping @MainActor @Sendable () -> Void = {},
        initialTab: AppTab = .learn
    ) {
        self.lessons = lessons
        self.app = app
        _rejections = StateObject(wrappedValue: RejectionBannerModel(source: lessons?.rejections))
        _shell = StateObject(wrappedValue: SignedInShell(
            app: app, onboarding: onboarding, downloads: downloads, onSignedOut: onSignedOut))
        _selection = State(initialValue: initialTab)
    }

    @ViewBuilder
    private func content(for tab: AppTab) -> some View {
        switch tab {
        case .learn: LearnTab(shell: shell)
        case .library: LibraryTab(shell: shell)
        case .review: ReviewTab(shell: shell)
        case .leagues: LeaguesTab(shell: shell)
        case .profile: ProfileTab(shell: shell)
        }
    }

    private var tabs: some View {
        TabView(selection: $selection) {
            ForEach(AppTab.allCases) { tab in
                content(for: tab)
                    .offlineStrip(connectivity)
                    .tabItem { Label(tab.title, systemImage: tab.systemImage) }
                    .tag(tab)
            }
        }
        .environment(\.startLesson, { lessonRoute = $0 })
        .safeAreaInset(edge: .top) { RejectionBannerView(model: rejections) }
        // The download banner's changes are said once, here, and not over a lesson.
        .courseDownloadAnnouncements(shell, covered: lessonRoute != nil)
        .task { await rejections.watch() }
        .task { await connectivity.watch() }
        .task { await shell.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: CheckpointRefresh.notification)) { _ in
            Task { await shell.refresh() }
        }
        .onReceive(NotificationCenter.default.publisher(for: LessonSubmitRefresh.notification)) { _ in
            Task { await shell.refresh() }
        }
        .onReceive(NotificationCenter.default.publisher(for: BasicsRefresh.notification)) { _ in
            Task {
                await shell.refresh()
                await shell.leagues.refresh()
            }
        }
        .onChange(of: connectivity.isOnline) { _, online in
            if online, let basics = app?.basics { Task { await basics.flush() } }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                Task { await shell.refresh() }
                if let flush = app?.flushReaderCompletions { Task { await flush() } }
            }
        }
    }

    var body: some View {
        ReenablePromptHost(app: app) {
            if let lessons = lessons {
                tabs.lessonCover(route: $lessonRoute, environment: lessons, remixHost: { shell.makeRemixHost(route: $0, environment: lessons) }, connectivity: connectivity)
            } else {
                tabs
            }
        }
    }
}
