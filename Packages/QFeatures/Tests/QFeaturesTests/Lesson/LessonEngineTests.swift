import XCTest
import QModel
import QDomain
@testable import QFeatures

private final class FakeGrader: Grader {
    var verdicts: [String]
    var requests: [GraderRequest] = []
    var erroring = false
    init(_ verdicts: [String]) { self.verdicts = verdicts }

    func gradeEnvelope(_ request: GraderRequest) -> GraderResponse {
        requests.append(request)
        if erroring { return GraderResponse(verdict: nil, error: "boom") }
        let v = verdicts.isEmpty ? "Correct" : verdicts.removeFirst()
        return GraderResponse(verdict: v, matchedAnswer: request.acceptedAnswers.first, correct: v == "Correct", acceptedWithCorrection: v == "AcceptedWithCorrection", xp: 0)
    }

    func xp(verdict: String, attempt: Int, usedHint: Bool, retype: Bool, retypeNumber: Int?) -> Int { 0 }
}

final class LessonEngineTests: XCTestCase {
    private func exercise(_ answer: String) -> ExerciseArtifact {
        ExerciseArtifact(type: .typeIn, scriptMode: .native, prompt: "p", answer: [answer], tags: [answer])
    }

    private func engine(_ answers: [String], grader: Grader?) -> LessonEngine {
        let skill = SkillArtifact(id: "s", title: "S", exercises: answers.map { exercise($0) })
        let instances = buildInstances(skills: [(ref: SkillRef(unitKey: "u", skillKey: "s"), skill: skill)], cards: [:])
        return LessonEngine(state: LessonState(queue: instances), courseCode: "fa", grader: grader)
    }

    private func keys(_ e: LessonEngine) -> [String] { e.state.queue.map { $0.exercise.answer[0] } }

    func testBuildsOneInstancePerExerciseInOrder() {
        let e = engine(["a", "b", "c"], grader: nil)
        XCTAssertEqual(keys(e), ["a", "b", "c"])
        XCTAssertEqual(e.state.queue[1].key, "u/s/1")
        XCTAssertEqual(e.state.totalCount, 3)
    }

    func testCorrectMovesOnAndScoresTen() {
        var e = engine(["a", "b"], grader: FakeGrader(["Correct"]))
        let outcome = e.submit("a")
        XCTAssertEqual(outcome?.xpGained, 10)
        XCTAssertEqual(keys(e), ["b"])
        XCTAssertEqual(e.state.firstTryCorrect, 1)
        XCTAssertEqual(e.state.firstTryPoints, 1)
    }

    func testWrongAnswerComesBackThreeLaterAndRecorded() {
        var e = engine(["a", "b", "c", "d", "e"], grader: FakeGrader(["Incorrect"]))
        let outcome = e.submit("x")
        XCTAssertEqual(outcome?.requeued, true)
        XCTAssertEqual(keys(e), ["b", "c", "d", "a", "e"])
        XCTAssertEqual(e.state.queue[3].attempt, 1)
        XCTAssertEqual(e.state.items.count, 1)
        XCTAssertEqual(e.state.items[0].item.attempt, 1)
        XCTAssertEqual(e.state.firstTryPoints, 0)
        XCTAssertEqual(e.state.xp, 0)
    }

    func testNearTheEndARetryGoesLast() {
        var e = engine(["a", "b"], grader: FakeGrader(["Incorrect"]))
        e.submit("x")
        XCTAssertEqual(keys(e), ["b", "a"])
    }

    func testSecondWrongAttemptIsNotRequeued() {
        var e = engine(["a"], grader: FakeGrader(["Incorrect", "Incorrect"]))
        e.submit("x")
        let second = e.submit("y")
        XCTAssertEqual(second?.requeued, false)
        XCTAssertTrue(e.state.finished)
        XCTAssertEqual(e.state.items.map { $0.item.attempt }, [1, 2])
    }

    func testRetryCorrectEarnsThreeAndNoFirstTryCredit() {
        var e = engine(["a"], grader: FakeGrader(["Incorrect", "Correct"]))
        e.submit("x")
        let second = e.submit("a")
        XCTAssertEqual(second?.xpGained, 3)
        XCTAssertEqual(e.state.firstTryCorrect, 0)
    }

