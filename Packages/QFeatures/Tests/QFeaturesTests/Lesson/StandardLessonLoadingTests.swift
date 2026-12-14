import XCTest
import QModel
import QDomain
import QNetwork
import QData
@testable import QFeatures

private final class Calls: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [String] = []
    var values: [String] {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }

    func add(_ value: String) {
        lock.lock()
        stored.append(value)
        lock.unlock()
    }
}

private func word(_ text: String) -> ExerciseArtifact {
    ExerciseArtifact(type: .wordBank, scriptMode: .native, prompt: "p-\(text)", tiles: [text], answer: [text], tags: [text])
}

private func lesson(_ key: String, count: Int = 2) -> SkillArtifact {
    SkillArtifact(id: key, title: key, exercises: (0..<count).map { word("\(key)\($0)") })
}

private func plan(version: Int, _ skills: [(String, String)]) -> SessionPlanResponse {
    SessionPlanResponse(
        courseVersion: version, skills: skills.map { SkillRef(unitKey: $0.0, skillKey: $0.1) },
        reviewTags: [], newTags: [], prefetchTags: [])
}

private func ref(_ version: Int) -> CourseRef {
    CourseRef(code: "fa", version: version, manifestSha256: "sha\(version)")
}

/// A loader whose content is keyed "v<version>/<unit>/<skill>".
private func makeLoader(
    pins: @escaping @Sendable () -> CourseRef,
    files: [String: SkillArtifact],
    downloaded: Set<Int>,
    planned: SessionPlanResponse,
    calls: Calls = Calls(),
    position: PositionRef? = PositionRef(unitKey: "u1", skillKey: "a"),
    completed: Set<String> = []
) -> LiveLessonSetupLoader {
    let content = LessonContentSource(
        skill: { course, unitKey, skillKey in files["v\(course.version)/\(unitKey)/\(skillKey)"] },
        skillAtPath: { _, _ in nil },
        themes: { _ in nil },
        isDownloaded: { course in downloaded.contains(course.version) },
        newestDownloaded: { _, below in downloaded.filter { $0 < below }.max().map { ref($0) } },
        findSkill: { course, skillKey in
            files.keys.sorted().compactMap { key -> String? in
                let parts = key.split(separator: "/").map(String.init)
                guard parts.count == 3, parts[0] == "v\(course.version)", parts[2] == skillKey else { return nil }
                return parts[1]
            }.first
        }
    )
    return LiveLessonSetupLoader(
        course: { pins() },
        userId: { "user-1" },
        cards: { _ in [:] },
        plan: { _, _ in throw URLError(.badServerResponse) },
        content: content,
        position: { position },
        sessionPlan: { course, at in
            calls.add("plan v\(course.version) at \(at?.skillKey ?? "-")")
            return planned
        },
        lessonPlan: { course, key in
            calls.add("lesson v\(course.version) \(key)")
            return planned
        },
        completedLessons: { code in code == "fa" ? completed : [] }
    )
}

final class StandardLessonLoadingTests: XCTestCase {
    func testCursorLessonPlaysTheTappedSkillWhenThePlanHasItElseTheFirst() async throws {
        let calls = Calls()
        let files = ["v4/u1/a": lesson("a"), "v4/u1/b": lesson("b", count: 3)]
        let loader = makeLoader(
            pins: { ref(4) }, files: files, downloaded: [4], planned: plan(version: 4, [("u1", "a"), ("u1", "b")]), calls: calls)
        let tapped = try await loader.setup(for: LessonRoute(unitKey: "u1", skillKey: "b"))
        XCTAssertEqual(tapped?.instances.map { $0.key }, ["u1/b/0", "u1/b/1", "u1/b/2"])
        XCTAssertEqual(tapped?.courseVersion, 4)
        XCTAssertEqual(tapped?.exerciseCountBySkill, ["b": 3])
        XCTAssertEqual(tapped?.practice, false)
        XCTAssertEqual(calls.values, ["plan v4 at a"])

        let other = try await loader.setup(for: LessonRoute(unitKey: "u1", skillKey: "z"))
        XCTAssertEqual(other?.instances.map { $0.key }, ["u1/a/0", "u1/a/1"])
    }

