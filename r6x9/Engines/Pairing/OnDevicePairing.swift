import Combine
import Darwin
import Foundation
import Network
import os
import UserNotifications

public enum R6X9PairingStage: String, Sendable {
    case unpaired = "Unpaired"
    case startingTunnel = "Starting Tunnel"
    case advertisingBonjour = "Advertising Bonjour"
    case awaitingPIN = "Awaiting 6-Digit PIN"
    case completingHandshake = "Completing Handshake"
    case verified = "Verified Pairing"
    case failed = "Pairing Failed"
}

public struct R6X9DiscoveredRemotePairingEndpoint: Sendable {
    public let hostIP: String
    public let port: UInt16
}

/// Real on-device iOS RemotePairing orchestrator backed by `r6x9RustCore` (idevice 0.1.68).
///
/// Zero dummy/mock records: every pairing record persisted to `pairingURL` is produced
/// by a genuine cryptographic SRP-6a + ChaCha20Poly1305 + Ed25519 handshake with iOS
/// (and verified through `r6x9_validate_pairing`).
@MainActor
public final class OnDevicePairing: NSObject, ObservableObject {
    @Published public private(set) var stage: R6X9PairingStage = .unpaired
    @Published public private(set) var isWiFiConnected: Bool = false
    @Published public private(set) var isBonjourAdvertising: Bool = false
    @Published public private(set) var advertisedPort: UInt16 = 0
    @Published public private(set) var discoveredRemotePairing: R6X9DiscoveredRemotePairingEndpoint?
    @Published public private(set) var generatedHostPIN: String = ""
    @Published public private(set) var statusMessage: String = "Tap \"Pair This iPhone (On-Device)\" to run the real iOS RemotePairing handshake."
    @Published public private(set) var pairingRecordKind: String = "Not Paired"

    /// Persistent path inside the shared App Group (or Application Support) where the genuine iOS pairing record lives.
    public let pairingURL: URL

    private let bridge: R6X9DeviceLocationBridge
    private let logger = Logger(subsystem: R6X9Constants.appBundleIdentifier, category: "OnDevicePairing")

    // Wi-Fi path monitor
    private let wifiMonitor = NWPathMonitor(requiredInterfaceType: .wifi)
    private let wifiQueue = DispatchQueue(label: "com.r6x9.pairing.wifi", qos: .utility)

    // Bonjour advertisement (`_remotepairing-pairable-host._tcp`) & discovery (`_remotepairing._tcp`)
    private var publishedNetService: NetService?
    private var serviceBrowser: NetServiceBrowser?
    private var resolvingServices: [NetService] = []

    // Active native Rust SRP pairing handle + state poll timer
    private var activePairHandle: UnsafeMutableRawPointer?
    private var pollTimer: Timer?
    private var dispatchedPINNotification: Bool = false

    public init(bridge: R6X9DeviceLocationBridge = R6X9NativeIDeviceBridge()) {
        self.bridge = bridge
        let baseDir = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: R6X9Constants.appGroupIdentifier)
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let pairingDir = baseDir.appendingPathComponent("r6x9Pairing", isDirectory: true)
        try? FileManager.default.createDirectory(at: pairingDir, withIntermediateDirectories: true)
        self.pairingURL = pairingDir.appendingPathComponent("r6x9_verified_pairing.plist")
        super.init()

