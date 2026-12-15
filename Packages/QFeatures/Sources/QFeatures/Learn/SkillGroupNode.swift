import SwiftUI
import QDomain
import QDesign

/// A fork collapsed into one node (web SkillGroupNode, Android SkillGroupNode), with a count pill: a phone cannot show
/// several lesson titles legibly side by side. Its leaf is drawn by the road. Takes plain values; the caller supplies
/// the tap.
public struct SkillGroupNodeView: View {
    private let position: PathPosition
    private let size: CGFloat?
    private let theme: PathTheme
    private let palette: AppPalette?
    private let leafOpen: Bool
    private let onTap: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    public init(
        position: PathPosition,
        size: CGFloat? = nil,
        theme: PathTheme = .standard,
        palette: AppPalette? = nil,
        leafOpen: Bool = false,
        onTap: @escaping () -> Void = {}
    ) {
        self.position = position
        self.size = size
        self.theme = theme
        self.palette = palette
        self.leafOpen = leafOpen
        self.onTap = onTap
    }

    public var body: some View {
        let p = palette ?? (colorScheme == .dark ? AppPalette.dark : AppPalette.light)
        let count = position.skills.count
        SkillNodeView(
            title: "\(count) lessons",
            status: position.status,
            completed: allBranchesFinished(position),
            branch: false,
            accessibilityLabel: "\(count) lesson choices\(groupDoneNote(position)): \(position.skills.map { $0.title }.joined(separator: ", "))",
            size: size,
            theme: theme,
            palette: p,
            leafOpen: leafOpen,
            onTap: onTap,
            badge: {
                Text("\(count)")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundColor(Color(argb: p.primaryContrast))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 4)
                    .frame(minWidth: 18, minHeight: 18)
                    .background(Capsule().fill(Color(argb: p.primary)))
                    .offset(x: 12, y: -12)
            }
        )
    }
}
