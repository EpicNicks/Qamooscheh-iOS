import Foundation
import QModel
import QNetwork

public struct DownloadProgress: Equatable, Sendable {
    public let done: Int
    public let discovered: Int

    public init(done: Int, discovered: Int) {
        self.done = done
        self.discovered = discovered
    }
}

/// A content-addressed file did not hash to the sha256 in its name. It is not kept.
public struct FileHashMismatchError: Error, Equatable, Sendable {
    public let path: String
    public let expected: String
    public let actual: String

    public init(path: String, expected: String, actual: String) {
        self.path = path
        self.expected = expected
        self.actual = actual
    }
}

/// The skill files and recordings a `DownloadSelection` stands for in one version, as store keys. Never holds the
/// base (manifest, indexes, unit JSONs).
public struct SelectionFiles: Equatable, Sendable {
    public var text: Set<String>
    public var audio: Set<String>

    public init(text: Set<String> = [], audio: Set<String> = []) {
        self.text = text
        self.audio = audio
    }

    public var all: Set<String> { text.union(audio) }
}

/// Downloads a pinned course version to a ContentFileStore: always its base (the manifest, the indexes, Journey Basics and every
/// unit JSON, so every unit's header can be drawn offline), then what a `DownloadSelection` asks for (skill files of
/// some or all units, theme lessons for the whole course, and recordings in the ticked voices, Journey Basics' always among them). Anything else is read
/// from the CDN when it is needed.
///
/// The manifest is verified against the bootstrap hash; every other file is reached through its relative paths. The
/// course manifest carries no per-file hashes, so only the content-addressed audio files (named `<sha256>.<ext>`) are
/// hash-checked, as on Android. Resumable: files already in the store are skipped (audio is re-verified).
/// The base is marked complete (`.complete`) only after every base file is in; a selection is recorded (`.selection`,
/// and `.usable`) only after every one of its files is in, and a later download of the same selection fetches nothing.
///
/// After the base, the selection comes unit by unit: the learner's unit, the units after it, then the ones before it;
/// each unit's lessons and recordings, then a checkpoint naming them. A unit whose checkpoint covers what is asked and
/// whose files are all still there is skipped without reading them again. Theme lessons and the whole-course phrase
/// recordings come last. Every file is tried again when its failure may pass (`RetryingContentFetcher`); one that still
/// fails doesn't stop the others until `maxFailuresInARow` say nothing is getting through, and then the download throws.
public struct CourseDownloader: Sendable {
    /// Files failing one after another before the download stops trying the rest (Android MAX_FAILURES_IN_A_ROW).
    public static let maxFailuresInARow = 6

    private let cdn: CdnClient
    private let store: ContentFileStore
    private let fetcher: ContentFetcher
    /// Where the files it keeps are downloaded, when not through `fetcher` (a background session).
    private let storeFiles: StoreFileDownloading?
    private let parallelism: Int
    private let retryDelay: TimeInterval

    public init(
        cdn: CdnClient, store: ContentFileStore, session: URLSession = .shared, parallelism: Int = 6, retryDelay: TimeInterval = 1
    ) {
        self.init(
            cdn: cdn, store: store, fetcher: URLSessionContentFetcher(session: session),
            parallelism: parallelism, retryDelay: retryDelay)
    }

    /// Reads every file through `fetcher`, trying each again as `RetryingContentFetcher` does. With `files`, the manifest
    /// and what is read to find the files still come through `fetcher`, while every file kept is handed to `files` (a
    /// background session), a unit's at once, and tried again under the same rules.
    public init(
        cdn: CdnClient, store: ContentFileStore, fetcher: ContentFetcher, files: StoreFileDownloading? = nil,
        parallelism: Int = 6, retryDelay: TimeInterval = 1
    ) {
        self.cdn = cdn
        self.store = store
        self.fetcher = RetryingContentFetcher(fetcher, retryDelay: retryDelay)
        self.storeFiles = files
        self.parallelism = max(1, parallelism)
        self.retryDelay = retryDelay
    }

    /// The learner cancelled `courseCode`: its transfers still under way on `files` stop; other courses' go on. Files
    /// already in are kept.
    public func cancelTransfers(courseCode: String) {
        storeFiles?.cancel(courseCode: courseCode)
    }

    /// True when the version's base is on disk (the version can be opened offline).
    public func isComplete(courseCode: String, version: Int, manifestSha256: String) -> Bool {
        ContentStoreKeys.isComplete(store, courseCode: courseCode, version: version, manifestSha256: manifestSha256)
    }

