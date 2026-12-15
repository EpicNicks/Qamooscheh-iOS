import SwiftUI
import QDomain
import QDesign

/// Room around a vine inside its box, for its leaves and bends.
let vineMarginX: CGFloat = 24
let vineMarginY: CGFloat = 16

/// A vine starts under the middle of its leaf, which hides its first stretch, and ends just under the next leaf's stem.
let vineEndTuck: CGFloat = 6

/// One vine of the road, placed in the road's top-leading coordinates (already mirrored for right-to-left).
struct PlacedVine: Identifiable, Equatable {
    enum Shape: Equatable {
        /// From (`x`, `y`) running `length` down, ending `endOffsetX` to the side.
        case down(x: CGFloat, y: CGFloat, length: CGFloat, endOffsetX: CGFloat)
        /// From (`fromX`, `y`) level to `toX`.
        case side(fromX: CGFloat, toX: CGFloat, y: CGFloat)
    }

    let id: String
    let pose: VinePose
    let shape: Shape
}

/// One leaf of the road, centred on its node, in the road's top-leading coordinates.
struct PlacedLeaf: Identifiable, Equatable {
    let id: String
    let pose: LeafPose
    let height: CGFloat
    let centreX: CGFloat
    let centreY: CGFloat
    let stowed: Bool
}

/// Where a unit road's parsley goes at a real width (Android SkillRoad's placement), kept apart from the views so it is
/// tested on any host.
@MainActor
struct RoadParsleyPlacement {
    let road: UnitRoad
    let width: CGFloat
    let nodeSize: CGFloat
    let storySize: CGFloat
    let rtl: Bool
    /// The poses while a transition plays; nil draws every vine and leaf in its plain state.
    let poses: JourneyRevealModel?

    var nodeHeight: CGFloat { skillNodeHeight(nodeSize) }
    var storyHeight: CGFloat { skillNodeHeight(storySize) }

    func centreX(_ logicalX: Double) -> CGFloat {
        let scale = width / CGFloat(road.config.logicalWidth)
        return CGFloat(roadMirroredX(logicalX * Double(scale), width: Double(width), rtl: rtl))
    }

    /// Clamped against the real width, so a narrow phone cannot hang a node off the edge.
    func leftOf(_ logicalX: Double, size: CGFloat) -> CGFloat {
        min(max(centreX(logicalX) - size / 2, 0), max(width - size, 0))
    }

    func nodeCentreX(_ logicalX: Double, size: CGFloat) -> CGFloat {
        leftOf(logicalX, size: size) + size / 2
    }

    /// The top-left corner of the box of a node `size` wide centred on (`logicalX`, `y`), already mirrored: the road
    /// places it from the left in both directions, so where it lands never depends on its own width.
    func nodeOrigin(_ logicalX: Double, y: Double, size: CGFloat) -> CGPoint {
        CGPoint(x: leftOf(logicalX, size: size), y: CGFloat(y) - skillNodeHeight(size) / 2)
    }

    private func startX(_ vine: RoadVine) -> CGFloat { nodeCentreX(vine.fromX, size: nodeSize) }
    private func endX(_ vine: RoadVine) -> CGFloat { nodeCentreX(vine.toX, size: nodeSize) }
    private func startY(_ vine: RoadVine) -> CGFloat { CGFloat(vine.fromY) }
    private func endY(_ vine: RoadVine) -> CGFloat { CGFloat(vine.toY) - nodeHeight / 2 + vineEndTuck }

    /// Where a side vine leaves the road: on the grown vine nearest its story, which beside a fork is not the centre.
    private func spurStart(y: CGFloat, storyX: CGFloat, centre: CGFloat, vines: [RoadVine]) -> CGFloat {
        var best: CGFloat?
        for vine in vines where vine.grown && y > startY(vine) && y < endY(vine) {
            let x = startX(vine) + (endX(vine) - startX(vine)) * ((y - startY(vine)) / (endY(vine) - startY(vine)))
            if let current = best, abs(storyX - current) <= abs(storyX - x) { continue }
            best = x
        }
        return best ?? centre
    }

