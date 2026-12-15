import Foundation
import QModel
import QDomain
import QNetwork
import QData

// The loader behind the lesson cover: a checkpoint (the server plans it, the skills come from disk), a story chapter
// (one skill read through), a remix of picked topics, saved-words practice, a passed lesson played again (practice) and
// a cursor lesson (GET /v1/sessions/next, one skill), on the course version actually on disk (Android LessonViewModel).

/// Why a route could not be turned into a lesson.
public enum LessonLoadError: Error, Equatable, Sendable {
    case noCourse
    case noUnit
    case contentMissing
    /// Saved practice was picked against a different course version than the one on disk, so its ordinals could point at other exercises.
    case courseVersionMismatch
    /// The plan names a course version the device doesn't have, even after a refresh.
    case courseUpdated
    /// The plan is for a newer version than the one on the device and that version has none of the planned lessons.
    case needsCourseUpdate
    /// A lesson, story or checkpoint holds an exercise this build can't play (a type it doesn't know, or a listening exercise with no recording). A submitted lesson needs every ordinal answered, so it is declined, not skipped.
    case unplayable
}

extension LessonLoadError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .courseUpdated: return "This Parsle was updated. Reopen it to continue."
        case .unplayable: return unplayableLessonMessage
        case .needsCourseUpdate: return needsCourseUpdateMessage
        default: return nil
        }
    }
}

/// Android NEEDS_COURSE_UPDATE.
public let needsCourseUpdateMessage = "This opens once your course update has downloaded."

/// What the loader is about to read, so a course downloaded in part can fetch it first.
public enum LessonContentNeed: Sendable {
    /// These skills (a ref with no unit: wherever the version has it).
    case skills([SkillRef])
    /// The theme lessons (a Repack or Deep Dive).
    case themeLessons
}

/// Course files the loader reads, as closures so tests need no disk.
public struct LessonContentSource: Sendable {
    public var skill: @Sendable (_ course: CourseRef, _ unitKey: String, _ skillKey: String) throws -> SkillArtifact?
    public var skillAtPath: @Sendable (_ course: CourseRef, _ path: String) throws -> SkillArtifact?
    public var themes: @Sendable (_ course: CourseRef) throws -> ThemeLibraryData?
    /// Whether every file of that version is on disk.
    public var isDownloaded: @Sendable (_ course: CourseRef) -> Bool
    /// The newest complete version of a course below a version, or nil.
    public var newestDownloaded: @Sendable (_ code: String, _ below: Int) -> CourseRef?
    /// The unit a lesson sits on in that version, searching every unit (Android CourseContentReader.findSkill); nil if none.
    public var findSkill: @Sendable (_ course: CourseRef, _ skillKey: String) throws -> String?
    /// Fetches what a read will need when it isn't on the device (online); a no-op for a store on disk only.
    public var prepare: @Sendable (_ course: CourseRef, _ need: LessonContentNeed) async -> Void
    /// The path's units in order; nil when the path isn't on disk.
    public var unitKeys: @Sendable (_ course: CourseRef) throws -> [String]?

    public init(
        skill: @escaping @Sendable (CourseRef, String, String) throws -> SkillArtifact?,
        skillAtPath: @escaping @Sendable (CourseRef, String) throws -> SkillArtifact?,
        themes: @escaping @Sendable (CourseRef) throws -> ThemeLibraryData?,
        isDownloaded: @escaping @Sendable (CourseRef) -> Bool = { _ in true },
        newestDownloaded: @escaping @Sendable (String, Int) -> CourseRef? = { _, _ in nil },
        findSkill: @escaping @Sendable (CourseRef, String) throws -> String? = { _, _ in nil },
        prepare: @escaping @Sendable (CourseRef, LessonContentNeed) async -> Void = { _, _ in },
        unitKeys: @escaping @Sendable (CourseRef) throws -> [String]? = { _ in nil }
    ) {
        self.prepare = prepare
        self.unitKeys = unitKeys
        self.skill = skill
        self.skillAtPath = skillAtPath
        self.themes = themes
        self.isDownloaded = isDownloaded
        self.newestDownloaded = newestDownloaded
        self.findSkill = findSkill
    }

