import SwiftUI
import QDomain
import QDesign

/// A lesson on the road (Android SkillNode): the tap target and the title, on a plate over its parsley leaf. The leaf
/// itself is drawn by the road, in a layer under every node (see `SkillLeafView`), so its art can spill past the node
/// without covering a neighbour's tap target. Takes plain values; the caller supplies the tap.
public struct SkillNodeView<Badge: View>: View {
    private let title: String
    private let status: SkillStatus
    private let completed: Bool
    private let branch: Bool
    private let stowed: Bool
    private let leafOpen: Bool
    private let accessibilityText: String
    private let size: CGFloat?
    private let theme: PathTheme
    private let palette: AppPalette?
    private let onTap: () -> Void
    private let badge: Badge

    @Environment(\.colorScheme) private var colorScheme

    /// - Parameters:
    ///   - completed: a finished fork branch (blue) or, with `branch` false, a fully finished group (green): a check.
    ///   - branch: whether `completed` marks one finished alternate of a fork rather than a whole finished group.
    ///   - stowed: stowed and not yet passed: its leaf is grey (see `SkillLeafView`) but it is still open to tap.
    ///   - size: the node's width; the theme's `nodeSize` when nil. A phone's is smaller.
    ///   - leafOpen: whether the leaf under it is fully open, so the title sits on its palm (see `LeafLabel`).
    public init(
        title: String,
        status: SkillStatus,
        completed: Bool = false,
        branch: Bool = true,
        stowed: Bool = false,
        accessibilityLabel: String? = nil,
        size: CGFloat? = nil,
        theme: PathTheme = .standard,
        palette: AppPalette? = nil,
        leafOpen: Bool = false,
        onTap: @escaping () -> Void = {},
        @ViewBuilder badge: () -> Badge
    ) {
        self.title = title
        self.status = status
        self.completed = completed
        self.branch = branch
        self.stowed = stowed
        self.leafOpen = leafOpen
        self.accessibilityText = accessibilityLabel ?? title
        self.size = size
        self.theme = theme
        self.palette = palette
        self.onTap = onTap
        self.badge = badge()
    }

    public var body: some View {
        let p = palette ?? (colorScheme == .dark ? AppPalette.dark : AppPalette.light)
        // A stowed lesson reads from StowedNodeStyle only: a muted not-done title that stays tappable.
        let look = stowed ? StowedNodeStyle.placeholder : nil
        let muted = status == .locked || (look?.gray ?? false)
        let drawCompleted = (look?.showsDone ?? true) ? completed : false
        let tappable = look?.tappable ?? (status != .locked)
        let width = size ?? theme.nodeSize
        let titleColor: UInt32 = muted ? p.textMuted : (status == .current ? p.current : p.text)
        let check: UInt32? = drawCompleted ? (branch ? p.current : p.primary) : nil
        Button(action: onTap) {
            ZStack {
                LeafLabel(open: leafOpen, nodeHeight: skillNodeHeight(width)) {
                    TitlePlate(text: title, color: titleColor, check: check, palette: p, badge: badge)
                }
            }
            .frame(width: width, height: skillNodeHeight(width))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!tappable)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(accessibilityText), \(stowed ? "stowed" : nodeStatusWord(status: status, completed: completed))")
        .accessibilityAddTraits(.isButton)
    }
}

extension SkillNodeView where Badge == EmptyView {
    public init(
        title: String,
        status: SkillStatus,
        completed: Bool = false,
        branch: Bool = true,
        stowed: Bool = false,
        accessibilityLabel: String? = nil,
        size: CGFloat? = nil,
        theme: PathTheme = .standard,
        palette: AppPalette? = nil,
        leafOpen: Bool = false,
        onTap: @escaping () -> Void = {}
    ) {
        self.init(
            title: title, status: status, completed: completed, branch: branch, stowed: stowed,
            accessibilityLabel: accessibilityLabel, size: size, theme: theme, palette: palette, leafOpen: leafOpen, onTap: onTap,
            badge: { EmptyView() }
        )
    }
}

/// How far above the node's centre a label sits on an open leaf, as a share of the node's height: on the leaf's palm.
let leafLabelRaise: CGFloat = 0.2

/// Places what is written on a leaf (today a `TitlePlate`; any content will do, such as an image) over the node's
/// centre, where the closed bud is. Once the leaf has finished opening (`open`) it moves up onto the open leaf's palm. A
/// leaf already open when this is first shown starts there. Only the label moves: the node's tap target stays put.
struct LeafLabel<Content: View>: View {
    let open: Bool
    let nodeHeight: CGFloat
    let content: Content

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(open: Bool, nodeHeight: CGFloat, @ViewBuilder content: () -> Content) {
        self.open = open
        self.nodeHeight = nodeHeight
        self.content = content()
    }

