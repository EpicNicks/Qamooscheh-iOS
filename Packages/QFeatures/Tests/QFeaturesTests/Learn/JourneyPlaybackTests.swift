import XCTest
import QDomain
@testable import QFeatures

@MainActor
final class JourneyPlaybackTests: XCTestCase {
    private let ab1 = JourneyEdge(from: "a", to: "b1")
    private let ab2 = JourneyEdge(from: "a", to: "b2")

    private let transition = JourneyTransition(
        completedSkillKey: "a", edges: [JourneyEdge(from: "a", to: "b1"), JourneyEdge(from: "a", to: "b2")],
        unlockedSkillKeys: ["b1", "b2"], openedStoryKeys: ["s1"])

    /// What the road shows of the transition's parsley, sampled at one moment.
    private struct Snapshot: Equatable {
        var vine: VinePose
        var branch: VinePose
        var leaf: LeafPose
        var story: LeafPose
    }

    private final class SleepLog {
        var sleeps: [(UInt64, Snapshot)] = []
        var count = 0
    }

    private func snapshot(_ model: JourneyRevealModel) -> Snapshot {
        Snapshot(
            vine: model.vinePose(from: ["a"], to: ["b1", "b2"], grown: true),
            branch: model.branchPose(storyKeys: ["s1"], grown: true),
            leaf: model.leafPose(skillKeys: ["b1", "b2"], reached: true),
            story: model.leafPose(skillKeys: ["s1"], reached: true))
    }

    func testHoldKeepsEverythingNewWaitingUntilItPlays() {
        let model = JourneyRevealModel()
        XCTAssertEqual(snapshot(model), Snapshot(vine: .grown, branch: .grown, leaf: .open, story: .open))
        model.hold(transition)
        XCTAssertEqual(snapshot(model), Snapshot(vine: .idle, branch: .idle, leaf: .closed, story: .closed))
        // Only the vines that lead into the waiting lessons are held.
        XCTAssertEqual(model.vinePose(from: ["b1"], to: ["c"], grown: true), .grown)
        XCTAssertEqual(model.vinePose(from: ["b1"], to: ["c"], grown: false), .idle)
        XCTAssertEqual(model.leafPose(skillKeys: ["c"], reached: false), .closed)
        model.release()
        XCTAssertEqual(snapshot(model), Snapshot(vine: .grown, branch: .grown, leaf: .open, story: .open))
    }

    func testVinesGrowTogetherForFourSecondsThenLeavesOpenTogetherForTwo() async {
        let model = JourneyRevealModel()
        let log = SleepLog()
        let animator = RoadJourneyAnimator(model: model, sleep: { nanos in log.sleeps.append((nanos, self.snapshot(model))) })
        model.holdOnce(transition, reduceMotion: false)
        await playJourneyTransition(transition, animator: animator, reduceMotion: false)
        let sleeps = log.sleeps
        XCTAssertEqual(sleeps.count, 2)
        XCTAssertEqual(sleeps[0].0, 4_000_000_000)
        XCTAssertEqual(sleeps[0].1, Snapshot(vine: .growing, branch: .growing, leaf: .closed, story: .closed))
        XCTAssertEqual(sleeps[1].0, 2_000_000_000)
        XCTAssertEqual(sleeps[1].1, Snapshot(vine: .grown, branch: .grown, leaf: .opening, story: .opening))
        XCTAssertEqual(snapshot(model), Snapshot(vine: .grown, branch: .grown, leaf: .open, story: .open))
        model.release()
        XCTAssertTrue(model.edgePhase.isEmpty && model.branchPhase.isEmpty && model.unlockPhase.isEmpty)
    }

    func testNothingToPlaySleepsNot() async {
        let model = JourneyRevealModel()
        let log = SleepLog()
        let animator = RoadJourneyAnimator(model: model, sleep: { _ in log.count += 1 })
        await animator.drawEdges([], storyKeys: [])
        await animator.playUnlock([])
        XCTAssertEqual(log.count, 0)
    }

    func testReduceMotionHoldsNothingAndPlaysNothing() async {
        let model = JourneyRevealModel()
        let log = SleepLog()
        let animator = RoadJourneyAnimator(model: model, sleep: { _ in log.count += 1 })
        model.holdOnce(transition, reduceMotion: true)
        XCTAssertEqual(snapshot(model), Snapshot(vine: .grown, branch: .grown, leaf: .open, story: .open))
        await playJourneyTransition(transition, animator: animator, reduceMotion: true)
        XCTAssertEqual(log.count, 0)
        XCTAssertEqual(model.reveal, .none)
    }

    func testEachTransitionIsHeldOnce() {
        let model = JourneyRevealModel()
        model.holdOnce(transition, reduceMotion: false)
        model.release()
        // The same transition seen again (the body recomputed before it was consumed) is not held again.
        model.holdOnce(transition, reduceMotion: false)
        XCTAssertEqual(snapshot(model), Snapshot(vine: .grown, branch: .grown, leaf: .open, story: .open))
        // Once it is consumed, an equal transition later is a new one.
        model.holdOnce(nil, reduceMotion: false)
        model.holdOnce(transition, reduceMotion: false)
        XCTAssertEqual(snapshot(model), Snapshot(vine: .idle, branch: .idle, leaf: .closed, story: .closed))
    }

    func testLegacyRevealHidesWaitingEdgesAndDrawsPlayingOnes() {
        let model = JourneyRevealModel()
        XCTAssertEqual(model.reveal, .none)
        model.hold(transition)
        XCTAssertEqual(model.reveal.edgeProgress[ab1], 0)
        XCTAssertEqual(model.reveal.edgeProgress[ab2], 0)
        XCTAssertTrue(model.reveal.pulse.isEmpty)
        model.setVines([ab1, ab2], storyKeys: ["s1"], .playing)
        XCTAssertEqual(model.reveal.edgeProgress[ab1], 1)
        model.setLeaves(["b1"], .playing)
        XCTAssertEqual(model.reveal.pulse["b1"], 1)
        model.release()
        XCTAssertEqual(model.reveal, .none)
    }

    func testRoadDrawsOnlyThePlayingEdgePartway() {
        let road = PathRoadFixtures.road(compact: false)
        let reveal = JourneyReveal(edgeProgress: [ab1: 0.5])
        let edges = road.edges
        let toB1 = edges.first { $0.fromPositionIndex == 0 && $0.toPositionIndex == 1 && $0.toSkillIndex == 0 }!
        let toB2 = edges.first { $0.fromPositionIndex == 0 && $0.toPositionIndex == 1 && $0.toSkillIndex == 1 }!
        let later = edges.first { $0.fromPositionIndex == 2 }!
        XCTAssertEqual(road.journeyProgress(toB1, reveal: reveal), 0.5)
        XCTAssertEqual(road.journeyProgress(toB2, reveal: reveal), 1)
        XCTAssertEqual(road.journeyProgress(later, reveal: reveal), 1)
        XCTAssertEqual(road.journeyProgress(toB1, reveal: .none), 1)
    }

    func testCollapsedForkEdgeFollowsItsBranches() {
        let road = PathRoadFixtures.road(compact: true)
        let reveal = JourneyReveal(edgeProgress: [ab1: 0.25, ab2: 0.75])
        let edge = road.edges.first { $0.fromPositionIndex == 0 && $0.toPositionIndex == 1 }!
        XCTAssertEqual(road.journeyProgress(edge, reveal: reveal), 0.25)
    }
}