    public static func reader(_ reader: CourseContentReader) -> LessonContentSource {
        return LessonContentSource(
            skill: { course, unitKey, skillKey in try reader.skill(course, unitKey: unitKey, skillKey: skillKey) },
            skillAtPath: { course, path in try reader.skill(course, path: path) },
            themes: { course in try reader.themeLibrary(course) },
            isDownloaded: { course in reader.isDownloaded(course) },
            newestDownloaded: { code, version in reader.newestDownloaded(code: code, below: version) },
            findSkill: { course, skillKey in
                // From the unit files alone, which are always on the device; the skill files may not be.
                try reader.unitKey(course, containing: skillKey)
            },
            prepare: { course, need in
                switch need {
                case .skills(let refs): await reader.prefetchSkills(course, skills: refs)
                case .themeLessons: await reader.prefetchThemeLessons(course)
                }
            },
            unitKeys: { course in try reader.pathUnits(course)?.map { $0.unitKey } }
        )
    }

    /// The version a lesson plays from (Android BootstrapRepository.contentCourse): the pin when it is downloaded, else
    /// the newest complete older version, else the pin.
    public func contentCourse(_ pinned: CourseRef) -> CourseRef {
        if isDownloaded(pinned) { return pinned }
        return newestDownloaded(pinned.code, pinned.version) ?? pinned
    }
}

/// The cursor's plan for a course at a position (`LessonRepository.plan`, offline falling back to the position).
public typealias SessionPlanFunction = @Sendable (_ course: CourseRef, _ position: PositionRef?) async throws -> SessionPlanResponse
/// One lesson's plan (`LessonRepository.deepDivePlan`); nil when the server doesn't know it.
public typealias LessonPlanFunction = @Sendable (_ course: CourseRef, _ lessonKey: String) async throws -> SessionPlanResponse?

/// Tells the shell that a checkpoint was passed, so it reloads the bootstrap and the path moves on.
public enum CheckpointRefresh {
    public static let notification = Notification.Name("QamooschehCheckpointPassed")

    /// Posts `notification` when the server passed the checkpoint.
    public static func announce(_ response: CheckpointSubmitResponse, center: NotificationCenter = .default) {
        if response.passed { center.post(name: notification, object: nil) }
    }
}

public struct LiveLessonSetupLoader: LessonSetupLoading {
    private let course: @Sendable () async throws -> CourseRef?
    private let userId: @Sendable () async -> String?
    private let cards: @Sendable (String) async -> [String: CardState]
    private let plan: @Sendable (_ unitKey: String, _ skillKey: String) async throws -> CheckpointPlanResponse
    private let content: LessonContentSource
    private let roughSpots: RoughSpotsSource?
    private let audio: @Sendable (CourseRef) async -> LessonAudio
    private let position: @Sendable () async -> PositionRef?
    private let sessionPlan: SessionPlanFunction
    private let lessonPlan: LessonPlanFunction
    private let prefs: @Sendable () async -> PrefsSync?
    /// The lessons this device holds as completed for a course (`CompletedLessonsStore`, Android progress.completedLessonKeys).
    private let completedLessons: @Sendable (_ courseCode: String) async -> Set<String>

    public init(
        course: @escaping @Sendable () async throws -> CourseRef?,
        userId: @escaping @Sendable () async -> String?,
        cards: @escaping @Sendable (String) async -> [String: CardState],
        plan: @escaping @Sendable (String, String) async throws -> CheckpointPlanResponse,
        content: LessonContentSource,
        roughSpots: RoughSpotsSource? = nil,
        audio: @escaping @Sendable (CourseRef) async -> LessonAudio = { _ in .none },
        position: @escaping @Sendable () async -> PositionRef? = { nil },
        sessionPlan: @escaping SessionPlanFunction = LiveLessonSetupLoader.offlinePlan,
        lessonPlan: @escaping LessonPlanFunction = LiveLessonSetupLoader.offlineLessonPlan,
        prefs: @escaping @Sendable () async -> PrefsSync? = { nil },
        completedLessons: @escaping @Sendable (String) async -> Set<String> = { _ in [] }
    ) {
        self.course = course
        self.userId = userId
        self.cards = cards
        self.plan = plan
        self.content = content
        self.roughSpots = roughSpots
        self.audio = audio
        self.position = position
        self.sessionPlan = sessionPlan
        self.lessonPlan = lessonPlan
        self.prefs = prefs
        self.completedLessons = completedLessons
    }

