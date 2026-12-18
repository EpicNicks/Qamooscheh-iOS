import XCTest
import QModel
import QDomain
import QNetwork
import QData
@testable import QFeatures

private struct OfflineBasics: BasicsCalling {
    func progress(courseCode: String) async throws -> BasicsProgressResponse { throw URLError(.notConnectedToInternet) }
    func complete(_ request: CompleteBasicsRequest) async throws -> CompleteBasicsResponse { throw URLError(.notConnectedToInternet) }
    func skip(_ request: SkipBasicsRequest) async throws -> SkipBasicsResponse { throw URLError(.notConnectedToInternet) }
}

private actor Attempts {
    private var count = 0
    func next() -> Int {
        count += 1
        return count
    }
}

@MainActor
final class BasicsModelTests: XCTestCase {
    private let course = CourseRef(code: "fa", version: 4, manifestSha256: "x")
    private let lessons = [BasicsLesson(key: "a", title: "A"), BasicsLesson(key: "b", title: "B")]

    private func prefs() -> LocalPrefsStore {
        LocalPrefsStore(defaults: UserDefaults(suiteName: "basics-\(UUID().uuidString)")!)
    }

    private func services(load: @escaping @Sendable (CourseRef) async throws -> BasicsCourse?) -> BasicsServices {
        BasicsServices(
            repository: BasicsRepository(api: OfflineBasics(), store: InMemoryContentStore(), currentUserId: { "u" }),
            userId: { "u" }, load: load)
    }

    private func wait(_ condition: () -> Bool) async {
        for _ in 0..<300 where !condition() { try? await Task.sleep(nanoseconds: 10_000_000) }
    }

    private func opened(_ prefs: LocalPrefsStore) async -> BasicsModel {
        let lessons = self.lessons
        let model = BasicsModel(services: services { BasicsCourse(course: $0, lessons: lessons) }, prefs: prefs)
        model.open(course)
        await wait { if case .ready = model.state { return true } else { return false } }
        return model
    }

    private func statuses(_ model: BasicsModel) -> [String: BasicsStatus]? {
        if case .ready(_, let statuses) = model.state { return statuses }
        return nil
    }

    func testOfflineFinishesAndSkipsShowAtOnce() async {
        let model = await opened(prefs())
        let result = await model.record("a", completed: true)
        XCTAssertEqual(result, .kept)
        _ = await model.record("b", completed: false)
        _ = await model.record("a", completed: false)
        XCTAssertEqual(statuses(model), ["a": .completed, "b": .skipped])
    }

    func testACourseWithoutBasicsHasNone() async {
        let model = BasicsModel(services: services { _ in nil }, prefs: prefs())
        model.open(course)
        await wait { model.state == .none }
        XCTAssertEqual(model.state, .none)
    }

    func testLessonsThatCannotBeReadYetAreTriedAgain() async {
        let attempts = Attempts()
        let lessons = self.lessons
        let model = BasicsModel(services: services { course in
            if await attempts.next() < 3 { throw BasicsContentError.unavailable }
            return BasicsCourse(course: course, lessons: lessons)
        }, prefs: prefs(), retrySeconds: 0.01)
        model.open(course)
        await wait { statuses(model) != nil }
        XCTAssertEqual(statuses(model), [:])
    }

    private var units: [PathUnit] { PathScreenFixtures.readyState().units }

    func testTheOfferStopsOnceDismissedOrStarted() async {
        let store = prefs()
        let model = await opened(store)
        let first = await model.offers(afterQuitting: "hello", units: units)
        XCTAssertTrue(first)
        let secondUnit = await model.offers(afterQuitting: "trains", units: units)
        XCTAssertFalse(secondUnit)
        await model.dismissOffer()
        let dismissed = await model.offers(afterQuitting: "hello", units: units)
        XCTAssertFalse(dismissed)
        let other = await opened(prefs())
        _ = await other.record("a", completed: false)
        let started = await other.offers(afterQuitting: "hello", units: units)
        XCTAssertFalse(started)
    }

    func testOnlyAJourneyParsleBringsUpTheOffer() {
        XCTAssertEqual(LessonQuit.offerableSkillKey(LessonRoute(unitKey: "u1", skillKey: "s1")), "s1")
        XCTAssertNil(LessonQuit.offerableSkillKey(LessonRoute(skillKey: "s1", origin: .topic)))
        XCTAssertNil(LessonQuit.offerableSkillKey(LessonRoute.forCheckpoint(unitKey: "u1", skillKey: "s1")))
        XCTAssertNil(LessonQuit.offerableSkillKey(LessonRoute.forDeepDive(lessonKey: "s1")))
    }

    func testTheHintAndTheEnd() {
        XCTAssertEqual(basicsHint(lessons, statuses: [:]), "New to the script? Start here")
        XCTAssertEqual(basicsHint(lessons, statuses: ["b": .skipped]), "1 of 2 done")
        XCTAssertEqual(basicsHint(lessons, statuses: ["a": .completed, "b": .skipped]), "All done")
        XCTAssertEqual(basicsResultText(.sent(xp: 5)), "+5 XP")
        XCTAssertNil(basicsResultText(.sent(xp: 0)))
    }

    func testTheLettersPageIsInTheGlossary() {
        XCTAssertNotNil(basicsGlossaryPage(loadGlossary(), courseCode: "fa", ref: BasicsListView.lettersPage))
        XCTAssertNil(basicsGlossaryPage(loadGlossary(), courseCode: "fa", ref: "nowhere"))
        XCTAssertNil(basicsGlossaryPage(loadGlossary(), courseCode: "fa", ref: nil))
    }

    func testBasicsAreReadFromTheVersionOnTheDevice() async throws {
        let store = InMemoryContentStore()
        let reader = CourseContentReader(store: store)
        do {
            _ = try await BasicsServices.readBasics(course, reader: reader)
            XCTFail("nothing is on the device")
        } catch {}
        let manifest = "{\"courseCode\":\"fa\",\"version\":4,\"units\":[],\"lexemeIndexPath\":\"lexemes.json\",\"basicsPath\":\"basics.json\"}"
        try store.write(Data(manifest.utf8), to: "course/fa/v4/manifest.json")
        try store.write(Data("{\"lessons\":[{\"key\":\"a\",\"title\":\"A\"}]}".utf8), to: "course/fa/v4/basics.json")
        let found = try await BasicsServices.readBasics(course, reader: reader)
        XCTAssertEqual(found, BasicsCourse(course: course, lessons: [BasicsLesson(key: "a", title: "A")]))
    }
}
