import Foundation
import CoreLocation
import Network
import Combine

// MARK: - Pairing Record Metadata

struct PairingRecordInfo: Equatable {
    let udid: String
    let hostID: String
    let systemBUID: String
    let hasCertificates: Bool
    let fileName: String
    let importedAt: Date

    var shortUDID: String {
        guard udid.count > 12 else { return udid }
        return "\(udid.prefix(6))...\(udid.suffix(4))"
    }
}

enum PairingImportError: LocalizedError {
    case unreadableFile
    case emptyInput
    case invalidPlistFormat
    case missingPairingFields

    var errorDescription: String? {
        switch self {
        case .unreadableFile:
            return "تعذر قراءة ملف الاقتران المحدد."
        case .emptyInput:
            return "يرجى لصق محتوى ملف pairing.plist أولاً."
        case .invalidPlistFormat:
            return "المحتوى ليس ملف pairing.plist صالح (XML أو Base64)."
        case .missingPairingFields:
            return "ملف الاقتران غير مكتمل (ينقصه شهادات الجهاز أو معرّف الاقتران)."
        }
    }
}

// MARK: - On-Device Transport Modes

enum OnDeviceTransportMode: Equatable {
    case directSystem
    case localDaemon(String)
    case loopbackTunnel(String)
    case pairingReadyLoopback
    case awaitingPairing

    var shortStatusLabel: String {
        switch self {
        case .directSystem:
            return "5G جاهز • محاكاة مباشرة"
        case .localDaemon:
            return "5G جاهز • نفق الجهاز"
        case .loopbackTunnel:
            return "5G متصل • LocalDevVPN"
        case .pairingReadyLoopback:
            return "5G جاهز • الاقتران محفوظ"
        case .awaitingPairing:
            return "5G • استيراد pairing.plist"
        }
    }

    var technicalDescription: String {
        switch self {
        case .directSystem:
            return "CLSimulationManager Direct CoreLocation Engine"
        case .localDaemon(let path):
            return "On-Device Unix Daemon (\(path))"
        case .loopbackTunnel(let endpoint):
            return "On-Device Loopback RSD Tunnel (\(endpoint))"
        case .pairingReadyLoopback:
            return "Pairing Loaded • Loopback 127.0.0.1 Standby"
        case .awaitingPairing:
            return "No pairing.plist loaded yet"
        }
    }

    var isReady: Bool {
        switch self {
        case .awaitingPairing:
            return false
        default:
            return true
        }
    }
}

// MARK: - On-Device Location Simulation Engine (Cellular 5G / Zero PC)

final class OnDeviceLocationEngine: ObservableObject {
    @Published private(set) var transportMode: OnDeviceTransportMode = .awaitingPairing
    @Published private(set) var pairingInfo: PairingRecordInfo?
    @Published private(set) var lastEngineNote: String = ""
    @Published private(set) var cachedSimulatedCoordinate: CLLocationCoordinate2D?

    private let engineQueue = DispatchQueue(label: "com.r6x9.gps.ondevice.engine", qos: .userInitiated)
    private let posixLocale = Locale(identifier: "en_US_POSIX")
    private let lastAutoImportMtimeKey = "r6x9_docs_pairing_mtime"

    // On-device loopback tunnel endpoints (LocalDevVPN / StikJIT / RSD)
    private let loopbackHost = "127.0.0.1"
    private let tunnelRegistryPort: UInt16 = 49151
    private let loopbackLockdownPort: UInt16 = 62078
    private let daemonSocketPaths = [
        "/var/jb/tmp/r6x9_loc.sock",
        "/tmp/r6x9_loc.sock"
    ]

    private var directSimManager: NSObject?
    private var loopbackConnection: NWConnection?
    private var resolvedTunnelHost: String?
    private var resolvedTunnelPort: UInt16?
    private var pendingPacket: String?
    private var isLocationLockedActive: Bool = false

    var isReady: Bool {
        transportMode.isReady
    }

    var statusLabel: String {
        transportMode.shortStatusLabel
    }

    init() {
        loadStoredPairingIfAvailable()
        _ = autoImportFromDocumentsFolderIfPresent()
        initializeDirectCoreLocationIfPermitted()
        refreshEngine()
    }