    func testPracticePlaysTheTappedSkillWholeFromDiskAndIsNotSubmitted() async throws {
        let calls = Calls()
        let loader = makeLoader(
            pins: { ref(4) }, files: ["v4/u1/a": lesson("a", count: 3)], downloaded: [4],
            planned: plan(version: 4, [("u1", "z")]), calls: calls)
        let setup = try await loader.setup(for: LessonRoute(unitKey: "u1", skillKey: "a", practice: true))
        XCTAssertEqual(setup?.practice, true)
        XCTAssertEqual(setup?.instances.map { $0.key }, ["u1/a/0", "u1/a/1", "u1/a/2"])
        XCTAssertEqual(setup?.courseVersion, 4)
        XCTAssertTrue(calls.values.isEmpty, "practice needs no plan")
    }

    func testAPassedOverForkAlternateIsGradedUnlessCompletedSince() async throws {
        let calls = Calls()
        let files = ["v4/u1/a": lesson("a", count: 3)]
        let route = LessonRoute(unitKey: "u1", skillKey: "a", practice: true, firstAttempt: true)
        let first = makeLoader(pins: { ref(4) }, files: files, downloaded: [4], planned: plan(version: 4, [("u1", "z")]), calls: calls)
        let graded = try await first.setup(for: route)
        XCTAssertEqual(graded?.practice, false)
        XCTAssertEqual(graded?.instances.map { $0.key }, ["u1/a/0", "u1/a/1", "u1/a/2"])
        XCTAssertEqual(graded?.courseVersion, 4)
        XCTAssertTrue(calls.values.isEmpty, "played whole, not planned")

        let since = makeLoader(pins: { ref(4) }, files: files, downloaded: [4], planned: plan(version: 4, [("u1", "z")]), completed: ["a"])
        let replay = try await since.setup(for: route)
        XCTAssertEqual(replay?.practice, true)
    }

    func testAPracticeReplayLeavesOutWhatItCannotPlayButASubmittedOneDeclines() throws {
        let unknown = ExerciseArtifact(type: .unknown, scriptMode: .native, prompt: "p", answer: ["x"])
        let skill = SkillArtifact(id: "a", title: "a", exercises: [word("a0"), unknown, word("a2")])
        let instances = buildInstances(skills: [(ref: SkillRef(unitKey: "u1", skillKey: "a"), skill: skill)], cards: [:])
        let practice = LessonSetup(courseCode: "fa", courseVersion: 4, instances: instances, practice: true)
        let route = LessonRoute(unitKey: "u1", skillKey: "a", practice: true)
        XCTAssertEqual(try LessonEnvironment.screened(practice, route: route).instances.map { $0.key }, ["u1/a/0", "u1/a/2"])
        // A first attempt the loader graded is submitted, so it is declined like any lesson.
        var graded = practice
        graded.practice = false
        let first = LessonRoute(unitKey: "u1", skillKey: "a", practice: true, firstAttempt: true)
        XCTAssertThrowsError(try LessonEnvironment.screened(graded, route: first)) { error in
            XCTAssertEqual(error as? LessonLoadError, .unplayable)
        }
    }

    func testStowedRetryIsPlannedByName() async throws {
        let calls = Calls()
        let loader = makeLoader(
            pins: { ref(4) }, files: ["v4/u2/s": lesson("s")], downloaded: [4],
            planned: plan(version: 4, [("u2", "s")]), calls: calls)
        let setup = try await loader.setup(for: LessonRoute(unitKey: "u2", skillKey: "s", stowedRetry: true))
        XCTAssertEqual(setup?.instances.map { $0.key }, ["u2/s/0", "u2/s/1"])
        XCTAssertEqual(calls.values, ["lesson v4 s"])
    }

