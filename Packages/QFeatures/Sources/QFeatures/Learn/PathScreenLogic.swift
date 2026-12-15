import Foundation
import QData
import QModel
import QDomain

// SwiftUI-free rules for the Path screen (Android PathScreen.kt + PathViewModel.kt's PathContent half).

/// Which of the screen's four bodies shows.
public enum PathScreenPhase: Equatable, Sendable {
    case loading
    /// A first download: nothing of the course is on the device, so there is no road to show yet.
    case downloading(CourseDownloadState)
    case failed
    case ready
}

/// Android PathScreen's `when`: no course is still "loading"; an unfinished download comes before a read
/// failure or the road; then the read result.
public func pathScreenPhase(status: PathLoadStatus, download: CourseDownloadState?) -> PathScreenPhase {
    if status == .noCourse { return .loading }
    if let download = download { return .downloading(download) }
    switch status {
    case .noCourse, .loading: return .loading
    case .failed: return .failed
    case .ready: return .ready
    }
}

/// The button the path's download status offers (Android `DownloadingCourse`).
public enum PathDownloadAction: Equatable, Sendable {
    /// A download waiting for a connection or a retry starts at once.
    case tryNow
    /// A failed download starts over.
    case tryAgain
    /// A cancelled download: there is nothing to use without it, so it can be asked for again at once.
    case downloadNow

    public var label: String {
        switch self {
        case .tryNow: return CourseDownloadAction.tryNow.label
        case .tryAgain: return CourseDownloadAction.tryAgain.label
        case .downloadNow: return PathScreenCopy.downloadNow
        }
    }
}

/// What the path shows in place of the road while a first download runs (Android `DownloadingCourse`): the state in
/// plain words and its button. The count and the progress bar are the tabs' banner's.
public struct PathDownloadStatus: Equatable, Sendable {
    public var text: String
    /// Shown as an error, not beside a spinner.
    public var isError: Bool
    public var action: PathDownloadAction?

    public init(text: String, isError: Bool = false, action: PathDownloadAction? = nil) {
        self.text = text
        self.isError = isError
        self.action = action
    }

    public init(_ state: CourseDownloadState) {
        switch state {
        case .failed:
            self.init(text: state.label, isError: true, action: .tryAgain)
        case .waiting:
            self.init(text: state.label, action: .tryNow)
        case .cancelled:
            self.init(text: PathScreenCopy.downloadCancelled, action: .downloadNow)
        case .downloading:
            self.init(text: CourseDownloadState.queued.label)
        case .complete, .queued, .awaitingApproval:
            self.init(text: state.label)
        }
    }
}

public enum PathScreenCopy {
    public static let loading = "Loading your course\u{2026}"
    public static let readFailed = "Couldn't read this course from the device."
    public static let downloadCancelled = "Download cancelled."
    public static let downloadNow = "Download now"
    public static let jumpToCurrent = "Jump to current lesson"

    public static func reviewUnitVocabulary(_ title: String) -> String {
        "Review vocabulary: \(title)"
    }
}

/// What a lesson's primary button does.
public enum PathPrimaryAction: Equatable, Sendable {
    case retryStowed
    case startLesson
    /// A fork alternate passed over: a first attempt, graded like any lesson (Android `firstAttempt`).
    case firstAttempt
    case practice
}

/// A stowed lesson is behind the cursor but not passed: practising it would count for nothing. A passed-over fork
/// alternate was never completed, so it's a first attempt, not practice (Android skillActions). `siblings` are every
/// alternate at the skill's position, itself included.
public func pathPrimaryAction(_ skill: PathSkill, siblings: [PathSkill] = []) -> PathPrimaryAction {
    if skill.stowed { return .retryStowed }
    if skill.status == .current { return .startLesson }
    if isPassedOverAlternate(skill, siblings: siblings) { return .firstAttempt }
    return .practice
}

/// A fork alternate the learner skipped past (Android `isPassedOverAlternate`): never completed itself, but a sibling at
/// its position was, which is what moved the cursor on.
public func isPassedOverAlternate(_ skill: PathSkill, siblings: [PathSkill]) -> Bool {
    return skill.status != .current && !skill.completed
        && siblings.contains { $0.skillKey != skill.skillKey && $0.completed }
}

