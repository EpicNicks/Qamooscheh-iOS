import XCTest
import QModel
import QDomain
import QData
@testable import QFeatures

private final class ReadyGrader: Grader {
    var verdicts: [String]
    init(_ verdicts: [String]) { self.verdicts = verdicts }

    func gradeEnvelope(_ request: GraderRequest) -> GraderResponse {
        let v = verdicts.isEmpty ? "Correct" : verdicts.removeFirst()
        return GraderResponse(verdict: v, matchedAnswer: request.acceptedAnswers.first, correct: v == "Correct", acceptedWithCorrection: false, xp: 0)
    }

    func xp(verdict: String, attempt: Int, usedHint: Bool, retype: Bool, retypeNumber: Int?) -> Int { 0 }
}

private final class PlayerSpy: RecordingPlaying {
    private(set) var rates: [Double] = []
    /// How each play ends; a cut-off play costs nothing, so a test can tap many times.
    var end: PlayEnd = .cutOff
    func play(keys: [String], rate: Double, onEnd: @escaping (PlayEnd) -> Void) {
        rates.append(rate)
        onEnd(end)
    }
    func stop() {}
}

private final class VolumeStub: MediaVolumeReading {
    var isLow: Bool
    init(low: Bool) { isLow = low }
}

/// The listening ready screen and the low-volume warning (features.yaml listening-ready-screen, Android#171).
final class ListenReadyTests: XCTestCase {
    private let take = "../../../audio/" + String(repeating: "a", count: 64) + ".mp3"

    private func listening(_ answer: String = "a") -> ExerciseArtifact {
        ExerciseArtifact(type: .listenType, scriptMode: .native, prompt: "p", answer: [answer], tags: [answer], promptAudio: ["v": [take]])
    }

    private func engine(_ exercises: [ExerciseArtifact], grader: Grader? = ReadyGrader([])) -> LessonEngine {
        let skill = SkillArtifact(id: "s", title: "S", exercises: exercises)
        let instances = buildInstances(skills: [(ref: SkillRef(unitKey: "u", skillKey: "s"), skill: skill)], cards: [:])
        return LessonEngine(state: LessonState(queue: instances), courseCode: "fa", grader: grader, gradingOnDevice: grader != nil)
    }

    private func session(volume: VolumeStub?, player: PlayerSpy = PlayerSpy()) -> LessonSession {
        let instance = ExerciseInstance(key: "u/s/0", unitKey: "u", skillKey: "s", ordinal: 0, exercise: listening(), renderType: .listenType)
        let setup = LessonSetup(courseCode: "fa", courseVersion: 4, instances: [instance])
        let deps = LessonDependencies(submit: { _ in LessonSubmitResult.queued }, recordings: player, mediaVolume: volume)
        return LessonSession(setup: setup, dependencies: deps)
    }

    // Engine

    func testAListeningQuestionWaitsForItsReadyButton() {
        var e = engine([listening()])
        XCTAssertEqual(e.state.current?.awaitingFirstPlay, true)
        e.startListening(key: "somewhere/else")
        XCTAssertEqual(e.state.current?.awaitingFirstPlay, true, "another question's press changes nothing")
        e.startListening(key: e.state.current?.key ?? "")
        XCTAssertEqual(e.state.current?.awaitingFirstPlay, false)
    }

    func testAQuestionWithAPlaySpentIsPastItsReadyScreen() {
        var e = engine([listening()])
        e.recordPlay(key: e.state.current?.key ?? "")
        XCTAssertEqual(e.state.current?.awaitingFirstPlay, false)
    }

    func testOtherExercisesHaveNoReadyScreen() {
        let plain = ExerciseArtifact(type: .typeIn, scriptMode: .native, prompt: "p", answer: ["a"], tags: ["a"])
        XCTAssertEqual(engine([plain]).state.current?.awaitingFirstPlay, false)
    }

    func testARetryWaitsForItsReadyButtonAgain() {
        var e = engine([listening()], grader: ReadyGrader(["Incorrect"]))
        let key = e.state.current?.key ?? ""
        e.startListening(key: key)
        e.recordPlay(key: key)
        let outcome = e.submit("wrong")
        XCTAssertEqual(outcome?.requeued, true)
        XCTAssertEqual(e.state.current?.awaitingFirstPlay, true)
    }

