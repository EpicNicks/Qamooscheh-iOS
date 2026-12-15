import SwiftUI
import QDomain
import QDesign

/// Fixture data and a gallery of every road and node state, for snapshot tests and previews.
public enum PathRoadFixtures {
    private static func skill(_ key: String, _ title: String, status: SkillStatus, completed: Bool, position: Int) -> PathSkill {
        PathSkill(
            skillKey: key, title: title, category: .standard, arc: nil, unitKey: "u1",
            status: status, completed: completed, positionIndex: position
        )
    }

    /// done, a half-finished fork, the current lesson, then locked road ahead.
    public static func positions() -> [PathPosition] {
        return [
            PathPosition(positionIndex: 0, status: .unlocked, skills: [skill("a", "Greetings", status: .unlocked, completed: true, position: 0)]),
            PathPosition(positionIndex: 1, status: .unlocked, skills: [
                skill("b1", "Food", status: .unlocked, completed: true, position: 1),
                skill("b2", "Drinks", status: .unlocked, completed: false, position: 1),
            ]),
            PathPosition(positionIndex: 2, status: .current, skills: [skill("c", "Numbers and counting things", status: .current, completed: false, position: 2)]),
            PathPosition(positionIndex: 3, status: .locked, skills: [
                skill("d1", "Family", status: .locked, completed: false, position: 3),
                skill("d2", "Friends", status: .locked, completed: false, position: 3),
            ]),
            PathPosition(positionIndex: 4, status: .locked, skills: [skill("e", "Travel", status: .locked, completed: false, position: 4)]),
        ]
    }

    public static func road(compact: Bool) -> UnitRoad {
        return UnitRoad(positions: positions(), config: PathTheme.standard.layoutFor(compact: compact), collapseForks: compact)
    }
}

/// Every node state over its leaf, then the road. Used by the app's snapshot tests, with StaticParsleyArt.
public struct PathRoadShowcase: View {
    private let rtl: Bool

    @Environment(\.colorScheme) private var colorScheme

    public init(rtl: Bool = false) {
        self.rtl = rtl
    }

    public var body: some View {
        let p = colorScheme == .dark ? AppPalette.dark : AppPalette.light
        ScrollView {
            VStack(spacing: 24) {
                HStack(spacing: 16) {
                    leafed(reached: false) { SkillNodeView(title: "Locked", status: .locked) }
                    leafed(reached: true) { SkillNodeView(title: "Current", status: .current, leafOpen: true) }
                    leafed(reached: true) { SkillNodeView(title: "Done", status: .unlocked, leafOpen: true) }
                }
                HStack(spacing: 16) {
                    leafed(reached: true) { SkillNodeView(title: "Branch done", status: .unlocked, completed: true, leafOpen: true) }
                    leafed(reached: true, stowed: true) { SkillNodeView(title: "Stowed", status: .unlocked, completed: true, stowed: true, leafOpen: true) }
                }
                HStack(spacing: 24) {
                    leafed(reached: false) { SkillGroupNodeView(position: PathRoadFixtures.positions()[3]) }
                    leafed(reached: true) { SkillGroupNodeView(position: PathRoadFixtures.positions()[1], leafOpen: true) }
                }
                PlacementTestNodeView()
                SkillRoadView(road: PathRoadFixtures.road(compact: true))
            }
            .padding(16)
        }
        .background(Color(argb: p.bg))
        .environment(\.layoutDirection, rtl ? .rightToLeft : .leftToRight)
        .environment(\.parsleyArt, StaticParsleyArt())
    }

    /// A lone node of the theme's size over its leaf, as the road draws it.
    private func leafed<Node: View>(reached: Bool, stowed: Bool = false, @ViewBuilder node: () -> Node) -> some View {
        let width = PathTheme.standard.nodeSize
        let height = skillNodeHeight(width)
        return ZStack(alignment: .topLeading) {
            SkillLeafView(pose: reached ? .open : .closed, height: height, centreX: width / 2, centreY: height / 2, stowed: stowed)
            node()
        }
        .frame(width: width, height: height, alignment: .topLeading)
    }
}