    func testPlanOnANewerVersionUsesTheRefreshedPinOnceItIsOnDisk() async throws {
        let reads = Calls()
        let loader = makeLoader(
            pins: {
                reads.add("read")
                return ref(reads.values.count == 1 ? 4 : 5)
            },
            files: ["v4/u1/a": lesson("a"), "v5/u1/a": lesson("a", count: 3)], downloaded: [4, 5],
            planned: plan(version: 5, [("u1", "a")]))
        let setup = try await loader.setup(for: LessonRoute(unitKey: "u1", skillKey: "a"))
        XCTAssertEqual(setup?.courseVersion, 5)
        XCTAssertEqual(setup?.instances.count, 3)
    }

    func testPlanAheadOfTheDevicePlaysTheTappedLessonFromTheOlderVersionAndSubmitsUnderIt() async throws {
        // The pin is v5 but only v4 is on disk; the cursor has moved to a lesson v4 lacks.
        let loader = makeLoader(
            pins: { ref(5) }, files: ["v4/u1/a": lesson("a"), "v4/u1/b": lesson("b")], downloaded: [4],
            planned: plan(version: 5, [("u1", "new")]))
        let setup = try await loader.setup(for: LessonRoute(unitKey: "u1", skillKey: "b"))
        XCTAssertEqual(setup?.courseVersion, 4)
        XCTAssertEqual(setup?.instances.map { $0.key }, ["u1/b/0", "u1/b/1"])
    }

    func testOlderVersionFindsTheTappedLessonOnAnotherUnit() async throws {
        // In v4 lesson b sat on u0; the pin's v5 moved it to u1, which is the unit the route names.
        let loader = makeLoader(
            pins: { ref(5) }, files: ["v4/u0/b": lesson("b", count: 3)], downloaded: [4],
            planned: plan(version: 5, [("u1", "new")]))
        let setup = try await loader.setup(for: LessonRoute(unitKey: "u1", skillKey: "b"))
        XCTAssertEqual(setup?.courseVersion, 4)
        XCTAssertEqual(setup?.instances.map { $0.key }, ["u0/b/0", "u0/b/1", "u0/b/2"])
    }

    func testOlderVersionWithoutTheLessonWaitsForTheUpdate() async {
        let loader = makeLoader(
            pins: { ref(5) }, files: ["v4/u1/a": lesson("a")], downloaded: [4],
            planned: plan(version: 5, [("u1", "new")]))
        do {
            _ = try await loader.setup(for: LessonRoute(unitKey: "u1", skillKey: "gone"))
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error as? LessonLoadError, .needsCourseUpdate)
            XCTAssertEqual(LessonScreenLogic.loadFailureMessage(for: error), "This opens once your course update has downloaded.")
        }
    }

    func testPlanOnAVersionTheDeviceCannotPlayTellsTheLearnerTheCourseWasUpdated() async {
        let loader = makeLoader(
            pins: { ref(4) }, files: [:], downloaded: [],
            planned: plan(version: 5, [("u1", "a")]))
        do {
            _ = try await loader.setup(for: LessonRoute(unitKey: "u1", skillKey: "a"))
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual(error as? LessonLoadError, .courseUpdated)
        }
    }
}

private final class PrefsServer: PrefsAPI, @unchecked Sendable {
    private let lock = NSLock()
    private var stored = PrefsResponse(
        scriptMode: .native, register: .both, autoplayAudio: true, keyboardMode: .isolated, desiredRetention: 0.9, dailyGoalXp: 50)
    private var saveError: Error?
    private var savedModes: [ScriptMode] = []

    var saved: [ScriptMode] {
        lock.lock()
        defer { lock.unlock() }
        return savedModes
    }

    func failSaves(with error: Error?) {
        lock.lock()
        saveError = error
        lock.unlock()
    }

