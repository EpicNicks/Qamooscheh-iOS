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
        XCTAssertTrue(model.edgePhase.isEmpty && model.branchPhase.isEmpty && model.unlockPhase.isEmpty)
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
}
