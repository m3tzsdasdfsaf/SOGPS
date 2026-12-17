import Foundation
import NetworkExtension
import Combine

enum VPNTunnelError: LocalizedError {
    case entitlementUnavailable(String)
    case connectionTimedOut
    case failedToStart(String)

    var errorDescription: String? {
        switch self {
        case .entitlementUnavailable(let detail):
            return "تعذر تفعيل نفق NetworkExtension (يتطلب توقيع شهادة مطوّر بصلاحية NetworkExtension): \(detail)"
        case .connectionTimedOut:
            return "انتهت مهلة اتصال نفق الـ VPN بالسيرفر."
        case .failedToStart(let detail):
            return "تعذر تشغيل نفق الـ VPN: \(detail)"
        }
    }
}

/// Manages the NEPacketTunnelProvider (`com.mjro7.sogps.tunnel`) lifecycle for
/// short-lived Connect -> Execute -> Disconnect bursts so the VPN icon disappears immediately.
final class VPNTunnelController: ObservableObject {
    static let tunnelBundleIdentifier = "com.mjro7.sogps.tunnel"

    @Published private(set) var status: NEVPNStatus = .disconnected

    private var activeManager: NETunnelProviderManager?
    private var statusObserver: NSObjectProtocol?
    private var pendingConnectCompletion: ((Result<Void, Error>) -> Void)?
    private var connectTimeoutWorkItem: DispatchWorkItem?

    var statusLabel: String {
        switch status {
        case .connected:
            return "VPN متصل (مؤقت)"
        case .connecting, .reasserting:
            return "جاري تشغيل VPN..."
        case .disconnecting:
            return "جاري فصل VPN..."
        case .disconnected, .invalid:
            return "VPN مفصول (مخفي)"
        @unknown default:
            return "VPN مفصول"
        }
    }

    init() {
        statusObserver = NotificationCenter.default.addObserver(
            forName: .NEVPNStatusDidChange,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let self = self,
                  let connection = notification.object as? NEVPNConnection else { return }
            self.handleStatusUpdate(connection.status)
        }
        loadExistingManager()
    }

    deinit {
        connectTimeoutWorkItem?.cancel()
        if let observer = statusObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    private func loadExistingManager() {
        NETunnelProviderManager.loadAllFromPreferences { [weak self] managers, _ in
            guard let self = self else { return }
            DispatchQueue.main.async {
                if let existing = managers?.first(where: {
                    ($0.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier == Self.tunnelBundleIdentifier
                }) {
                    self.activeManager = existing
                    self.status = existing.connection.status
                }
            }
        }
    }

    /// Ensures the VPN profile is configured, starts the tunnel, and calls `completion` once `.connected`.
    func connectTemporarily(
        serverHost: String,
        tunnelPort: Int = 51820,
        timeoutSeconds: TimeInterval = 7.0,
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        if let manager = activeManager, manager.connection.status == .connected {
            completion(.success(()))
            return
        }

        NETunnelProviderManager.loadAllFromPreferences { [weak self] managers, loadError in
            guard let self = self else { return }

            if let loadError = loadError {
                DispatchQueue.main.async {
                    completion(.failure(VPNTunnelError.entitlementUnavailable(loadError.localizedDescription)))
                }
                return
            }

            let manager = managers?.first(where: {
                ($0.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier == Self.tunnelBundleIdentifier
            }) ?? NETunnelProviderManager()

            let proto = (manager.protocolConfiguration as? NETunnelProviderProtocol) ?? NETunnelProviderProtocol()
            proto.providerBundleIdentifier = Self.tunnelBundleIdentifier
            proto.serverAddress = serverHost
            proto.disconnectOnSleep = false
            proto.providerConfiguration = [
                "serverHost": serverHost,
                "tunnelPort": tunnelPort,
                "tunnelLocalIP": "10.66.66.2",
                "tunnelSubnetMask": "255.255.255.0",
                "dnsServer": "1.1.1.1",
                "mtu": 1280
            ]

            manager.protocolConfiguration = proto
            manager.localizedDescription = "R6X9 GPS Tunnel"
            manager.isEnabled = true

            manager.saveToPreferences { saveError in
                if let saveError = saveError {
                    DispatchQueue.main.async {
                        completion(.failure(VPNTunnelError.entitlementUnavailable(saveError.localizedDescription)))
                    }
                    return
                }

                manager.loadFromPreferences { reloadError in
                    DispatchQueue.main.async {
                        if let reloadError = reloadError {
                            completion(.failure(VPNTunnelError.failedToStart(reloadError.localizedDescription)))
                            return
                        }

                        self.activeManager = manager
                        self.status = manager.connection.status

                        if manager.connection.status == .connected {
                            completion(.success(()))
                            return
                        }

                        self.beginWaitingForConnect(timeoutSeconds: timeoutSeconds, completion: completion)

                        let startOptions: [String: NSObject] = [
                            "serverHost": serverHost as NSString,
                            "tunnelPort": NSNumber(value: tunnelPort)
                        ]
                        do {
                            try manager.connection.startVPNTunnel(options: startOptions)
                        } catch {
                            self.finishPendingConnect(.failure(VPNTunnelError.failedToStart(error.localizedDescription)))
                        }
                    }
                }
            }
        }
    }

    /// Immediately stops the VPN tunnel so the VPN badge vanishes from the iOS status bar.
    func disconnectImmediately() {
        DispatchQueue.main.async {
            self.connectTimeoutWorkItem?.cancel()
            self.connectTimeoutWorkItem = nil
            self.pendingConnectCompletion = nil
            self.activeManager?.connection.stopVPNTunnel()
        }
    }

    // MARK: - Private Wait Helpers

    private func beginWaitingForConnect(
        timeoutSeconds: TimeInterval,
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        connectTimeoutWorkItem?.cancel()
        pendingConnectCompletion = completion

        let timeout = DispatchWorkItem { [weak self] in
            self?.finishPendingConnect(.failure(VPNTunnelError.connectionTimedOut))
        }
        connectTimeoutWorkItem = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + timeoutSeconds, execute: timeout)
    }

    private func handleStatusUpdate(_ newStatus: NEVPNStatus) {
        status = newStatus

        guard pendingConnectCompletion != nil else { return }
        switch newStatus {
        case .connected:
            finishPendingConnect(.success(()))
        case .disconnected, .invalid:
            finishPendingConnect(.failure(VPNTunnelError.failedToStart("تم رفض الاتصال أو فشل النفق.")))
        default:
            break
        }
    }

    private func finishPendingConnect(_ result: Result<Void, Error>) {
        connectTimeoutWorkItem?.cancel()
        connectTimeoutWorkItem = nil
        guard let callback = pendingConnectCompletion else { return }
        pendingConnectCompletion = nil
        callback(result)
    }
}