    /// The cursor plan with no server: the position's skill, at the course's version.
    public static let offlinePlan: SessionPlanFunction = { course, position in
        let skills = position.map { [SkillRef(unitKey: $0.unitKey, skillKey: $0.skillKey)] } ?? []
        return SessionPlanResponse(courseVersion: course.version, skills: skills, reviewTags: [], newTags: [], prefetchTags: [])
    }

    /// One lesson's plan with no server: the lesson whole, at the course's version.
    public static let offlineLessonPlan: LessonPlanFunction = { course, lessonKey in
        SessionPlanResponse(courseVersion: course.version, skills: [SkillRef(unitKey: nil, skillKey: lessonKey)], reviewTags: [], newTags: [], prefetchTags: [])
    }

    /// The production loader: course files and the card mirror under Application Support/content (where the downloader and the submit pipeline keep them).
    public static func live(
        baseURL: URL,
        clientHeader: String,
        store: SessionStore,
        pinnedCourse: @escaping @Sendable () async throws -> CourseRef?,
        position: @escaping @Sendable () async -> PositionRef? = { nil },
        prefs: @escaping @Sendable () async -> PrefsSync? = { nil },
        preferredVoice: @escaping @Sendable (_ courseCode: String) async -> String? = { _ in nil }
    ) -> LiveLessonSetupLoader {
        let client = ApiClient(baseURL: baseURL, clientHeader: clientHeader, store: store)
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let files = FileContentStore(root: support.appendingPathComponent("content", isDirectory: true))
        let cardStore = CardStateStore(store: files)
        let checkpoints = CheckpointRepository(client: client)
        let lessons = LessonRepository(client: client)
        // Lessons outside the downloaded part of the course are read from the CDN when online.
        let reader = CourseContentReader(store: RemoteContentStore(disk: files, cdnBaseURL: ContentCdn.defaultBaseURL))
        let completed = CompletedLessonsStore(store: files)
        return LiveLessonSetupLoader(
            course: pinnedCourse,
            userId: { await store.load()?.userId },
            cards: { id in await cardStore.all(userId: id) },
            plan: { unitKey, skillKey in try await checkpoints.plan(unitKey: unitKey, skillKey: skillKey) },
            content: LessonContentSource.reader(reader),
            roughSpots: LiveRoughSpotsSource(repository: RoughSpotsRepository(client: client)),
            audio: { found in
                let index = try? reader.audioIndex(found)
                let lexemes = (try? reader.lexemeIndex(found)) ?? [:]
                return LessonAudio(
                    lexemes: lexemes, voices: index?.voices.map { $0.id } ?? [],
                    preferredVoice: await preferredVoice(found.code), speakers: index?.speakers ?? [])
            },
            position: position,
            sessionPlan: { found, at in try await lessons.plan(course: found, position: at) },
            lessonPlan: { found, key in try await lessons.deepDivePlan(course: found, lessonKey: key) },
            prefs: prefs,
            completedLessons: { code in
                guard let id = await store.load()?.userId, !id.isEmpty else { return [] }
                return await completed.keys(userId: id, courseCode: code)
            }
        )
    }