    var vines: [PlacedVine] {
        let roadVines = road.vines
        var result: [PlacedVine] = []
        for vine in roadVines {
            let pose = poses?.vinePose(from: vine.skillKeys, to: vine.toSkillKeys, grown: vine.grown)
                ?? (vine.grown ? .grown : .idle)
            if pose == .idle && !vine.showsSeed { continue }
            let x = startX(vine)
            let y = startY(vine)
            result.append(PlacedVine(
                id: "vine:\(vine.skillKeys.joined(separator: ","))>\(vine.toSkillKeys.joined(separator: ","))",
                pose: pose,
                shape: .down(x: x, y: y, length: endY(vine) - y, endOffsetX: endX(vine) - x)))
        }
        for branch in road.branches {
            let pose = poses?.branchPose(storyKeys: branch.storyKeys, grown: branch.grown)
                ?? (branch.grown ? .grown : .idle)
            // Only the road below the last lesson leaves a seed behind: the others start at no lesson.
            if pose == .idle && branch.kind != .tail { continue }
            let id = "\(branch.kind):\(branch.storyKeys.joined(separator: ","))"
            let fromY = CGFloat(branch.fromY)
            switch branch.kind {
            case .spur:
                // As far as the story's leaf, tucked under its near side.
                let story = nodeCentreX(branch.toX, size: storySize)
                let from = spurStart(y: fromY, storyX: story, centre: centreX(branch.fromX), vines: roadVines)
                let reach = storySize * 0.3
                result.append(PlacedVine(
                    id: id, pose: pose, shape: .side(fromX: from, toX: story > from ? story - reach : story + reach, y: fromY)))
            case .head:
                result.append(PlacedVine(
                    id: id, pose: pose,
                    shape: .down(x: centreX(branch.fromX), y: fromY, length: CGFloat(branch.toY) - nodeHeight / 2 + vineEndTuck - fromY, endOffsetX: 0)))
            case .tail:
                // From under the middle of the last lesson's leaf, like the vines between lessons.
                result.append(PlacedVine(
                    id: id, pose: pose,
                    shape: .down(x: centreX(branch.fromX), y: fromY, length: max(CGFloat(branch.toY) - fromY, 0), endOffsetX: 0)))
            }
        }
        return result
    }

    // The leaf and the label on it follow the same pose: the label moves onto the leaf once it is open.
    private func leafPose(skillKeys: [String], reached: Bool) -> LeafPose {
        poses?.leafPose(skillKeys: skillKeys, reached: reached) ?? (reached ? .open : .closed)
    }

    private func skills(of node: RoadNode) -> [PathSkill] {
        let position = road.positions[node.positionIndex]
        return road.collapseForks ? position.skills : [position.skills[node.skillIndex]]
    }

    func skillLeafPose(_ node: RoadNode) -> LeafPose {
        leafPose(skillKeys: skills(of: node).map { $0.skillKey }, reached: road.positions[node.positionIndex].status != .locked)
    }

    func storyLeafPose(_ skill: PathSkill) -> LeafPose {
        leafPose(skillKeys: [skill.skillKey], reached: skill.roadStatus != .locked)
    }

    var leaves: [PlacedLeaf] {
        var result: [PlacedLeaf] = []
        for node in road.layout.nodes {
            let nodeSkills = skills(of: node)
            let pose = skillLeafPose(node)
            result.append(PlacedLeaf(
                id: "leaf:\(node.positionIndex):\(node.skillIndex)",
                pose: pose,
                height: nodeHeight,
                centreX: nodeCentreX(node.x, size: nodeSize),
                centreY: CGFloat(node.y),
                stowed: nodeSkills.allSatisfy { $0.stowed }))
        }
        for node in road.sideNodes {
            let pose = storyLeafPose(node.skill)
            result.append(PlacedLeaf(
                id: "story:\(node.skill.skillKey)",
                pose: pose,
                height: storyHeight,
                centreX: nodeCentreX(node.x, size: storySize),
                centreY: CGFloat(node.y),
                stowed: false))
        }
        return result
    }
}