        UNUserNotificationCenter.current().delegate = self
        registerNotificationCategories()
        startWiFiMonitoring()
        startBrowsingRemotePairingServices()
        verifyPersistedPairingOnLaunch()
    }

    public var isPaired: Bool {
        stage == .verified && FileManager.default.fileExists(atPath: pairingURL.path)
    }

    public var isPairingInProgress: Bool {
        switch stage {
        case .startingTunnel, .advertisingBonjour, .awaitingPIN, .completingHandshake:
            return true
        default:
            return false
        }
    }

    /// Launches the full on-device RemotePairing flow:
    /// 1. Starts `r6x9Tunnel` (Loopback VPN) automatically if not running.
    /// 2. Verifies Wi-Fi / local network connectivity so Bonjour can resolve locally.
    /// 3. Starts the real Rust SRP handshake (`r6x9_pair_start`) against discovered `_remotepairing._tcp`
    ///    or advertises `_remotepairing-pairable-host._tcp` with Apple's genuine TXT records.
    /// 4. Dispatches an interactive `UNTextInputNotificationAction` notification + enables the in-app PIN field.
    public func pairThisDevice(tunnelManager: R6X9TunnelManager) async {
        cancelActivePairing(resetStage: false)
        generatedHostPIN = ""
        dispatchedPINNotification = false

        // Step 1: Ensure r6x9Tunnel loopback VPN is connected
        stage = .startingTunnel
        statusMessage = "Starting r6x9Tunnel loopback interface (10.7.0.1 <-> 10.7.0.3)..."
        let tunnelUp = await tunnelManager.ensureConnected(timeoutSeconds: 5.0)
        guard tunnelUp else {
            stage = .failed
            statusMessage = tunnelManager.lastError ?? R6X9DeviceInteropError.tunnelNotRunning.localizedDescription
            return
        }

        // Step 2: Verify Wi-Fi is active for local Bonjour RemotePairing
        guard isWiFiConnected else {
            stage = .failed
            statusMessage = R6X9DeviceInteropError.wifiRequired.localizedDescription
            return
        }

        // Step 3: Refresh `_remotepairing._tcp` discovery briefly if not yet resolved
        stage = .advertisingBonjour
        statusMessage = "Scanning local Bonjour (_remotepairing._tcp) & preparing SRP handshake..."
        startBrowsingRemotePairingServices()
        if discoveredRemotePairing == nil {
            try? await Task.sleep(nanoseconds: 1_200_000_000)
        }

        // Step 4: Start REAL r6x9RustCore RemotePairing handshake
        let targetHost = discoveredRemotePairing?.hostIP
        let targetPort = discoveredRemotePairing?.port ?? 0

        do {
            let result = try bridge.startRemotePairing(
                targetHost: targetHost,
                targetPort: targetPort,
                outputURL: pairingURL
            )
            activePairHandle = result.handle

            if targetPort > 0, let targetHost {
                // Active RemotePairingClient mode connecting to discovered iOS _remotepairing._tcp
                statusMessage = "Connected to iOS RemotePairing (\(targetHost):\(targetPort)). Enter the 6-digit PIN when prompted."
            } else {
                // Genuine `_remotepairing-pairable-host._tcp` responder mode with real Apple TXT records
                advertisedPort = result.listenPort
                publishPairableHostBonjour(
                    serviceIdentifier: result.serviceIdentifier,
                    port: result.listenPort,
                    txtRecords: result.txtRecords
                )
                statusMessage = "Advertising _remotepairing-pairable-host._tcp on port \(result.listenPort). Waiting for iOS SRP handshake..."
            }

            await dispatchInteractivePINNotification(
                title: "r6x9 On-Device Pairing",
                body: "Pull down to enter the 6-digit iOS pairing PIN, or enter it directly inside r6x9."
            )
            startPollingRustPairingState()
        } catch {
            stage = .failed
            statusMessage = error.localizedDescription
            logger.error("r6x9_pair_start failed: \(error.localizedDescription)")
        }
    }

    /// Submits the user's 6-digit PIN from either the interactive notification or the in-app PIN input field
    /// straight into `r6x9_pair_submit_pin` to finish the real SRP-6a handshake.
    public func submitPairingPIN(_ rawPIN: String) {
        let cleaned = rawPIN.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleaned.count == 6, cleaned.allSatisfy(\.isNumber) else {
            statusMessage = "Please enter the exact 6-digit numeric PIN."
            return
        }
        guard let handle = activePairHandle else {
            statusMessage = "No active pairing handshake. Tap \"Pair This iPhone (On-Device)\" first."
            return
        }

        do {
            stage = .completingHandshake
            statusMessage = "Completing cryptographic SRP-6a / Ed25519 handshake with iOS..."
            try bridge.submitPairingPIN(handle: handle, pin: cleaned)
        } catch {
            stage = .failed
            statusMessage = error.localizedDescription
        }
    }

    public func cancelActivePairing(resetStage: Bool = true) {
        pollTimer?.invalidate()
        pollTimer = nil
        stopPairableHostBonjour()

        if let handle = activePairHandle {
            bridge.cancelPairing(handle: handle)
            activePairHandle = nil
        }

        if resetStage && !isPaired {
            stage = .unpaired
            statusMessage = "Pairing cancelled."
        }
    }

    public func deletePairingRecord() {
        cancelActivePairing(resetStage: false)
        try? FileManager.default.removeItem(at: pairingURL)
        stage = .unpaired
        pairingRecordKind = "Not Paired"
        generatedHostPIN = ""
        statusMessage = "Pairing record removed. Tap \"Pair This iPhone (On-Device)\" to pair again."
    }

    /// Secondary fallback: validates and stores an externally supplied real iOS pairing plist via `r6x9RustCore`.
    public func importVerifiedPairingFallback(from sourceURL: URL) throws {
        let accessed = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if accessed { sourceURL.stopAccessingSecurityScopedResource() }
        }

        let rawData = try Data(contentsOf: sourceURL)
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("r6x9_verify_\(UUID().uuidString).plist")
        defer { try? FileManager.default.removeItem(at: tempURL) }
        try rawData.write(to: tempURL, options: [.atomic])

        try bridge.validatePairingFile(at: tempURL)
        try rawData.write(to: pairingURL, options: [.atomic])
        verifyPersistedPairingOnLaunch()
    }

    // MARK: - Live Rust Pairing State Polling

    private func startPollingRustPairingState() {
        pollTimer?.invalidate()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.pollRustPairingOnce()
            }
        }
        if let pollTimer {
            RunLoop.main.add(pollTimer, forMode: .common)
        }
    }

    private func pollRustPairingOnce() {
        guard let handle = activePairHandle else {
            pollTimer?.invalidate()
            pollTimer = nil
            return
        }

        let rustState = bridge.pollPairingState(handle: handle)
        switch rustState {
        case .idle, .advertising:
            if stage != .advertisingBonjour {
                stage = .advertisingBonjour
            }
        case .awaitingPIN:
            if stage != .awaitingPIN {
                stage = .awaitingPIN
                let hostPin = bridge.copyGeneratedPIN(handle: handle)
                if !hostPin.isEmpty {
                    generatedHostPIN = hostPin
                    statusMessage = "Enter this 6-digit PIN on the iOS pairing prompt: \(hostPin)"
                    if !dispatchedPINNotification {
                        dispatchedPINNotification = true
                        Task {
                            await dispatchInteractivePINNotification(
                                title: "r6x9 Pairing PIN: \(hostPin)",
                                body: "Enter \(hostPin) on the iOS pairing prompt to finish pairing."
                            )
                        }
                    }
                } else {
                    statusMessage = "iOS requested the 6-digit PIN. Enter it in the notification or below."
                }
            }
        case .completingHandshake:
            stage = .completingHandshake
            statusMessage = "Verifying SRP keys and writing genuine iOS pairing record..."
        case .verified:
            finishPairingSuccess()
        case .failed:
            let errMsg = bridge.lastErrorMessage()
            pollTimer?.invalidate()
            pollTimer = nil
            stopPairableHostBonjour()
            bridge.cancelPairing(handle: handle)
            activePairHandle = nil
            stage = .failed
            statusMessage = errMsg
        }
    }

    private func finishPairingSuccess() {
        pollTimer?.invalidate()
        pollTimer = nil
        stopPairableHostBonjour()

        if let handle = activePairHandle {
            bridge.cancelPairing(handle: handle)
            activePairHandle = nil
        }

        do {
            try bridge.validatePairingFile(at: pairingURL)
            stage = .verified
            pairingRecordKind = detectPairingRecordKind(at: pairingURL)
            statusMessage = "Verified genuine iOS pairing record saved. Ready for RSD/DVT simulation."
            logger.info("On-device RemotePairing verified and persisted at \(self.pairingURL.path, privacy: .public)")
        } catch {
            stage = .failed
            statusMessage = "Pairing verification failed: \(error.localizedDescription)"
        }
    }

    private func verifyPersistedPairingOnLaunch() {
        guard FileManager.default.fileExists(atPath: pairingURL.path) else {
            stage = .unpaired
            pairingRecordKind = "Not Paired"
            return
        }

        do {
            try bridge.validatePairingFile(at: pairingURL)
            stage = .verified
            pairingRecordKind = detectPairingRecordKind(at: pairingURL)
            statusMessage = "Verified iOS pairing record loaded (\(pairingRecordKind)). Ready to simulate."
        } catch {
            // Never accept stale/corrupt/unverified records
            stage = .unpaired
            pairingRecordKind = "Not Paired"
            statusMessage = "Tap \"Pair This iPhone (On-Device)\" to establish a verified iOS pairing."
        }
    }

    private func detectPairingRecordKind(at url: URL) -> String {
        guard let data = try? Data(contentsOf: url),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            return "Verified Record"
        }
        if plist["public_key"] != nil && plist["private_key"] != nil {
            return "RemotePairing (RpPairingFile)"
        }
        if plist["DeviceCertificate"] != nil && plist["HostPrivateKey"] != nil {
            return "Lockdown Pairing Record"
        }
        return "Verified Record"
    }

    // MARK: - Wi-Fi Monitor & Bonjour Services

    private func startWiFiMonitoring() {
        wifiMonitor.pathUpdateHandler = { [weak self] path in
            let satisfied = (path.status == .satisfied)
            Task { @MainActor [weak self] in
                self?.isWiFiConnected = satisfied
            }
        }
        wifiMonitor.start(queue: wifiQueue)
    }

    private func publishPairableHostBonjour(
        serviceIdentifier: String,
        port: UInt16,
        txtRecords: [String: String]
    ) {
        stopPairableHostBonjour()
        let service = NetService(
            domain: "local.",
            type: "\(R6X9Constants.remotePairingHostBonjourType).",
            name: serviceIdentifier,
            port: Int32(port)
        )
        var txtDataDict: [String: Data] = [:]
        for (k, v) in txtRecords {
            txtDataDict[k] = Data(v.utf8)
        }
        service.setTXTRecord(NetService.data(fromTXTRecord: txtDataDict))
        service.delegate = self
        service.publish()
        publishedNetService = service
        isBonjourAdvertising = true
    }

    private func stopPairableHostBonjour() {
        publishedNetService?.stop()
        publishedNetService = nil
        isBonjourAdvertising = false
        advertisedPort = 0
    }

    public func startBrowsingRemotePairingServices() {
        serviceBrowser?.stop()
        resolvingServices.removeAll()
        let browser = NetServiceBrowser()
        browser.delegate = self
        browser.searchForServices(ofType: "\(R6X9Constants.remotePairingClientBonjourType).", inDomain: "local.")
        serviceBrowser = browser
    }

    // MARK: - Interactive Local UserNotification

    private func registerNotificationCategories() {
        let codeInputAction = UNTextInputNotificationAction(
            identifier: R6X9Constants.pairingNotificationActionInput,
            title: "Enter 6-Digit PIN",
            options: [],
            textInputButtonTitle: "Pair",
            textInputPlaceholder: "6-digit PIN"
        )
        let category = UNNotificationCategory(
            identifier: R6X9Constants.pairingNotificationCategory,
            actions: [codeInputAction],
            intentIdentifiers: [],
            options: []
        )
        UNUserNotificationCenter.current().setNotificationCategories([category])
    }

    private func dispatchInteractivePINNotification(title: String, body: String) async {
        let center = UNUserNotificationCenter.current()
        do {
            let granted = try await center.requestAuthorization(options: [.alert, .sound, .badge])
            guard granted else { return }

            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.sound = .default
            content.categoryIdentifier = R6X9Constants.pairingNotificationCategory

            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 0.6, repeats: false)
            let request = UNNotificationRequest(
                identifier: "r6x9.pairing.\(UUID().uuidString)",
                content: content,
                trigger: trigger
            )
            try await center.add(request)
        } catch {
            logger.debug("Notification dispatch skipped: \(error.localizedDescription)")
        }
    }

    private static func extractIPString(from addressData: Data) -> String? {
        addressData.withUnsafeBytes { rawBuffer -> String? in
            guard let base = rawBuffer.baseAddress else { return nil }
            let sa = base.assumingMemoryBound(to: sockaddr.self)
            var hostBuf = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let rc = getnameinfo(
                sa,
                socklen_t(addressData.count),
                &hostBuf,
                socklen_t(hostBuf.count),
                nil,
                0,
                NI_NUMERICHOST
            )
            guard rc == 0 else { return nil }
            return String(cString: hostBuf)
        }
    }
}