    func fetch() async throws -> PrefsResponse {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }

    func save(_ request: UpdatePrefsRequest) async throws -> PrefsResponse {
        lock.lock()
        defer { lock.unlock() }
        if let saveError { throw saveError }
        savedModes.append(request.scriptMode)
        stored.scriptMode = request.scriptMode
        return stored
    }
}

final class LessonServerPrefsTests: XCTestCase {
    private func makeLoader(_ sync: PrefsSync) -> LiveLessonSetupLoader {
        LiveLessonSetupLoader(
            course: { CourseRef(code: "fa", version: 4, manifestSha256: "sha4") },
            userId: { "user-1" }, cards: { _ in [:] },
            plan: { _, _ in throw URLError(.badServerResponse) },
            content: LessonContentSource(skill: { _, _, _ in nil }, skillAtPath: { _, _ in nil }, themes: { _ in nil }),
            prefs: { sync })
    }

    func testServerPrefsAreReadAndTheScriptModeIsSaved() async {
        let server = PrefsServer()
        let defaults = UserDefaults(suiteName: "lesson.prefs." + UUID().uuidString)!
        let sync = PrefsSync(userId: "user-1", courseCode: "fa", api: server, defaults: defaults)
        let loader = makeLoader(sync)
        let read = await loader.serverPrefs()
        XCTAssertEqual(read, LessonServerPrefs(scriptMode: .native, keyboardMode: .isolated, autoplayAudio: true))
        await loader.saveScriptMode(.romanized)
        XCTAssertEqual(server.saved, [.romanized])
        let after = await loader.serverPrefs()
        XCTAssertEqual(after.scriptMode, .romanized)
    }

    func testAFailedScriptModeSaveIsRolledBack() async {
        let server = PrefsServer()
        let defaults = UserDefaults(suiteName: "lesson.prefs." + UUID().uuidString)!
        let sync = PrefsSync(userId: "user-1", courseCode: "fa", api: server, defaults: defaults)
        let loader = makeLoader(sync)
        _ = await loader.serverPrefs()
        server.failSaves(with: ApiError(status: 400, body: nil))
        await loader.saveScriptMode(.both)
        let rejected = await sync.prefs
        XCTAssertEqual(rejected?.scriptMode, .native)
        server.failSaves(with: ApiError(status: 401, body: nil))
        await loader.saveScriptMode(.romanized)
        let failed = await sync.prefs
        XCTAssertEqual(failed?.scriptMode, .native)
    }

    func testAnOfflineScriptModeSaveIsRolledBackNotLeftPending() async {
        let server = PrefsServer()
        let defaults = UserDefaults(suiteName: "lesson.prefs." + UUID().uuidString)!
        let sync = PrefsSync(userId: "user-1", courseCode: "fa", api: server, defaults: defaults)
        let loader = makeLoader(sync)
        _ = await loader.serverPrefs()
        server.failSaves(with: URLError(.notConnectedToInternet))
        await loader.saveScriptMode(.romanized)
        let offline = await sync.prefs
        XCTAssertEqual(offline?.scriptMode, .native)
        let pending = await sync.hasPendingEdit
        XCTAssertFalse(pending)
        // Back online, nothing old is sent.
        server.failSaves(with: nil)
        _ = try? await sync.sync()
        XCTAssertEqual(server.saved, [])
    }

    func testNoPrefsSyncMeansDefaults() async {
        let loader = LiveLessonSetupLoader(
            course: { nil }, userId: { nil }, cards: { _ in [:] },
            plan: { _, _ in throw URLError(.badServerResponse) },
            content: LessonContentSource(skill: { _, _, _ in nil }, skillAtPath: { _, _ in nil }, themes: { _ in nil }))
        let read = await loader.serverPrefs()
        XCTAssertEqual(read, LessonServerPrefs())
        await loader.saveScriptMode(.both)
    }
}
