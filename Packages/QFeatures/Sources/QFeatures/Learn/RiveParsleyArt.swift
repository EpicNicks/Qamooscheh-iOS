import Foundation
import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
#if canImport(RiveRuntime)
import RiveRuntime

/// The Rive files, loaded once and shared by every view. Falls back to `StaticParsleyArt` if the runtime or a file
/// can't be loaded.
@MainActor
final class RiveParsleyFiles: ObservableObject {
    enum LoadState {
        case loading
        case loaded(leaf: File, babyLeaf: File, vine: File)
        case failed
    }

    static let shared = RiveParsleyFiles()

    @Published private(set) var state: LoadState = .loading
    private var started = false

    var art: any ParsleyArt {
        switch state {
        case .loading:
            return RiveParsleyArt(leafFile: nil, babyLeafFile: nil, vineFile: nil)
        case .loaded(let leaf, let babyLeaf, let vine):
            return RiveParsleyArt(leafFile: leaf, babyLeafFile: babyLeaf, vineFile: vine)
        case .failed:
            return StaticParsleyArt()
        }
    }

    func load() async {
        if started { return }
        started = true
        do {
            let worker = try await Worker()
            let leaf = try await File(source: .data(try Self.data(ParsleyRive.leafFile)), worker: worker)
            let babyLeaf = try await File(source: .data(try Self.data(ParsleyRive.babyLeafFile)), worker: worker)
            let vine = try await File(source: .data(try Self.data(ParsleyRive.vineFile)), worker: worker)
            state = .loaded(leaf: leaf, babyLeaf: babyLeaf, vine: vine)
        } catch {
            state = .failed
        }
    }

    private static func data(_ name: String) throws -> Data {
        guard let url = ParsleyRive.url(name, in: ParsleyRive.bundle) else {
            throw CocoaError(.fileNoSuchFile)
        }
        return try Data(contentsOf: url)
    }
}

private struct RiveParsleyArtModifier: ViewModifier {
    @ObservedObject var files: RiveParsleyFiles

    func body(content: Content) -> some View {
        content
            .environment(\.parsleyArt, files.art)
            .task { await files.load() }
    }
}

extension View {
    /// Draws the parsley inside this view with Rive, from the `parsley-leaf`, `parsley-leaf-baby` and `parsley-vine` projects.
    @MainActor func riveParsleyArt() -> some View {
        modifier(RiveParsleyArtModifier(files: RiveParsleyFiles.shared))
    }
}

/// The road's parsley drawn by Rive. A nil file is still loading and draws nothing.
struct RiveParsleyArt: ParsleyArt {
    let leafFile: File?
    /// The simplified leaf of Journey Basics: the same view model as `leafFile`.
    let babyLeafFile: File?
    let vineFile: File?

    @MainActor func leaf(pose: LeafPose, kind: LeafKind) -> AnyView {
        guard let file = kind == .basics ? babyLeafFile : leafFile else { return AnyView(EmptyView()) }
        return AnyView(
            NearScreen {
                RivePlaying(file: file, role: .leaf, resting: pose == .closed, finished: pose == .open)
            }
        )
    }

    @MainActor func vine(pose: VinePose, shape: VineShape) -> AnyView {
        guard let file = vineFile else { return AnyView(EmptyView()) }
        return AnyView(
            NearScreen {
                RivePlaying(file: file, role: .vine(shape), resting: pose == .idle, finished: pose == .grown)
            }
        )
    }
}

private enum RiveRole: Equatable {
    case leaf
    case vine(VineShape)

    var trigger: String {
        switch self {
        case .leaf: return ParsleyRive.leafTrigger
        case .vine: return ParsleyRive.vineTrigger
        }
    }
}

/// Makes its content only while its box is on or near the screen: a unit's road is laid out at once, and each Rive view
/// has its own surface and frame loop.
private struct NearScreen<Content: View>: View {
    @ViewBuilder let content: () -> Content
    @State private var near = false

