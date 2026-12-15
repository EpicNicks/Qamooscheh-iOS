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

/// Downloads a pinned course version to a ContentFileStore: always its base (the manifest, the four indexes and every
/// unit JSON, so every unit's header can be drawn offline), then what a `DownloadSelection` asks for (skill files of
/// some or all units, theme lessons for the whole course, and recordings in the ticked voices). Anything else is read
/// from the CDN when it is needed.
///
/// The manifest is verified against the bootstrap hash; every other file is reached through its relative paths. The
/// course manifest carries no per-file hashes, so only the content-addressed audio files (named `<sha256>.<ext>`) are
/// hash-checked, as on Android. Resumable: files already in the store are skipped (audio is re-verified).
/// The base is marked complete (`.complete`) only after every base file is in; a selection is recorded (`.selection`)
/// only after every one of its files is in, and a later download of the same selection fetches nothing.
public struct CourseDownloader: Sendable {
    private let cdn: CdnClient
    private let store: ContentFileStore
    private let fetcher: ContentFetcher
    private let parallelism: Int

    public init(cdn: CdnClient, store: ContentFileStore, session: URLSession = .shared, parallelism: Int = 6) {
        self.init(cdn: cdn, store: store, fetcher: URLSessionContentFetcher(session: session), parallelism: parallelism)
    }

    /// Reads every file through `fetcher` (a background session, say).
    public init(cdn: CdnClient, store: ContentFileStore, fetcher: ContentFetcher, parallelism: Int = 6) {
        self.cdn = cdn
        self.store = store
        self.fetcher = fetcher
        self.parallelism = max(1, parallelism)
    }

    /// True when the version's base is on disk (the version can be opened offline).
    public func isComplete(courseCode: String, version: Int, manifestSha256: String) -> Bool {
        ContentStoreKeys.isComplete(store, courseCode: courseCode, version: version, manifestSha256: manifestSha256)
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

    /// Downloads the base and then `selection`.
    public func download(
        courseCode: String, version: Int, manifestSha256: String,
        selection: DownloadSelection = .base,
        onProgress: @escaping @Sendable (DownloadProgress) -> Void = { _ in }
    ) async throws {
        let complete = isComplete(courseCode: courseCode, version: version, manifestSha256: manifestSha256)
        if complete, appliedSelection(courseCode: courseCode, version: version) == selection { return }
        let loaded = try await loadManifest(courseCode: courseCode, version: version, manifestSha256: manifestSha256)
        let context = Context(downloader: self, courseCode: courseCode, version: version, manifest: loaded.manifest)
        let tracker = Tracker(onProgress)

        if !complete {
            try await fetchAll(try context.baseTargets(), tracker)
            try Task.checkCancellation()
            // The reader needs the manifest offline; store it before the marker.
            try store.write(loaded.data, to: try context.locate("manifest.json").key)
            try ContentStoreKeys.markComplete(store, courseCode: courseCode, version: version, manifestSha256: manifestSha256)
        }

        let text = try await context.textTargets(selection)
        try await fetchAll(text, tracker)
        let audio = try await context.audioTargets(selection)
        try await fetchAll(audio, tracker)
        try Task.checkCancellation()
        let marker = try JSONEncoder().encode(selection)
        try store.write(marker, to: ContentStoreKeys.selectionMarker(courseCode: courseCode, version: version))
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
        let before = try await files(courseCode: courseCode, version: version, manifestSha256: manifestSha256, selection: old)
        let after = try await files(courseCode: courseCode, version: version, manifestSha256: manifestSha256, selection: new)
        let gone = before.all.subtracting(after.all)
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
            return Target(key: try downloader.key(for: url, courseCode: courseCode, version: version), url: url)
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
            [manifest.lexemeIndexPath] + [manifest.themeIndexPath, manifest.audioIndexPath, manifest.verbIndexPath].compactMap { $0 }
        }

        func baseTargets() throws -> [Target] {
            try (manifest.units.map { $0.path } + indexPaths).map { try locate($0) }
        }

        func skillPaths(_ unit: ManifestRef) async throws -> [String] {
            let artifact = try await load(unit.path, as: UnitArtifact.self)
            return artifact.positions.flatMap { $0.skills.map { $0.path } }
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

        /// `audio/<sha256>.<ext>` names its own hash.
        var expectedSha256: String? {
            let parts = key.split(separator: "/")
            guard parts.count == 2, parts[0] == "audio" else { return nil }
            let stem = String(parts[1].split(separator: ".", maxSplits: 1)[0]).lowercased()
            let isHex = stem.count == 64 && stem.allSatisfy { $0.isHexDigit }
            return isHex ? stem : nil
        }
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

    private func fetchAll(_ targets: [Target], _ tracker: Tracker) async throws {
        var seen = Set<String>()
        let unique = targets.filter { seen.insert($0.key).inserted }
        try Task.checkCancellation()
        tracker.discover(unique.count)
        try await withThrowingTaskGroup(of: Void.self) { group in
            var iterator = unique.makeIterator()
            var running = 0
            while running < parallelism, let target = iterator.next() {
                group.addTask { try await self.fetchOne(target, tracker) }
                running += 1
            }
            while try await group.next() != nil {
                try Task.checkCancellation()
                if let target = iterator.next() {
                    group.addTask { try await self.fetchOne(target, tracker) }
                }
            }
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
    }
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
