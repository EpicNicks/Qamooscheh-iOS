import Foundation
import SwiftUI

/// A lesson's leaf: a closed bud until reached, then open. `opening` plays the change once.
enum LeafPose: Equatable, CaseIterable, Sendable {
    case closed, opening, open
}

/// A lesson's vine: a seed bud until done, then grown to the next lesson. `growing` plays the change once.
enum VinePose: Equatable, CaseIterable, Sendable {
    case idle, growing, grown
}

/// Where a vine starts inside its own box, how far down it reaches and how far sideways it ends up, in points.
struct VineShape: Equatable, Sendable {
    var startX: CGFloat
    var startY: CGFloat
    var length: CGFloat
    var endOffsetX: CGFloat
}

/// The leaf's box, in the units of its Rive artboard (400 square). The art is drawn whole so the sparkles are not cut
/// off; these say which part of it lines up with a node.
enum LeafArtboard {
    static let size: CGFloat = 400
    static let stemX: CGFloat = 200

    /// The open leaf's height, which fills a node, and the middle of it.
    static let height: CGFloat = 243
    static let leafCentreY: CGFloat = 233

    /// The middle of the closed bud.
    static let budCentreY: CGFloat = 135
}

/// Which leaf: a Parsle's, or the simplified baby leaf (the `parsley-leaf-baby` project) that marks Journey Basics, a
/// section of short lessons rather than one lesson (Qamooscheh-Android#194).
enum LeafKind: Equatable, CaseIterable, Sendable {
    case parsle, basics

    /// The share of the artboard a node's height covers, and the point of the open leaf that sits on the node's centre.
    /// `leafTopY` is the open leaf's top, where a vine reaching it ends.
    var height: CGFloat { self == .parsle ? LeafArtboard.height : 272 }
    var leafCentreY: CGFloat { self == .parsle ? LeafArtboard.leafCentreY : 200 }
    var leafTopY: CGFloat { self == .parsle ? 112 : 108 }
}

/// Draws the road's parsley. The Rive renderer is installed with `riveParsleyArt()`; `StaticParsleyArt` stands in where
/// the native runtime isn't available (unit tests, previews, a device where it fails to start).
protocol ParsleyArt: Sendable {
    /// Fills a square box covering the whole leaf artboard. The baby leaf (`LeafKind.basics`) has the same box and bud.
    @MainActor func leaf(pose: LeafPose, kind: LeafKind) -> AnyView

    @MainActor func vine(pose: VinePose, shape: VineShape) -> AnyView
}

extension ParsleyArt {
    /// A Parsle's leaf.
    @MainActor func leaf(pose: LeafPose) -> AnyView { leaf(pose: pose, kind: .parsle) }
}

let parsleyLeafGreen = Color(red: 0x5C / 255.0, green: 0x8E / 255.0, blue: 0x37 / 255.0)

/// Flat shapes in the same places as the Rive art, with nothing moving.
struct StaticParsleyArt: ParsleyArt {
    @MainActor func leaf(pose: LeafPose, kind: LeafKind) -> AnyView {
        AnyView(
            Canvas { context, size in
                let unit = size.width / LeafArtboard.size
                if pose == .closed {
                    let radius = 38 * unit
                    let centre = CGPoint(x: LeafArtboard.stemX * unit, y: LeafArtboard.budCentreY * unit)
                    let rect = CGRect(x: centre.x - radius, y: centre.y - radius, width: radius * 2, height: radius * 2)
                    context.fill(Path(ellipseIn: rect), with: .color(parsleyLeafGreen))
                } else if kind == .basics {
                    // The baby leaf, roughly: a broad top tapering to a short lobe.
                    var outline = Path()
                    let points: [(CGFloat, CGFloat)] = [(200, 108), (312, 200), (240, 230), (200, 292), (160, 230), (85, 200)]
                    outline.addLines(points.map { CGPoint(x: $0.0 * unit, y: $0.1 * unit) })
                    outline.closeSubpath()
                    context.fill(outline, with: .color(parsleyLeafGreen))
                } else {
                    let rect = CGRect(x: 115 * unit, y: 112 * unit, width: 170 * unit, height: 240 * unit)
                    context.fill(Path(ellipseIn: rect), with: .color(parsleyLeafGreen))
                }
            }
        )
    }

