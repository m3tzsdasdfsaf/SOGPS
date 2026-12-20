import Combine
import Foundation
import NetworkExtension
import os

public enum K7TunnelConnectionState: String, Sendable {
    case disconnected = "Off"
    case connecting = "Starting"
    case connected = "Protected"
    case disconnecting = "Stopping"
    case invalid = "Unavailable"
}

/// Main-app controller for installing, toggling, monitoring, and synchronizing rules
/// with the `K7Tunnel` Network Extension (`NEPacketTunnelProvider`).
@MainActor
public final class K7TunnelManager: ObservableObject {
    @Published public private(set) var connectionState: K7TunnelConnectionState = .disconnected
    @Published public private(set) var stats: K7TunnelStats = K7SharedDefaults.shared.tunnelStats
    @Published public private(set) var logs: [K7TunnelLogEntry] = K7SharedDefaults.shared.tunnelLogs
    @Published public var blockedDomains: [String] = K7SharedDefaults.shared.blockedDomains
    @Published public private(set) var lastError: String?

    private var manager: NETunnelProviderManager?
    private var statusObserver: NSObjectProtocol?
    private var statsTimer: Timer?
    private let logger = Logger(subsystem: K7Constants.appBundleIdentifier, category: "K7TunnelManager")

    public var isConnectedOrConnecting: Bool {
        connectionState == .connected || connectionState == .connecting
    }

    public init() {
        registerStatusObserver()
        startStatsPolling()
        Task {
            await loadOrCreateProfile()
        }
    }

    deinit {
        if let observer = statusObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        statsTimer?.invalidate()
    }

    public func toggleTunnel() async {
        if isConnectedOrConnecting {
            stopTunnel()
        } else {
            await startTunnel()
        }
    }

    public func startTunnel() async {
        lastError = nil
        K7SharedDefaults.shared.blockedDomains = blockedDomains

        if manager == nil {
            await loadOrCreateProfile()
        }

        guard let manager else {
            lastError = "Unable to initialize VPN profile (check NetworkExtension entitlement)."
            return
        }

        do {
            manager.isEnabled = true
            try await manager.saveToPreferences()
            try await manager.loadFromPreferences()
            try manager.connection.startVPNTunnel()
            syncState(from: manager.connection.status)
        } catch {
            lastError = error.localizedDescription
            logger.error("Failed to start K7Tunnel: \(error.localizedDescription)")
        }
    }

    public func stopTunnel() {
        manager?.connection.stopVPNTunnel()
        if let status = manager?.connection.status {
            syncState(from: status)
        } else {
            connectionState = .disconnected
        }
    }

    public func addBlockedDomain(_ domain: String) {
        let cleaned = domain.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !cleaned.isEmpty, !blockedDomains.contains(cleaned) else { return }
        blockedDomains.append(cleaned)
        persistAndNotifyRules()
    }

    public func removeBlockedDomains(at offsets: IndexSet) {
        for index in offsets.sorted(by: >) where blockedDomains.indices.contains(index) {
            blockedDomains.remove(at: index)
        }
        persistAndNotifyRules()
    }

    public func resetDefaultDomains() {
        blockedDomains = K7Constants.defaultBlockedDomains
        persistAndNotifyRules()
    }

    public func clearLogs() {
        K7SharedDefaults.shared.tunnelLogs = []
        logs = []
    }

    // MARK: - Private Profile & IPC Management

    private func loadOrCreateProfile() async {
        do {
            let managers = try await NETunnelProviderManager.loadAllFromPreferences()
            if let existing = managers.first(where: {
                ($0.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier == K7Constants.tunnelBundleIdentifier
            }) {
                self.manager = existing
                syncState(from: existing.connection.status)
                return
            }

            let newManager = NETunnelProviderManager()
            newManager.localizedDescription = "K7Location Anti-Snapback"

            let proto = NETunnelProviderProtocol()
            proto.providerBundleIdentifier = K7Constants.tunnelBundleIdentifier
            proto.serverAddress = K7Constants.tunnelLocalIP
            proto.disconnectOnSleep = false

            newManager.protocolConfiguration = proto
            newManager.isEnabled = true
            try await newManager.saveToPreferences()
            try await newManager.loadFromPreferences()

            self.manager = newManager
            syncState(from: newManager.connection.status)
        } catch {
            lastError = error.localizedDescription
            logger.debug("loadOrCreateProfile note: \(error.localizedDescription)")
        }
    }

    private func persistAndNotifyRules() {
        K7SharedDefaults.shared.blockedDomains = blockedDomains
        if let session = manager?.connection as? NETunnelProviderSession,
           connectionState == .connected {
            try? session.sendProviderMessage(Data("RELOAD_RULES".utf8)) { _ in }
        }
    }

    private func registerStatusObserver() {
        statusObserver = NotificationCenter.default.addObserver(
            forName: .NEVPNStatusDidChange,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let connection = notification.object as? NEVPNConnection else { return }
            let status = connection.status
            Task { @MainActor [weak self] in
                self?.syncState(from: status)
            }
        }
    }

    private func syncState(from vpnStatus: NEVPNStatus) {
        switch vpnStatus {
        case .connected:
            connectionState = .connected
        case .connecting, .reasserting:
            connectionState = .connecting
        case .disconnecting:
            connectionState = .disconnecting
        case .disconnected:
            connectionState = .disconnected
        case .invalid:
            connectionState = .invalid
        @unknown default:
            connectionState = .disconnected
        }
        refreshSharedTelemetry()
    }

    private func startStatsPolling() {
        statsTimer?.invalidate()
        statsTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshSharedTelemetry()
            }
        }
        if let statsTimer {
            RunLoop.main.add(statsTimer, forMode: .common)
        }
    }

    private func refreshSharedTelemetry() {
        stats = K7SharedDefaults.shared.tunnelStats
        logs = K7SharedDefaults.shared.tunnelLogs
    }
}
