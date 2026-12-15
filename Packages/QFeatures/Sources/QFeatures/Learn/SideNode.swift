import SwiftUI
import QDomain
import QDesign

/// A story or listening lesson off the road (Android StoryNode): its title over a leaf, like a lesson's, with a check
/// once done. The leaf is drawn by the road (see `SkillLeafView`). Takes plain values; the caller supplies the tap. A
/// locked node is not tappable.
public struct SideNodeView: View {
    private let skill: PathSkill
    private let locked: Bool
    private let size: CGFloat?
    private let theme: PathTheme
    private let palette: AppPalette?
    private let leafOpen: Bool
    private let onTap: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    /// - Parameters:
    ///   - size: the node's width; the theme's `sideNodeSize` when nil. A phone's is smaller.
    ///   - leafOpen: whether the leaf under it is fully open, so the title sits on its palm (see `LeafLabel`).
    public init(
        skill: PathSkill,
        locked: Bool,
        size: CGFloat? = nil,
        theme: PathTheme = .standard,
        palette: AppPalette? = nil,
        leafOpen: Bool = false,
        onTap: @escaping () -> Void = {}
    ) {
        self.skill = skill
        self.locked = locked
        self.size = size
        self.theme = theme
        self.palette = palette
        self.leafOpen = leafOpen
        self.onTap = onTap
    }

    public var body: some View {
        let p = palette ?? (colorScheme == .dark ? AppPalette.dark : AppPalette.light)
        let width = size ?? theme.sideNodeSize
        let color: UInt32 = locked ? p.textMuted : (skill.completed ? p.text : p.current)
        Button(action: onTap) {
            ZStack {
                LeafLabel(open: leafOpen, nodeHeight: skillNodeHeight(width)) {
                    TitlePlate(text: skill.title, color: color, check: skill.completed ? p.primary : nil, palette: p)
                }
            }
            .frame(width: width, height: skillNodeHeight(width))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(locked)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(sideNodeLabel(skill, locked: locked))
        .accessibilityAddTraits(.isButton)
    }
}