    public func setup(for route: LessonRoute) async throws -> LessonSetup? {
        if route.checkpoint { return try await checkpointSetup(route) }
        if route.isRemix { return try await remixSetup(route, contents: route.remixContents ?? .all) }
        if let refs = route.exerciseRefs { return try await exercisesSetup(refs, pickedVersion: route.exerciseCourseVersion) }
        guard let pin = try await course() else { throw LessonLoadError.noCourse }
        let onDisk = content.contentCourse(pin)
        var tapped: SkillArtifact?
        if let unitKey = route.unitKey {
            await content.prepare(onDisk, .skills([SkillRef(unitKey: unitKey, skillKey: route.skillKey)]))
            tapped = try content.skill(onDisk, unitKey, route.skillKey)
            if let skill = tapped {
                switch skill.category {
                case .story:
                    return await storySetup(course: onDisk, unitKey: unitKey, skillKey: route.skillKey, skill: skill)
                case .listening:
                    return await listeningSetup(course: onDisk, unitKey: unitKey, skillKey: route.skillKey, skill: skill)
                case .unknown:
                    // A category added after this build: declined, never opened as a story or a standard lesson.
                    throw LessonLoadError.unplayable
                case .standard, .conversation, .song:
                    break
                }
            }
        }
        if route.practice {
            guard let unitKey = route.unitKey, let skill = tapped else { throw LessonLoadError.contentMissing }
            // A passed-over fork alternate is a first attempt, graded unless completed since (Android planSession PRACTICE `first`).
            var graded = false
            if route.firstAttempt {
                let held = await completedLessons(pin.code)
                graded = !held.contains(route.skillKey)
            }
            return await practiceSetup(course: onDisk, unitKey: unitKey, skillKey: route.skillKey, skill: skill, graded: graded)
        }
        return try await plannedSetup(route, pin: pin, onDisk: onDisk)
    }

    /// Where the route's lesson sits on the path: 0 for the first unit. Nil when that can't be read from disk.
    public func unitIndex(for route: LessonRoute) async -> Int? {
        guard let pin = try? await course() else { return nil }
        let onDisk = content.contentCourse(pin)
        guard let units = (try? content.unitKeys(onDisk)) ?? nil,
              let unitKey = route.unitKey ?? ((try? content.findSkill(onDisk, route.skillKey)) ?? nil) else { return nil }
        return units.firstIndex(of: unitKey)
    }

    public func serverPrefs() async -> LessonServerPrefs {
        guard let sync = await prefs() else { return LessonServerPrefs() }
        return await LessonServerPrefsSync.read(sync)
    }

    /// The pinned course's lexemes and voice order, when it is the lesson's course.
    public func lessonAudio(courseCode: String) async -> LessonAudio {
        guard let found = try? await course(), found.code == courseCode else { return .none }
        return await audio(found)
    }
    public func saveScriptMode(_ mode: ScriptMode) async {
        guard let sync = await prefs() else { return }
        await LessonServerPrefsSync.saveScriptMode(mode, sync: sync)
    }

    private func cardsForUser() async -> [String: CardState] {
        guard let id = await userId(), !id.isEmpty else { return [:] }
        return await cards(id)
    }

    /// A passed lesson again (Android PRACTICE): the tapped skill whole, from the version on disk; nothing is submitted
    /// unless `graded` (a passed-over fork alternate's first attempt), which is submitted under that version.
    private func practiceSetup(course found: CourseRef, unitKey: String, skillKey: String, skill: SkillArtifact, graded: Bool) async -> LessonSetup {
        let held = await cardsForUser()
        let ref = SkillRef(unitKey: unitKey, skillKey: skillKey)
        return LessonSetup(
            courseCode: found.code,
            courseVersion: found.version,
            instances: buildInstances(skills: [(ref: ref, skill: skill)], cards: held),
            exerciseCountBySkill: [skillKey: skill.exercises.count],
            practice: !graded
        )
    }