    func testRetryEarnsHalfCreditTowardTheScoreButNotFirstTryPoints() {
        var e = engine(["a"], grader: FakeGrader(["Incorrect", "Correct"]))
        e.submit("x")
        e.submit("a")
        XCTAssertEqual(e.state.firstTryPoints, 0)
        XCTAssertEqual(e.state.score, 0.5)
    }

    func testCorrectedRetryEarnsQuarterCredit() {
        var e = engine(["a"], grader: FakeGrader(["Incorrect", "AcceptedWithCorrection"]))
        e.submit("x")
        e.submit("a")
        XCTAssertEqual(e.state.score, 0.25)
    }

    func testUncheckedRetryLeavesCompletionToTheServer() {
        let fake = FakeGrader(["Incorrect"])
        var e = engine(["a"], grader: fake)
        e.submit("x")
        fake.erroring = true
        e.submit("a")
        XCTAssertEqual(e.state.uncheckedFirstTries, 1)
        XCTAssertNil(e.state.localLessonCompleted(exerciseCountBySkill: ["s": 1]))
    }

    func testScoreIsAveragedOverExercisesAnsweredViaLessonScore() {
        var e = engine(["a", "b"], grader: FakeGrader(["Correct", "Incorrect", "Correct"]))
        e.submit("a")
        e.submit("x")
        e.submit("b")
        // a = 1, b right on attempt 2 = 0.5.
        XCTAssertEqual(e.state.score, 0.75)

        // An exercise never answered doesn't dilute the average.
        let queue = engine(["a", "b"], grader: nil).state.queue
        let feedback = AnswerFeedback(verdict: .correct, note: nil, xp: 0, separators: nil)
        let one = LessonState(queue: queue).answer(feedback, submittedText: "a")!.state
        XCTAssertEqual(one.score, 1)
    }

    func testCorrectedAnswerIsHalfPointAndSevenXpHintHalves() {
        var e = engine(["a", "b"], grader: FakeGrader(["AcceptedWithCorrection", "Correct"]))
        XCTAssertEqual(e.submit("a")?.xpGained, 7)
        XCTAssertEqual(e.submit("b", usedHint: true)?.xpGained, 5)
        XCTAssertEqual(e.state.firstTryPoints, 1.5)
        XCTAssertEqual(e.state.score, 0.75)
    }

    func testDeferredGradingWhenNoGrader() {
        var e = engine(["a", "b"], grader: nil)
        let outcome = e.submit("a")
        XCTAssertEqual(outcome?.feedback.verdict, .pending)
        XCTAssertEqual(outcome?.xpGained, 0)
        XCTAssertEqual(outcome?.requeued, false)
        XCTAssertEqual(e.state.uncheckedFirstTries, 1)
        XCTAssertEqual(keys(e), ["b"])
    }

    func testGraderErrorAndGradingOffAreDeferred() {
        let fake = FakeGrader([])
        fake.erroring = true
        var e = engine(["a"], grader: fake)
        XCTAssertEqual(e.submit("a")?.feedback.verdict, .pending)

        let ok = FakeGrader([])
        var off = engine(["a"], grader: ok)
        off.gradingOnDevice = false
        XCTAssertEqual(off.submit("a")?.feedback.verdict, .pending)
        XCTAssertTrue(ok.requests.isEmpty)
    }

    func testGraderReceivesGraderSpelling() {
        let fake = FakeGrader(["Correct"])
        var e = engine(["a"], grader: fake)
        e.submit("a")
        XCTAssertEqual(fake.requests.first?.exerciseType, "TypeIn")
        XCTAssertEqual(fake.requests.first?.scriptMode, "Native")
        XCTAssertEqual(fake.requests.first?.acceptedAnswers, ["a"])
    }