    func testThePressIsKeptInASavedDraftAndOldDraftsReadAsUnpressed() throws {
        var e = engine([listening()])
        e.startListening(key: e.state.current?.key ?? "")
        let data = try JSONEncoder().encode(e.state)
        let restored = try JSONDecoder().decode(LessonState.self, from: data)
        XCTAssertEqual(restored.current?.awaitingFirstPlay, false)

        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(e.state.current)) as? [String: Any])
        json.removeValue(forKey: "listenStarted")
        let old = try JSONDecoder().decode(ExerciseInstance.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertFalse(old.listenStarted)
    }

    // Session

    func testTheReadyButtonIsTheFirstPlayAtNormalSpeed() {
        let player = PlayerSpy()
        let lesson = session(volume: VolumeStub(low: false), player: player)
        lesson.startListening()
        XCTAssertEqual(player.rates, [1])
        XCTAssertEqual(lesson.engine.state.current?.awaitingFirstPlay, false, "the question shows")
        lesson.startListening()
        XCTAssertEqual(player.rates, [1], "pressed once only")
    }

    func testLowVolumeWarnsWithoutPlayingAndOkKeepsAskingWhileStillLow() {
        let player = PlayerSpy()
        let volume = VolumeStub(low: true)
        let lesson = session(volume: volume, player: player)
        lesson.startListening()
        XCTAssertEqual(lesson.volumeWarning, .low)
        XCTAssertTrue(player.rates.isEmpty)
        XCTAssertEqual(lesson.engine.state.current?.awaitingFirstPlay, true, "still on the ready screen")

        lesson.confirmLowVolume()
        XCTAssertNil(lesson.volumeWarning)
        XCTAssertTrue(player.rates.isEmpty, "Ok doesn't play")
        lesson.startListening()
        XCTAssertEqual(lesson.volumeWarning, .low, "still low: asks again")

        lesson.confirmLowVolume()
        volume.isLow = false
        lesson.startListening()
        XCTAssertNil(lesson.volumeWarning)
        XCTAssertEqual(player.rates, [1])
    }

    func testIgnoreLetsTheNextTapThroughThenWarnsAgain() {
        let player = PlayerSpy()
        let lesson = session(volume: VolumeStub(low: true), player: player)
        lesson.startListening()
        lesson.ignoreLowVolume()
        XCTAssertEqual(lesson.volumeWarning, .ignoreHowLong)
        lesson.ignoreLowVolumeOnce()
        XCTAssertNil(lesson.volumeWarning)
        XCTAssertTrue(player.rates.isEmpty, "Ignore doesn't play")

        lesson.startListening()
        XCTAssertEqual(player.rates, [1])
        lesson.playListening(slow: false)
        XCTAssertEqual(lesson.volumeWarning, .low)
        XCTAssertEqual(player.rates, [1])
    }

    func testIgnoreForRestOfThisLessonStopsTheWarning() {
        let player = PlayerSpy()
        let lesson = session(volume: VolumeStub(low: true), player: player)
        lesson.startListening()
        lesson.ignoreLowVolume()
        lesson.ignoreLowVolumeForLesson()
        lesson.startListening()
        lesson.playListening(slow: false)
        lesson.playListening(slow: true)
        XCTAssertNil(lesson.volumeWarning)
        XCTAssertEqual(player.rates.count, 3)
    }

    func testNoVolumeReaderNeverWarns() {
        let player = PlayerSpy()
        let lesson = session(volume: nil, player: player)
        lesson.startListening()
        XCTAssertNil(lesson.volumeWarning)
        XCTAssertEqual(player.rates, [1])
    }

    // Copy

    func testCopy() {
        XCTAssertEqual(ListenReadyCopy.title(completed: 2), "Question 3")
        XCTAssertEqual(ListenReadyCopy.caption(paysXp: true), "Tap to listen. Your first play is worth the most XP.")
        XCTAssertEqual(ListenReadyCopy.caption(paysXp: false), "Tap to listen.")
        XCTAssertEqual(ListenReadyCopy.ignoreTitle, "Ignore low volume warning?")
        XCTAssertEqual(ListenReadyCopy.ignoreForLesson, "Ignore for rest of this lesson")
    }
}