    /// True when the version may be the one in use (`ContentStoreKeys.isUsable`): an update only once it is whole.
    public func isUsable(courseCode: String, version: Int, manifestSha256: String) -> Bool {
        ContentStoreKeys.isUsable(store, courseCode: courseCode, version: version, manifestSha256: manifestSha256)
    }

    /// The last selection fully downloaded for this version, or nil.
    public func appliedSelection(courseCode: String, version: Int) -> DownloadSelection? {
        guard let data = try? store.read(ContentStoreKeys.selectionMarker(courseCode: courseCode, version: version)) else { return nil }
        return try? JSONDecoder().decode(DownloadSelection.self, from: data)
    }

    /// The version's manifest: from the store when it is there and verifies, else fetched and verified.
    public func manifest(courseCode: String, version: Int, manifestSha256: String) async throws -> CourseManifest {
        try await loadManifest(courseCode: courseCode, version: version, manifestSha256: manifestSha256).manifest
    }

    /// Downloads the base and then `selection`, unit by unit from `currentUnitId` (a manifest unit id; nil or unknown
    /// starts at the first unit).
    public func download(
        courseCode: String, version: Int, manifestSha256: String,
        selection: DownloadSelection = .base,
        currentUnitId: String? = nil,
        onProgress: @escaping @Sendable (DownloadProgress) -> Void = { _ in }
    ) async throws {
        let complete = isComplete(courseCode: courseCode, version: version, manifestSha256: manifestSha256)
        if complete, appliedSelection(courseCode: courseCode, version: version) == selection {
            // A version recorded whole before `.usable` existed.
            if selection != .base, !ContentStoreKeys.hasUsableMarker(
                store, courseCode: courseCode, version: version, manifestSha256: manifestSha256) {
                try ContentStoreKeys.markUsable(store, courseCode: courseCode, version: version, manifestSha256: manifestSha256)
            }
            return
        }
        let loaded = try await loadManifest(courseCode: courseCode, version: version, manifestSha256: manifestSha256)
        let context = Context(downloader: self, courseCode: courseCode, version: version, manifest: loaded.manifest)
        let tracker = Tracker(onProgress)
        let failures = Failures()

        if !complete {
            _ = try await fetchAll(try context.baseTargets(), tracker, failures)
            try Task.checkCancellation()
            try failures.throwIfAny()
            // The reader needs the manifest offline; store it before the marker.
            try store.write(loaded.data, to: try context.locate("manifest.json").key)
            try ContentStoreKeys.markComplete(store, courseCode: courseCode, version: version, manifestSha256: manifestSha256)
        }

        let audioPlan = try await context.audioPlan(selection)
        for unit in context.unitOrder(selection, currentUnitId: currentUnitId) {
            if failures.givenUp { break }
            try Task.checkCancellation()
            do {
                try await downloadUnit(unit, selection: selection, audioPlan: audioPlan, context: context, tracker, failures)
            } catch {
                if error is CancellationError || Task.isCancelled { throw error }
                failures.failed(error)
            }
        }
        if !failures.givenUp {
            do {
                try await downloadCourseWide(selection: selection, audioPlan: audioPlan, context: context, tracker, failures)
            } catch {
                if error is CancellationError || Task.isCancelled { throw error }
                failures.failed(error)
            }
        }
        try Task.checkCancellation()
        try failures.throwIfAny()
        // A real plan always names at least the current unit; `.base` alone is a caller that doesn't know the plan yet.
        let wholePlan = selection != .base || loaded.manifest.units.isEmpty
        if wholePlan {
            try ContentStoreKeys.markUsable(store, courseCode: courseCode, version: version, manifestSha256: manifestSha256)
        }
        // `.selection` counts as usable (versions recorded before `.usable`), so an update's base alone records none.
        if wholePlan || isUsable(courseCode: courseCode, version: version, manifestSha256: manifestSha256) {
            let marker = try JSONEncoder().encode(selection)
            try store.write(marker, to: ContentStoreKeys.selectionMarker(courseCode: courseCode, version: version))
        }
    }