    /// A cursor lesson (Android CURSOR: GET /v1/sessions/next, one skill: the tapped one if planned, else the first) or a
    /// stowed lesson's retry (Android DEEP_DIVE: GET /v1/sessions/for-lesson). Played from the version the plan names, or
    /// meanwhile from an older one on disk and submitted under it (Android load: alignedCourse / olderContent / playableFrom).
    private func plannedSetup(_ route: LessonRoute, pin: CourseRef, onDisk: CourseRef) async throws -> LessonSetup? {
        let planned: SessionPlanResponse
        var refs: [SkillRef]
        if route.stowedRetry {
            guard let response = try await lessonPlan(onDisk, route.skillKey) else { throw LessonLoadError.contentMissing }
            planned = response
            refs = response.skills
        } else {
            // With no position known (offline, no bootstrap) the tapped skill stands in, so the offline plan plays it.
            var at = await position()
            if at == nil, let unitKey = route.unitKey { at = PositionRef(unitKey: unitKey, skillKey: route.skillKey) }
            planned = try await sessionPlan(onDisk, at)
            if let match = planned.skills.first(where: { $0.skillKey == route.skillKey }) {
                refs = [match]
            } else {
                refs = Array(planned.skills.prefix(1))
            }
        }
        if refs.isEmpty { return nil }
        let aligned = try await alignedCourse(onDisk: onDisk, pin: pin, plannedVersion: planned.courseVersion)
        let found = aligned.course
        let older = found.version < planned.courseVersion
        if older || (!route.stowedRetry && isBehindPin(found, pin: aligned.pin)) {
            refs = try playable(refs, in: found, route: route)
            if refs.isEmpty { throw LessonLoadError.needsCourseUpdate }
        }
        await content.prepare(found, .skills(refs.map { ref in
            SkillRef(unitKey: ref.unitKey ?? (ref.skillKey == route.skillKey ? route.unitKey : nil), skillKey: ref.skillKey)
        }))
        var skills: [(ref: SkillRef, skill: SkillArtifact)] = []
        var counts: [String: Int] = [:]
        for ref in refs {
            guard let unitKey = ref.unitKey ?? (ref.skillKey == route.skillKey ? route.unitKey : nil),
                  let skill = try content.skill(found, unitKey, ref.skillKey) else { throw LessonLoadError.contentMissing }
            skills.append((ref: SkillRef(unitKey: unitKey, skillKey: ref.skillKey), skill: skill))
            counts[ref.skillKey] = skill.exercises.count
        }
        let held = await cardsForUser()
        return LessonSetup(
            courseCode: found.code,
            courseVersion: found.version,
            instances: buildInstances(skills: skills, cards: held),
            exerciseCountBySkill: counts
        )
    }

    /// The course a planned lesson plays, which must be the version it submits under (Android alignedCourse, then
    /// olderContent): the version on disk when the plan names it; else the pin re-read once, if its content on disk now is
    /// that version; else an older version on disk to play meanwhile; else the learner is told the course was updated.
    /// Also returns the latest pin read.
    private func alignedCourse(onDisk: CourseRef, pin: CourseRef, plannedVersion: Int) async throws -> (course: CourseRef, pin: CourseRef) {
        if onDisk.version == plannedVersion { return (onDisk, pin) }
        var latest = pin
        if let refreshed = try? await course(), refreshed.code == pin.code {
            latest = refreshed
            let current = content.contentCourse(refreshed)
            if current.version == plannedVersion && content.isDownloaded(current) { return (current, latest) }
        }
        let current = content.contentCourse(latest)
        if current.code == onDisk.code && current.version < plannedVersion && content.isDownloaded(current) {
            return (current, latest)
        }
        throw LessonLoadError.courseUpdated
    }

    /// Whether the pin is a newer version of this course than the one being played.
    private func isBehindPin(_ found: CourseRef, pin: CourseRef) -> Bool {
        return pin.code == found.code && pin.version > found.version
    }

    /// The planned lessons an older version can play (Android playableFrom): a cursor lesson plays the one tapped, since
    /// the cursor may have moved to a lesson this version lacks; otherwise the planned ones it has. A lesson is found on
    /// any unit of that version (Android findSkill), the named unit first.
    private func playable(_ refs: [SkillRef], in found: CourseRef, route: LessonRoute) throws -> [SkillRef] {
        if !route.stowedRetry, let unitKey = try unit(of: route.skillKey, preferring: route.unitKey, in: found) {
            return [SkillRef(unitKey: unitKey, skillKey: route.skillKey)]
        }
        var kept: [SkillRef] = []
        for ref in refs {
            let named = ref.unitKey ?? (ref.skillKey == route.skillKey ? route.unitKey : nil)
            if let unitKey = try unit(of: ref.skillKey, preferring: named, in: found) {
                kept.append(SkillRef(unitKey: unitKey, skillKey: ref.skillKey))
            }
        }
        return kept
    }

    /// The unit `skillKey` sits on in `found`: `preferred` when the lesson is there, else wherever the version has it.
    private func unit(of skillKey: String, preferring preferred: String?, in found: CourseRef) throws -> String? {
        if let preferred = preferred, try content.findSkill(found, skillKey) == preferred || content.skill(found, preferred, skillKey) != nil {
            return preferred
        }
        return try content.findSkill(found, skillKey)
    }

