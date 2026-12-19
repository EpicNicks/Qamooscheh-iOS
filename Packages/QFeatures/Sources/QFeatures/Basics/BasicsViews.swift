import SwiftUI
import QModel
import QDomain
import QDesign
import QData

// Journey Basics beside the Journey (web PathPage's entrance and BasicsPage, Android BasicsEntrance, BasicsScreen and
// BasicsOfferDialog).

private func basicsPalette(_ scheme: ColorScheme) -> AppPalette {
    scheme == .dark ? AppPalette.dark : AppPalette.light
}

// MARK: The way in

/// What the Journey needs to draw the way into Journey Basics.
public struct PathBasicsEntrance {
    var hint: String
    /// Goes up when the Journey should return to its top: Basics lies beside its start.
    var topRequest: Int
    var onOpen: () -> Void

    public init(hint: String, topRequest: Int = 0, onOpen: @escaping () -> Void = {}) {
        self.hint = hint
        self.topRequest = topRequest
        self.onOpen = onOpen
    }
}

/// Above the leaf, room for its stem; below it, a stretch of vine before the first lesson.
private let entranceLeafTop: CGFloat = 24
private let entranceVineBelowLeaf: CGFloat = 20

/// The way into Journey Basics: an open baby leaf at the very start of the Journey, over the first lesson, where the
/// vine forks (Android BasicsEntrance, #192 and #194). One arm runs off the left of the screen, where the Basics lie,
/// and the other down to the first lesson. `offscreen` is how far this column's edge is from the screen's.
struct BasicsEntranceView: View {
    let entrance: PathBasicsEntrance
    let road: UnitRoad
    let theme: PathTheme
    let compact: Bool
    let offscreen: CGFloat
    let palette: AppPalette

    private var size: CGFloat { theme.nodeSizeFor(compact: compact) }
    private var leafHeight: CGFloat { skillNodeHeight(size) }
    private var height: CGFloat { entranceLeafTop + leafHeight + entranceVineBelowLeaf }
    private var leafY: CGFloat { entranceLeafTop + leafHeight / 2 }

    var body: some View {
        GeometryReader { proxy in
            let turn = turnX(width: proxy.size.width)
            ZStack(alignment: .topLeading) {
                // Both arms start under the middle of the leaf, so it sits where they part.
                ForEach(vines(turn: turn)) { VineView(vine: $0) }
                // The simplified leaf: a section of short lessons, not a Parsle.
                SkillLeafView(pose: .open, height: leafHeight, centreX: turn, centreY: leafY, kind: .basics)
                button.offset(x: turn - size / 2, y: entranceLeafTop)
            }
            .frame(width: proxy.size.width, height: height, alignment: .topLeading)
            .environment(\.layoutDirection, .leftToRight)
        }
        .frame(height: height)
    }

    /// Over the first lesson, clamped like the road's nodes so the two line up on a narrow phone too.
    private func turnX(width: CGFloat) -> CGFloat {
        let logicalX = road.layout.nodes.first?.x ?? road.config.logicalWidth / 2
        let centre = width * CGFloat(logicalX / road.config.logicalWidth)
        return min(max(centre - size / 2, 0), max(width - size, 0)) + size / 2
    }

    private func vines(turn: CGFloat) -> [PlacedVine] {
        let firstTop = road.layout.nodes.first.map { CGFloat($0.y) - leafHeight / 2 } ?? 0
        return [
            PlacedVine(id: "basics:side", pose: .grown, shape: .side(fromX: turn, toX: -offscreen - 8, y: leafY)),
            PlacedVine(id: "basics:down", pose: .grown, shape: .down(
                x: turn, y: leafY, length: max(0, height - leafY + firstTop + vineEndTuck), endOffsetX: 0)),
        ]
    }