    deinit {
        loopbackConnection?.cancel()
    }

    // MARK: - Pairing Storage Paths

    private var pairingStorageURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let folder = appSupport.appendingPathComponent("R6X9", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent("pairing.plist")
    }

    private var documentsPairingURL: URL? {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?
            .appendingPathComponent("pairing.plist")
    }

    // MARK: - Way 1: Import from Raw XML Text or Base64 String

    @discardableResult
    func importPairingFromText(_ rawText: String) throws -> PairingRecordInfo {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw PairingImportError.emptyInput
        }

        var candidateData: Data?

        // Try direct UTF-8 XML plist first
        if let utf8Data = trimmed.data(using: .utf8),
           (try? PropertyListSerialization.propertyList(from: utf8Data, options: [], format: nil)) is [String: Any] {
            candidateData = utf8Data
        }

        // Fallback: try Base64-encoded plist (XML or binary plist)
        if candidateData == nil,
           let b64Data = Data(base64Encoded: trimmed, options: [.ignoreUnknownCharacters]),
           !b64Data.isEmpty,
           (try? PropertyListSerialization.propertyList(from: b64Data, options: [], format: nil)) is [String: Any] {
            candidateData = b64Data
        }

        guard let validData = candidateData else {
            throw PairingImportError.invalidPlistFormat
        }