    /// One unit's part of the selection, then its checkpoint. Skipped when its checkpoint covers what is asked and every
    /// file it names is still there.
    private func downloadUnit(
        _ unit: ManifestRef, selection: DownloadSelection, audioPlan: AudioPlan?, context: Context,
        _ tracker: Tracker, _ failures: Failures
    ) async throws {
        let wantText = selection.text.contains(unit.id)
        let wantAudio = audioPlan != nil && selection.audio.contains(unit.id)
        guard wantText || wantAudio else { return }
        let voices = wantAudio ? selection.voices : []
        let wholeAudio: Bool? = wantAudio ? audioPlan?.whole : nil
        let checkpointKey = ContentStoreKeys.unitCheckpoint(courseCode: context.courseCode, version: context.version, unitId: unit.id)
        if let data = try? store.read(checkpointKey), let checkpoint = try? JSONDecoder().decode(UnitCheckpoint.self, from: data),
           checkpoint.covers(text: wantText, voices: voices, wholeAudio: wholeAudio), checkpoint.keys.allSatisfy({ store.exists($0) }) {
            tracker.skipped(checkpoint.keys.count)
            return
        }
        let skills = try await context.skillPaths(unit)
        var keys: [String] = []
        var whole = true
        if wantText {
            let targets = try uniquePaths(skills).map { try context.locate($0) }
            whole = try await fetchAll(targets, tracker, failures) && whole
            keys += targets.map { $0.key }
        }
        if wantAudio, let audioPlan {
            var paths: [String] = []
            for path in uniquePaths(skills) {
                let skill = try await context.load(path, as: AudioSkill.self)
                paths += audioPlan.whole
                    ? skill.exerciseRecordings(audioPlan.filter)
                    : skill.recordings(audioPlan.filter, lexemes: audioPlan.lexemes)
            }
            let targets = try uniquePaths(paths).map { try context.locate($0) }
            whole = try await fetchAll(targets, tracker, failures) && whole
            keys += targets.map { $0.key }
        }
        try Task.checkCancellation()
        guard whole else { return }
        let checkpoint = UnitCheckpoint(text: wantText, voices: voices, wholeAudio: wholeAudio, keys: uniquePaths(keys))
        try store.write(try JSONEncoder().encode(checkpoint), to: checkpointKey)
    }

    /// What belongs to no unit, last: Journey Basics' recordings, the theme lessons with theirs, and the whole-course phrases.
    private func downloadCourseWide(
        selection: DownloadSelection, audioPlan: AudioPlan?, context: Context, _ tracker: Tracker, _ failures: Failures
    ) async throws {
        var lessons: [String] = []
        if selection.text == .whole || audioPlan?.whole == true { lessons = try await context.themeLessonPaths() }
        if selection.text == .whole {
            _ = try await fetchAll(try lessons.map { try context.locate($0) }, tracker, failures)
        }
        guard let audioPlan else { return }
        // Journey Basics belongs to no unit: its recordings come with any choice of audio.
        var paths = try await context.basicsRecordings(audioPlan.filter)
        guard audioPlan.whole else {
            _ = try await fetchAll(try uniquePaths(paths).map { try context.locate($0) }, tracker, failures)
            return
        }
        for path in lessons {
            let lesson = try await context.load(path, as: AudioSkill.self)
            paths += lesson.exerciseRecordings(audioPlan.filter)
        }
        paths += audioPlan.phrases
        _ = try await fetchAll(try uniquePaths(paths).map { try context.locate($0) }, tracker, failures)
    }

    /// The store keys `selection` stands for in this version. Skill files not on disk are read from the CDN (not kept).
    public func files(courseCode: String, version: Int, manifestSha256: String, selection: DownloadSelection) async throws -> SelectionFiles {
        let manifest = try await loadManifest(courseCode: courseCode, version: version, manifestSha256: manifestSha256).manifest
        let context = Context(downloader: self, courseCode: courseCode, version: version, manifest: manifest)
        let text = try await context.textTargets(selection)
        let audio = try await context.audioTargets(selection)
        return SelectionFiles(text: Set(text.map { $0.key }), audio: Set(audio.map { $0.key }))
    }

    /// Removes what `old` held and `new` does not: the skill files of units that left the window, and recordings no
    /// unit of `new` plays. Recordings are content-addressed and shared between units and versions, so one is removed
    /// only when `new` doesn't need it. The base is never removed. Returns the keys removed.
    @discardableResult
    public func prune(
        courseCode: String, version: Int, manifestSha256: String, from old: DownloadSelection, to new: DownloadSelection
    ) async throws -> Set<String> {
        if old == new { return [] }
        let manifest = try await loadManifest(courseCode: courseCode, version: version, manifestSha256: manifestSha256).manifest
        let before = try await files(courseCode: courseCode, version: version, manifestSha256: manifestSha256, selection: old)
        let after = try await files(courseCode: courseCode, version: version, manifestSha256: manifestSha256, selection: new)
        let gone = before.all.subtracting(after.all)
        // Checkpoints first: one that names a removed file must never outlive it (Android #188).
        for unit in manifest.units {
            let key = ContentStoreKeys.unitCheckpoint(courseCode: courseCode, version: version, unitId: unit.id)
            guard let data = try? store.read(key) else { continue }
            let checkpoint = try? JSONDecoder().decode(UnitCheckpoint.self, from: data)
            if let checkpoint, Set(checkpoint.keys).isDisjoint(with: gone) { continue }
            try store.remove(key)
        }
        for key in gone { try store.remove(key) }
        return gone
    }

