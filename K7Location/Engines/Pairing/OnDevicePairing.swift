import Combine
import CryptoKit
import Foundation
import Network
import os
import UserNotifications

public struct K7PairingRecord: Codable, Sendable {
    public let hostID: String
    public let systemBUID: String
    public let udid: String?
    public let wifiMACAddress: String?
    public let isVerifiedApplePairing: Bool
    public let rsdEndpointHost: String
    public let rsdEndpointPort: UInt16
    public let createdAt: Date
}

public enum K7PairingState: String, Sendable {
    case unpaired = "Unpaired"
    case advertising = "Advertising Bonjour"
    case awaitingCode = "Awaiting Pairing Code"
    case paired = "Verified Pairing"
    case localOnly = "Local Key Only"
    case failed = "Pairing Failed"
}

/// Manages pairing files for on-device iOS 17–26 RSD/XPC Location Simulation:
/// 1. Imports and validates genuine `.mobiledevicepairing` / `.plist` pairing records
///    (from `idevice_pair`, `SideStore`, `StikDebug`, `JitterbugPair`, etc.).
/// 2. Also advertises `_remotepairing-pairable-host._tcp` via `Network.framework` and
///    dispatches local `UserNotification` code prompts.
@MainActor
public final class OnDevicePairing: NSObject, ObservableObject {
    @Published public private(set) var state: K7PairingState = .unpaired
    @Published public private(set) var isBonjourAdvertising: Bool = false
    @Published public private(set) var advertisedPort: UInt16 = 0
    @Published public private(set) var pairingRecord: K7PairingRecord?
    @Published public private(set) var lastMessage: String = "Import a real .mobiledevicepairing / .plist file to enable system GPS spoofing."

    /// Local filesystem URL where the active pairing plist is persisted.
    public let pairingURL: URL

    private let listenerQueue = DispatchQueue(label: "com.k7location.pairing.bonjour", qos: .userInitiated)
    private var listener: NWListener?
    private let bridge: K7DeviceLocationBridge
    private let logger = Logger(subsystem: K7Constants.appBundleIdentifier, category: "OnDevicePairing")

    public init(bridge: K7DeviceLocationBridge = K7DynamicIDeviceBridge()) {
        self.bridge = bridge
        let baseDir = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: K7Constants.appGroupIdentifier)
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let pairingDir = baseDir.appendingPathComponent("K7Pairing", isDirectory: true)
        try? FileManager.default.createDirectory(at: pairingDir, withIntermediateDirectories: true)
        self.pairingURL = pairingDir.appendingPathComponent("k7_pairing.mobiledevicepairing")
        super.init()