    func testCompletionPayloadAndPassMark() {
        var e = engine(["a", "b", "c", "d"], grader: FakeGrader(["Correct", "Correct", "Correct", "Incorrect", "Correct"]))
        // d is missed once, requeued, then answered again; 3 right first time, d half credit on the retry.
        for text in ["a", "b", "c", "x", "d"] { e.submit(text) }
        XCTAssertTrue(e.state.finished)
        let when = Date(timeIntervalSince1970: 1_000)
        var n = 0
        guard let done = e.completion(courseCode: "fa", courseVersion: 7, occurredAt: when, exerciseCountBySkill: ["s": 4], newId: { n += 1; return "id\(n)" }) else { return XCTFail("finished lesson completes") }
        XCTAssertEqual(done.sessions.count, 1)
        let s = done.sessions[0]
        XCTAssertEqual(s.submissionId, "id1")
        XCTAssertEqual(s.courseCode, "fa")
        XCTAssertEqual(s.courseVersion, 7)
        XCTAssertEqual(s.unitKey, "u")
        XCTAssertEqual(s.skillKey, "s")
        XCTAssertEqual(s.occurredAt, when)
        XCTAssertTrue(s.completed)
        XCTAssertEqual(s.items.count, 5)
        XCTAssertEqual(done.locallyCompleted, true)
        XCTAssertEqual(done.score, 0.875)
    }

    func testBelowPassMarkAndUncheckedLeaveCompletion() {
        var low = engine(["a", "b"], grader: FakeGrader(["Incorrect", "Incorrect", "Incorrect", "Incorrect"]))
        for text in ["x", "y", "x", "y"] { low.submit(text) }
        XCTAssertEqual(low.state.localLessonCompleted(exerciseCountBySkill: ["s": 2]), false)

        var deferred = engine(["a"], grader: nil)
        deferred.submit("a")
        XCTAssertNil(deferred.state.localLessonCompleted(exerciseCountBySkill: ["s": 1]))
    }

    func testCountsKeyedByUnitAndSkillAreNotSharedAcrossUnits() {
        var e = engine(["a", "b"], grader: FakeGrader(["Correct", "Correct"]))
        for text in ["a", "b"] { e.submit(text) }
        // Skill "s" in unit "u" has 2 exercises and both were answered; a same-named skill elsewhere with 5 must not count.
        XCTAssertEqual(e.state.localLessonCompleted(exerciseCountBySkill: ["u/s": 2, "v/s": 5]), true)
        XCTAssertEqual(e.state.localLessonCompleted(exerciseCountBySkill: ["u/s": 3]), false)
    }

    func testPracticeSubmitsNothing() {
        let skill = SkillArtifact(id: "s", title: "S", exercises: [exercise("a")])
        let instances = buildInstances(skills: [(ref: SkillRef(unitKey: nil, skillKey: "s"), skill: skill)], cards: [:])
        var e = LessonEngine(state: LessonState(queue: instances, practice: true), courseCode: "fa", grader: FakeGrader(["Correct"]))
        e.submit("a")
        let done = e.completion(courseCode: "fa", courseVersion: 1, occurredAt: Date(), exerciseCountBySkill: ["s": 1])
        XCTAssertTrue(done?.sessions.isEmpty ?? false)
        XCTAssertNil(done?.locallyCompleted)
    }

    func testRestartAfterPracticeAgainStillCountsOnRetake() {
        var e = engine(["a"], grader: FakeGrader(["Correct", "Correct", "Correct"]))
        let again = e.state.queue
        e.submit("a")
        e.restart(again, practice: true)
        XCTAssertTrue(e.state.practice)
        e.submit("a")
        e.restart(again, practice: false)
        XCTAssertFalse(e.state.practice)
        e.submit("a")
        XCTAssertEqual(e.completion(courseCode: "fa", courseVersion: 1, occurredAt: Date(), exerciseCountBySkill: ["s": 1])?.sessions.count, 1)
    }

    func testRestartOfPracticeSessionStaysPractice() {
        let skill = SkillArtifact(id: "s", title: "S", exercises: [exercise("a")])
        let instances = buildInstances(skills: [(ref: SkillRef(unitKey: nil, skillKey: "s"), skill: skill)], cards: [:])
        var e = LessonEngine(state: LessonState(queue: instances, practice: true), courseCode: "fa", grader: nil)
        e.restart(instances, practice: false)
        XCTAssertTrue(e.state.practice)
    }