extension OnDevicePairing: NetServiceDelegate, NetServiceBrowserDelegate {
    public nonisolated func netServiceBrowser(
        _ browser: NetServiceBrowser,
        didFind service: NetService,
        moreComing: Bool
    ) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            service.delegate = self
            self.resolvingServices.append(service)
            service.resolve(withTimeout: 5.0)
        }
    }

    public nonisolated func netServiceDidResolveAddress(_ sender: NetService) {
        let port = UInt16(max(0, sender.port))
        let addresses = sender.addresses ?? []
        Task { @MainActor [weak self] in
            guard let self, port > 0 else { return }
            // Prefer IPv4 address if present, otherwise IPv6
            var ipv4Match: String?
            var fallbackMatch: String?
            for addrData in addresses {
                if let ip = Self.extractIPString(from: addrData) {
                    if !ip.contains(":") {
                        ipv4Match = ip
                        break
                    } else if fallbackMatch == nil {
                        fallbackMatch = ip
                    }
                }
            }
            if let ip = ipv4Match ?? fallbackMatch {
                self.discoveredRemotePairing = R6X9DiscoveredRemotePairingEndpoint(hostIP: ip, port: port)
            }
        }
    }

    public nonisolated func netServiceDidPublish(_ sender: NetService) {
        Task { @MainActor [weak self] in
            self?.isBonjourAdvertising = true
        }
    }

    public nonisolated func netService(_ sender: NetService, didNotPublish errorDict: [String: NSNumber]) {
        Task { @MainActor [weak self] in
            self?.isBonjourAdvertising = false
            self?.stage = .failed
            self?.statusMessage = "Failed to advertise Bonjour service (_remotepairing-pairable-host._tcp). Check Local Network permission."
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
        if response.actionIdentifier == R6X9Constants.pairingNotificationActionInput,
           let textResponse = response as? UNTextInputNotificationResponse {
            let pin = textResponse.userText
            await MainActor.run {
                self.submitPairingPIN(pin)
            }
        }
    }
}