    private var button: some View {
        Button(action: entrance.onOpen) {
            // On the middle of the leaf, its widest part.
            TitlePlate(
                text: "Journey Basics", color: palette.text, check: entrance.hint == basicsAllDone ? palette.primary : nil,
                palette: palette, subtitle: entrance.hint)
                .frame(maxWidth: size)
                .frame(width: size, height: leafHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
    }
}

// MARK: The list

struct BasicsListActions {
    var onBack: () -> Void = {}
    var onOpenLesson: (String) -> Void = { _ in }
    var onSkip: (String) -> Void = { _ in }
    var onOpenLetters: () -> Void = {}
    var onOpenDrawing: (String) -> Void = { _ in }
}

/// Every lesson in order, none of them locked and each one skippable on the spot, grown as a vine of baby leaves.
struct BasicsListView: View {
    /// The glossary's letters page, offered to a learner in a hurry.
    static let lettersPage = "abjad"

    let state: BasicsState
    var glossary: Glossary = loadGlossary()
    var actions = BasicsListActions()
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let p = basicsPalette(colorScheme)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Spacing.standard.s2) {
                // On the right, since that is where the Journey lies from here.
                Button(action: actions.onBack) {
                    Text("Back to the Journey →")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundColor(Color(argb: p.primary))
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .frame(maxWidth: .infinity, alignment: .trailing)
                Text("Short lessons on how the script works. Skip anything you already know.")
                    .font(.system(size: 16))
                    .foregroundColor(Color(argb: p.textMuted))
                    .fixedSize(horizontal: false, vertical: true)
                content(p)
            }
            .padding(Spacing.standard.s3)
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
        }
        .background(Color(argb: p.bg).ignoresSafeArea())
    }

