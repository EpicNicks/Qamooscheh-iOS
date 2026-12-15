import Foundation
import QNetwork

/// A store that can fetch what isn't on the device from the CDN, for the reads that follow.
public protocol ContentPrefetching: Sendable {
    /// Fetches the keys that are not in the store. Failures (offline, say) leave them missing; it never throws.
    func prefetch(_ keys: [String]) async
}

/// Course files read through the device first and the CDN second (course-offline-download-choice: only the chosen
/// part of a course is downloaded; the rest is read from the CDN when online, as the web does).
///
/// Reads are synchronous: the disk, else the files fetched earlier this session (kept in memory, never written to
/// disk, so they don't count as downloaded and need no clean-up). `prefetch` fills that memory ahead of the reads.
/// Writes and removals go to the disk. A content-addressed recording (`audio/<sha256>.<ext>`) is kept only when its
/// bytes hash to its name.
public final class RemoteContentStore: ContentFileStore, ContentPrefetching, @unchecked Sendable {
    private let disk: ContentFileStore
    private let base: String
    private let session: URLSession
    private let cache: ContentMemoryCache
    private let parallelism: Int

    public init(
        disk: ContentFileStore, cdnBaseURL: URL, session: URLSession = .shared,
        cache: ContentMemoryCache = .shared, parallelism: Int = 6
    ) {
        self.disk = disk
        var text = cdnBaseURL.absoluteString
        while text.hasSuffix("/") { text.removeLast() }
        self.base = text
        self.session = session
        self.cache = cache
        self.parallelism = max(1, parallelism)
    }

    public func read(_ key: String) throws -> Data? {
        if let data = try disk.read(key) { return data }
        return cache.get(key)
    }

    public func write(_ data: Data, to key: String) throws {
        try disk.write(data, to: key)
    }

    public func remove(_ key: String) throws {
        cache.remove(key)
        try disk.remove(key)
    }

    public func exists(_ key: String) -> Bool {
        disk.exists(key) || cache.get(key) != nil
    }

    /// Whether `key` is on the device (not just fetched this session).
    public func isOnDisk(_ key: String) -> Bool {
        disk.exists(key)
    }

    /// The device's own store, without the CDN (what the downloader writes to and checks).
    public var diskStore: ContentFileStore { disk }

    public func prefetch(_ keys: [String]) async {
        var seen = Set<String>()
        let missing = keys.filter { seen.insert($0).inserted && !exists($0) }
        if missing.isEmpty { return }
        await withTaskGroup(of: Void.self) { group in
            var iterator = missing.makeIterator()
            var running = 0
            while running < parallelism, let key = iterator.next() {
                group.addTask { _ = await self.fetch(key) }
                running += 1
            }
            while await group.next() != nil {
                if let key = iterator.next() {
                    group.addTask { _ = await self.fetch(key) }
                }
            }
        }
    }

    /// One file: the store's copy, else the CDN's (kept in memory). Nil when neither can be had.
    public func fetch(_ key: String) async -> Data? {
        if let data = try? read(key) { return data }
        guard (try? ContentStoreKeys.validate(key)) != nil, let url = url(for: key) else { return nil }
        guard let result = try? await session.data(from: url),
              let http = result.1 as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return nil }
        let data = result.0
        if let expected = Self.expectedSha256(key), Sha256.hex(data) != expected { return nil }
        cache.put(data, for: key)
        return data
    }

    func url(for key: String) -> URL? {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/")
        let path = key.split(separator: "/").map { String($0).addingPercentEncoding(withAllowedCharacters: allowed) ?? String($0) }
        return URL(string: base + "/" + path.joined(separator: "/"))
    }

    /// `audio/<sha256>.<ext>` names its own hash.
    static func expectedSha256(_ key: String) -> String? {
        let parts = key.split(separator: "/")
        guard parts.count == 2, parts[0] == "audio" else { return nil }
        let stem = String(parts[1].split(separator: ".", maxSplits: 1)[0]).lowercased()
        let isHex = stem.count == 64 && stem.allSatisfy { $0.isHexDigit }
        return isHex ? stem : nil
    }
}

/// Files fetched from the CDN this session, bounded by total size (the oldest go first).
public final class ContentMemoryCache: @unchecked Sendable {
    public static let shared = ContentMemoryCache()

    private let lock = NSLock()
    private let limit: Int
    private var files: [String: Data] = [:]
    private var order: [String] = []
    private var total = 0

    public init(limitBytes: Int = 64 * 1024 * 1024) {
        self.limit = limitBytes
    }

    public func get(_ key: String) -> Data? {
        lock.lock()
        defer { lock.unlock() }
        return files[key]
    }

    public func put(_ data: Data, for key: String) {
        lock.lock()
        defer { lock.unlock() }
        if let old = files[key] {
            total -= old.count
            order.removeAll { $0 == key }
        }
        files[key] = data
        order.append(key)
        total += data.count
        while total > limit, order.count > 1 {
            let oldest = order.removeFirst()
            if let gone = files.removeValue(forKey: oldest) { total -= gone.count }
        }
    }

    public func remove(_ key: String) {
        lock.lock()
        defer { lock.unlock() }
        if let gone = files.removeValue(forKey: key) {
            total -= gone.count
            order.removeAll { $0 == key }
        }
    }
}

/// The course CDN.
public enum ContentCdn {
    public static let defaultBaseURL = URL(string: "https://cdn.parsling.com")!
}