    /// What of this version is on the device already, for the download sizes. Reads only the store; units whose skill
    /// files are not on disk count as having none of their recordings on disk.
    public func onDevice(courseCode: String, version: Int, manifest: CourseManifest, voices: [String]) -> OnDeviceContent {
        let context = Context(downloader: self, courseCode: courseCode, version: version, manifest: manifest)
        return context.onDevice(voices: voices)
    }

    /// For a version that may not be on the device yet: how many distinct recordings each of `units` plays in each
    /// voice, and how many of those are missing from the store. Reads the units' lesson files from the store, else
    /// from the CDN (not kept; the update downloads them anyway). Throws when a file can't be read.
    public func recordingCounts(
        courseCode: String, version: Int, manifest: CourseManifest, units: [String], voices: [String], courseHasVoices: Bool
    ) async throws -> [UnitRecordingCount] {
        let context = Context(downloader: self, courseCode: courseCode, version: version, manifest: manifest)
        return try await context.recordingCounts(units: units, voices: voices, courseHasVoices: courseHasVoices)
    }

    /// The version's audio.json from the store, or nil.
    public func storedAudioIndex(courseCode: String, version: Int, manifest: CourseManifest) -> AudioIndexArtifact? {
        guard let path = manifest.audioIndexPath else { return nil }
        let context = Context(downloader: self, courseCode: courseCode, version: version, manifest: manifest)
        return context.stored(path, as: AudioIndexArtifact.self)
    }

    // MARK: - Manifest

    private func loadManifest(courseCode: String, version: Int, manifestSha256: String) async throws -> (manifest: CourseManifest, data: Data) {
        let url = try cdn.contentURL(courseCode: courseCode, version: version, relativePath: "manifest.json")
        let key = try key(for: url, courseCode: courseCode, version: version)
        if let stored = try? store.read(key), Sha256.hex(stored).lowercased() == manifestSha256.lowercased(),
           let manifest = try? QJSON.makeDecoder().decode(CourseManifest.self, from: stored) {
            return (manifest, stored)
        }
        let data = try await fetchData(url)
        let actual = Sha256.hex(data)
        guard actual.lowercased() == manifestSha256.lowercased() else {
            throw ManifestHashMismatchError(expected: manifestSha256, actual: actual)
        }
        return (try QJSON.makeDecoder().decode(CourseManifest.self, from: data), data)
    }

    // MARK: - What a selection names

