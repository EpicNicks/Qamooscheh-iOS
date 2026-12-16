import Foundation
#if canImport(Network)
import Network
#endif

/// What the device's connection costs, for deciding whether a course update may download without asking.
public enum NetworkKind: String, Equatable, Sendable {
    /// Wi-Fi or wired, not marked expensive or constrained (Low Data Mode).
    case unmetered
    /// Mobile data, a personal hotspot, or any path the system marks expensive or constrained.
    case metered
    case offline
    /// Not reported yet.
    case unknown
}

public extension Notification.Name {
    /// Posted (on no particular queue) when `SystemNetworkCost` sees the connection's kind change; the app's course
    /// downloads start the jobs waiting for a connection on it.
    static let networkKindChanged = Notification.Name("qamooscheh.networkKindChanged")
}

public protocol NetworkCostReading: Sendable {
    func current() -> NetworkKind
}

/// A fixed answer, for tests and previews.
public struct FixedNetworkCost: NetworkCostReading {
    public let kind: NetworkKind

    public init(_ kind: NetworkKind) {
        self.kind = kind
    }

    public func current() -> NetworkKind { kind }
}

#if canImport(Network)
/// The system's current path, from NWPathMonitor.
public final class SystemNetworkCost: NetworkCostReading, @unchecked Sendable {
    public static let shared = SystemNetworkCost()

    private let monitor = NWPathMonitor()
    private let lock = NSLock()
    private var kind: NetworkKind = .unknown

    public init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let next = SystemNetworkCost.kind(of: path)
            guard let self = self else { return }
            self.lock.lock()
            let changed = self.kind != next
            self.kind = next
            self.lock.unlock()
            if changed { NotificationCenter.default.post(name: .networkKindChanged, object: self) }
        }
        monitor.start(queue: DispatchQueue(label: "qamooscheh.network-cost"))
    }

    deinit {
        monitor.cancel()
    }

    public func current() -> NetworkKind {
        lock.lock()
        defer { lock.unlock() }
        return kind
    }

    static func kind(of path: NWPath) -> NetworkKind {
        guard path.status == .satisfied else { return .offline }
        if path.isExpensive || path.isConstrained { return .metered }
        if path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet) { return .unmetered }
        return .metered
    }
}
#endif

/// What to do about a course version that isn't on the device yet (course-download-consent, silent-update-on-wifi).
public enum UpdateDownloadDecision: Equatable, Sendable {
    /// Download in the background without asking.
    case download
    /// Show the size and ask first; keep the older version in use meanwhile.
    case ask
    /// Offline: nothing to do until a connection comes back.
    case wait
}

public enum UpdateDownloadPolicy {
    /// A first download (nothing of the course on the device) never asks. An update downloads silently on Wi-Fi only;
    /// on mobile data, or an unknown connection, it asks first.
    public static func decide(firstDownload: Bool, network: NetworkKind) -> UpdateDownloadDecision {
        if firstDownload { return .download }
        if network == .offline { return .wait }
        return network == .unmetered ? .download : .ask
    }
}