        UNUserNotificationCenter.current().delegate = self
        registerNotificationCategories()
        loadExistingPairingRecord()
    }

    public var isPaired: Bool {
        pairingRecord?.isVerifiedApplePairing == true && FileManager.default.fileExists(atPath: pairingURL.path)
    }

    /// Imports and cryptographically validates a real Apple iOS pairing plist (`.mobiledevicepairing` / `.plist`).
    public func importPairingFile(from sourceURL: URL) throws {
        let accessed = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if accessed {
                sourceURL.stopAccessingSecurityScopedResource()
            }
        }

        let rawData = try Data(contentsOf: sourceURL)
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("k7_validate_\(UUID().uuidString).plist")
        defer { try? FileManager.default.removeItem(at: tempURL) }
        try rawData.write(to: tempURL, options: [.atomic])

        // Validate via plist key inspection + native Rust idevice::PairingFile parser
        try bridge.validatePairingFile(at: tempURL)

        let plistObj = try PropertyListSerialization.propertyList(from: rawData, format: nil) as? [String: Any]
        let hostID = (plistObj?["HostID"] as? String) ?? UUID().uuidString
        let systemBUID = (plistObj?["SystemBUID"] as? String) ?? UUID().uuidString
        let udid = plistObj?["UDID"] as? String
        let wifiMAC = plistObj?["WiFiMACAddress"] as? String

        try rawData.write(to: pairingURL, options: [.atomic])

        let record = K7PairingRecord(
            hostID: hostID,
            systemBUID: systemBUID,
            udid: udid,
            wifiMACAddress: wifiMAC,
            isVerifiedApplePairing: true,
            rsdEndpointHost: K7Constants.tunnelLoopbackPeerIP,
            rsdEndpointPort: K7Constants.lockdowndPort,
            createdAt: Date()
        )
        self.pairingRecord = record
        self.state = .paired
        let shortID = udid.map { String($0.prefix(10)) + "…" } ?? String(hostID.prefix(8)) + "…"
        self.lastMessage = "Verified Apple pairing file imported (\(shortID)). Ready for iOS 17–26 RSD."
        logger.info("Imported verified iOS pairing file to \(self.pairingURL.path, privacy: .public)")
    }

    /// Starts advertising `_remotepairing-pairable-host._tcp` on the local network and triggers
    /// an interactive UserNotification allowing the user to submit a 6-digit pairing code.
    public func beginOnDevicePairing() async {
        state = .advertising
        lastMessage = "Starting Bonjour advertiser (\(K7Constants.remotePairingBonjourType))..."

        startBonjourAdvertisement()
        await requestNotificationPermissionAndPrompt()
    }

    public func stopBonjourAdvertisement() {
        listener?.cancel()
        listener = nil
        isBonjourAdvertising = false
        advertisedPort = 0
        if !isPaired {
            state = .unpaired
        }
    }

    /// Accepts a 6-digit code from the notification or in-app input (local key session scaffold).
    public func completePairing(withCode rawCode: String) throws {
        let cleaned = rawCode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else {
            state = .failed
            lastMessage = "Pairing code cannot be empty."
            return
        }

        let record = K7PairingRecord(
            hostID: UUID().uuidString,
            systemBUID: UUID().uuidString,
            udid: nil,
            wifiMACAddress: nil,
            isVerifiedApplePairing: false,
            rsdEndpointHost: K7Constants.tunnelLoopbackPeerIP,
            rsdEndpointPort: K7Constants.lockdowndPort,
            createdAt: Date()
        )
        self.pairingRecord = record
        self.state = .localOnly
        self.lastMessage = "Local session code accepted. For real system GPS injection, import a .mobiledevicepairing / .plist file."
    }

    public func deletePairingRecord() {
        try? FileManager.default.removeItem(at: pairingURL)
        pairingRecord = nil
        state = isBonjourAdvertising ? .advertising : .unpaired
        lastMessage = "Pairing record removed. Import a .mobiledevicepairing / .plist file."
    }

    // MARK: - Bonjour Advertisement

    private func startBonjourAdvertisement() {
        listener?.cancel()
        listener = nil

        do {
            let tcpOptions = NWProtocolTCP.Options()
            tcpOptions.noDelay = true
            let params = NWParameters(tls: nil, tcp: tcpOptions)
            params.includePeerToPeer = true

            let nwListener = try NWListener(using: params)
            nwListener.service = NWListener.Service(
                name: "K7Location-Host-\(String(UUID().uuidString.prefix(4)))",
                type: K7Constants.remotePairingBonjourType
            )

            nwListener.stateUpdateHandler = { [weak self] newState in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    switch newState {
                    case .ready:
                        self.isBonjourAdvertising = true
                        self.advertisedPort = nwListener.port?.rawValue ?? 0
                        if !self.isPaired {
                            self.state = .awaitingCode
                        }
                        self.lastMessage = "Bonjour active on port \(self.advertisedPort)."
                    case .failed(let error):
                        self.isBonjourAdvertising = false
                        self.state = .failed
                        self.lastMessage = "Bonjour error: \(error.localizedDescription)"
                    case .cancelled:
                        self.isBonjourAdvertising = false
                        self.advertisedPort = 0
                    default:
                        break
                    }
                }
            }

            nwListener.newConnectionHandler = { [weak self] connection in
                self?.handleIncomingPairingConnection(connection)
            }

            self.listener = nwListener
            nwListener.start(queue: listenerQueue)
        } catch {
            state = .failed
            lastMessage = "Failed to start Bonjour listener: \(error.localizedDescription)"
        }
    }

    private nonisolated func handleIncomingPairingConnection(_ connection: NWConnection) {
        connection.stateUpdateHandler = { state in
            if case .ready = state {
                connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { _, _, _, _ in }
            }
        }
        connection.start(queue: listenerQueue)
    }

    // MARK: - Local UserNotification Pairing Code Prompt

    private func registerNotificationCategories() {
        let codeInputAction = UNTextInputNotificationAction(
            identifier: K7Constants.pairingNotificationActionInput,
            title: "Enter Pairing Code",
            options: [],
            textInputButtonTitle: "Pair",
            textInputPlaceholder: "6-digit code"
        )
        let category = UNNotificationCategory(
            identifier: K7Constants.pairingNotificationCategory,
            actions: [codeInputAction],
            intentIdentifiers: [],
            options: []
        )
        UNUserNotificationCenter.current().setNotificationCategories([category])
    }

    private func requestNotificationPermissionAndPrompt() async {
        let center = UNUserNotificationCenter.current()
        do {
            let granted = try await center.requestAuthorization(options: [.alert, .sound, .badge])
            guard granted else {
                lastMessage = "Notifications denied — enter code or import pairing file inside K7Location."
                return
            }

            let content = UNMutableNotificationContent()
            content.title = "K7Location On-Device Pairing"
            content.body = "Pull down to enter the 6-digit pairing code, or import your .mobiledevicepairing file in Engine Diagnostics."
            content.sound = .default
            content.categoryIdentifier = K7Constants.pairingNotificationCategory

            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 1.0, repeats: false)
            let request = UNNotificationRequest(
                identifier: "k7.pairing.prompt.\(UUID().uuidString)",
                content: content,
                trigger: trigger
            )
            try await center.add(request)
        } catch {
            lastMessage = "Notification error: \(error.localizedDescription)"
        }
    }

    private func loadExistingPairingRecord() {
        guard FileManager.default.fileExists(atPath: pairingURL.path) else {
            state = .unpaired
            pairingRecord = nil
            return
        }

        do {
            try bridge.validatePairingFile(at: pairingURL)
            let data = try Data(contentsOf: pairingURL)
            let plistObj = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
            let hostID = (plistObj?["HostID"] as? String) ?? UUID().uuidString
            let systemBUID = (plistObj?["SystemBUID"] as? String) ?? UUID().uuidString
            let udid = plistObj?["UDID"] as? String
            let wifiMAC = plistObj?["WiFiMACAddress"] as? String

            pairingRecord = K7PairingRecord(
                hostID: hostID,
                systemBUID: systemBUID,
                udid: udid,
                wifiMACAddress: wifiMAC,
                isVerifiedApplePairing: true,
                rsdEndpointHost: K7Constants.tunnelLoopbackPeerIP,
                rsdEndpointPort: K7Constants.lockdowndPort,
                createdAt: Date()
            )
            state = .paired
            lastMessage = "Verified iOS pairing file loaded (\(hostID.prefix(8))…)."
        } catch {
            state = .unpaired
            pairingRecord = nil
            lastMessage = "Import a valid .mobiledevicepairing / .plist file to enable system GPS simulation."
        }
    }
}

extension OnDevicePairing: UNUserNotificationCenterDelegate {
    public nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        return [.banner, .sound]
    }

    public nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        if response.actionIdentifier == K7Constants.pairingNotificationActionInput,
           let textResponse = response as? UNTextInputNotificationResponse {
            let code = textResponse.userText
            await MainActor.run {
                try? self.completePairing(withCode: code)
            }
        }
    }
}
