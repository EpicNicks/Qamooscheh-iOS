import Foundation

/// Where downloaded course files live. Keys are paths relative to the CDN base
/// (for example "course/fa/v3/units/u1.json" or "audio/<sha256>.mp3"), so the
/// course tree is pinned per version while audio is shared and hash-addressed.
/// Writes must be atomic: a key that reads back is a whole file.
public protocol ContentFileStore: Sendable {
    func read(_ key: String) throws -> Data?
    func write(_ data: Data, to key: String) throws
    func remove(_ key: String) throws
    /// Whether `key` is in the store, without reading it.
    func exists(_ key: String) -> Bool
}

public extension ContentFileStore {
    func exists(_ key: String) -> Bool {
        (try? read(key)) != nil
    }
}

public struct InvalidStoreKeyError: Error, Equatable, Sendable {
    public let key: String

    public init(key: String) {
        self.key = key
    }
}

public enum ContentStoreKeys {
    /// Marker written only after a version's base (manifest, indexes, every unit JSON) has verified: the version can
    /// be opened offline. Lessons outside the downloaded selection still come from the CDN.
    public static func completeMarker(courseCode: String, version: Int) -> String {
        "course/\(courseCode)/v\(version)/.complete"
    }

    /// The last `DownloadSelection` fully downloaded for a version.
    public static func selectionMarker(courseCode: String, version: Int) -> String {
        "course/\(courseCode)/v\(version)/.selection"
    }

    public static func isComplete(_ store: ContentFileStore, courseCode: String, version: Int, manifestSha256: String) -> Bool {
        let key = completeMarker(courseCode: courseCode, version: version)
        guard let data = try? store.read(key), let text = String(data: data, encoding: .utf8) else { return false }
        return text.lowercased() == manifestSha256.lowercased()
    }

    public static func markComplete(_ store: ContentFileStore, courseCode: String, version: Int, manifestSha256: String) throws {
        try store.write(Data(manifestSha256.lowercased().utf8), to: completeMarker(courseCode: courseCode, version: version))
    }

    /// Marker written with the selection marker once a version's base and the plan's selection are both in: an update
    /// may replace an older version on the device only from then on. Holds the manifest hash, as `.complete` does.
    public static func usableMarker(courseCode: String, version: Int) -> String {
        "course/\(courseCode)/v\(version)/.usable"
    }

    public static func markUsable(_ store: ContentFileStore, courseCode: String, version: Int, manifestSha256: String) throws {
        try store.write(Data(manifestSha256.lowercased().utf8), to: usableMarker(courseCode: courseCode, version: version))
    }

    /// Whether a version may be the one in use: its base is in and either the plan's selection is in too (`.usable`,
    /// or a `.selection` marker) or no older version of the course is on the device (a first download shows the road
    /// once its base is in).
    public static func isUsable(_ store: ContentFileStore, courseCode: String, version: Int, manifestSha256: String) -> Bool {
        guard isComplete(store, courseCode: courseCode, version: version, manifestSha256: manifestSha256) else { return false }
        if hasUsableMarker(store, courseCode: courseCode, version: version, manifestSha256: manifestSha256) { return true }
        return !hasOlderComplete(store, courseCode: courseCode, below: version)
    }

    /// Whether the version's selection is recorded whole: `.usable` with this manifest hash, or a `.selection` marker.
    /// A version made whole before `.usable` existed has only `.selection`, and stays usable. The downloader writes
    /// `.selection` only with `.usable`, or for a version that is usable already (a first download's base), so the
    /// marker alone never lets an unfinished update take over.
    static func hasUsableMarker(_ store: ContentFileStore, courseCode: String, version: Int, manifestSha256: String) -> Bool {
        if let data = try? store.read(usableMarker(courseCode: courseCode, version: version)),
           let text = String(data: data, encoding: .utf8) {
            return text.lowercased() == manifestSha256.lowercased()
        }
        return store.exists(selectionMarker(courseCode: courseCode, version: version))
    }

    /// Whether any version of the course below `version` has its base on the device.
    static func hasOlderComplete(_ store: ContentFileStore, courseCode: String, below version: Int) -> Bool {
        var candidate = version - 1
        while candidate >= 0 {
            if store.exists(completeMarker(courseCode: courseCode, version: candidate)) { return true }
            candidate -= 1
        }
        return false
    }

    /// One unit's checkpoint in a version: written once every file the unit's part of a selection names is in.
    public static func unitCheckpoint(courseCode: String, version: Int, unitId: String) -> String {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_")
        let name = unitId.addingPercentEncoding(withAllowedCharacters: allowed) ?? "unit"
        return "course/\(courseCode)/v\(version)/.units/\(name).json"
    }

    static func validate(_ key: String) throws {
        let parts = key.split(separator: "/", omittingEmptySubsequences: false)
        let bad = key.isEmpty || key.hasPrefix("/") || key.contains("\\")
            || parts.contains(where: { $0.isEmpty || $0 == ".." || $0 == "." })
        if bad { throw InvalidStoreKeyError(key: key) }
    }
}

/// FileManager-backed store rooted at a directory. Writes are atomic
/// (unique temp file, then atomic replace).
public struct FileContentStore: ContentFileStore {
    private let root: URL

    public init(root: URL) {
        self.root = root
    }

    private func fileURL(_ key: String) throws -> URL {
        try ContentStoreKeys.validate(key)
        return root.appendingPathComponent(key, isDirectory: false)
    }

    public func read(_ key: String) throws -> Data? {
        let url = try fileURL(key)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try Data(contentsOf: url)
    }

    public func write(_ data: Data, to key: String) throws {
        let url = try fileURL(key)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Data's atomic write uses a unique temp file and an atomic replace,
        // so concurrent writers of the same key are safe.
        try data.write(to: url, options: .atomic)
    }

    public func remove(_ key: String) throws {
        let url = try fileURL(key)
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
    }

    public func exists(_ key: String) -> Bool {
        guard let url = try? fileURL(key) else { return false }
        return FileManager.default.fileExists(atPath: url.path)
    }
}

/// In-memory store for tests and previews.
public final class InMemoryContentStore: ContentFileStore, @unchecked Sendable {
    private let lock = NSLock()
    private var files: [String: Data] = [:]
    private var writeLog: [String] = []

    public init() {}

    public func read(_ key: String) throws -> Data? {
        try ContentStoreKeys.validate(key)
        lock.lock()
        defer { lock.unlock() }
        return files[key]
    }

    public func write(_ data: Data, to key: String) throws {
        try ContentStoreKeys.validate(key)
        lock.lock()
        defer { lock.unlock() }
        files[key] = data
        writeLog.append(key)
    }

    public func remove(_ key: String) throws {
        try ContentStoreKeys.validate(key)
        lock.lock()
        defer { lock.unlock() }
        files[key] = nil
    }

    public var keys: Set<String> {
        lock.lock()
        defer { lock.unlock() }
        return Set(files.keys)
    }

    /// Every key written, in order, including rewrites.
    public var writes: [String] {
        lock.lock()
        defer { lock.unlock() }
        return writeLog
    }
}
