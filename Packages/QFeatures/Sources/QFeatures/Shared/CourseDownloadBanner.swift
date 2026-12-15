import SwiftUI
import QData
import QModel
import QDesign

// The tabs' course download banner (Android `CourseDownloadBanner` in QamooschehApp.kt): one line of the download's
// state, its button, and a progress bar while it downloads. Shown on each tab's own screen, under its navigation bar,
// never over a lesson or a screen pushed from the tab.

/// The app's course download coordinator, by a name the app target can use without importing QData.
public typealias AppCourseDownloads = CourseDownloadCoordinator

/// The download the tabs' banner shows: the active course's (any version of it), nil when there is none.
public func courseDownloadBannerStatus(_ statuses: [String: CourseDownloadStatus], course: CourseRef?) -> CourseDownloadStatus? {
    guard let code = course?.code else { return nil }
    return statuses[code]
}

/// The banner's progress bar.
public enum CourseDownloadBannerProgress: Equatable, Sendable {
    case none
    /// Downloading, but the total isn't known yet.
    case indeterminate
    /// Done over total, 0...1.
    case fraction(Double)

    public init(_ state: CourseDownloadState) {
        switch state {
        case .queued:
            self = .indeterminate
        case let .downloading(done, total):
            self = total > 0 ? .fraction(min(1, max(0, Double(done) / Double(total)))) : .indeterminate
        case .complete, .waiting, .failed, .cancelled, .awaitingApproval:
            self = .none
        }
    }
}

/// What VoiceOver says when the banner's state changes: its line, once per change of state, never on a progress tick
/// (a count moving on, or the total becoming known). Nil when nothing is to be said.
public func courseDownloadAnnouncement(from old: CourseDownloadState?, to new: CourseDownloadState?) -> String? {
    guard let new = new else { return nil }
    if let old = old, courseDownloadStep(old) == courseDownloadStep(new) { return nil }
    return new.label
}

/// A state without its counts.
private func courseDownloadStep(_ state: CourseDownloadState) -> String {
    switch state {
    case .complete: return "complete"
    case .queued, .downloading: return "downloading"
    case let .waiting(offline): return offline ? "waiting-offline" : "waiting-retry"
    case .failed: return "failed"
    case .cancelled: return "cancelled"
    case let .awaitingApproval(course): return "approval-\(course.code)-\(course.version)"
    }
}

/// The banner's "Download": the Learn tab asks again about the update, with its size (Android `reviewUpdate`).
public enum CourseUpdateReview {
    public static let notification = Notification.Name("qamooscheh.courseUpdateReview")

    public static func request() {
        NotificationCenter.default.post(name: notification, object: nil)
    }
}

/// The banner itself, from plain values.
public struct CourseDownloadBanner: View {
    private let state: CourseDownloadState
    private let palette: AppPalette?
    private let onAction: (CourseDownloadAction) -> Void

    @Environment(\.colorScheme) private var colorScheme

    public init(state: CourseDownloadState, palette: AppPalette? = nil, onAction: @escaping (CourseDownloadAction) -> Void = { _ in }) {
        self.state = state
        self.palette = palette
        self.onAction = onAction
    }

    public var body: some View {
        let p = palette ?? (colorScheme == .dark ? AppPalette.dark : AppPalette.light)
        VStack(spacing: 0) {
            HStack(spacing: Spacing.standard.s2) {
                Text(state.label)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(Color(argb: p.textMuted))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, Spacing.standard.s2)
                    .accessibilityAddTraits(.updatesFrequently)
                if let action = state.action {
                    Button(action: { onAction(action) }) {
                        Text(action.label)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(Color(argb: p.primary))
                            .padding(.horizontal, Spacing.standard.s2)
                            .frame(minHeight: 44)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, Spacing.standard.s3)
            switch CourseDownloadBannerProgress(state) {
            case .none:
                EmptyView()
            case .indeterminate:
                IndeterminateBar(color: Color(argb: p.primary), track: Color(argb: p.border))
                    .accessibilityLabel(state.label)
            case let .fraction(value):
                ProgressView(value: value)
                    .progressViewStyle(.linear)
                    .tint(Color(argb: p.primary))
                    .accessibilityLabel(state.label)
            }
        }
        .frame(maxWidth: .infinity)
        .background(Color(argb: p.surface))
        .accessibilityElement(children: .contain)
    }
}

/// A linear bar for a download whose total isn't known yet; still under Reduce Motion.
private struct IndeterminateBar: View {
    let color: Color
    let track: Color

    @State private var moving = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            ZStack(alignment: .leading) {
                Rectangle().fill(track)
                Rectangle()
                    .fill(color)
                    .frame(width: width * 0.3)
                    .offset(x: reduceMotion ? width * 0.35 : (moving ? width : -width * 0.3))
            }
            .clipped()
        }
        .frame(height: 4)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.linear(duration: 1.2).repeatForever(autoreverses: false)) { moving = true }
        }
    }
}

/// The banner for the active course, wired to the app's downloads. VoiceOver hears each change of state once.
struct CourseDownloadBannerSlot: View {
    @ObservedObject var shell: SignedInShell
    @ObservedObject var downloads: CourseDownloadCoordinator

    var body: some View {
        let status = courseDownloadBannerStatus(downloads.statuses, course: shell.course)
        // A stack, not a Group: it stays in the hierarchy with no banner, so the change that empties it is still heard.
        VStack(spacing: 0) {
            if let status = status {
                CourseDownloadBanner(state: status.state, onAction: { action in act(action, on: status.course) })
            }
        }
        .onChange(of: status?.state) { old, new in
            if let line = courseDownloadAnnouncement(from: old, to: new) {
                AccessibilityNotification.Announcement(line).post()
            }
        }
    }

    private func act(_ action: CourseDownloadAction, on course: CourseRef) {
        switch action {
        case .tryNow, .tryAgain:
            downloads.tryNow(course)
        case .download:
            CourseUpdateReview.request()
        }
    }
}

extension View {
    /// The tabs' course download banner above this tab's own screen; nothing without the app's downloads.
    func courseDownloadBanner(_ shell: SignedInShell) -> some View {
        safeAreaInset(edge: .top, spacing: 0) {
            if let downloads = shell.downloads {
                CourseDownloadBannerSlot(shell: shell, downloads: downloads)
            }
        }
    }
}

/// Gallery for snapshot tests: every banner state.
public struct CourseDownloadBannerShowcase: View {
    private let rtl: Bool

    @Environment(\.colorScheme) private var colorScheme

    public init(rtl: Bool = false) {
        self.rtl = rtl
    }

    public static let states: [CourseDownloadState] = [
        .queued,
        .downloading(done: 0, total: 0),
        .downloading(done: 12, total: 40),
        .waiting(offline: true),
        .waiting(offline: false),
        .failed,
        .cancelled,
        .awaitingApproval(CourseRef(code: "fa", version: 4, manifestSha256: "a")),
        .complete,
    ]

    public var body: some View {
        let p = colorScheme == .dark ? AppPalette.dark : AppPalette.light
        VStack(spacing: 12) {
            ForEach(Array(Self.states.enumerated()), id: \.offset) { _, state in
                CourseDownloadBanner(state: state)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color(argb: p.bg))
        .environment(\.layoutDirection, rtl ? .rightToLeft : .leftToRight)
    }
}