    fileprivate struct Context: Sendable {
        let downloader: CourseDownloader
        let courseCode: String
        let version: Int
        let manifest: CourseManifest

        var store: ContentFileStore { downloader.store }

        func locate(_ path: String) throws -> Target {
            let url = try downloader.cdn.contentURL(courseCode: courseCode, version: version, relativePath: path)
            return Target(
                key: try downloader.key(for: url, courseCode: courseCode, version: version), url: url,
                courseCode: courseCode, version: version)
        }

        func isStored(_ path: String) -> Bool {
            guard let target = try? locate(path) else { return false }
            return store.exists(target.key)
        }

        /// A JSON file from the store, else from the CDN (not kept).
        func load<T: Decodable>(_ path: String, as type: T.Type) async throws -> T {
            let target = try locate(path)
            let data: Data
            if let stored = try store.read(target.key) {
                data = stored
            } else {
                data = try await downloader.fetchData(target.url)
            }
            return try QJSON.makeDecoder().decode(T.self, from: data)
        }

        /// A JSON file from the store only.
        func stored<T: Decodable>(_ path: String, as type: T.Type) -> T? {
            guard let target = try? locate(path), let data = try? store.read(target.key) else { return nil }
            return try? QJSON.makeDecoder().decode(T.self, from: data)
        }

        var indexPaths: [String] {
            [manifest.lexemeIndexPath] + [manifest.themeIndexPath, manifest.audioIndexPath, manifest.verbIndexPath, manifest.basicsPath].compactMap { $0 }
        }

        func baseTargets() throws -> [Target] {
            try (manifest.units.map { $0.path } + indexPaths).map { try locate($0) }
        }

        func skillPaths(_ unit: ManifestRef) async throws -> [String] {
            let artifact = try await load(unit.path, as: UnitArtifact.self)
            return artifact.positions.flatMap { $0.skills.map { $0.path } }
        }

        /// Journey Basics' recordings; none for a version without it.
        func basicsRecordings(_ filter: VoiceFilter) async throws -> [String] {
            guard let path = manifest.basicsPath else { return [] }
            return try await load(path, as: BasicsArtifact.self).recordings(filter)
        }

        func themeLessonPaths() async throws -> [String] {
            guard let path = manifest.themeIndexPath else { return [] }
            let themes = try await load(path, as: ThemeIndexArtifact.self)
            return uniquePaths(themes.themes.flatMap { $0.lessons.map { $0.path } })
        }

        func textTargets(_ selection: DownloadSelection) async throws -> [Target] {
            var paths: [String] = []
            for unit in manifest.units where selection.text.contains(unit.id) {
                paths += try await skillPaths(unit)
            }
            if selection.text == .whole { paths += try await themeLessonPaths() }
            return try uniquePaths(paths).map { try locate($0) }
        }

        func audioTargets(_ selection: DownloadSelection) async throws -> [Target] {
            guard selection.wantsAudio else { return [] }
            var paths: [String] = []
            var audioIndex: AudioIndexArtifact?
            if let path = manifest.audioIndexPath { audioIndex = try await load(path, as: AudioIndexArtifact.self) }
            // Versions without voices have one take per phrase, under any key.
            let filter = VoiceFilter(voices: selection.voices, courseHasVoices: !(audioIndex?.voices.isEmpty ?? true))
            paths += try await basicsRecordings(filter)
            if selection.audio == .whole {
                for phrase in audioIndex?.phrases ?? [] where filter.accepts(phrase.voice) { paths.append(phrase.path) }
                var skills: [String] = []
                for unit in manifest.units { skills += try await skillPaths(unit) }
                skills += try await themeLessonPaths()
                for path in uniquePaths(skills) {
                    let skill = try await load(path, as: AudioSkill.self)
                    paths += skill.exerciseRecordings(filter)
                }
            } else {
                let lexemes = try await load(manifest.lexemeIndexPath, as: [String: LexemeAudio].self)
                for unit in manifest.units where selection.audio.contains(unit.id) {
                    for path in try await skillPaths(unit) {
                        let skill = try await load(path, as: AudioSkill.self)
                        paths += skill.recordings(filter, lexemes: lexemes)
                    }
                }
            }
            return try uniquePaths(paths).map { try locate($0) }
        }

        /// The units the selection names, from the learner's unit to the last, then the ones before it.
        func unitOrder(_ selection: DownloadSelection, currentUnitId: String?) -> [ManifestRef] {
            let units = manifest.units
            let start = currentUnitId.flatMap { id in units.firstIndex { $0.id == id } } ?? 0
            let ordered = Array(units[start...]) + Array(units[..<start])
            return ordered.filter { selection.text.contains($0.id) || (selection.wantsAudio && selection.audio.contains($0.id)) }
        }

        /// What the selection's recordings are picked by; nil when it wants none.
        func audioPlan(_ selection: DownloadSelection) async throws -> AudioPlan? {
            guard selection.wantsAudio else { return nil }
            var audioIndex: AudioIndexArtifact?
            if let path = manifest.audioIndexPath { audioIndex = try await load(path, as: AudioIndexArtifact.self) }
            // Versions without voices have one take per phrase, under any key.
            let filter = VoiceFilter(voices: selection.voices, courseHasVoices: !(audioIndex?.voices.isEmpty ?? true))
            if selection.audio == .whole {
                let phrases = (audioIndex?.phrases ?? []).filter { filter.accepts($0.voice) }.map { $0.path }
                return AudioPlan(filter: filter, whole: true, lexemes: [:], phrases: phrases)
            }
            let lexemes = try await load(manifest.lexemeIndexPath, as: [String: LexemeAudio].self)
            return AudioPlan(filter: filter, whole: false, lexemes: lexemes, phrases: [])
        }

        func recordingCounts(units: [String], voices: [String], courseHasVoices: Bool) async throws -> [UnitRecordingCount] {
            let lexemes = try await load(manifest.lexemeIndexPath, as: [String: LexemeAudio].self)
            var result: [UnitRecordingCount] = []
            for unit in manifest.units where units.contains(unit.id) {
                var skills: [AudioSkill] = []
                for path in try await skillPaths(unit) { skills.append(try await load(path, as: AudioSkill.self)) }
                for voice in voices {
                    let filter = VoiceFilter(voices: [voice], courseHasVoices: courseHasVoices)
                    let paths = uniquePaths(skills.flatMap { $0.recordings(filter, lexemes: lexemes) })
                    result.append(UnitRecordingCount(
                        unitId: unit.id, voice: voice, total: paths.count, missing: paths.filter { !isStored($0) }.count))
                }
            }
            for voice in voices where manifest.basicsPath != nil {
                let filter = VoiceFilter(voices: [voice], courseHasVoices: courseHasVoices)
                let paths = uniquePaths(try await basicsRecordings(filter))
                result.append(UnitRecordingCount(
                    unitId: UnitRecordingCount.basics, voice: voice, total: paths.count, missing: paths.filter { !isStored($0) }.count))
            }
            return result
        }

        func onDevice(voices: [String]) -> OnDeviceContent {
            var result = OnDeviceContent()
            result.indexes = indexPaths.allSatisfy { isStored($0) }
            var audioIndex: AudioIndexArtifact?
            if let path = manifest.audioIndexPath { audioIndex = stored(path, as: AudioIndexArtifact.self) }
            let courseHasVoices = !(audioIndex?.voices.isEmpty ?? true)
            let lexemes: [String: LexemeAudio] = stored(manifest.lexemeIndexPath, as: [String: LexemeAudio].self) ?? [:]
            for unit in manifest.units {
                guard let artifact = stored(unit.path, as: UnitArtifact.self) else { continue }
                let paths = artifact.positions.flatMap { $0.skills.map { $0.path } }
                let skills = paths.compactMap { stored($0, as: AudioSkill.self) }
                guard skills.count == paths.count else { continue }
                result.unitText.insert(unit.id)
                for voice in voices {
                    let filter = VoiceFilter(voices: [voice], courseHasVoices: courseHasVoices)
                    let recordings = skills.flatMap { $0.recordings(filter, lexemes: lexemes) }
                    if recordings.allSatisfy({ isStored($0) }) { result.unitAudio[voice, default: []].insert(unit.id) }
                }
            }
            if let path = manifest.themeIndexPath {
                if let themes = stored(path, as: ThemeIndexArtifact.self) {
                    result.themeLessons = themes.themes.flatMap { $0.lessons.map { $0.path } }.allSatisfy { isStored($0) }
                }
            } else {
                result.themeLessons = true
            }
            for voice in voices {
                let filter = VoiceFilter(voices: [voice], courseHasVoices: courseHasVoices)
                if let path = manifest.basicsPath, let basics = stored(path, as: BasicsArtifact.self) {
                    let recordings = uniquePaths(basics.recordings(filter))
                    if !recordings.isEmpty {
                        result.basicsAudioShare[voice] = Double(recordings.filter { isStored($0) }.count) / Double(recordings.count)
                    }
                }
                let phrases = (audioIndex?.phrases ?? []).filter { filter.accepts($0.voice) }
                guard !phrases.isEmpty else { continue }
                let present = phrases.filter { isStored($0.path) }.count
                result.voiceShare[voice] = Double(present) / Double(phrases.count)
            }
            return result
        }
    }