    var body: some View {
        // Android's tween(600) eases with FastOutSlowIn; reduce motion snaps.
        let animation: Animation? = reduceMotion ? nil : .timingCurve(0.4, 0, 0.2, 1, duration: 0.6)
        content
            .animation(animation) { label in
                label.offset(y: -leafLabelOffset(open: open, nodeHeight: nodeHeight))
            }
    }
}

/// How far up a leaf's label sits: on the open leaf's palm, or over the node's centre while the leaf is not open.
func leafLabelOffset(open: Bool, nodeHeight: CGFloat) -> CGFloat {
    open ? nodeHeight * leafLabelRaise : 0
}

/// A node's title on a plate, so it stays legible over a leaf. Its width is at most what the node proposes. `check`
/// draws a done mark in that colour on its bottom corner; `badge` sits over its top corner. `subtitle` is a smaller,
/// muted line under the title.
struct TitlePlate<Badge: View>: View {
    let text: String
    let color: UInt32
    let check: UInt32?
    let palette: AppPalette
    let badge: Badge
    var subtitle: String? = nil

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Radii.standard.md)
        VStack(spacing: 0) {
            Text(text)
                .font(.system(size: 12, weight: .semibold))
                .lineSpacing(2)
                .foregroundColor(Color(argb: color))
                .multilineTextAlignment(.center)
                .lineLimit(3)
                .truncationMode(.tail)
            if let subtitle = subtitle {
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundColor(Color(argb: palette.textMuted))
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .truncationMode(.tail)
            }
        }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .background(shape.fill(Color(argb: palette.surface).opacity(0.94)))
            .overlay(shape.strokeBorder(Color(argb: palette.border), lineWidth: 1))
            .overlay(alignment: .topTrailing) { badge }
            .overlay(alignment: .bottomTrailing) {
                if let check = check {
                    Text("\u{2713}")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(Color(argb: palette.primaryContrast))
                        .frame(width: 18, height: 18)
                        .background(Circle().fill(Color(argb: check)))
                        .offset(x: 8, y: 8)
                }
            }
    }
}

extension TitlePlate where Badge == EmptyView {
    init(text: String, color: UInt32, check: UInt32?, palette: AppPalette, subtitle: String? = nil) {
        self.init(text: text, color: color, check: check, palette: palette, badge: EmptyView(), subtitle: subtitle)
    }
}

/// How much the closed bud is enlarged: at the open leaf's scale the title plate would cover it whole.
let leafBudScale: CGFloat = 2.3

/// The leaf of the node centred on (`centreX`, `centreY`), `height` tall when open, in its parent's top-leading
/// coordinates. The art is centred on the node in both poses: the closed bud sits high in its artboard and the open leaf
/// hangs below it, so opening slides the one to the other while the bud's enlargement eases off.
struct SkillLeafView: View {
    let pose: LeafPose
    let height: CGFloat
    let centreX: CGFloat
    let centreY: CGFloat
    var stowed: Bool = false
    var kind: LeafKind = .parsle

    @Environment(\.parsleyArt) private var art
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let unit = height / kind.height
        let closedness: CGFloat = pose == .closed ? 1 : 0
        // Android's tween(900) eases with FastOutSlowIn.
        let animation: Animation? = reduceMotion ? nil : .timingCurve(0.4, 0, 0.2, 1, duration: 0.9)
        art.leaf(pose: pose, kind: kind)
            .frame(width: unit * LeafArtboard.size, height: unit * LeafArtboard.size)
            .saturation(stowed ? 0 : 1)
            .compositingGroup()
            .opacity(stowed ? 0.6 : 1)
            .animation(animation) { content in
                content.modifier(LeafFocus(closedness: closedness, unit: unit, centreX: centreX, centreY: centreY, kind: kind))
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// Places the leaf art for how closed it is (0 open, 1 closed): scaled about the part that sits on the node's centre, so
/// it stays there.
struct LeafFocus: ViewModifier, Animatable {
    var closedness: CGFloat
    let unit: CGFloat
    let centreX: CGFloat
    let centreY: CGFloat
    var kind: LeafKind = .parsle

    var animatableData: CGFloat {
        get { closedness }
        set { closedness = newValue }
    }

    /// The artboard y that sits on the node's centre.
    static func focus(_ closedness: CGFloat, kind: LeafKind = .parsle) -> CGFloat {
        kind.leafCentreY + (LeafArtboard.budCentreY - kind.leafCentreY) * closedness
    }

    static func scale(_ closedness: CGFloat) -> CGFloat {
        1 + (leafBudScale - 1) * closedness
    }

    func body(content: Content) -> some View {
        let focus = Self.focus(closedness, kind: kind)
        content
            .scaleEffect(
                Self.scale(closedness),
                anchor: UnitPoint(x: LeafArtboard.stemX / LeafArtboard.size, y: focus / LeafArtboard.size)
            )
            .offset(x: centreX - unit * LeafArtboard.stemX, y: centreY - unit * focus)
    }
}