    var body: some View {
        Color.clear
            .overlay {
                if near { content() }
            }
            .background {
                GeometryReader { geometry in
                    Color.clear
                        .onAppear { update(geometry.frame(in: .global)) }
                        .onChange(of: geometry.frame(in: .global)) { _, frame in update(frame) }
                }
            }
    }

    private func update(_ frame: CGRect) {
        let value = ParsleyRive.isNearScreen(top: frame.minY, height: frame.height, screenHeight: Self.screenHeight)
        if value != near { near = value }
    }

    private static var screenHeight: CGFloat {
        #if canImport(UIKit)
        return UIScreen.main.bounds.height
        #else
        return NSScreen.main?.frame.height ?? 1000
        #endif
    }
}

/// One instance of `file`, resting in its idle loop until the trigger is fired. Going back to resting after having
/// fired needs a fresh instance: the leaf has no way to close again.
private struct RivePlaying: View {
    let file: File
    let role: RiveRole
    let resting: Bool
    let finished: Bool

    @State private var generation = 0

    var body: some View {
        RiveBound(file: file, role: role, resting: resting, finished: finished) { generation += 1 }
            .id(generation)
    }
}

private struct RiveBound: View {
    let file: File
    let role: RiveRole
    let resting: Bool
    let finished: Bool
    let startOver: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale
    @State private var rive: Rive?
    @State private var instance: ViewModelInstance?
    @State private var fired = false

    var body: some View {
        Color.clear
            .overlay {
                if let rive {
                    RiveUIViewRepresentable(rive: rive).paused(reduceMotion)
                }
            }
            // Both files react to taps. This keeps touches off them so the road still scrolls.
            .allowsHitTesting(false)
            .task { await start() }
            .onChange(of: role) { _, _ in configure() }
            .onChange(of: displayScale) { _, _ in rive?.fit = fit }
            .onChange(of: resting) { _, _ in applyPose() }
            .onChange(of: finished) { _, _ in applyPose() }
    }

    private var fit: Fit {
        switch role {
        case .leaf:
            return .contain(alignment: .center)
        case .vine:
            // The artboard takes the box's size, so the shape is in the box's own coordinates.
            return .layout(scaleFactor: .explicit(ParsleyRive.vineScaleFactor(displayScale: displayScale)))
        }
    }

    /// A fresh instance bound to the default view model and the state machine.
    private func start() async {
        do {
            let artboard = try await file.createArtboard()
            let made = try await file.createViewModelInstance(.viewModelDefault(from: .artboardDefault(artboard)))
            let machine = try await artboard.createStateMachine(binding: made)
            let view = try await Rive(file: file, artboard: artboard, stateMachine: machine, fit: fit)
            instance = made
            rive = view
            configure()
            applyPose()
        } catch {
            // Nothing is drawn, as on Android when an instance can't be made.
        }
    }

    private func configure() {
        guard let instance else { return }
        if case .vine(let shape) = role {
            for number in ParsleyRive.vineNumbers(shape) {
                instance.setValue(of: NumberProperty(path: number.name), to: number.value)
            }
        }
    }

    private func applyPose() {
        guard let rive, let instance else { return }
        let trigger = TriggerProperty(path: role.trigger)
        switch ParsleyRive.step(resting: resting, finished: finished, fired: fired) {
        case .none:
            break
        case .startOver:
            startOver()
        case .play:
            fired = true
            rive.stateMachine.advance(by: 0)
            instance.fire(trigger: trigger)
        case .skipToEnd:
            fired = true
            // An already open leaf is skipped to its end without the burst that goes with opening.
            if role == .leaf {
                instance.setValue(of: BoolProperty(path: ParsleyRive.leafParticles), to: false)
            }
            instance.fire(trigger: trigger)
            for seconds in ParsleyRive.skipAdvances {
                rive.stateMachine.advance(by: seconds)
            }
            if role == .leaf {
                instance.setValue(of: BoolProperty(path: ParsleyRive.leafParticles), to: true)
            }
        }
    }
}

#else

extension View {
    /// The Rive runtime isn't available here: the parsley stays `StaticParsleyArt`.
    @MainActor func riveParsleyArt() -> some View { self }
}

#endif