    private func checkpointSetup(_ route: LessonRoute) async throws -> LessonSetup? {
        guard let unitKey = route.unitKey else { throw LessonLoadError.noUnit }
        guard var found = try await course() else { throw LessonLoadError.noCourse }
        let response = try await plan(unitKey, route.skillKey)
        // A lesson shows the version it submits under: refresh once, then say so rather than mix versions.
        if response.courseVersion != found.version {
            guard let refreshed = try await course(), refreshed.version == response.courseVersion else {
                throw LessonLoadError.courseUpdated
            }
            found = refreshed
        }
        var skills: [(ref: SkillRef, skill: SkillArtifact)] = []
        var seen = Set<String>()
        await content.prepare(found, .skills(response.skills.map { SkillRef(unitKey: $0.unitKey, skillKey: $0.skillKey) }))
        for entry in response.skills where seen.insert(entry.unitKey + "/" + entry.skillKey).inserted {
            guard let skill = try content.skill(found, entry.unitKey, entry.skillKey) else { throw LessonLoadError.contentMissing }
            skills.append((ref: SkillRef(unitKey: entry.unitKey, skillKey: entry.skillKey), skill: skill))
        }
        let held = await cardsForUser()
        // Testing out never comes with free hints: a checkpoint marks no new words.
        var setup = CheckpointLogic.setup(courseCode: found.code, plan: response, skills: skills, cards: held)
        for i in setup.instances.indices { setup.instances[i].newLexemes = [] }
        return setup
    }

    private func storySetup(course found: CourseRef, unitKey: String, skillKey: String, skill: SkillArtifact) async -> LessonSetup {
        let held = await cardsForUser()
        let ref = SkillRef(unitKey: unitKey, skillKey: skillKey)
        return LessonSetup(
            courseCode: found.code,
            courseVersion: found.version,
            instances: buildInstances(skills: [(ref: ref, skill: skill)], cards: held),
            exerciseCountBySkill: [skillKey: skill.exercises.count],
            story: StoryChapter(title: skill.title, exercises: skill.exercises)
        )
    }

    /// A listening lesson plays in the ordinary lesson player (no story chapter) and is submitted like any lesson. It
    /// never moves the cursor; a recording missing from one of its exercises is declined later by `screened`.
    private func listeningSetup(course found: CourseRef, unitKey: String, skillKey: String, skill: SkillArtifact) async -> LessonSetup {
        let held = await cardsForUser()
        let ref = SkillRef(unitKey: unitKey, skillKey: skillKey)
        return LessonSetup(
            courseCode: found.code,
            courseVersion: found.version,
            instances: buildInstances(skills: [(ref: ref, skill: skill)], cards: held),
            exerciseCountBySkill: [skillKey: skill.exercises.count]
        )
    }

    /// Saved-words practice: just the exercises the server picked, in its order; ones whose skill file or ordinal is gone are skipped.
    private func exercisesSetup(_ refs: [StarredPracticeExercise], pickedVersion: Int?) async throws -> LessonSetup? {
        guard let found = try await course() else { throw LessonLoadError.noCourse }
        // The server picked ordinals against its course version; against another version they could play the wrong exercises.
        if let pickedVersion, pickedVersion != found.version { throw LessonLoadError.courseVersionMismatch }
        let held = await cardsForUser()
        await content.prepare(found, .skills(refs.map { SkillRef(unitKey: $0.unitKey, skillKey: $0.skillKey) }))
        let built = try exerciseInstances(refs, found: found, held: held)
        if built.instances.isEmpty { return nil }
        return LessonSetup(courseCode: found.code, courseVersion: found.version, instances: built.instances, exerciseCountBySkill: built.counts)
    }

