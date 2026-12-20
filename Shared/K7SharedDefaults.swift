import Foundation

/// App Group shared persistence for synchronizing blocked domains, tunnel status,
/// and live packet filter telemetry between K7Location and K7Tunnel.
public final class K7SharedDefaults: @unchecked Sendable {
    public static let shared = K7SharedDefaults()

    private let defaults: UserDefaults
    private let lock = NSLock()

    private enum Keys {
        static let blockedDomains = "k7.tunnel.blockedDomains"
        static let tunnelStats = "k7.tunnel.stats"
        static let tunnelLogs = "k7.tunnel.logs"
        static let lastCoordinate = "k7.simulation.lastCoordinate"
    }

    private init() {
        if let groupDefaults = UserDefaults(suiteName: K7Constants.appGroupIdentifier) {
            self.defaults = groupDefaults
        } else {
            self.defaults = .standard
        }
    }

    public var blockedDomains: [String] {
        get {
            lock.lock()
            defer { lock.unlock() }
            if let saved = defaults.stringArray(forKey: Keys.blockedDomains), !saved.isEmpty {
                return saved
            }
            return K7Constants.defaultBlockedDomains
        }
        set {
            lock.lock()
            defer { lock.unlock() }
            defaults.set(newValue, forKey: Keys.blockedDomains)
        }
    }

    public var tunnelStats: K7TunnelStats {
        get {
            lock.lock()
            defer { lock.unlock() }
            guard let data = defaults.data(forKey: Keys.tunnelStats),
                  let decoded = try? JSONDecoder().decode(K7TunnelStats.self, from: data) else {
                return K7TunnelStats()
            }
            return decoded
        }
        set {
            lock.lock()
            defer { lock.unlock() }
            if let data = try? JSONEncoder().encode(newValue) {
                defaults.set(data, forKey: Keys.tunnelStats)
            }
        }
    }

    public var tunnelLogs: [K7TunnelLogEntry] {
        get {
            lock.lock()
            defer { lock.unlock() }
            guard let data = defaults.data(forKey: Keys.tunnelLogs),
                  let decoded = try? JSONDecoder().decode([K7TunnelLogEntry].self, from: data) else {
                return []
            }
            return decoded
        }
        set {
            lock.lock()
            defer { lock.unlock() }
            let trimmed = Array(newValue.prefix(80))
            if let data = try? JSONEncoder().encode(trimmed) {
                defaults.set(data, forKey: Keys.tunnelLogs)
            }
        }
    }

    public func appendTunnelLog(action: String, target: String) {
        var logs = tunnelLogs
        logs.insert(K7TunnelLogEntry(action: action, target: target), at: 0)
        tunnelLogs = logs
    }

    public var lastCoordinate: K7Coordinate {
        get {
            lock.lock()
            defer { lock.unlock() }
            guard let data = defaults.data(forKey: Keys.lastCoordinate),
                  let decoded = try? JSONDecoder().decode(K7Coordinate.self, from: data) else {
                return K7Coordinate(
                    latitude: K7Constants.defaultLatitude,
                    longitude: K7Constants.defaultLongitude
                )
            }
            return decoded
        }
        set {
            lock.lock()
            defer { lock.unlock() }
            if let data = try? JSONEncoder().encode(newValue) {
                defaults.set(data, forKey: Keys.lastCoordinate)
            }
        }
    }
}