/// The straight, branching road of a unit's standard skills (web SkillRoad, Android SkillRoad), grown in parsley: a leaf
/// per lesson, closed until reached, and a vine from each finished lesson to the next. Stories and listening lessons are
/// leaves too, reached by a vine growing sideways off the road. Art is drawn underneath, nodes placed on top, both from
/// the same QDomain layout. x scales from the theme's logical width to the real width; y is already in points. In a
/// right-to-left layout the whole road mirrors, as Compose's offset does.
public struct SkillRoadView: View {
    private let road: UnitRoad
    private let theme: PathTheme
    private let compact: Bool
    private let palette: AppPalette?
    private let onSkillTap: (PathSkill) -> Void
    private let onGroupTap: (PathPosition) -> Void
    private let onSideTap: (PathSkill) -> Void
    private let openPopoverId: String?
    private let popoverContent: ((PathSkill) -> AnyView)?
    private let onPopoverDismiss: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.journeyPoses) private var poses

    /// - Parameter compact: the phone sizes of the theme's nodes; nil follows `road.collapseForks`.
    public init(
        road: UnitRoad,
        theme: PathTheme = .standard,
        compact: Bool? = nil,
        palette: AppPalette? = nil,
        onSkillTap: @escaping (PathSkill) -> Void = { _ in },
        onGroupTap: @escaping (PathPosition) -> Void = { _ in },
        onSideTap: @escaping (PathSkill) -> Void = { _ in },
        openPopoverId: String? = nil,
        popoverContent: ((PathSkill) -> AnyView)? = nil,
        onPopoverDismiss: @escaping () -> Void = {}
    ) {
        self.road = road
        self.theme = theme
        self.compact = compact ?? road.collapseForks
        self.palette = palette
        self.onSkillTap = onSkillTap
        self.onGroupTap = onGroupTap
        self.onSideTap = onSideTap
        self.openPopoverId = openPopoverId
        self.popoverContent = popoverContent
        self.onPopoverDismiss = onPopoverDismiss
    }

    public var body: some View {
        if road.positions.isEmpty && road.sideNodes.isEmpty {
            EmptyView()
        } else {
            GeometryReader { proxy in
                if let poses = poses {
                    // Observed here, so the road redraws as the transition's poses change.
                    JourneyPoseObserver(model: poses) { model in
                        content(width: proxy.size.width, poses: model)
                    }
                } else {
                    content(width: proxy.size.width, poses: nil)
                }
            }
            .frame(height: CGFloat(road.layout.totalHeight))
        }
    }

    @ViewBuilder
    private func content(width: CGFloat, poses: JourneyRevealModel?) -> some View {
        let p = palette ?? (colorScheme == .dark ? AppPalette.dark : AppPalette.light)
        let nodeSize = theme.nodeSizeFor(compact: compact)
        let storySize = theme.sideNodeSizeFor(compact: compact)
        let placement = RoadParsleyPlacement(
            road: road, width: width, nodeSize: nodeSize, storySize: storySize,
            rtl: layoutDirection == .rightToLeft, poses: poses)
        ZStack(alignment: .topLeading) {
            ForEach(placement.vines) { vine in
                VineView(vine: vine)
            }
            ForEach(placement.leaves) { leaf in
                SkillLeafView(pose: leaf.pose, height: leaf.height, centreX: leaf.centreX, centreY: leaf.centreY, stowed: leaf.stowed)
            }

            // Tapping a side lesson opens it directly (no popover); a locked one does nothing.
            ForEach(Array(road.sideNodes.enumerated()), id: \.offset) { entry in
                let node = entry.element
                let origin = placement.nodeOrigin(node.x, y: node.y, size: storySize)
                SideNodeView(
                    skill: node.skill,
                    locked: node.locked,
                    size: storySize,
                    theme: theme,
                    palette: p,
                    leafOpen: placement.storyLeafPose(node.skill) == .open,
                    onTap: { onSideTap(node.skill) }
                )
                .environment(\.layoutDirection, layoutDirection)
                .offset(x: origin.x, y: origin.y)
            }

            ForEach(Array(road.layout.nodes.enumerated()), id: \.offset) { entry in
                let node = entry.element
                let position = road.positions[node.positionIndex]
                let origin = placement.nodeOrigin(node.x, y: node.y, size: nodeSize)
                nodeView(
                    position: position, skillIndex: node.skillIndex, size: nodeSize, palette: p,
                    leafOpen: placement.skillLeafPose(node) == .open)
                    .environment(\.layoutDirection, layoutDirection)
                    .offset(x: origin.x, y: origin.y)
            }
        }
        .frame(width: width, height: CGFloat(road.layout.totalHeight), alignment: .topLeading)
        // The placement already mirrors x, so every child is placed from the left whatever the direction; each node's
        // own content keeps the road's direction.
        .environment(\.layoutDirection, .leftToRight)
    }

    @ViewBuilder
    private func nodeView(position: PathPosition, skillIndex: Int, size: CGFloat, palette p: AppPalette, leafOpen: Bool) -> some View {
        if road.collapseForks && position.skills.count > 1 {
            SkillGroupNodeView(
                position: position,
                size: size,
                theme: theme,
                palette: p,
                leafOpen: leafOpen,
                onTap: { onGroupTap(position) }
            )
        } else {
            let skill = position.skills[skillIndex]
            SkillNodeView(
                title: skill.title,
                status: skill.status,
                completed: position.skills.count > 1 && skill.completed,
                stowed: skill.stowed,
                size: size,
                theme: theme,
                palette: p,
                leafOpen: leafOpen,
                onTap: { onSkillTap(skill) }
            )
            // The lesson popover opens above the node it belongs to (one open at a time, by popover id).
            .lessonStartPopover(isPresented: Binding(
                get: { popoverContent != nil && openPopoverId == pathPopoverId(unitKey: skill.unitKey, skillKey: skill.skillKey) },
                set: { shown in if !shown { onPopoverDismiss() } }
            )) {
                if let content = popoverContent {
                    content(skill)
                }
            }
        }
    }
}