    @MainActor func vine(pose: VinePose, shape: VineShape) -> AnyView {
        AnyView(
            Canvas { context, _ in
                let start = CGPoint(x: shape.startX, y: shape.startY)
                if pose == .idle {
                    let rect = CGRect(x: start.x - 3, y: start.y - 3, width: 6, height: 6)
                    context.fill(Path(ellipseIn: rect), with: .color(parsleyLeafGreen))
                } else {
                    var line = Path()
                    line.move(to: start)
                    line.addLine(to: CGPoint(x: start.x + shape.endOffsetX, y: start.y + shape.length))
                    context.stroke(
                        line, with: .color(parsleyLeafGreen),
                        style: StrokeStyle(lineWidth: 4, lineCap: .round)
                    )
                }
            }
        )
    }
}

private struct ParsleyArtKey: EnvironmentKey {
    static let defaultValue: any ParsleyArt = StaticParsleyArt()
}

extension EnvironmentValues {
    /// The road's parsley renderer; `StaticParsleyArt` unless `riveParsleyArt()` installs the Rive one.
    var parsleyArt: any ParsleyArt {
        get { self[ParsleyArtKey.self] }
        set { self[ParsleyArtKey.self] = newValue }
    }
}

// MARK: - What the Rive renderer does, kept free of the runtime so it is tested on any host

/// The Rive files' names, values and steps.
enum ParsleyRive {
    static let leafFile = "parsley_leaf"
    static let babyLeafFile = "parsley_leaf_baby"
    static let vineFile = "parsley_vine"

    /// One point per this many vine artboard units: a stem about 4pt wide.
    static let vinePointsPerUnit: CGFloat = 0.22

    /// How far the vine's bends swing, in artboard units.
    static let vineAmplitude: Float = 28

    /// How far beyond the screen, as a share of its height, a view is still made.
    static let nearScreenMargin: CGFloat = 0.15

    static let leafTrigger = "open"
    static let vineTrigger = "grow"
    static let leafParticles = "particles"

    /// The bundle holding the files.
    static var bundle: Bundle { .module }

    /// Where a bundled file is: `.process` may keep or flatten the Rive folder.
    static func url(_ name: String, in bundle: Bundle) -> URL? {
        bundle.url(forResource: name, withExtension: "riv")
            ?? bundle.url(forResource: name, withExtension: "riv", subdirectory: "Rive")
    }

    /// The vine's number inputs for a shape, in artboard units.
    static func vineNumbers(_ shape: VineShape) -> [(name: String, value: Float)] {
        return [
            ("startX", Float(shape.startX / vinePointsPerUnit)),
            ("startY", Float(shape.startY / vinePointsPerUnit)),
            ("length", Float(shape.length / vinePointsPerUnit)),
            ("endOffsetX", Float(shape.endOffsetX / vinePointsPerUnit)),
            ("amplitude", vineAmplitude),
        ]
    }

    /// The vine's layout scale: device pixels per artboard unit.
    static func vineScaleFactor(displayScale: CGFloat) -> Float {
        Float(vinePointsPerUnit * displayScale)
    }

    /// Whether a box with this top and height, in screen coordinates, is on or near a screen this tall.
    static func isNearScreen(top: CGFloat, height: CGFloat, screenHeight: CGFloat) -> Bool {
        let margin = screenHeight * nearScreenMargin
        return top < screenHeight + margin && top + height > -margin
    }

    /// What one instance does when its pose is applied.
    enum Step: Equatable {
        /// Nothing to do.
        case none
        /// Back to resting after having fired: the leaf has no way to close again, so a fresh instance.
        case startOver
        /// Fire the trigger after an advance of zero, so a view made already playing has reached its idle state.
        case play
        /// The change already happened before this view existed: fire and skip to the end without replaying it.
        case skipToEnd
    }

    static func step(resting: Bool, finished: Bool, fired: Bool) -> Step {
        if resting { return fired ? .startOver : .none }
        if fired { return .none }
        return finished ? .skipToEnd : .play
    }

    /// Past the change and into the looping state after it: the step into that state needs an advance of its own.
    static let skipAdvances: [TimeInterval] = [0, 5, 5, 5]
}