    @ViewBuilder
    private func content(_ p: AppPalette) -> some View {
        switch state {
        case .loading:
            ProgressView("Loading Journey Basics…").frame(maxWidth: .infinity).padding(Spacing.standard.s4)
        case .none:
            message("This course has no Journey Basics.", p)
        case .failed:
            message("Couldn't load Journey Basics.", p)
        case .ready(let content, let statuses):
            if basicsGlossaryPage(glossary, courseCode: content.course.code, ref: Self.lettersPage) != nil {
                Button(action: actions.onOpenLetters) {
                    Text("In a hurry? See all the letters in the glossary")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(Color(argb: p.primary))
                        .multilineTextAlignment(.leading)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            BasicsRoadView(lessons: content.lessons, statuses: statuses, palette: p, actions: actions)
        }
    }

    private func message(_ text: String, _ p: AppPalette) -> some View {
        Text(text).font(.system(size: 16, weight: .semibold)).foregroundColor(Color(argb: p.danger))
    }
}

/// The widest a lesson's leaf gets; a narrow phone's is smaller. A drawing's is this share of it.
private let basicsMaxLessonWidth: CGFloat = 120
private let basicsDrawingScale: CGFloat = 0.8

/// From one lesson's centre to the next, as a share of the lesson's width: room in between for a drawing.
private let basicsPitch: CGFloat = 1.25

/// Between a lesson's leaf and a drawing's beside the vine.
private let basicsDrawingGap: CGFloat = 8

/// How far above its centre the open baby leaf of node width `width` begins. Its leaf is scaled for a node's height,
/// as on the Journey, though it fills less of it.
private func basicsLeafTop(_ width: CGFloat) -> CGFloat {
    skillNodeHeight(width) * (LeafKind.basics.leafCentreY - LeafKind.basics.leafTopY) / LeafKind.basics.height
}

/// Where Journey Basics' leaves and vines go at a real width (Android BasicsRoad), kept apart from the views.
struct BasicsRoadPlacement {
    /// A drawing, in the gap below the lesson it hangs off.
    struct Drawing: Equatable {
        let drawing: BasicsDrawing
        let lessonIndex: Int
        let left: Bool
    }

    let lessons: [BasicsLesson]
    let width: CGFloat

    var lessonWidth: CGFloat { min(basicsMaxLessonWidth, width * 0.36) }
    var drawingWidth: CGFloat { lessonWidth * basicsDrawingScale }
    var pitch: CGFloat { lessonWidth * basicsPitch }
    var centre: CGFloat { width / 2 }

    /// Drawings on alternating sides; a second drawing of one lesson goes on the other side, level with the first.
    var drawings: [Drawing] {
        var result: [Drawing] = []
        var left = true
        for (index, lesson) in lessons.enumerated() {
            for (j, drawing) in lesson.drawings.enumerated() {
                result.append(Drawing(drawing: drawing, lessonIndex: index, left: j % 2 == 0 ? left : !left))
            }
            if !lesson.drawings.isEmpty { left.toggle() }
        }
        return result
    }

    var height: CGFloat {
        pitch * CGFloat(lessons.count) + ((lessons.last?.drawings.isEmpty ?? true) ? 0 : pitch / 2)
    }

    func lessonY(_ index: Int) -> CGFloat { pitch / 2 + pitch * CGFloat(index) }

    /// Clear of the lesson's leaf, and kept on screen.
    func drawingX(_ placed: Drawing) -> CGFloat {
        let offset = min((lessonWidth + drawingWidth) / 2 + basicsDrawingGap, centre - drawingWidth / 2)
        return placed.left ? centre - offset : centre + offset
    }

    func drawingY(_ placed: Drawing) -> CGFloat { lessonY(placed.lessonIndex) + pitch / 2 }

    /// Each lesson to the next straight down, and to each of its drawings diagonally, ending under the leaf's stem.
    var vines: [PlacedVine] {
        var result: [PlacedVine] = []
        for index in lessons.indices.dropLast() {
            let top = lessonY(index + 1) - basicsLeafTop(lessonWidth) + vineEndTuck
            result.append(PlacedVine(
                id: "basics:\(lessons[index].key)", pose: .grown,
                shape: .down(x: centre, y: lessonY(index), length: top - lessonY(index), endOffsetX: 0)))
        }
        for placed in drawings {
            let y = lessonY(placed.lessonIndex)
            let top = drawingY(placed) - basicsLeafTop(drawingWidth) + vineEndTuck
            result.append(PlacedVine(
                id: "basics:\(placed.drawing.key)", pose: .grown,
                shape: .down(x: centre, y: y, length: top - y, endOffsetX: drawingX(placed) - centre)))
        }
        return result
    }
}

/// Journey Basics as a vine of baby leaves, grown the way the Journey is: the lessons in order straight down, each joined
/// to the next. A lesson's drawings hang off it in the gap below it, on alternating sides, reached by a vine that runs
/// down to them diagonally. Nothing is locked, so every leaf is open and every vine grown. A lesson not yet done or
/// skipped has a Skip button beside it.
private struct BasicsRoadView: View {
    let lessons: [BasicsLesson]
    let statuses: [String: BasicsStatus]
    let palette: AppPalette
    let actions: BasicsListActions

    @State private var width: CGFloat = 0

    var body: some View {
        let placement = BasicsRoadPlacement(lessons: lessons, width: width)
        let next = nextBasicsLesson(lessons, statuses: statuses)?.key
        ZStack(alignment: .topLeading) {
            if width > 0 {
                // Art first, under every tap target: vines, then leaves over their ends.
                ForEach(placement.vines) { VineView(vine: $0) }
                ForEach(Array(lessons.enumerated()), id: \.element.key) { index, _ in
                    SkillLeafView(
                        pose: .open, height: skillNodeHeight(placement.lessonWidth), centreX: placement.centre,
                        centreY: placement.lessonY(index), kind: .basics)
                }
                ForEach(placement.drawings, id: \.drawing.key) { placed in
                    SkillLeafView(
                        pose: .open, height: skillNodeHeight(placement.drawingWidth), centreX: placement.drawingX(placed),
                        centreY: placement.drawingY(placed), kind: .basics)
                }
                ForEach(Array(lessons.enumerated()), id: \.element.key) { index, lesson in
                    lessonNode(lesson, upNext: next == lesson.key, y: placement.lessonY(index), placement: placement)
                }
                ForEach(placement.drawings, id: \.drawing.key) { placed in
                    drawingNode(placed, placement: placement)
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: placement.height, maxHeight: placement.height, alignment: .topLeading)
        .background(GeometryReader { proxy in
            Color.clear
                .onAppear { width = proxy.size.width }
                .onChange(of: proxy.size.width) { _, new in width = new }
        })
        .environment(\.layoutDirection, .leftToRight)
    }

    @ViewBuilder
    private func lessonNode(_ lesson: BasicsLesson, upNext: Bool, y: CGFloat, placement: BasicsRoadPlacement) -> some View {
        let status = statuses[lesson.key]
        let size = placement.lessonWidth
        let leafHeight = basicsLeafTop(size) * 2
        let label: String? = status == .completed ? "Done" : status == .skipped ? "Skipped" : upNext ? "Up next" : nil
        Button(action: { actions.onOpenLesson(lesson.key) }) {
            TitlePlate(
                text: lesson.title,
                color: upNext ? palette.current : status == .skipped ? palette.textMuted : palette.text,
                check: status == .completed ? palette.primary : nil, palette: palette, subtitle: label)
                .frame(maxWidth: size)
                .frame(width: size, height: leafHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .offset(x: placement.centre - size / 2, y: y - leafHeight / 2)
        if status == nil {
            // Level with the leaf, where no drawing hangs: those are in the gaps between lessons.
            Button(action: { actions.onSkip(lesson.key) }) {
                Text("Skip")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(Color(argb: palette.textMuted))
                    .frame(minWidth: 44, minHeight: 44)
                    .padding(.horizontal, 8)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Skip \(lesson.title)")
            .offset(x: placement.centre + size / 2, y: y - 22)
        }
    }

    private func drawingNode(_ placed: BasicsRoadPlacement.Drawing, placement: BasicsRoadPlacement) -> some View {
        let done = statuses[placed.drawing.key] == .completed
        let size = placement.drawingWidth
        let leafHeight = basicsLeafTop(size) * 2
        // Nothing asks for a drawing, so it has no number and nothing to skip.
        return Button(action: { actions.onOpenDrawing(placed.drawing.key) }) {
            TitlePlate(
                text: placed.drawing.title, color: palette.text, check: done ? palette.primary : nil, palette: palette,
                subtitle: done ? nil : "Optional")
                .frame(maxWidth: size)
                .frame(width: size, height: leafHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .offset(x: placement.drawingX(placed) - size / 2, y: placement.drawingY(placed) - leafHeight / 2)
    }
}

// MARK: The offer

enum BasicsOfferCopy {
    static let title = "Go over the basics first?"
    static let body = "Journey Basics has short lessons on the letters and how the script works. This Parsle will still be here after."
    static let dontAskAgain = "Don't ask again"
    static let yes = "Yes, show me"
    static let no = "No thanks"
}

/// Asked when a first-unit Parsle is quit partway. Tapping outside is a no; the tick counts with either answer.
struct BasicsOfferDialog: View {
    let onYes: (_ dontAskAgain: Bool) -> Void
    let onNo: (_ dontAskAgain: Bool) -> Void
    @State private var dontAskAgain = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let p = basicsPalette(colorScheme)
        ZStack {
            Color.black.opacity(0.4)
                .ignoresSafeArea()
                .onTapGesture { onNo(dontAskAgain) }
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Spacing.standard.s3) {
                Text(BasicsOfferCopy.title)
                    .font(.system(size: 20, weight: .bold))
                    .foregroundColor(Color(argb: p.text))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Text(BasicsOfferCopy.body)
                    .font(.system(size: 16))
                    .foregroundColor(Color(argb: p.text))
                    .fixedSize(horizontal: false, vertical: true)
                Button(action: { dontAskAgain.toggle() }) {
                    HStack(spacing: Spacing.standard.s2) {
                        Image(systemName: dontAskAgain ? "checkmark.square.fill" : "square")
                            .font(.system(size: 22))
                            .foregroundColor(Color(argb: dontAskAgain ? p.primary : p.textMuted))
                        Text(BasicsOfferCopy.dontAskAgain)
                            .font(.system(size: 16))
                            .foregroundColor(Color(argb: p.text))
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(BasicsOfferCopy.dontAskAgain)
                .accessibilityAddTraits(dontAskAgain ? [.isButton, .isSelected] : .isButton)
                .accessibilityAction { dontAskAgain.toggle() }
                PathPopupButton(text: BasicsOfferCopy.yes, kind: .primary, palette: p, action: { onYes(dontAskAgain) })
                PathPopupButton(text: BasicsOfferCopy.no, kind: .secondary, palette: p, action: { onNo(dontAskAgain) })
            }
            .padding(Spacing.standard.s4)
            .frame(maxWidth: 400)
            .background(RoundedRectangle(cornerRadius: Radii.standard.lg, style: .continuous).fill(Color(argb: p.bg)))
            .overlay(RoundedRectangle(cornerRadius: Radii.standard.lg, style: .continuous).stroke(Color(argb: p.border)))
            .padding(Spacing.standard.s4)
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.isModal)
            .accessibilityAction(.escape) { onNo(dontAskAgain) }
        }
    }
}
