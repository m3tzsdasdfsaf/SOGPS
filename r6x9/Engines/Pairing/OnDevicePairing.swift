import Combine
import Darwin
import Foundation
import Network
import os
import UIKit
import UserNotifications

public enum R6X9PairingStage: String, Sendable {
    case unpaired = "Unpaired"
    case startingTunnel = "Preparing Network"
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
/// Uses Network.framework (`NWBrowser`) to trigger iOS Local Network permission cleanly,
/// publishes `_remotepairing-pairable-host._tcp` on RunLoop.main with `includesPeerToPeer = true`
/// pointing at a dual-stack IPv6+IPv4 `PairableHost` TCP listener, keeps the app alive in the
/// background via `UIBackgroundTaskIdentifier`, and delivers the generated 6-digit SRP PIN
/// via local notification when iOS connects.
@MainActor
public final class OnDevicePairing: NSObject, ObservableObject {
    @Published public private(set) var stage: R6X9PairingStage = .unpaired
    @Published public private(set) var isWiFiConnected: Bool = false
    @Published public private(set) var localNetworkDenied: Bool = false
    @Published public private(set) var isBonjourAdvertising: Bool = false
    @Published public private(set) var advertisedHostName: String = "r6x9"
    @Published public private(set) var advertisedPort: UInt16 = 0
    @Published public private(set) var discoveredRemotePairing: R6X9DiscoveredRemotePairingEndpoint?
    @Published public private(set) var generatedHostPIN: String = ""
    @Published public private(set) var isClientPINMode: Bool = false
    @Published public private(set) var statusMessage: String = "Tap \"Pair This iPhone (On-Device)\", then open Settings → Privacy & Security → Developer Mode → Other Devices and pair \"r6x9\"."
    @Published public private(set) var pairingRecordKind: String = "Not Paired"

    public let pairingURL: URL

    private let bridge: R6X9DeviceLocationBridge
    private let logger = Logger(subsystem: R6X9Constants.appBundleIdentifier, category: "OnDevicePairing")

    // Wi-Fi & Local Network monitors (Network.framework)
    private let wifiMonitor = NWPathMonitor(requiredInterfaceType: .wifi)
    private let networkQueue = DispatchQueue(label: "com.r6x9.pairing.network", qos: .userInitiated)
    private var localNetworkBrowser: NWBrowser?

    // Bonjour advertisement (`_remotepairing-pairable-host._tcp`) & discovery (`_remotepairing._tcp`)
    private var publishedNetService: NetService?
    private var serviceBrowser: NetServiceBrowser?
    private var resolvingServices: [NetService] = []

    // Background execution guard so iOS does not suspend the listener while user is in Settings
    private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid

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

    /// Launches the real on-device RemotePairing flow:
    /// 1. Requests Notification authorization and triggers iOS Local Network permission via `NWBrowser`.
    /// 2. Acquires a `UIBackgroundTask` so pairing stays alive when switching to iOS Settings.
    /// 3. Binds a dual-stack IPv6+IPv4 `PairableHost` socket in `r6x9RustCore` (or connects to discovered `_remotepairing._tcp`).
    /// 4. Publishes `_remotepairing-pairable-host._tcp` on the exact non-zero bound port with Apple TXT records.
    /// 5. Posts the real 6-digit SRP PIN notification the instant iOS connects.
    public func pairThisDevice(
        tunnelManager: R6X9TunnelManager,
        backgroundAudio: R6X9BackgroundAudioKeeper
    ) async {
        cancelActivePairing(resetStage: false)
        generatedHostPIN = ""
        isClientPINMode = false
        dispatchedPINNotification = false
        localNetworkDenied = false

        stage = .startingTunnel
        statusMessage = "Requesting Local Network & Notification permissions..."

        // 1. Trigger Local Network permission dialog via Network.framework NWBrowser
        triggerLocalNetworkPermissionProbe()
        startBrowsingRemotePairingServices()
        await requestNotificationAuthorization()

        // Allow iOS a brief window to evaluate Wi-Fi & Local Network authorization
        try? await Task.sleep(nanoseconds: 500_000_000)

        if localNetworkDenied {
            stage = .failed
            statusMessage = "Local Network permission is denied. Open iOS Settings → r6x9 → Local Network and enable it, then retry."
            return
        }

        guard isWiFiConnected else {
            stage = .failed
            statusMessage = R6X9DeviceInteropError.wifiRequired.localizedDescription
            return
        }

        // 2. Keep r6x9 alive in background while the user opens iOS Settings / system pairing prompt
        beginPairingBackgroundTask()
        backgroundAudio.start()

        stage = .advertisingBonjour
        statusMessage = "Binding dual-stack RemotePairing listener & publishing Bonjour..."

        // 3. Start REAL r6x9RustCore PairableHost (`_remotepairing-pairable-host._tcp`) or client mode
        let targetHost: String? = nil
        let targetPort: UInt16 = 0

        do {
            let result = try bridge.startRemotePairing(
                targetHost: targetHost,
                targetPort: targetPort,
                outputURL: pairingURL
            )
            activePairHandle = result.handle

            guard result.listenPort > 0 else {
                throw R6X9DeviceInteropError.pairingFailed("Failed to bind a non-zero TCP listener port.")
            }

            isClientPINMode = false
            advertisedHostName = result.txtRecords["name"] ?? "r6x9"
            publishPairableHostBonjour(
                serviceIdentifier: result.serviceIdentifier,
                port: result.listenPort,
                txtRecords: result.txtRecords
            )

            statusMessage = "Advertising \"\(advertisedHostName)\" on port :\(result.listenPort). Open Settings → Privacy & Security → Developer Mode → Other Devices, select \"\(advertisedHostName)\", and tap Pair."
            startPollingRustPairingState()
        } catch {
            endPairingBackgroundTask()
            stage = .failed
            statusMessage = error.localizedDescription
            logger.error("r6x9_pair_start failed: \(error.localizedDescription)")
        }
    }