    // MARK: - Fetching

    fileprivate struct Target: Sendable {
        let key: String
        let url: URL
        /// The course version it is fetched for, so a cancel stops only that course's transfers.
        let courseCode: String
        let version: Int

        /// `audio/<sha256>.<ext>` names its own hash.
        var expectedSha256: String? { contentAddressedSha256(key) }
    }

    fileprivate func key(for url: URL, courseCode: String, version: Int) throws -> String {
        let parts = cdn.courseRoot(courseCode: courseCode, version: version).split(separator: "/", omittingEmptySubsequences: false)
        let base = parts.dropLast(3).joined(separator: "/") + "/"
        let text = url.absoluteString
        guard text.hasPrefix(base), let decoded = String(text.dropFirst(base.count)).removingPercentEncoding else {
            throw InvalidContentPathError(path: text)
        }
        try ContentStoreKeys.validate(decoded)
        return decoded
    }

    /// Fetches `targets`, `parallelism` at a time (all at once on a background session, which runs them as it sees fit). A file that fails is recorded in `failures` and the rest go on, until
    /// `failures` gives up. Returns whether every target is in.
    private func fetchAll(_ targets: [Target], _ tracker: Tracker, _ failures: Failures) async throws -> Bool {
        var seen = Set<String>()
        let unique = targets.filter { seen.insert($0.key).inserted }
        try Task.checkCancellation()
        tracker.discover(unique.count)
        let missed = Counter()
        let width = storeFiles == nil ? parallelism : max(1, unique.count)
        try await withThrowingTaskGroup(of: Void.self) { group in
            var iterator = unique.makeIterator()
            var running = 0
            while running < width, let target = iterator.next() {
                group.addTask { try await self.fetchKeepingOn(target, tracker, failures, missed) }
                running += 1
            }
            while try await group.next() != nil {
                try Task.checkCancellation()
                if let target = iterator.next() {
                    group.addTask { try await self.fetchKeepingOn(target, tracker, failures, missed) }
                }
            }
        }
        return missed.value == 0
    }

