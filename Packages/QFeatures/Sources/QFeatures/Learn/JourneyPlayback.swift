import SwiftUI
import QDomain

// The Journey's completion playback (Qamooscheh-Android#133 JourneyAnimator): the new vines and story branches are held
// back until the road first shows the finished lesson, then grow together, then the newly reached leaves open together.
// The art does the animating; this only says which parsley is still waiting or playing. The look is not yet checked on a
// device (CI and unit tests only); the sequencing below is what the tests pin.

/// The legacy draw values the current road still reads (v4 moves the road onto the poses below and drops this).
public struct JourneyReveal: Equatable, Sendable {
    /// 0 = hidden, 1 = fully drawn. An edge that is absent is fully drawn.
    public var edgeProgress: [JourneyEdge: Double] = [:]
    /// 0...1 per skill key; absent = at rest.
    public var pulse: [String: Double] = [:]

    public init(edgeProgress: [JourneyEdge: Double] = [:], pulse: [String: Double] = [:]) {
        self.edgeProgress = edgeProgress
        self.pulse = pulse
    }

    public static let none = JourneyReveal()
}

private struct JourneyRevealKey: EnvironmentKey {
    static let defaultValue = JourneyReveal.none
}

/// The poses the road is drawn with while a transition plays; nil when none is (Android `LocalJourneyAnimator`).
private struct JourneyPosesKey: EnvironmentKey {
    static let defaultValue: JourneyRevealModel? = nil
}

extension EnvironmentValues {
    var journeyReveal: JourneyReveal {
        get { self[JourneyRevealKey.self] }
        set { self[JourneyRevealKey.self] = newValue }
    }

    var journeyPoses: JourneyRevealModel? {
        get { self[JourneyPosesKey.self] }
        set { self[JourneyPosesKey.self] = newValue }
    }
}

enum JourneyPhase: Equatable, Sendable {
    case waiting, playing
}

/// Which of the road's parsley is still waiting or playing. Absent = nothing pending: drawn as its plain state.
@MainActor
public final class JourneyRevealModel: ObservableObject {
    private(set) var edgePhase: [JourneyEdge: JourneyPhase] = [:]
    private(set) var branchPhase: [String: JourneyPhase] = [:]
    private(set) var unlockPhase: [String: JourneyPhase] = [:]
    /// The transition `holdOnce` last saw, so each one is held once (Android `remember(transition)`).
    private var seen: JourneyTransition?

    public init() {}

    /// Marks everything new in `transition` waiting. Called before the road is first drawn with the finished lesson, so
    /// nothing new shows as already grown. Does not publish: it runs while the road's body is being computed.
    func hold(_ transition: JourneyTransition) {
        for edge in transition.edges { edgePhase[edge] = .waiting }
        for key in transition.openedStoryKeys { branchPhase[key] = .waiting }
        for key in transition.unlockedSkillKeys + transition.openedStoryKeys { unlockPhase[key] = .waiting }
    }

    /// Holds `transition` the first time it is seen; under reduce-motion nothing is held and the end state shows.
    func holdOnce(_ transition: JourneyTransition?, reduceMotion: Bool) {
        if transition == seen { return }
        seen = transition
        if !reduceMotion, let transition { hold(transition) }
    }

    func release() {
        objectWillChange.send()
        edgePhase.removeAll()
        branchPhase.removeAll()
        unlockPhase.removeAll()
    }

    /// Sets (or with nil clears) the phase of `edges` and of the branches to `storyKeys`.
    func setVines(_ edges: [JourneyEdge], storyKeys: [String], _ phase: JourneyPhase?) {
        objectWillChange.send()
        for edge in edges { edgePhase[edge] = phase }
        for key in storyKeys { branchPhase[key] = phase }
    }

    /// Sets (or with nil clears) the phase of the leaves of `skillKeys`.
    func setLeaves(_ skillKeys: [String], _ phase: JourneyPhase?) {
        objectWillChange.send()
        for key in skillKeys { unlockPhase[key] = phase }
    }

    /// The pose of the vine from any of `from` towards `to`, given whether it is `grown` once everything has played.
    func vinePose<From: Collection, To: Collection>(from: From, to: To, grown: Bool) -> VinePose
    where From.Element == String, To.Element == String {
        let phases = edgePhase.filter { from.contains($0.key.from) && to.contains($0.key.to) }.map { $0.value }
        return Self.poseOf(phases, grown: grown)
    }

    /// The pose of a branch serving `storyKeys`.
    func branchPose<Keys: Collection>(storyKeys: Keys, grown: Bool) -> VinePose where Keys.Element == String {
        Self.poseOf(storyKeys.compactMap { branchPhase[$0] }, grown: grown)
    }

    func leafPose<Keys: Collection>(skillKeys: Keys, reached: Bool) -> LeafPose where Keys.Element == String {
        let phases = skillKeys.compactMap { unlockPhase[$0] }
        if phases.contains(.waiting) { return .closed }
        if phases.contains(.playing) { return .opening }
        return reached ? .open : .closed
    }