/// Every alternate at a standard lesson's position, itself included; empty for a side lesson or an unknown key.
public func pathSiblings(of skill: PathSkill, in units: [PathUnit]) -> [PathSkill] {
    for unit in units where unit.unitKey == skill.unitKey {
        for position in unit.standardPositions where position.skills.contains(where: { $0.skillKey == skill.skillKey }) {
            return position.skills
        }
    }
    return []
}

/// What tapping a side lesson (story, listening) does: nothing while locked, local practice once it is done (nothing is
/// submitted), else the lesson itself. Side lessons never offer a Stow, skip or Deep Dive, so there is no popover.
public func pathSideTapAction(_ skill: PathSkill, locked: Bool) -> PathPrimaryAction? {
    if locked { return nil }
    return skill.completed ? .practice : .startLesson
}

/// The widest the road's column grows; wider screens keep a phone-like column.
public let pathColumnMaxWidth: Double = 560

/// Compact layout (collapsed forks, tighter rows) below the theme's breakpoint.
public func pathIsCompact(width: Double) -> Bool {
    width < Double(PathTheme.compactBreakpoint)
}

/// A lesson of the loaded course by key, standard positions first.
public func pathSkill(key: String, in units: [PathUnit]) -> PathSkill? {
    for unit in units {
        for position in unit.standardPositions {
            if let skill = position.skills.first(where: { $0.skillKey == key }) { return skill }
        }
        if let skill = unit.otherSkills.first(where: { $0.skillKey == key }) { return skill }
    }
    return nil
}

/// Whether every position of the unit is behind the cursor. A deferred unit still reads as complete here;
/// the badge swaps the check for the Stow icon.
public func pathUnitComplete(_ unit: PathUnit) -> Bool {
    !unit.standardPositions.isEmpty && unit.standardPositions.allSatisfy { $0.status == .unlocked }
}

/// Where the screen scrolls to: the unit whose road holds the current node, and that node's y in the road.
public struct CurrentRoadTarget: Equatable, Sendable {
    public var unitIndex: Int
    public var nodeY: Double

    public init(unitIndex: Int, nodeY: Double) {
        self.unitIndex = unitIndex
        self.nodeY = nodeY
    }
}

public func currentRoadTarget(_ roads: [UnitRoad]) -> CurrentRoadTarget? {
    for (index, road) in roads.enumerated() {
        if let y = road.currentNodeY { return CurrentRoadTarget(unitIndex: index, nodeY: y) }
    }
    return nil
}

/// The screen opens on the current lesson once per course content: a new key scrolls again (Android
/// LaunchedEffect keys: the first unit and the unit count).
public func pathScrollKey(course: CourseRef?, units: [PathUnit]) -> String {
    "\(course?.code ?? "")/\(course?.version ?? 0)/\(units.first?.unitKey ?? "")/\(units.count)"
}

/// The anchor (0...1, top to bottom) that `scrollTo` needs so the node sits mid-viewport. A road's point at
/// fraction `a` of its height lands on the viewport's point at fraction `a`; solving
/// `roadTop + a*roadHeight = a*viewport` for `roadTop = viewport/2 - nodeY` gives the fraction below,
/// clamped where the node cannot be centred.
public func pathScrollAnchorFraction(viewportHeight: Double, roadHeight: Double, nodeY: Double) -> Double {
    let spread = viewportHeight - roadHeight
    if abs(spread) < 1 { return 0.5 }
    let fraction = (viewportHeight / 2 - nodeY) / spread
    return min(max(fraction, 0), 1)
}

/// Where the current road sits in the scroll view, from its frame in the viewport's space. A road that is
/// not on screen points the way it is, as Android does for an item that is not laid out.
public func currentRoadScroll(roadMinY: Double, roadHeight: Double, nodeY: Double, viewportHeight: Double, roadOnScreen: Bool) -> CurrentRoadScroll {
    if roadOnScreen {
        return .visible(nodeCentre: roadMinY + nodeY, viewportStart: 0, viewportEnd: viewportHeight)
    }
    let middle = roadMinY + roadHeight / 2
    return middle < viewportHeight / 2 ? .offscreenAbove : .offscreenBelow
}

/// The reminder shows only when it is due and enabled, never over the Stow dialogs, and only once the path
/// it lists is drawn.
public func stowReminderPresented(isShown: Bool, flowOpen: Bool, phase: PathScreenPhase, hasGroups: Bool) -> Bool {
    isShown && !flowOpen && phase == .ready && hasGroups
}
