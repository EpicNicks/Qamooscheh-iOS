import XCTest
import QModel
import QDomain
import QData
@testable import QFeatures

private struct UnitLoader: LessonSetupLoading {
    var result: LessonSetup
    var unit: Int?
    func setup(for route: LessonRoute) async throws -> LessonSetup? { result }
    func serverPrefs() async -> LessonServerPrefs { LessonServerPrefs() }
    func saveScriptMode(_ mode: ScriptMode) async {}
    func unitIndex(for route: LessonRoute) async -> Int? { unit }
}

private final class OfferLog: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [Bool] = []
    var answers: [Bool] {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }
    func add(_ turnOff: Bool) {
        lock.lock()
        stored.append(turnOff)
        lock.unlock()
    }
}

final class VowelMarksOfferTests: XCTestCase {
    private func lesson(course: String = "fa", practice: Bool = false) -> LessonSetup {
        let exercise = ExerciseArtifact(type: .wordBank, scriptMode: .native, prompt: "p", tiles: ["a"], answer: ["a"], tags: ["t"])
        let instance = ExerciseInstance(key: "u/s/0", unitKey: "u", skillKey: "s", ordinal: 0, exercise: exercise, renderType: .wordBank)
        return LessonSetup(courseCode: course, courseVersion: 1, instances: [instance], exerciseCountBySkill: ["s": 1], practice: practice)
    }

    private func makeStore() -> LocalPrefsStore {
        LocalPrefsStore(defaults: UserDefaults(suiteName: "vowel-offer-" + UUID().uuidString) ?? .standard)
    }

    private func environment(
        _ setup: LessonSetup, unit: Int?, answered: Bool?, store: LocalPrefsStore, log: OfferLog = OfferLog()
    ) -> LessonEnvironment {
        LessonEnvironment(
            loader: UnitLoader(result: setup, unit: unit),
            userId: { "u" },
            prefsStore: store,
            submit: { _, _ in .queued },
            vowelMarksOffer: VowelMarksOfferSource(
                answered: { _, _ in answered },
                answer: { _, _, turnOff in log.add(turnOff) }))
    }

    func testOnlyAGradedJourneyParsleInPersianQualifies() {
        let route = LessonRoute(unitKey: "u2", skillKey: "s")
        XCTAssertTrue(VowelMarksOfferRule.routeQualifies(route, setup: lesson()))
        XCTAssertFalse(VowelMarksOfferRule.routeQualifies(route, setup: lesson(course: "ja")))
        XCTAssertFalse(VowelMarksOfferRule.routeQualifies(route, setup: lesson(practice: true)))
        XCTAssertFalse(VowelMarksOfferRule.routeQualifies(LessonRoute.forRemix(themeIds: ["t"]), setup: lesson()))
        XCTAssertFalse(VowelMarksOfferRule.routeQualifies(LessonRoute.forDeepDive(lessonKey: "s"), setup: lesson()))
        XCTAssertFalse(VowelMarksOfferRule.routeQualifies(LessonRoute.forCheckpoint(unitKey: "u2", skillKey: "s"), setup: lesson()))
        XCTAssertFalse(VowelMarksOfferRule.routeQualifies(LessonRoute(unitKey: "u2", skillKey: "s", stowedRetry: true), setup: lesson()))
        XCTAssertFalse(VowelMarksOfferRule.routeQualifies(LessonRoute(skillKey: "s", exerciseRefs: []), setup: lesson()))
    }

    func testOfferedFromUnit2WhenTheServerSaysItWasNeverAnswered() async throws {
        let store = makeStore()
        let unit1 = try await environment(lesson(), unit: 0, answered: false, store: store)
            .makeSession(for: LessonRoute(unitKey: "u1", skillKey: "s"))
        XCTAssertEqual(unit1?.vowelMarksOffer, false)

        let unit2 = try await environment(lesson(), unit: 1, answered: false, store: store)
            .makeSession(for: LessonRoute(unitKey: "u2", skillKey: "s"))
        XCTAssertEqual(unit2?.vowelMarksOffer, true)
    }

    func testNotOfferedOfflineOnceAnsweredOrWithTheMarksOff() async throws {
        let route = LessonRoute(unitKey: "u2", skillKey: "s")
        let offline = try await environment(lesson(), unit: 1, answered: nil, store: makeStore()).makeSession(for: route)
        XCTAssertEqual(offline?.vowelMarksOffer, false)

        let answered = try await environment(lesson(), unit: 1, answered: true, store: makeStore()).makeSession(for: route)
        XCTAssertEqual(answered?.vowelMarksOffer, false)

        let marksOff = makeStore()
        marksOff.update(userId: "u") { $0.showVowelMarks = false }
        let off = try await environment(lesson(), unit: 1, answered: false, store: marksOff).makeSession(for: route)
        XCTAssertEqual(off?.vowelMarksOffer, false)
    }

    func testTurningThemOffHidesTheMarksAndRecordsTheAnswer() async throws {
        let store = makeStore()
        let log = OfferLog()
        let made = try await environment(lesson(), unit: 1, answered: false, store: store, log: log)
            .makeSession(for: LessonRoute(unitKey: "u2", skillKey: "s"))
        let session = try XCTUnwrap(made)

        session.answerVowelMarksOffer(turnOff: true)

        XCTAssertFalse(session.vowelMarksOffer)
        XCTAssertFalse(session.prefs.showVowelMarks)
        XCTAssertFalse(store.current(userId: "u").showVowelMarks)
        for _ in 0..<50 where log.answers.isEmpty { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(log.answers, [true])
    }

    func testKeepingThemLeavesTheMarksOn() async throws {
        let log = OfferLog()
        let made = try await environment(lesson(), unit: 1, answered: false, store: makeStore(), log: log)
            .makeSession(for: LessonRoute(unitKey: "u2", skillKey: "s"))
        let session = try XCTUnwrap(made)

        session.answerVowelMarksOffer(turnOff: false)

        XCTAssertFalse(session.vowelMarksOffer)
        XCTAssertTrue(session.prefs.showVowelMarks)
        for _ in 0..<50 where log.answers.isEmpty { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(log.answers, [false])
    }
}