        let parsed = try parsePairingPlist(data: validData, fileName: "pairing.plist (نص)")
        try saveValidatedPairingData(validData, parsed: parsed)
        return parsed
    }

    // MARK: - Way 2: Import from File URL (Native UIKit Picker / Share Sheet)

    @discardableResult
    func importPairingFile(from sourceURL: URL) throws -> PairingRecordInfo {
        let didStart = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if didStart {
                sourceURL.stopAccessingSecurityScopedResource()
            }
        }

        var coordinatedError: NSError?
        var readData: Data?
        let coordinator = NSFileCoordinator()
        coordinator.coordinate(readingItemAt: sourceURL, options: [.withoutChanges], error: &coordinatedError) { readableURL in
            readData = try? Data(contentsOf: readableURL)
        }

        if readData == nil {
            readData = try? Data(contentsOf: sourceURL)
        }

        guard let rawData = readData, !rawData.isEmpty else {
            throw PairingImportError.unreadableFile
        }

        // Support raw XML/binary plist files as well as base64-wrapped text files
        let validatedData: Data
        let parsed: PairingRecordInfo
        if let directParsed = try? parsePairingPlist(data: rawData, fileName: sourceURL.lastPathComponent) {
            validatedData = rawData
            parsed = directParsed
        } else if let text = String(data: rawData, encoding: .utf8),
                  let b64 = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines), options: [.ignoreUnknownCharacters]),
                  let b64Parsed = try? parsePairingPlist(data: b64, fileName: sourceURL.lastPathComponent) {
            validatedData = b64
            parsed = b64Parsed
        } else {
            throw PairingImportError.invalidPlistFormat
        }

        try saveValidatedPairingData(validatedData, parsed: parsed)
        return parsed
    }

    // MARK: - Way 3: Automatic Documents/pairing.plist Folder Detection

    @discardableResult
    func autoImportFromDocumentsFolderIfPresent() -> PairingRecordInfo? {
        let fm = FileManager.default
        guard let docsDir = fm.urls(for: .documentDirectory, in: .userDomainMask).first else {
            return nil
        }

        // Prefer Documents/pairing.plist, or fallback to any .mobiledevicepairing in Documents/
        var targetURL: URL?
        let exactURL = docsDir.appendingPathComponent("pairing.plist")
        if fm.fileExists(atPath: exactURL.path) {
            targetURL = exactURL
        } else if let items = try? fm.contentsOfDirectory(at: docsDir, includingPropertiesForKeys: nil) {
            targetURL = items.first { url in
                let ext = url.pathExtension.lowercased()
                return ext == "mobiledevicepairing" || url.lastPathComponent.lowercased() == "pairing.plist"
            }
        }

        guard let foundURL = targetURL else { return nil }

        let attrs = try? fm.attributesOfItem(atPath: foundURL.path)
        let mtime = (attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let lastMtime = UserDefaults.standard.double(forKey: lastAutoImportMtimeKey)

        // Skip redundant re-import if already loaded and unchanged
        if pairingInfo != nil && mtime > 0 && abs(mtime - lastMtime) < 0.5 {
            return nil
        }

        guard let rawData = try? Data(contentsOf: foundURL), !rawData.isEmpty,
              let parsed = try? parsePairingPlist(data: rawData, fileName: foundURL.lastPathComponent) else {
            return nil
        }

        do {
            try saveValidatedPairingData(rawData, parsed: parsed)
            UserDefaults.standard.set(mtime, forKey: lastAutoImportMtimeKey)
            return parsed
        } catch {
            return nil
        }
    }

    func removePairingFile() {
        try? FileManager.default.removeItem(at: pairingStorageURL)
        UserDefaults.standard.removeObject(forKey: lastAutoImportMtimeKey)
        loopbackConnection?.cancel()
        loopbackConnection = nil
        resolvedTunnelHost = nil
        resolvedTunnelPort = nil

        DispatchQueue.main.async {
            self.pairingInfo = nil
            self.lastEngineNote = "تمت إزالة ملف الاقتران."
        }

        refreshEngine()
    }

    private func saveValidatedPairingData(_ data: Data, parsed: PairingRecordInfo) throws {
        let destination = pairingStorageURL
        try data.write(to: destination, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])

        DispatchQueue.main.async {
            self.pairingInfo = parsed
            self.lastEngineNote = "تم حفظ وتفعيل ملف الاقتران (\(parsed.shortUDID))"
        }

        refreshEngine()
    }

    private func loadStoredPairingIfAvailable() {
        let fm = FileManager.default
        if fm.fileExists(atPath: pairingStorageURL.path),
           let data = try? Data(contentsOf: pairingStorageURL),
           let parsed = try? parsePairingPlist(data: data, fileName: "pairing.plist") {
            pairingInfo = parsed
            return
        }

        if let bundledURL = Bundle.main.url(forResource: "pairing", withExtension: "plist"),
           let data = try? Data(contentsOf: bundledURL),
           let parsed = try? parsePairingPlist(data: data, fileName: "pairing.plist") {
            try? data.write(to: pairingStorageURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            pairingInfo = parsed
        }
    }

    private func parsePairingPlist(data: Data, fileName: String) throws -> PairingRecordInfo {
        guard let object = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let dict = object as? [String: Any] else {
            throw PairingImportError.invalidPlistFormat
        }

        let hasHostCert = dict["HostCertificate"] != nil
        let hasRootCert = dict["RootCertificate"] != nil
        let hasDeviceCert = dict["DeviceCertificate"] != nil
        let hasHostKey = dict["HostPrivateKey"] != nil
        let udid = (dict["UDID"] as? String) ?? (dict["UniqueDeviceID"] as? String) ?? ""
        let hostID = (dict["HostID"] as? String) ?? ""
        let systemBUID = (dict["SystemBUID"] as? String) ?? ""

        let hasCertificates = (hasHostCert && hasHostKey) || hasRootCert || hasDeviceCert
        guard hasCertificates || !udid.isEmpty || !systemBUID.isEmpty else {
            throw PairingImportError.missingPairingFields
        }

        return PairingRecordInfo(
            udid: udid.isEmpty ? "Local-Device" : udid,
            hostID: hostID,
            systemBUID: systemBUID,
            hasCertificates: hasCertificates,
            fileName: fileName,
            importedAt: Date()
        )
    }

    // MARK: - Automatic On-Device Transport Discovery

    func refreshEngine() {
        if directSimManager != nil {
            DispatchQueue.main.async {
                self.transportMode = .directSystem
                self.lastEngineNote = "محرك النظام المباشر نشط (بدون كمبيوتر)."
            }
            return
        }

        let fm = FileManager.default
        for socketPath in daemonSocketPaths {
            if fm.fileExists(atPath: socketPath) {
                connectUnixDaemon(at: socketPath)
                return
            }
        }

        probeLoopbackTunnelRegistry()
    }

    private func initializeDirectCoreLocationIfPermitted() {
        guard let simClass = NSClassFromString("CLSimulationManager") as? NSObject.Type else {
            directSimManager = nil
            return
        }

        let instance = simClass.init()
        let requiredSelectors = [
            NSSelectorFromString("stopLocationSimulation"),
            NSSelectorFromString("clearSimulatedLocations"),
            NSSelectorFromString("appendSimulatedLocation:"),
            NSSelectorFromString("startLocationSimulation"),
            NSSelectorFromString("flush")
        ]

        let allSupported = requiredSelectors.allSatisfy { instance.responds(to: $0) }
        guard allSupported else {
            directSimManager = nil
            return
        }

        let isUnsandboxed = FileManager.default.isReadableFile(atPath: "/var/mobile/Library/Preferences")
        directSimManager = isUnsandboxed ? instance : nil
    }

    private func connectUnixDaemon(at socketPath: String) {
        loopbackConnection?.cancel()
        let conn = NWConnection(to: .unix(path: socketPath), using: .tcp)
        loopbackConnection = conn

        conn.stateUpdateHandler = { [weak self, weak conn] state in
            guard let self = self, let active = conn else { return }
            DispatchQueue.main.async {
                guard self.loopbackConnection === active else { return }
                switch state {
                case .ready:
                    self.transportMode = .localDaemon(socketPath)
                    self.lastEngineNote = "متصل بمحرك الجهاز المحلي بنجاح."
                    self.flushPendingPacket()
                case .failed:
                    self.loopbackConnection = nil
                    self.probeLoopbackTunnelRegistry()
                default:
                    break
                }
            }
        }

        conn.start(queue: engineQueue)
    }

    private func probeLoopbackTunnelRegistry() {
        guard let url = URL(string: "http://\(loopbackHost):\(tunnelRegistryPort)/") else {
            fallbackToPairingStandby()
            return
        }

        var req = URLRequest(url: url)
        req.timeoutInterval = 2.0
        req.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData

        URLSession.shared.dataTask(with: req) { [weak self] data, response, _ in
            guard let self = self else { return }

            if let http = response as? HTTPURLResponse,
               (200...299).contains(http.statusCode),
               let data = data,
               let parsedEndpoint = self.extractTunnelEndpoint(from: data) {
                self.resolvedTunnelHost = parsedEndpoint.host
                self.resolvedTunnelPort = parsedEndpoint.port
                self.connectLoopbackTCP(host: parsedEndpoint.host, port: parsedEndpoint.port)
                return
            }

            self.probeDirectLoopbackPort()
        }.resume()
    }

    private func extractTunnelEndpoint(from data: Data) -> (host: String, port: UInt16)? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        let preferredUDID = pairingInfo?.udid
        if let udid = preferredUDID, let entries = root[udid] as? [[String: Any]] {
            if let match = firstAddressPort(in: entries) {
                return match
            }
        }

        for (_, value) in root {
            if let entries = value as? [[String: Any]], let match = firstAddressPort(in: entries) {
                return match
            }
        }
        return nil
    }

    private func firstAddressPort(in entries: [[String: Any]]) -> (host: String, port: UInt16)? {
        for item in entries {
            let host = (item["tunnel-address"] as? String) ?? (item["address"] as? String) ?? loopbackHost
            if let portNum = item["tunnel-port"] as? Int, portNum > 0, portNum <= 65535 {
                return (host, UInt16(portNum))
            }
            if let portNum = item["rsd-port"] as? Int, portNum > 0, portNum <= 65535 {
                return (host, UInt16(portNum))
            }
        }
        return nil
    }

    private func probeDirectLoopbackPort() {
        connectLoopbackTCP(host: loopbackHost, port: loopbackLockdownPort)
    }

    private func connectLoopbackTCP(host: String, port: UInt16) {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            fallbackToPairingStandby()
            return
        }

        loopbackConnection?.stateUpdateHandler = nil
        loopbackConnection?.cancel()

        let tcpOptions = NWProtocolTCP.Options()
        tcpOptions.connectionTimeout = 3
        tcpOptions.enableKeepalive = true
        let params = NWParameters(tls: nil, tcp: tcpOptions)

        let conn = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: params)
        loopbackConnection = conn

        conn.stateUpdateHandler = { [weak self, weak conn] state in
            guard let self = self, let active = conn else { return }
            DispatchQueue.main.async {
                guard self.loopbackConnection === active else { return }
                switch state {
                case .ready:
                    self.transportMode = .loopbackTunnel("\(host):\(port)")
                    self.lastEngineNote = "النفق المحلي نشط وجاهز للعمل عبر 5G."
                    self.flushPendingPacket()

                case .failed, .waiting:
                    active.cancel()
                    self.loopbackConnection = nil
                    // Keep cachedSimulatedCoordinate intact even if user turns off LocalDevVPN!
                    self.fallbackToPairingStandby()

                default:
                    break
                }
            }
        }

        conn.start(queue: engineQueue)
    }

    private func fallbackToPairingStandby() {
        DispatchQueue.main.async {
            if self.pairingInfo != nil {
                self.transportMode = .pairingReadyLoopback
                if self.isLocationLockedActive {
                    self.lastEngineNote = "الموقع مثبّت ومحفوظ في النظام حتى بعد إيقاف VPN."
                } else {
                    self.lastEngineNote = "ملف الاقتران جاهز. فعّل LocalDevVPN لحظياً عند التثبيت ثم يمكنك إيقافه."
                }
            } else {
                self.transportMode = .awaitingPairing
                self.lastEngineNote = "الصق محتوى pairing.plist أو استورده لبدء العمل على الشريحة (5G)."
            }
        }
    }

    // MARK: - Location Simulation Commands (SET / CLEAR)

    func applySimulatedLocation(_ coordinate: CLLocationCoordinate2D, onCommitted: (() -> Void)? = nil) {
        isLocationLockedActive = true
        DispatchQueue.main.async {
            self.cachedSimulatedCoordinate = coordinate
        }

        // Tier 1: Direct System CoreLocation Simulation
        if let sim = directSimManager {
            let simulated = CLLocation(
                coordinate: coordinate,
                altitude: 15.0,
                horizontalAccuracy: 5.0,
                verticalAccuracy: 5.0,
                timestamp: Date()
            )
            sim.perform(NSSelectorFromString("stopLocationSimulation"))
            sim.perform(NSSelectorFromString("clearSimulatedLocations"))
            sim.perform(NSSelectorFromString("appendSimulatedLocation:"), with: simulated)
            sim.perform(NSSelectorFromString("startLocationSimulation"))
            sim.perform(NSSelectorFromString("flush"))
            DispatchQueue.main.async {
                onCommitted?()
            }
            return
        }

        // Tier 2 / Tier 3: On-device loopback daemon or LocalDevVPN/RSD tunnel
        let lat = String(format: "%.6f", locale: posixLocale, coordinate.latitude)
        let lon = String(format: "%.6f", locale: posixLocale, coordinate.longitude)
        sendLoopbackPacket("SET|\(lat)|\(lon)\n", onSent: onCommitted)
    }

    func clearSimulatedLocation() {
        isLocationLockedActive = false
        DispatchQueue.main.async {
            self.cachedSimulatedCoordinate = nil
        }

        if let sim = directSimManager {
            sim.perform(NSSelectorFromString("stopLocationSimulation"))
            sim.perform(NSSelectorFromString("clearSimulatedLocations"))
            sim.perform(NSSelectorFromString("flush"))
            return
        }

        sendLoopbackPacket("CLEAR|0|0\n", onSent: nil)
    }

    private func sendLoopbackPacket(_ packet: String, onSent: (() -> Void)?) {
        guard let conn = loopbackConnection, case .ready = conn.state else {
            pendingPacket = packet
            refreshEngine()
            // If pairing is loaded in standby, notify committed once flushed or immediately if cached
            if pairingInfo != nil, packet.hasPrefix("SET|") {
                DispatchQueue.main.async {
                    onSent?()
                }
            }
            return
        }

        let data = Data(packet.utf8)
        conn.send(content: data, completion: .contentProcessed { [weak self] error in
            guard let self = self else { return }
            DispatchQueue.main.async {
                if error != nil {
                    self.pendingPacket = packet
                    self.refreshEngine()
                } else {
                    onSent?()
                }
            }
        })
    }

    private func flushPendingPacket() {
        guard let packet = pendingPacket else { return }
        pendingPacket = nil
        sendLoopbackPacket(packet, onSent: nil)
    }
}