    /// Submits a 6-digit PIN into an active `RemotePairingClient` handshake (if in client-PIN mode).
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
        endPairingBackgroundTask()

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

    public func openAppSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
    }

    // MARK: - Live Rust Pairing State Polling

    private func startPollingRustPairingState() {
        pollTimer?.invalidate()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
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
            let hostPin = bridge.copyGeneratedPIN(handle: handle)
            if stage != .awaitingPIN || (!hostPin.isEmpty && hostPin != generatedHostPIN) {
                stage = .awaitingPIN
                if !hostPin.isEmpty {
                    generatedHostPIN = hostPin
                    statusMessage = "iOS connected! Type this 6-digit PIN into the iOS prompt: \(hostPin)"
                    if !dispatchedPINNotification {
                        dispatchedPINNotification = true
                        Task {
                            await dispatchPairingNotification(
                                title: "r6x9 Pairing PIN: \(hostPin)",
                                body: "Enter \(hostPin) in the iOS pairing dialog to complete pairing.",
                                interactiveInput: false
                            )
                        }
                    }
                } else {
                    isClientPINMode = true
                    statusMessage = "iOS requested the 6-digit PIN. Enter it in the notification or below."
                    if !dispatchedPINNotification {
                        dispatchedPINNotification = true
                        Task {
                            await dispatchPairingNotification(
                                title: "Enter iOS Pairing PIN",
                                body: "Pull down this notification to enter the 6-digit code shown by iOS.",
                                interactiveInput: true
                            )
                        }
                    }
                }
            }
        case .completingHandshake:
            stage = .completingHandshake
            statusMessage = "Completing cryptographic SRP-6a / Ed25519 handshake with iOS..."
        case .verified:
            finishPairingSuccess()
        case .failed:
            let errMsg = bridge.lastErrorMessage()
            pollTimer?.invalidate()
            pollTimer = nil
            stopPairableHostBonjour()
            endPairingBackgroundTask()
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
        endPairingBackgroundTask()

        if let handle = activePairHandle {
            bridge.cancelPairing(handle: handle)
            activePairHandle = nil
        }

        do {
            try bridge.validatePairingFile(at: pairingURL)
            stage = .verified
            pairingRecordKind = detectPairingRecordKind(at: pairingURL)
            statusMessage = "Verified genuine iOS pairing record saved. Tap Start Simulation on the map."
            Task {
                await dispatchPairingNotification(
                    title: "r6x9 Paired Successfully",
                    body: "Return to r6x9 and tap Start Simulation.",
                    interactiveInput: false
                )
            }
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

    // MARK: - Background Task Guard

    private func beginPairingBackgroundTask() {
        endPairingBackgroundTask()
        backgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "r6x9.onDevicePairing") { [weak self] in
            Task { @MainActor [weak self] in
                self?.endPairingBackgroundTask()
            }
        }
    }

    private func endPairingBackgroundTask() {
        if backgroundTaskID != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundTaskID)
            backgroundTaskID = .invalid
        }
    }

    // MARK: - Wi-Fi, Local Network Permission Trigger & Bonjour Services

    private func startWiFiMonitoring() {
        wifiMonitor.pathUpdateHandler = { [weak self] path in
            let satisfied = (path.status == .satisfied)
            Task { @MainActor [weak self] in
                self?.isWiFiConnected = satisfied
            }
        }
        wifiMonitor.start(queue: networkQueue)
    }

    /// Starts an `NWBrowser` via Network.framework for `_remotepairing-pairable-host._tcp`
    /// which reliably triggers iOS's Local Network privacy dialog and registers `Settings -> r6x9 -> Local Network`.
    private func triggerLocalNetworkPermissionProbe() {
        localNetworkBrowser?.cancel()
        let params = NWParameters.tcp
        params.includePeerToPeer = true
        let descriptor = NWBrowser.Descriptor.bonjour(
            type: R6X9Constants.remotePairingHostBonjourType,
            domain: "local."
        )
        let browser = NWBrowser(for: descriptor, using: params)
        browser.stateUpdateHandler = { [weak self] state in
            if case .waiting(let error) = state {
                // kDNSServiceErr_PolicyDenied == -65570 (Local Network permission denied)
                if case .dns(let dnsErr) = error, dnsErr == -65570 {
                    Task { @MainActor [weak self] in
                        self?.localNetworkDenied = true
                    }
                }
            } else if case .ready = state {
                Task { @MainActor [weak self] in
                    self?.localNetworkDenied = false
                }
            }
        }
        browser.browseResultsChangedHandler = { _, _ in }
        localNetworkBrowser = browser
        browser.start(queue: networkQueue)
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
        service.includesPeerToPeer = true
        var txtDataDict: [String: Data] = [:]
        for (k, v) in txtRecords {
            txtDataDict[k] = Data(v.utf8)
        }
        service.setTXTRecord(NetService.data(fromTXTRecord: txtDataDict))
        service.delegate = self
        service.schedule(in: .main, forMode: .common)
        service.publish()

        publishedNetService = service
        advertisedPort = port
        isBonjourAdvertising = true
        logger.info("Published Bonjour \(R6X9Constants.remotePairingHostBonjourType, privacy: .public) id=\(serviceIdentifier, privacy: .public) port=\(port)")
    }

    private func stopPairableHostBonjour() {
        if let service = publishedNetService {
            service.stop()
            service.remove(from: .main, forMode: .common)
            publishedNetService = nil
        }
        isBonjourAdvertising = false
        advertisedPort = 0
    }

    public func startBrowsingRemotePairingServices() {
        serviceBrowser?.stop()
        resolvingServices.removeAll()
        let browser = NetServiceBrowser()
        browser.includesPeerToPeer = true
        browser.delegate = self
        browser.schedule(in: .main, forMode: .common)
        browser.searchForServices(ofType: "\(R6X9Constants.remotePairingClientBonjourType).", inDomain: "local.")
        serviceBrowser = browser
    }

    // MARK: - Local Notifications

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

    private func requestNotificationAuthorization() async {
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
    }

    private func dispatchPairingNotification(title: String, body: String, interactiveInput: Bool) async {
        let center = UNUserNotificationCenter.current()
        do {
            let granted = try await center.requestAuthorization(options: [.alert, .sound, .badge])
            guard granted else { return }

            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.sound = .default
            content.interruptionLevel = .timeSensitive
            if interactiveInput {
                content.categoryIdentifier = R6X9Constants.pairingNotificationCategory
            }

            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 0.25, repeats: false)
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
            let raw = String(cString: hostBuf)
            // Strip interface scope suffix (e.g. "fe80::1%en0" -> "fe80::1") so Rust IpAddr::parse succeeds
            if let pct = raw.firstIndex(of: "%") {
                return String(raw[..<pct])
            }
            return raw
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
            service.schedule(in: .main, forMode: .common)
            self.resolvingServices.append(service)
            service.resolve(withTimeout: 5.0)
        }
    }

    public nonisolated func netServiceDidResolveAddress(_ sender: NetService) {
        let port = UInt16(max(0, sender.port))
        let addresses = sender.addresses ?? []
        Task { @MainActor [weak self] in
            guard let self, port > 0 else { return }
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
        let publishedPort = UInt16(max(0, sender.port))
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.isBonjourAdvertising = true
            if publishedPort > 0 {
                self.advertisedPort = publishedPort
            }
        }
    }

    public nonisolated func netService(_ sender: NetService, didNotPublish errorDict: [String: NSNumber]) {
        let code = errorDict[NetService.errorCode]?.intValue ?? 0
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.isBonjourAdvertising = false
            self.stage = .failed
            if code == -72008 || code == -65570 {
                self.localNetworkDenied = true
                self.statusMessage = "Local Network permission denied (code \(code)). Open Settings → r6x9 → Local Network and enable it."
            } else {
                self.statusMessage = "Bonjour publish failed (code \(code)). Check Wi-Fi and Local Network permission in Settings."
            }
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