    /// The instances of server-picked exercises, in the server's order, de-duplicated; ones whose skill file or ordinal is gone are skipped.
    private func exerciseInstances(_ refs: [StarredPracticeExercise], found: CourseRef, held: [String: CardState]) throws -> (instances: [ExerciseInstance], counts: [String: Int]) {
        var built: [String: [ExerciseInstance]] = [:]
        var counts: [String: Int] = [:]
        var instances: [ExerciseInstance] = []
        var seen = Set<String>()
        for ref in refs {
            let skillId = ref.unitKey + "/" + ref.skillKey
            if built[skillId] == nil {
                guard let skill = try content.skill(found, ref.unitKey, ref.skillKey) else { continue }
                built[skillId] = buildInstances(skills: [(ref: SkillRef(unitKey: ref.unitKey, skillKey: ref.skillKey), skill: skill)], cards: held)
                counts[skillId] = skill.exercises.count
            }
            guard var instance = built[skillId]?.first(where: { $0.ordinal == ref.ordinal }) else { continue }
            instance.focusTag = ref.form
            // Practice is review: nothing in it is a new word.
            instance.newLexemes = []
            if seen.insert(instance.key).inserted { instances.append(instance) }
        }
        return (instances, counts)
    }

    /// The rough-spot words of a remix route, as exercises at the response's course version; nothing when the route
    /// doesn't ask for them, none are rough, or no source is wired. A word with no exercises is dropped (the Repack has no flashcard stage).
    private struct RoughSpotPlay {
        var instances: [ExerciseInstance] = []
        var counts: [String: Int] = [:]
        var tags: [String] = []
    }

    private func roughSpotPlay(_ route: LessonRoute, found: CourseRef, held: [String: CardState]) async throws -> RoughSpotPlay {
        guard route.includeRoughSpots, let source = roughSpots else { return RoughSpotPlay() }
        let response = try await source.roughSpots(count: roughSpotsWordCount)
        // The server picked ordinals against its course version; against another version they could play the wrong exercises.
        if response.courseVersion != found.version { throw LessonLoadError.courseVersionMismatch }
        let words = response.words.filter { !$0.exercises.isEmpty }
        let picked = words.flatMap { $0.exercises }
        await content.prepare(found, .skills(picked.map { SkillRef(unitKey: $0.unitKey, skillKey: $0.skillKey) }))
        let built = try exerciseInstances(picked, found: found, held: held)
        return RoughSpotPlay(instances: built.instances, counts: built.counts, tags: words.map { $0.tag })
    }

    /// As `roughSpotPlay`, but a remix that also has topics plays them alone when the fetch fails.
    private func roughSpotPlayOrFallback(_ route: LessonRoute, found: CourseRef, held: [String: CardState]) async throws -> RoughSpotPlay {
        do {
            return try await roughSpotPlay(route, found: found, held: held)
        } catch {
            let hasTopics = route.deepDiveLessonKey != nil || !(route.remixThemeIds ?? []).isEmpty
            if Task.isCancelled || !hasTopics { throw error }
            return RoughSpotPlay()
        }
    }

    /// The lessons a remix of `themeIds` plays, picked by how well the learner knows them.
    private struct RemixPick {
        var found: CourseRef
        var picked: [(ref: SkillRef, skill: SkillArtifact)]
        var counts: [String: Int]
        var held: [String: CardState]
        /// The Deep Dive's own lesson's new words, read even when the blend leaves that lesson out; [] for a repack.
        var sourceNewLexemes: [String] = []
    }

    public func remixCloze(for route: LessonRoute) async throws -> RemixClozePool? {
        guard route.isRemix else { return nil }
        let pick = try await pickRemix(route)
        let rough = try await roughSpotPlayOrFallback(route, found: pick.found, held: pick.held)
        // An exercise in both the rough spots and a picked topic is drawn once.
        let roughExercises = rough.instances.map { $0.exercise }
        let exercises = roughExercises + pick.picked.flatMap { $0.skill.exercises }.filter { !roughExercises.contains($0) }
        // The rough-spot words come first.
        var tags: [String] = rough.tags
        for exercise in exercises { tags.append(contentsOf: exercise.tags) }
        return RemixClozePool(
            courseCode: pick.found.code, exercises: exercises,
            tags: remixClozeTags(tags, cards: pick.held, now: Date()))
    }