    private static func poseOf(_ phases: [JourneyPhase], grown: Bool) -> VinePose {
        if phases.contains(.waiting) { return .idle }
        if phases.contains(.playing) { return .growing }
        return grown ? .grown : .idle
    }

    /// The phases as the current road's draw values: a waiting edge hidden, a growing one drawn (the change animates
    /// over the vine's time), an opening leaf pulsing. Only while SkillRoad still reads them; v4 removes this.
    var reveal: JourneyReveal {
        var result = JourneyReveal()
        for (edge, phase) in edgePhase { result.edgeProgress[edge] = phase == .waiting ? 0 : 1 }
        for (key, phase) in unlockPhase where phase == .playing { result.pulse[key] = 1 }
        return result
    }
}

/// Holds the new vines and leaves back and releases them in order, for as long as each takes, sleeping through `sleep`.
@MainActor
public final class RoadJourneyAnimator: JourneyAnimator {
    /// The vine's "Grow Down" timeline: 240 frames at 60fps.
    static let vineNanos: UInt64 = 4_000_000_000
    /// The leaf's "Opening" timeline (110 frames) and the blend into it.
    static let leafNanos: UInt64 = 2_000_000_000

    let model: JourneyRevealModel
    private let sleep: @MainActor (UInt64) async -> Void

    public init(
        model: JourneyRevealModel,
        sleep: @escaping @MainActor (UInt64) async -> Void = { try? await Task.sleep(nanoseconds: $0) }
    ) {
        self.model = model
        self.sleep = sleep
    }

    /// Grows the newly walked connectors and the branches to the newly reached stories, all together.
    public func drawEdges(_ edges: [JourneyEdge], storyKeys: [String]) async {
        if edges.isEmpty && storyKeys.isEmpty { return }
        if Task.isCancelled { return }
        withAnimation(.easeInOut(duration: Double(Self.vineNanos) / 1_000_000_000)) {
            model.setVines(edges, storyKeys: storyKeys, .playing)
        }
        await sleep(Self.vineNanos)
        if Task.isCancelled { return }
        model.setVines(edges, storyKeys: storyKeys, nil)
    }

    /// Plays the unlock on the lessons that just opened (several for a fork).
    public func playUnlock(_ skillKeys: [String]) async {
        if skillKeys.isEmpty { return }
        if Task.isCancelled { return }
        withAnimation(.easeInOut(duration: Double(Self.leafNanos) / 1_000_000_000)) {
            model.setLeaves(skillKeys, .playing)
        }
        await sleep(Self.leafNanos)
        if Task.isCancelled { return }
        model.setLeaves(skillKeys, nil)
    }

    func hold(_ transition: JourneyTransition) { model.hold(transition) }
    func release() { model.release() }

    func vinePose<From: Collection, To: Collection>(from: From, to: To, grown: Bool) -> VinePose
    where From.Element == String, To.Element == String {
        model.vinePose(from: from, to: to, grown: grown)
    }

    func branchPose<Keys: Collection>(storyKeys: Keys, grown: Bool) -> VinePose where Keys.Element == String {
        model.branchPose(storyKeys: storyKeys, grown: grown)
    }

    func leafPose<Keys: Collection>(skillKeys: Keys, reached: Bool) -> LeafPose where Keys.Element == String {
        model.leafPose(skillKeys: skillKeys, reached: reached)
    }
}

extension UnitRoad {
    /// How much of `edge` to draw: the least progress among the transition edges it stands for (all of
    /// them while forks are collapsed into one group node), or 1 when none is playing.
    func journeyProgress(_ edge: RoadEdgeGeometry, reveal: JourneyReveal) -> Double {
        if reveal.edgeProgress.isEmpty { return 1 }
        let from = positions[edge.fromPositionIndex].skills
        let to = positions[edge.toPositionIndex].skills
        func keys(_ skills: [PathSkill], _ index: Int) -> Set<String> {
            if collapseForks { return Set(skills.map { $0.skillKey }) }
            return index < skills.count ? [skills[index].skillKey] : []
        }
        let fromKeys = keys(from, edge.fromSkillIndex)
        let toKeys = keys(to, edge.toSkillIndex)
        let matching = reveal.edgeProgress.filter { fromKeys.contains($0.key.from) && toKeys.contains($0.key.to) }
        return matching.values.min() ?? 1
    }
}

/// Plays the path's pending completion transition once on return to the Journey, then clears it.
/// Under reduce-motion nothing is held or played and the end state simply shows.
struct JourneyPlayback: ViewModifier {
    @ObservedObject var model: PathModel
    let reveal: JourneyRevealModel
    let animator: JourneyAnimator
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        // While the body is computed, ahead of the road inside it: a later hook would let a frame show the vines grown.
        reveal.holdOnce(model.transition, reduceMotion: reduceMotion)
        return content
            .environment(\.journeyReveal, reveal.reveal)
            .environment(\.journeyPoses, reveal)
            .task(id: model.transition) {
                // Clear only after it has played: clearing first would change the task id and cancel playback.
                guard let transition = model.transition else { return }
                await playJourneyTransition(transition, animator: animator, reduceMotion: reduceMotion)
                reveal.release()
                _ = model.consumeTransition()
            }
    }
}