    private func fetchKeepingOn(_ target: Target, _ tracker: Tracker, _ failures: Failures, _ missed: Counter) async throws {
        if failures.givenUp {
            missed.add()
            return
        }
        do {
            try await fetchOne(target, tracker)
            failures.succeeded()
        } catch {
            if error is CancellationError || Task.isCancelled { throw error }
            missed.add()
            failures.failed(error)
        }
    }

    fileprivate func fetchData(_ url: URL) async throws -> Data {
        try await fetcher.fetch(url)
    }

    private func fetchOne(_ target: Target, _ tracker: Tracker) async throws {
        let expected = target.expectedSha256
        if let existing = try store.read(target.key) {
            if let expected, Sha256.hex(existing) != expected {
                try store.remove(target.key)
            } else {
                tracker.finished()
                return
            }
        }
        if let files = storeFiles {
            try await place(target, with: files)
            tracker.finished()
            return
        }
        let data = try await fetchData(target.url)
        if let expected {
            let actual = Sha256.hex(data)
            guard actual == expected else {
                throw FileHashMismatchError(path: target.key, expected: expected, actual: actual)
            }
        }
        try Task.checkCancellation()
        try store.write(data, to: target.key)
        tracker.finished()
    }

    /// Hands `target` to `files`, trying again as `RetryingContentFetcher` does: only a failure worth retrying, at most
    /// `RetryingContentFetcher.attempts` times, after `retryDelay` times the attempt.
    private func place(_ target: Target, with files: StoreFileDownloading) async throws {
        var attempt = 1
        while true {
            do {
                try await files.download(
                    StoreFileRequest(key: target.key, url: target.url, courseCode: target.courseCode, version: target.version))
                return
            } catch {
                try Task.checkCancellation()
                guard attempt < RetryingContentFetcher.attempts, RetryingContentFetcher.isTransient(error) else { throw error }
                let seconds = retryDelay * Double(attempt)
                try await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
                attempt += 1
            }
        }
    }

    /// Serialises progress callbacks so `done` and `discovered` never go backwards.
    private final class Tracker: @unchecked Sendable {
        private let lock = NSLock()
        private let onProgress: @Sendable (DownloadProgress) -> Void
        private var done = 0
        private var discovered = 0

        init(_ onProgress: @escaping @Sendable (DownloadProgress) -> Void) {
            self.onProgress = onProgress
        }

        func discover(_ count: Int) {
            lock.lock()
            defer { lock.unlock() }
            discovered += count
            onProgress(DownloadProgress(done: done, discovered: discovered))
        }

        func finished() {
            lock.lock()
            defer { lock.unlock() }
            done += 1
            onProgress(DownloadProgress(done: done, discovered: discovered))
        }

        /// `count` files found already in (a checkpointed unit): known and done at once.
        func skipped(_ count: Int) {
            guard count > 0 else { return }
            lock.lock()
            defer { lock.unlock() }
            discovered += count
            done += count
            onProgress(DownloadProgress(done: done, discovered: discovered))
        }
    }

    /// The download's failures: the files that failed, and how many failed one after another.
    private final class Failures: @unchecked Sendable {
        private let lock = NSLock()
        private var errors: [Error] = []
        private var inARow = 0

        /// So many files failed in a row that nothing is getting through: the rest aren't tried.
        var givenUp: Bool {
            lock.lock()
            defer { lock.unlock() }
            return inARow >= CourseDownloader.maxFailuresInARow
        }

        func failed(_ error: Error) {
            lock.lock()
            defer { lock.unlock() }
            errors.append(error)
            inARow += 1
        }

        func succeeded() {
            lock.lock()
            defer { lock.unlock() }
            inARow = 0
        }

        /// Throws a failure worth trying again if there is one, else the first.
        func throwIfAny() throws {
            lock.lock()
            let all = errors
            lock.unlock()
            if let error = all.first(where: { RetryingContentFetcher.isTransient($0) }) ?? all.first { throw error }
        }
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0

        func add() {
            lock.lock()
            count += 1
            lock.unlock()
        }

        var value: Int {
            lock.lock()
            defer { lock.unlock() }
            return count
        }
    }
}