    private func remixSetup(_ route: LessonRoute, contents: RemixContents) async throws -> LessonSetup? {
        let pick = try await pickRemix(route)
        // A Deep Dive marks the new words of the lesson it was started from, wherever they're written, and not the blended-in
        // lessons' own; a repack of topics marks none.
        let built = buildInstances(skills: pick.picked, cards: pick.held).map { instance -> ExerciseInstance in
            var played = instance
            played.newLexemes = pick.sourceNewLexemes
            return played
        }
        let rough = try await roughSpotPlayOrFallback(route, found: pick.found, held: pick.held)
        // Rough spots first, de-duplicated against the topics' exercises.
        var roughKept = filterRemixExercises(rough.instances, contents: contents, renderType: { $0.renderType })
        var seen = Set(roughKept.map { $0.key })
        let topicsKept = filterRemixExercises(built.filter { seen.insert($0.key).inserted }, contents: contents, renderType: { $0.renderType })
        // Topics keep at least half the cap (or all they have, if fewer) so rough spots can't crowd them out; rough spots take what the topics leave.
        let topicReserve = min(topicsKept.count, remixMaxExercises / 2)
        roughKept = Array(roughKept.prefix(max(remixMaxExercises - topicReserve, 0)))
        let instances = roughKept + Array(topicsKept.prefix(max(remixMaxExercises - roughKept.count, 0)))
        if instances.isEmpty { return nil }
        let counts = pick.counts.merging(rough.counts) { topic, _ in topic }
        return LessonSetup(courseCode: pick.found.code, courseVersion: pick.found.version, instances: instances, exerciseCountBySkill: counts)
    }

    /// A Deep Dive blends the other lessons under the topics its lesson touches, weighted to how well the learner knows that
    /// lesson; with none to blend it plays the lesson itself (Android LessonViewModel's REMIX mode).
    private func pickRemix(_ route: LessonRoute) async throws -> RemixPick {
        guard let found = try await course() else { throw LessonLoadError.noCourse }
        // Rough spots alone have no topics to read.
        if route.deepDiveLessonKey == nil && route.includeRoughSpots && (route.remixThemeIds ?? []).isEmpty {
            let held = await cardsForUser()
            return RemixPick(found: found, picked: [], counts: [:], held: held)
        }
        await content.prepare(found, .themeLessons)
        guard let library = try content.themes(found) else { throw LessonLoadError.contentMissing }
        let source = route.deepDiveLessonKey
        let themeIds = source.map { key in rootThemesForLesson(library.index, lessonKey: key).map { $0.id } } ?? (route.remixThemeIds ?? [])
        let pool = buildRemixPool(
            themeIndex: library.index, categoryOf: { library.headers[$0]?.category }, themeIds: themeIds, excludeLessonKey: source
        )
        var skills: [String: SkillArtifact] = [:]
        var tags: [String] = []
        var seenTags = Set<String>()
        func learn(_ lesson: ThemeLessonRef, into tags: inout [String]) throws {
            guard let skill = try content.skillAtPath(found, lesson.path) else { return }
            skills[lesson.id] = skill
            for exercise in skill.exercises {
                for tag in exercise.tags where seenTags.insert(tag).inserted { tags.append(tag) }
            }
        }
        var sourceRef: ThemeLessonRef?
        if let key = source {
            sourceRef = library.index.themes.flatMap { $0.lessons }.first { $0.id == key }
            if let ref = sourceRef { try learn(ref, into: &tags) }
        }
        let sourceTags = tags
        for lesson in pool { try learn(lesson, into: &tags) }
        let held = await cardsForUser()
        let chosen: [ThemeLessonRef]
        if let ref = sourceRef, pool.isEmpty {
            chosen = [ref]
        } else {
            chosen = selectRemixLessons(
                candidates: pool.filter { skills[$0.id] != nil },
                masteryScore: computeMasteryScore(cards: held, tags: source == nil ? tags : sourceTags),
                count: remixMaxLessons
            )
        }
        var picked: [(ref: SkillRef, skill: SkillArtifact)] = []
        var counts: [String: Int] = [:]
        for lesson in chosen {
            guard let skill = skills[lesson.id] else { continue }
            picked.append((ref: SkillRef(unitKey: nil, skillKey: lesson.id), skill: skill))
            counts[lesson.id] = skill.exercises.count
        }
        let sourceNewLexemes = sourceRef.flatMap { skills[$0.id]?.newLexemes } ?? []
        return RemixPick(found: found, picked: picked, counts: counts, held: held, sourceNewLexemes: sourceNewLexemes)
    }
}