    func testRestoredPracticeAgainRoundKeepsRetakeCounted() throws {
        var e = engine(["a"], grader: FakeGrader(["Correct", "Correct", "Correct"]))
        let again = e.state.queue
        e.submit("a")
        e.restart(again, practice: true)
        // process death mid practice-again round
        let back = try JSONDecoder().decode(LessonState.self, from: JSONEncoder().encode(e.state))
        XCTAssertTrue(back.practice)
        var restored = LessonEngine(state: back, courseCode: "fa", grader: FakeGrader(["Correct"]))
        restored.restart(again, practice: false)
        XCTAssertFalse(restored.state.practice)
        restored.submit("a")
        XCTAssertEqual(restored.completion(courseCode: "fa", courseVersion: 1, occurredAt: Date(), exerciseCountBySkill: ["s": 1])?.sessions.count, 1)
        // an old saved state without the field falls back to its practice flag
        var legacy = LessonEngine(state: LessonState(queue: again, practice: true), courseCode: "fa", grader: nil, sessionPractice: nil)
        legacy.restart(again, practice: false)
        XCTAssertTrue(legacy.state.practice)
        // an explicit session flag wins over the state's round flag
        var planned = LessonEngine(state: LessonState(queue: again, practice: true), courseCode: "fa", grader: nil, sessionPractice: false)
        planned.restart(again, practice: false)
        XCTAssertFalse(planned.state.practice)
    }

    func testCompletionIdsAreStableAcrossCallsAndRestoredState() throws {
        var e = engine(["a", "b"], grader: FakeGrader(["Correct", "Correct"]))
        e.submit("a")
        e.submit("b")
        var n = 0
        let first = e.completion(courseCode: "fa", courseVersion: 1, occurredAt: Date(), exerciseCountBySkill: ["s": 2], newId: { n += 1; return "id\(n)" })
        let second = e.completion(courseCode: "fa", courseVersion: 1, occurredAt: Date(), exerciseCountBySkill: ["s": 2], newId: { n += 1; return "id\(n)" })
        XCTAssertEqual(first?.sessions.map { $0.submissionId }, ["id1"])
        XCTAssertEqual(second?.sessions.map { $0.submissionId }, ["id1"])
        let back = try JSONDecoder().decode(LessonState.self, from: JSONEncoder().encode(e.state))
        var restored = LessonEngine(state: back, courseCode: "fa", grader: nil)
        let third = restored.completion(courseCode: "fa", courseVersion: 1, occurredAt: Date(), exerciseCountBySkill: ["s": 2], newId: { n += 1; return "id\(n)" })
        XCTAssertEqual(third?.sessions.map { $0.submissionId }, ["id1"])
    }

    func testCompletionRefusedUntilFinished() {
        var e = engine(["a", "b"], grader: FakeGrader(["Correct"]))
        e.submit("a")
        XCTAssertNil(e.completion(courseCode: "fa", courseVersion: 1, occurredAt: Date(), exerciseCountBySkill: ["s": 2]))
        XCTAssertNil(e.state.submissionIds)
    }

    func testDueTagFilterAndStateRoundTrip() throws {
        let skill = SkillArtifact(id: "s", title: "S", exercises: [exercise("a"), exercise("b")])
        let due = buildInstances(skills: [(ref: SkillRef(unitKey: "u", skillKey: "s"), skill: skill)], cards: [:], dueTags: ["b"])
        XCTAssertEqual(due.map { $0.exercise.answer[0] }, ["b"])

        var e = engine(["a", "b"], grader: FakeGrader(["Incorrect"]))
        e.submit("x")
        let data = try JSONEncoder().encode(e.state)
        let back = try JSONDecoder().decode(LessonState.self, from: data)
        XCTAssertEqual(back, e.state)
    }

