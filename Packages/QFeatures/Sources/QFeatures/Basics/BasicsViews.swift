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

private let entranceHeight: CGFloat = 96
private let entranceVineY: CGFloat = 44

/// A side node at the very start of the Journey, on a vine that runs off the left of the screen, where the Basics lie,
/// and down to the first lesson. `offscreen` is how far this column's edge is from the screen's.
struct BasicsEntranceView: View {
    let entrance: PathBasicsEntrance
    let road: UnitRoad
    let theme: PathTheme
    let compact: Bool
    let offscreen: CGFloat
    let palette: AppPalette

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .topLeading) {
                ForEach(vines(width: proxy.size.width)) { VineView(vine: $0) }
                button.offset(x: Spacing.standard.s3, y: entranceVineY - 34)
            }
            .frame(width: proxy.size.width, height: entranceHeight, alignment: .topLeading)
            .environment(\.layoutDirection, .leftToRight)
        }
        .frame(height: entranceHeight)
    }

    private func vines(width: CGFloat) -> [PlacedVine] {
        let first = road.layout.nodes.first
        let turn = width * CGFloat((first?.x ?? road.config.logicalWidth / 2) / road.config.logicalWidth)
        let leafTop = first.map { CGFloat($0.y) - skillNodeHeight(theme.nodeSizeFor(compact: compact)) / 2 + vineEndTuck } ?? 0
        return [
            PlacedVine(id: "basics:side", pose: .grown, shape: .side(fromX: turn, toX: -offscreen - 8, y: entranceVineY)),
            PlacedVine(id: "basics:down", pose: .grown, shape: .down(
                x: turn, y: entranceVineY, length: max(0, entranceHeight - entranceVineY + leafTop), endOffsetX: 0)),
        ]
    }

    private var button: some View {
        let shape = RoundedRectangle(cornerRadius: Radii.standard.md, style: .continuous)
        return Button(action: entrance.onOpen) {
            HStack(spacing: Spacing.standard.s3) {
                Text("ا ب")
                    .font(ScriptFonts().font(.persian, size: 24, weight: .bold))
                    .foregroundColor(Color(argb: palette.primary))
                    .directionalText(rtl: true)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 0) {
                    Text("Journey Basics")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundColor(Color(argb: palette.text))
                    Text(entrance.hint)
                        .font(.system(size: 13))
                        .foregroundColor(Color(argb: palette.textMuted))
                }
            }
            .padding(.horizontal, Spacing.standard.s3)
            .padding(.vertical, Spacing.standard.s2)
            .frame(minHeight: 68)
            .background(shape.fill(Color(argb: palette.surface)))
            .overlay(shape.strokeBorder(Color(argb: palette.primary), lineWidth: 2))
            .contentShape(shape)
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

/// Every lesson in order, none of them locked and each one skippable on the spot.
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
            let next = nextBasicsLesson(content.lessons, statuses: statuses)?.key
            ForEach(Array(content.lessons.enumerated()), id: \.element.key) { index, lesson in
                BasicsRow(
                    number: index + 1, lesson: lesson, status: statuses[lesson.key], upNext: next == lesson.key, palette: p,
                    onOpen: { actions.onOpenLesson(lesson.key) }, onSkip: { actions.onSkip(lesson.key) })
                ForEach(lesson.drawings, id: \.key) { drawing in
                    BasicsDrawingRow(
                        title: drawing.title, done: statuses[drawing.key] == .completed, palette: p,
                        onOpen: { actions.onOpenDrawing(drawing.key) })
                }
            }
        }
    }

    private func message(_ text: String, _ p: AppPalette) -> some View {
        Text(text).font(.system(size: 16, weight: .semibold)).foregroundColor(Color(argb: p.danger))
    }
}

private struct BasicsRow: View {
    let number: Int
    let lesson: BasicsLesson
    let status: BasicsStatus?
    let upNext: Bool
    let palette: AppPalette
    let onOpen: () -> Void
    let onSkip: () -> Void

    private var label: String? {
        switch status {
        case .completed: return "Done"
        case .skipped: return "Skipped"
        case nil: return upNext ? "Up next" : nil
        }
    }

    var body: some View {
        let completed = status == .completed
        let shape = RoundedRectangle(cornerRadius: Radii.standard.md, style: .continuous)
        HStack(spacing: Spacing.standard.s2) {
            Text(completed ? "✓" : "\(number)")
                .font(.system(size: 13, weight: .bold))
                .foregroundColor(Color(argb: completed ? palette.primaryContrast : upNext ? palette.primary : palette.textMuted))
                .frame(width: 32, height: 32)
                .background(Circle().fill(Color(argb: completed ? palette.primary : palette.surface)))
                .overlay(Circle().strokeBorder(Color(argb: completed || upNext ? palette.primary : palette.border), lineWidth: 2))
                .accessibilityHidden(true)
            Button(action: onOpen) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(lesson.title)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(Color(argb: palette.text))
                        .multilineTextAlignment(.leading)
                    if let label = label {
                        Text(label)
                            .font(.system(size: 13))
                            .foregroundColor(Color(argb: upNext ? palette.primary : palette.textMuted))
                    }
                }
                .padding(.horizontal, Spacing.standard.s3)
                .padding(.vertical, Spacing.standard.s2)
                .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
                .background(shape.fill(Color(argb: palette.surface)))
                .overlay(shape.strokeBorder(Color(argb: upNext ? palette.primary : palette.border), lineWidth: upNext ? 2 : 1))
                .contentShape(shape)
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            if status == nil {
                Button(action: onSkip) {
                    Text("Skip")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(Color(argb: palette.textMuted))
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Skip \(lesson.title)")
            }
        }
    }
}

/// A drawing, hung off the lesson that teaches its letters. Nothing asks for it, so it has no number and nothing to skip.
private struct BasicsDrawingRow: View {
    let title: String
    let done: Bool
    let palette: AppPalette
    let onOpen: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Radii.standard.md, style: .continuous)
        let gap = Spacing.standard.s2
        HStack(spacing: gap) {
            // The branch it hangs on, from under the lesson above.
            GeometryReader { proxy in
                Path { path in
                    path.move(to: CGPoint(x: 1, y: -gap))
                    path.addLine(to: CGPoint(x: 1, y: proxy.size.height / 2))
                    path.addLine(to: CGPoint(x: proxy.size.width, y: proxy.size.height / 2))
                }
                .stroke(Color(argb: palette.border), lineWidth: 2)
            }
            .frame(width: 20)
            .accessibilityHidden(true)
            Button(action: onOpen) {
                HStack(spacing: gap) {
                    Text(title)
                        .font(.system(size: 16))
                        .foregroundColor(Color(argb: palette.text))
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(done ? "Done" : "Optional").font(.system(size: 13)).foregroundColor(Color(argb: palette.textMuted))
                }
                .padding(.horizontal, Spacing.standard.s3)
                .padding(.vertical, gap)
                .frame(maxWidth: .infinity, minHeight: 48)
                .background(shape.fill(Color(argb: palette.surface)))
                .overlay(shape.strokeBorder(Color(argb: done ? palette.primary : palette.border), lineWidth: 1))
                .contentShape(shape)
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
        }
        .padding(.leading, 32 + gap)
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
