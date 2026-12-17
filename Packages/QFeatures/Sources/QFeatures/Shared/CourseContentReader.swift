import Foundation
import QModel
import QDomain
import QNetwork
import QData

/// Reads the pinned course from the downloaded store (the keys CourseDownloader wrote). Reads are synchronous; with a
/// store that can reach the CDN (`RemoteContentStore`), the `prefetch` calls first bring in what isn't downloaded, so
/// a course downloaded in part reads whole when online.
public struct CourseContentReader: Sendable {
    private let store: ContentFileStore

    public init(store: ContentFileStore) {
        self.store = store
    }

    /// Whether files missing from the device can be fetched (a remote-backed store). Without one, a missing skill file
    /// keeps its old meaning (a standard lesson titled by its key) instead of an unreachable unit.
    public var canReachCdn: Bool { store is ContentPrefetching }

    private func prefetch(_ keys: [String]) async {
        guard let prefetcher = store as? ContentPrefetching, !keys.isEmpty else { return }
        await prefetcher.prefetch(keys)
    }

    /// The skill files of `unitKeys` (every unit when nil) that aren't on the device, fetched for the reads that follow.
    public func prefetchSkills(_ course: CourseRef, unitKeys: [String]? = nil) async {
        guard canReachCdn, let manifest = try? manifest(course) else { return }
        var keys: [String] = []
        for ref in manifest.units where unitKeys?.contains(ref.id) ?? true {
            guard let unit = try? unitArtifact(course, path: ref.path) else { continue }
            keys += unit.positions.flatMap { $0.skills.compactMap { Self.key(course: course, path: $0.path) } }
        }
        await prefetch(keys)
    }

    /// One skill's file, fetched if it isn't on the device.
    public func prefetchSkill(_ course: CourseRef, unitKey: String, skillKey: String) async {
        await prefetchSkills(course, skills: [SkillRef(unitKey: unitKey, skillKey: skillKey)])
    }

    /// These skills' files (a ref with no unit is looked for on every unit), fetched if they aren't on the device.
    public func prefetchSkills(_ course: CourseRef, skills: [SkillRef]) async {
        guard canReachCdn, !skills.isEmpty, let manifest = try? manifest(course) else { return }
        var keys: [String] = []
        for ref in manifest.units {
            guard let unit = try? unitArtifact(course, path: ref.path) else { continue }
            for skillRef in unit.positions.flatMap({ $0.skills }) {
                let wanted = skills.contains { $0.skillKey == skillRef.id && ($0.unitKey == nil || $0.unitKey == unit.id) }
                if wanted, let key = Self.key(course: course, path: skillRef.path) { keys.append(key) }
            }
        }
        await prefetch(keys)
    }

    /// The theme lessons under `lessons/` that aren't on the device.
    public func prefetchThemeLessons(_ course: CourseRef) async {
        guard canReachCdn, let manifest = try? manifest(course), let path = manifest.themeIndexPath,
              let index = try? decode(ThemeIndexArtifact.self, course: course, path: path) else { return }
        await prefetch(index.themes.flatMap { $0.lessons.compactMap { Self.key(course: course, path: $0.path) } })
    }

    /// A file by its path under the version root, fetched if it isn't on the device.
    public func prefetchPath(_ course: CourseRef, path: String) async {
        guard let key = Self.key(course: course, path: path) else { return }
        await prefetch([key])
    }

    /// Whether a file under the version root is readable now (on the device, or fetched this session).
    public func hasFile(_ course: CourseRef, path: String) -> Bool {
        guard let key = Self.key(course: course, path: path) else { return false }
        return store.exists(key)
    }

    /// The unit `skillKey` sits on in `course`, from the unit files alone (they are always on the device); nil if none.
    public func unitKey(_ course: CourseRef, containing skillKey: String) throws -> String? {
        guard let manifest = try manifest(course) else { return nil }
        for ref in manifest.units {
            guard let unit = try unitArtifact(course, path: ref.path) else { continue }
            if unit.positions.contains(where: { $0.skills.contains(where: { $0.id == skillKey }) }) { return unit.id }
        }
        return nil
    }

    /// The store key for a path relative to the version root; ".." resolves within the version tree only.
    /// Nil for an empty or "." segment, an absolute path, or one that climbs above the version root.
    static func key(course: CourseRef, path: String) -> String? {
        let root = ["course", course.code, "v\(course.version)"]
        var parts = root
        for segment in path.split(separator: "/", omittingEmptySubsequences: false).map(String.init) {
            switch segment {
            case "", ".":
                return nil
            case "..":
                if parts.count <= root.count { return nil }
                parts.removeLast()
            default:
                parts.append(segment)
            }
        }
        return parts.count > root.count ? parts.joined(separator: "/") : nil
    }

    /// True when the version can be used on this device: its base is on disk and, for an update of an older version on
    /// the device, its download is whole (`DownloadedCourses.isDownloaded`).
    public func isDownloaded(_ course: CourseRef) -> Bool {
        DownloadedCourses.isDownloaded(course, store: store)
    }

    /// The newest usable version of `code` below `version` on this device, or nil.
    public func newestDownloaded(code: String, below version: Int) -> CourseRef? {
        DownloadedCourses.newest(code: code, below: version, store: store)
    }

    private func decode<T: Decodable>(_ type: T.Type, course: CourseRef, path: String) throws -> T? {
        guard let key = Self.key(course: course, path: path), let data = try store.read(key) else { return nil }
        return try QJSON.makeDecoder().decode(T.self, from: data)
    }

    public func manifest(_ course: CourseRef) throws -> CourseManifest? {
        try decode(CourseManifest.self, course: course, path: "manifest.json")
    }