    func testInstancesCarryTheirSkillsNewLexemes() throws {
        let fresh = SkillArtifact(id: "s", title: "S", exercises: [exercise("a")], newLexemes: ["a<n>"])
        let old = SkillArtifact(id: "t", title: "T", exercises: [exercise("b")])
        let built = buildInstances(skills: [(ref: SkillRef(unitKey: "u", skillKey: "s"), skill: fresh), (ref: SkillRef(unitKey: "u", skillKey: "t"), skill: old)], cards: [:])
        XCTAssertEqual(built.map { $0.newLexemes }, [["a<n>"], []])

        // A draft saved before new words has no `newLexemes`.
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(built[0])) as! [String: Any]
        json.removeValue(forKey: "newLexemes")
        let draft = try JSONDecoder().decode(ExerciseInstance.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertEqual(draft.newLexemes, [])
    }

    func testDropFromQueueForStory() {
        var e = engine(["a", "b"], grader: FakeGrader(["Incorrect"]))
        e.submit("x")
        e.dropFromQueue(key: "u/s/0")
        XCTAssertEqual(keys(e), ["b"])
    }

    func testXpForAnswerRounding() {
        XCTAssertEqual(xpForAnswer(.correct, attempt: 1, usedHint: true), 5)
        XCTAssertEqual(xpForAnswer(.acceptedWithCorrection, attempt: 1, usedHint: true), 4)
        XCTAssertEqual(xpForAnswer(.correct, attempt: 2, usedHint: true), 2)
        XCTAssertEqual(xpForAnswer(.incorrect, attempt: 1, usedHint: false), 0)
    }

    // The local fallback must price every answer as the grader does (backend xp-vectors.json, 21 Persian rows).
    func testFallbackXpAgreesWithGraderVectors() {
        let rows: [(AnswerVerdict, Int, Bool, Bool, Int, Int)] = [
            (.correct, 1, false, false, 1, 10),
            (.acceptedWithCorrection, 1, false, false, 1, 7),
            (.acceptedWithCorrection, 1, false, false, 1, 7),
            (.correct, 2, false, false, 1, 3),
            (.correct, 5, false, false, 1, 3),
            (.acceptedWithCorrection, 3, false, false, 1, 3),
            (.correct, 1, false, true, 1, 2),
            (.acceptedWithCorrection, 1, false, true, 1, 2),
            (.correct, 2, false, true, 1, 2),
            (.correct, 2, false, true, 2, 1),
            (.acceptedWithCorrection, 3, false, true, 2, 1),
            (.correct, 3, false, true, 3, 0),
            (.incorrect, 1, false, false, 1, 0),
            (.incorrect, 2, true, false, 1, 0),
            (.incorrect, 1, false, true, 1, 0),
            (.correct, 1, true, false, 1, 5),
            (.acceptedWithCorrection, 1, true, false, 1, 4),
            (.correct, 2, true, false, 1, 2),
            (.acceptedWithCorrection, 2, true, false, 1, 2),
            (.correct, 1, true, true, 1, 1),
            (.correct, 2, true, true, 2, 1),
        ]
        XCTAssertEqual(rows.count, 21)
        for (verdict, attempt, hint, retype, retypeNumber, xp) in rows {
            XCTAssertEqual(xpForAnswer(verdict, attempt: attempt, usedHint: hint, retype: retype, retypeNumber: retypeNumber), xp, "\(verdict) attempt \(attempt) hint \(hint) retype \(retype) #\(retypeNumber)")
        }
    }

    // A grader that priced the answer is authoritative; one that did not (older build) falls back.
    func testEngineTakesGraderXpWhenPricedAndFallsBackOtherwise() {
        let e = engine(["a"], grader: nil)
        let priced = AnswerFeedback(verdict: .correct, note: nil, xp: 4, separators: nil, xpBase: 4, xpReasons: ["retry"], xpLines: ["Right on a retry"])
        XCTAssertEqual(e.state.answer(priced, submittedText: "a")?.xpGained, 4)
        let unpriced = AnswerFeedback(verdict: .correct, note: nil, xp: 4, separators: nil)
        XCTAssertEqual(e.state.answer(unpriced, submittedText: "a")?.xpGained, 10)
    }
}