/// A unit's checkpoint: what of the unit was asked (its lessons, and recordings in `voices`) and every file that took.
struct UnitCheckpoint: Codable, Equatable, Sendable {
    var text: Bool
    /// The selection's voices when the unit's recordings were asked; empty when they weren't.
    var voices: [String]
    /// Which plan picked the recordings, when they were asked: true for a whole-course plan (each lesson's exercise
    /// recordings), false for a window plan (those plus the word recordings of the lexemes the unit introduces). Nil
    /// when no recordings were asked (or in a checkpoint written before this was recorded).
    var wholeAudio: Bool?
    var keys: [String]

    /// Whether this checkpoint holds what is asked now: the lessons when they are, and recordings in the same voices
    /// picked by the same kind of plan, so a whole-course unit never stands in for a window unit or the other way round.
    func covers(text wanted: Bool, voices wantedVoices: [String], wholeAudio wantedWhole: Bool?) -> Bool {
        if wanted && !text { return false }
        if !wantedVoices.isEmpty {
            if Set(voices) != Set(wantedVoices) { return false }
            guard let wholeAudio, let wantedWhole, wholeAudio == wantedWhole else { return false }
        }
        return true
    }
}

/// How a selection's recordings are picked.
private struct AudioPlan: Sendable {
    let filter: VoiceFilter
    /// Whole course: each unit's exercise recordings, then the theme lessons' and every phrase's.
    let whole: Bool
    let lexemes: [String: LexemeAudio]
    let phrases: [String]
}

// MARK: - Recordings a skill plays

private func uniquePaths(_ paths: [String]) -> [String] {
    var seen = Set<String>()
    return paths.filter { seen.insert($0).inserted }
}

/// Which voices' takes to keep.
private struct VoiceFilter: Sendable {
    let voices: Set<String>
    /// False for versions published before voices: every take is kept.
    let courseHasVoices: Bool

    init(voices: [String], courseHasVoices: Bool) {
        self.voices = Set(voices)
        self.courseHasVoices = courseHasVoices
    }

    func accepts(_ voice: String?) -> Bool {
        guard courseHasVoices, let voice else { return true }
        return voices.contains(voice)
    }

    func takes(_ map: AudioMap?) -> [String] {
        guard let map else { return [] }
        return map.keys.sorted().filter { accepts($0) }.flatMap { map[$0] ?? [] }.filter { !$0.isEmpty }
    }

    func slow(_ map: SlowAudioMap?) -> [String] {
        guard let map else { return [] }
        return map.keys.sorted().filter { accepts($0) }.compactMap { map[$0] }.filter { !$0.isEmpty }
    }
}

private extension BasicsArtifact {
    /// Every recording its cards and questions play.
    func recordings(_ filter: VoiceFilter) -> [String] {
        var result: [String] = []
        for lesson in lessons {
            for card in lesson.cards {
                for example in card.examples { result += filter.takes(example.audio) }
            }
            for question in lesson.questions { result += filter.takes(question.audio) }
        }
        return result
    }
}

/// Just the parts of a lexemes.json entry the download reads.
private struct LexemeAudio: Decodable, Sendable {
    var audio: AudioMap?
    var slowAudio: SlowAudioMap?
}

/// Just the parts of a skill or lesson file the download reads.
private struct AudioSkill: Decodable, Sendable {
    var exercises: [AudioExercise]?
    var newLexemes: [String]?

    /// Prompts, answers, accepted answers' takes and slow takes.
    func exerciseRecordings(_ filter: VoiceFilter) -> [String] {
        var result: [String] = []
        for exercise in exercises ?? [] {
            result += filter.takes(exercise.promptAudio)
            result += filter.takes(exercise.answerAudio)
            for variant in (exercise.answerVariantAudio ?? []).compactMap({ $0 }) { result += filter.takes(variant) }
            result += filter.slow(exercise.promptSlowAudio)
            result += filter.slow(exercise.answerSlowAudio)
        }
        return result
    }

    /// The exercise recordings plus the word recordings of the lexemes the skill introduces.
    func recordings(_ filter: VoiceFilter, lexemes: [String: LexemeAudio]) -> [String] {
        var result = exerciseRecordings(filter)
        for tag in newLexemes ?? [] {
            guard let entry = lexemes[tag] else { continue }
            result += filter.takes(entry.audio)
            result += filter.slow(entry.slowAudio)
        }
        return result
    }
}

private struct AudioExercise: Decodable, Sendable {
    var promptAudio: AudioMap?
    var answerAudio: AudioMap?
    var answerVariantAudio: [AudioMap?]?
    var promptSlowAudio: SlowAudioMap?
    var answerSlowAudio: SlowAudioMap?
}
