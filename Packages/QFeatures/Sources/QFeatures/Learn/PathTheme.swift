import CoreGraphics
import QDomain

/// The swap point for culture-specific path skins (web PathTheme, Android PathTheme.kt).
/// The road and nodes read geometry and sizes from here and hardcode none of it.
public struct PathTheme: Equatable, Sendable {
    public var id: String
    public var layout: RoadLayoutConfig
    /// Road metrics below `compactBreakpoint`. Nil means `layout` everywhere.
    public var compactLayout: RoadLayoutConfig?
    /// A lesson node's width; its height follows from the leaf (see `skillNodeHeight`). `nodeHalfWidth` is this
    /// halved, in logical units.
    public var nodeSize: CGFloat
    /// The node's width below `compactBreakpoint`; nil means `nodeSize`.
    public var compactNodeSize: CGFloat?
    /// The lane a side lesson (story, listening) hangs in off the road, in the road's logical units (web's
    /// spurRowHeight, storyOffset, storyHalfWidth). Below `compactBreakpoint` it is `compactSideLane`.
    public var sideLane: SideRoadConfig
    public var compactSideLane: SideRoadConfig
    /// A side lesson node's width, with `sideHalfWidth` half of it.
    public var sideNodeSize: CGFloat
    /// The side node's width below `compactBreakpoint`; nil means `sideNodeSize`.
    public var compactSideNodeSize: CGFloat?

    /// Phones and portrait tablets: compact road, collapsed forks.
    public static let compactBreakpoint: CGFloat = 768

    public init(
        id: String,
        layout: RoadLayoutConfig,
        compactLayout: RoadLayoutConfig?,
        nodeSize: CGFloat,
        compactNodeSize: CGFloat? = nil,
        sideLane: SideRoadConfig = SideRoadConfig(spurRowHeight: 130, sideOffset: 110, sideHalfWidth: 50),
        compactSideLane: SideRoadConfig = SideRoadConfig(spurRowHeight: 108, sideOffset: 110, sideHalfWidth: 42),
        sideNodeSize: CGFloat = 100,
        compactSideNodeSize: CGFloat? = 84
    ) {
        self.id = id
        self.layout = layout
        self.compactLayout = compactLayout
        self.nodeSize = nodeSize
        self.compactNodeSize = compactNodeSize
        self.sideLane = sideLane
        self.compactSideLane = compactSideLane
        self.sideNodeSize = sideNodeSize
        self.compactSideNodeSize = compactSideNodeSize
    }

    public func sideLaneFor(compact: Bool) -> SideRoadConfig {
        compact ? compactSideLane : sideLane
    }

    public func layoutFor(compact: Bool) -> RoadLayoutConfig {
        if compact, let compactLayout = compactLayout { return compactLayout }
        return layout
    }

    public func nodeSizeFor(compact: Bool) -> CGFloat {
        if compact, let compactNodeSize = compactNodeSize { return compactNodeSize }
        return nodeSize
    }

    public func sideNodeSizeFor(compact: Bool) -> CGFloat {
        if compact, let compactSideNodeSize = compactSideNodeSize { return compactSideNodeSize }
        return sideNodeSize
    }

    /// Web defaultPathTheme: a 100pt node in a 320-unit logical width, a branch spread small enough that the edge clamp
    /// never fires. The compact layout shortens rows so more of the road fits on a phone and shrinks the node to 84pt
    /// (nodeHalfWidth 42) to leave room for a story's spur.
    public static let standard = PathTheme(
        id: "default",
        layout: RoadLayoutConfig(rowHeight: 205, branchSpread: 110, logicalWidth: 320, nodeHalfWidth: 50),
        compactLayout: RoadLayoutConfig(rowHeight: 180, branchSpread: 108, logicalWidth: 320, nodeHalfWidth: 42),
        nodeSize: 100,
        compactNodeSize: 84
    )
}

/// A node's height for its width: the open leaf fills it, with the title across the middle.
public func skillNodeHeight(_ width: CGFloat) -> CGFloat {
    width * 1.2
}
