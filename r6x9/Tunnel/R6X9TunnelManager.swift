import Combine
import Foundation
import NetworkExtension
import os

public enum R6X9TunnelConnectionState: String, Sendable {
    case disconnected = "Off"
    case connecting = "Starting"
    case connected = "Protected"
    case disconnecting = "Stopping"
    case invalid = "Unavailable"
}

/// Main-app controller for installing, toggling, monitoring, and synchronizing rules
/// with the `r6x9Tunnel` Network Extension (`NEPacketTunnelProvider`).
@MainActor
public final class R6X9TunnelManager: ObservableObject {
    @Published public private(set) var connectionState: R6X9TunnelConnectionState = .disconnected
    @Published public private(set) var stats: R6X9TunnelStats = R6X9SharedDefaults.shared.tunnelStats
    @Published public private(set) var logs: [R6X9TunnelLogEntry] = R6X9SharedDefaults.shared.tunnelLogs
    @Published public var blockedDomains: [String] = R6X9SharedDefaults.shared.blockedDomains
    @Published public private(set) var lastError: String?

    private var manager: NETunnelProviderManager?
    private var statusObserver: NSObjectProtocol?
    private var statsTimer: Timer?
    private let logger = Logger(subsystem: R6X9Constants.appBundleIdentifier, category: "R6X9TunnelManager")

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
        R6X9SharedDefaults.shared.blockedDomains = blockedDomains

        if manager == nil {
            await loadOrCreateProfile()
        }

        guard let manager else {
            lastError = "Unable to initialize r6x9Tunnel VPN profile (verify NetworkExtension entitlement)."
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
            logger.error("Failed to start r6x9Tunnel: \(error.localizedDescription)")
        }
    }

    /// Starts `r6x9Tunnel` if needed and awaits up to `timeoutSeconds` until the loopback interface is connected.
    public func ensureConnected(timeoutSeconds: Double = 4.0) async -> Bool {
        if connectionState == .connected {
            return true
        }
        await startTunnel()
        let attempts = max(1, Int(timeoutSeconds / 0.15))
        for _ in 0..<attempts {
            if connectionState == .connected {
                return true
            }
            try? await Task.sleep(nanoseconds: 150_000_000)
        }
        return connectionState == .connected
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
        blockedDomains = R6X9Constants.defaultBlockedDomains
        persistAndNotifyRules()
    }

    public func clearLogs() {
        R6X9SharedDefaults.shared.tunnelLogs = []
        logs = []
    }

    private func loadOrCreateProfile() async {
        do {
            let managers = try await NETunnelProviderManager.loadAllFromPreferences()
            if let existing = managers.first(where: {
                ($0.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier == R6X9Constants.tunnelBundleIdentifier
            }) {
                self.manager = existing
                syncState(from: existing.connection.status)
                return
            }

            let newManager = NETunnelProviderManager()
            newManager.localizedDescription = "r6x9 Loopback & Anti-Snapback"

            let proto = NETunnelProviderProtocol()
            proto.providerBundleIdentifier = R6X9Constants.tunnelBundleIdentifier
            proto.serverAddress = R6X9Constants.tunnelLocalIP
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
        R6X9SharedDefaults.shared.blockedDomains = blockedDomains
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
        stats = R6X9SharedDefaults.shared.tunnelStats
        logs = R6X9SharedDefaults.shared.tunnelLogs
    }
}
