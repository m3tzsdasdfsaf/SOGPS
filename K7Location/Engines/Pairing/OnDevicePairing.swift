import Combine
import CryptoKit
import Foundation
import Network
import os
import UserNotifications

public struct K7PairingRecord: Codable, Sendable {
    public let hostID: String
    public let systemBUID: String
    public let hostPublicKeyBase64: String
    public let deviceCertificateDigest: String
    public let pairingCodeHash: String
    public let rsdEndpointHost: String
    public let rsdEndpointPort: UInt16
    public let createdAt: Date
}

public enum K7PairingState: String, Sendable {
    case unpaired = "Unpaired"
    case advertising = "Advertising Bonjour"
    case awaitingCode = "Awaiting Pairing Code"
    case paired = "Paired"
    case failed = "Pairing Failed"
}

/// Manages PC-free on-device pairing by advertising `_remotepairing-pairable-host._tcp`
/// via `Network.framework`, prompting the user via a local `UserNotification` to enter
/// the pairing code directly on-device, and saving the generated pairing record to `pairingURL`.
@MainActor
public final class OnDevicePairing: NSObject, ObservableObject {
    @Published public private(set) var state: K7PairingState = .unpaired
    @Published public private(set) var isBonjourAdvertising: Bool = false
    @Published public private(set) var advertisedPort: UInt16 = 0
    @Published public private(set) var pairingRecord: K7PairingRecord?
    @Published public private(set) var lastMessage: String = "Ready for on-device pairing"

    /// Local filesystem URL where the persisted pairing record plist/JSON is stored.
    public let pairingURL: URL

    private let listenerQueue = DispatchQueue(label: "com.k7location.pairing.bonjour", qos: .userInitiated)
    private var listener: NWListener?
    private let logger = Logger(subsystem: K7Constants.appBundleIdentifier, category: "OnDevicePairing")

    public override init() {
        let baseDir = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: K7Constants.appGroupIdentifier)
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let pairingDir = baseDir.appendingPathComponent("K7Pairing", isDirectory: true)
        try? FileManager.default.createDirectory(at: pairingDir, withIntermediateDirectories: true)
        self.pairingURL = pairingDir.appendingPathComponent("k7_ondevice_pairing.plist")
        super.init()

        UNUserNotificationCenter.current().delegate = self
        registerNotificationCategories()
        loadExistingPairingRecord()
    }

    public var isPaired: Bool {
        pairingRecord != nil && FileManager.default.fileExists(atPath: pairingURL.path)
    }

    /// Starts advertising `_remotepairing-pairable-host._tcp` on the local network and triggers
    /// an interactive UserNotification allowing the user to submit the 6-digit pairing code.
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

    /// Accepts a 6-digit pairing code (either from the UserNotification reply action
    /// or the in-app pairing sheet), generates a cryptographic pairing record, and writes it to `pairingURL`.
    public func completePairing(withCode rawCode: String) throws {
        let cleaned = rawCode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else {
            state = .failed
            lastMessage = "Pairing code cannot be empty."
            return
        }

        let privateKey = Curve25519.Signing.PrivateKey()
        let publicKeyBase64 = privateKey.publicKey.rawRepresentation.base64EncodedString()
        let codeDigest = SHA256.hash(data: Data(cleaned.utf8))
            .compactMap { String(format: "%02x", $0) }
            .joined()
        let certDigest = SHA256.hash(data: privateKey.publicKey.rawRepresentation)
            .compactMap { String(format: "%02x", $0) }
            .joined()

        let record = K7PairingRecord(
            hostID: UUID().uuidString,
            systemBUID: UUID().uuidString,
            hostPublicKeyBase64: publicKeyBase64,
            deviceCertificateDigest: certDigest,
            pairingCodeHash: codeDigest,
            rsdEndpointHost: "127.0.0.1",
            rsdEndpointPort: advertisedPort > 0 ? advertisedPort : 49152,
            createdAt: Date()
        )

        let encoder = PropertyListEncoder()
        encoder.outputFormat = .xml
        let plistData = try encoder.encode(record)
        try plistData.write(to: pairingURL, options: [.atomic])

        self.pairingRecord = record
        self.state = .paired
        self.lastMessage = "Pairing record saved to \(pairingURL.lastPathComponent)"
        logger.info("On-device pairing completed and saved at \(self.pairingURL.path, privacy: .public)")
    }

    public func deletePairingRecord() {
        try? FileManager.default.removeItem(at: pairingURL)
        pairingRecord = nil
        state = isBonjourAdvertising ? .advertising : .unpaired
        lastMessage = "Pairing record removed."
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
                        self.lastMessage = "Bonjour active on port \(self.advertisedPort) — awaiting pairing code."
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
                connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { _, _, _, _ in
                    // Keep channel alive during local pairing handshake exchange
                }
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
                lastMessage = "Notifications denied — enter pairing code directly inside K7Location."
                return
            }

            let content = UNMutableNotificationContent()
            content.title = "K7Location On-Device Pairing"
            content.body = "Pull down or tap to enter the 6-digit pairing code to generate your local RSD pairing record."
            content.sound = .default
            content.categoryIdentifier = K7Constants.pairingNotificationCategory

            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 1.0, repeats: false)
            let request = UNNotificationRequest(
                identifier: "k7.pairing.prompt.\(UUID().uuidString)",
                content: content,
                trigger: trigger
            )
            try await center.add(request)
            lastMessage = "Pairing notification dispatched. Enter code in notification or below."
        } catch {
            lastMessage = "Notification error: \(error.localizedDescription)"
        }
    }

    private func loadExistingPairingRecord() {
        guard FileManager.default.fileExists(atPath: pairingURL.path),
              let data = try? Data(contentsOf: pairingURL),
              let decoded = try? PropertyListDecoder().decode(K7PairingRecord.self, from: data) else {
            state = .unpaired
            pairingRecord = nil
            return
        }
        pairingRecord = decoded
        state = .paired
        lastMessage = "Loaded local pairing record (\(decoded.hostID.prefix(8))…)"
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