/// Re-renders its content whenever the transition's poses change.
private struct JourneyPoseObserver<Content: View>: View {
    @ObservedObject var model: JourneyRevealModel
    let content: (JourneyRevealModel) -> Content

    var body: some View {
        content(model)
    }
}

/// A placed vine, drawn through the `ParsleyArt` environment value.
private struct VineView: View {
    let vine: PlacedVine

    @Environment(\.parsleyArt) private var art

    var body: some View {
        Group {
            switch vine.shape {
            case let .down(x, y, length, endOffsetX):
                let boxLeft = min(x, x + endOffsetX) - vineMarginX
                art.vine(pose: vine.pose, shape: VineShape(startX: x - boxLeft, startY: vineMarginY, length: length, endOffsetX: endOffsetX))
                    .frame(width: max(x, x + endOffsetX) - boxLeft + vineMarginX, height: length + vineMarginY * 2)
                    .offset(x: boxLeft, y: y - vineMarginY)
            case let .side(fromX, toX, y):
                // The art only grows downwards, so this is a downward one turned a quarter turn about its middle.
                let length = abs(toX - fromX)
                let width = vineMarginX * 2
                let height = length + vineMarginY * 2
                art.vine(pose: vine.pose, shape: VineShape(startX: vineMarginX, startY: vineMarginY, length: length, endOffsetX: 0))
                    .frame(width: width, height: height)
                    .rotationEffect(.degrees(toX > fromX ? -90 : 90))
                    .offset(x: (fromX + toX) / 2 - width / 2, y: y - height / 2)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