    /// Journey Basics' lessons, by the manifest's `basicsPath`; nil when the file isn't on disk.
    public func basics(_ course: CourseRef, path: String) throws -> BasicsArtifact? {
        try decode(BasicsArtifact.self, course: course, path: path)
    }

    /// A unit file by its path under the version root (a manifest entry's `path`).
    public func unitArtifact(_ course: CourseRef, path: String) throws -> UnitArtifact? {
        return try decode(UnitArtifact.self, course: course, path: path)
    }

    /// The skill `skillKey` of unit `unitKey`, or nil when the manifest, the unit or the skill is not on disk.
    public func skill(_ course: CourseRef, unitKey: String, skillKey: String) throws -> SkillArtifact? {
        guard let manifest = try manifest(course), let unitRef = manifest.units.first(where: { $0.id == unitKey }),
              let unit = try decode(UnitArtifact.self, course: course, path: unitRef.path),
              let skillRef = unit.positions.flatMap({ $0.skills }).first(where: { $0.id == skillKey }) else { return nil }
        return try decode(SkillArtifact.self, course: course, path: skillRef.path)
    }

    /// A skill file by its path under the version root (a theme lesson's `path`).
    public func skill(_ course: CourseRef, path: String) throws -> SkillArtifact? {
        return try decode(SkillArtifact.self, course: course, path: path)
    }

    /// lexemes.json, or nil when it is not on disk.
    public func lexemeIndex(_ course: CourseRef) throws -> [String: LexemeIndexEntry]? {
        guard let manifest = try manifest(course) else { return nil }
        return try decode([String: LexemeIndexEntry].self, course: course, path: manifest.lexemeIndexPath)
    }

    /// audio.json (voices and story speakers), or nil when the course has none on disk.
    public func audioIndex(_ course: CourseRef) throws -> AudioIndexArtifact? {
        guard let manifest = try manifest(course), let path = manifest.audioIndexPath else { return nil }
        return try decode(AudioIndexArtifact.self, course: course, path: path)
    }

    /// Units, skills, the lexeme index and the verb index, or nil when the manifest, a unit or the lexeme index is missing.
    /// No verb index path, or no verbs.json on disk, gives no verbs rather than no content.
    public func vocabContent(_ course: CourseRef) throws -> VocabContent? {
        guard let manifest = try manifest(course) else { return nil }
        var units: [UnitArtifact] = []
        var skills: [String: SkillArtifact] = [:]
        for ref in manifest.units {
            guard let unit = try decode(UnitArtifact.self, course: course, path: ref.path) else { return nil }
            units.append(unit)
            for skillRef in unit.positions.flatMap({ $0.skills }) {
                if let skill = try decode(SkillArtifact.self, course: course, path: skillRef.path) {
                    skills["\(unit.id)/\(skillRef.id)"] = skill
                }
            }
        }
        guard let lexemes = try decode([String: LexemeIndexEntry].self, course: course, path: manifest.lexemeIndexPath) else { return nil }
        var verbs: [String: VerbIndexEntry] = [:]
        if let path = manifest.verbIndexPath, let decoded = try decode([String: VerbIndexEntry].self, course: course, path: path) {
            verbs = decoded
        }
        return VocabContent(
            courseCode: course.code, units: buildCourseVocabulary(units: units, skills: skills), lexemes: lexemes, verbs: verbs)
    }

    /// The course's voices (audio.json), default first, each with a word it recorded for the Play button.
    /// Like Android, a voice with no recordings is labelled so and has no sample, which hides Play.
    /// The sample is that voice's own recording of the word (there is no text-to-speech).
    public func settingsVoices(_ course: CourseRef) throws -> [SettingsVoice] {
        guard let manifest = try manifest(course), let path = manifest.audioIndexPath,
              let index = try decode(AudioIndexArtifact.self, course: course, path: path) else { return [] }
        let lexemes = try decode([String: LexemeIndexEntry].self, course: course, path: manifest.lexemeIndexPath) ?? [:]
        let tags = lexemes.keys.sorted()
        return index.voices.enumerated().map { offset, voice in
            let defaultMark = offset == 0 ? " (default)" : ""
            let emptyMark = voice.recordings > 0 ? "" : " \u{2014} no recordings yet"
            let sampleTag = tags.first { lexemes[$0]?.audio?[voice.id]?.first != nil }
            let samplePath = sampleTag.flatMap { lexemes[$0]?.audio?[voice.id]?.first }
            let key = samplePath.flatMap { RecordingKeys.storeKey(courseCode: course.code, version: course.version, path: $0) }
            return SettingsVoice(
                id: voice.id, label: voice.name + defaultMark + emptyMark,
                sampleText: key == nil ? nil : sampleTag.map { parseLexemeTag($0).surface }, sampleKey: key)
        }
    }

    /// themes.json and each lesson's title and category; nil when the course has no themes.
    public func themeLibrary(_ course: CourseRef) throws -> ThemeLibraryData? {
        guard let manifest = try manifest(course), let path = manifest.themeIndexPath,
              let index = try decode(ThemeIndexArtifact.self, course: course, path: path) else { return nil }
        var headers: [String: ThemeLessonHeader] = [:]
        for lesson in index.themes.flatMap({ $0.lessons }) where headers[lesson.id] == nil {
            if let skill = try decode(SkillArtifact.self, course: course, path: lesson.path) {
                headers[lesson.id] = ThemeLessonHeader(title: skill.title, category: skill.category)
            }
        }
        return ThemeLibraryData(index: index, headers: headers)
    }
}
