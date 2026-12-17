import Foundation
import CoreLocation
import Network
import Combine
import CoreGraphics
import CryptoKit
import UIKit

// MARK: - Models

enum SpoofMode: String, CaseIterable, Identifiable {
    case pin = "تثبيت"
    case route = "مسار"
    case joystick = "تحكم"

    var id: String { rawValue }

    var iconName: String {
        switch self {
        case .pin:
            return "mappin.and.ellipse"
        case .route:
            return "point.topleft.down.to.point.bottomright.curvepath"
        case .joystick:
            return "gamecontroller.fill"
        }
    }
}

struct SavedLocation: Codable, Identifiable, Equatable {
    let id: UUID
    let name: String
    let subtitle: String
    let latitude: Double
    let longitude: Double
    let createdAt: Date

    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }

    init(
        id: UUID = UUID(),
        name: String,
        subtitle: String = "",
        latitude: Double,
        longitude: Double,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.subtitle = subtitle
        self.latitude = latitude
        self.longitude = longitude
        self.createdAt = createdAt
    }
}

private struct LicenseAPIRequest: Encodable {
    let key: String
    let device_id: String
}

private struct LicenseAPIResponse: Decodable {
    let valid: Bool
    let status: String
    let key: String?
    let device_id: String?
    let duration_days: Int?
    let expires_at: String?
    let expires_at_ts: Int?
    let remaining_seconds: Int?
    let message: String?
}

// MARK: - LocationBridgeManager

final class LocationBridgeManager: NSObject, ObservableObject, CLLocationManagerDelegate {
    // MARK: - Constants

    private let licenseServerURL = "http://185.227.69.163:5050"
    private let licenseBundleHeader = "com.r6x9.gps"
    private let hmacReplayWindowSeconds: TimeInterval = 300.0

    // Shared HMAC-SHA256 secret (XOR 0x5A) matching license_server/server.py
    private let hmacMask: UInt8 = 0x5A
    private let obfuscatedHMACSecret: [UInt8] = [
        0x08, 0x6C, 0x02, 0x63, 0x05, 0x09, 0x69, 0x39,
        0x2F, 0x28, 0x69, 0x05, 0x12, 0x37, 0x3B, 0x39,
        0x05, 0x11, 0x69, 0x23, 0x05, 0x68, 0x6A, 0x68,
        0x6C, 0x05, 0x7B, 0x63, 0x22, 0x79, 0x6D, 0x2A,
        0x0B, 0x68, 0x37, 0x0C, 0x62, 0x20, 0x16, 0x6E,
        0x2D, 0x11
    ]

    private let bonjourType = "_sogps._tcp"
    private let bonjourDomain = "local."
    private let bridgePort: UInt16 = 8765
    private let resetDistanceThresholdKm: Double = 15.0

    private let licenseKeyDefaultsKey = "saved_license_key"
    private let deviceIDDefaultsKey = "saved_device_id"
    private let serverHostDefaultsKey = "saved_server_host"
    private let useManualIPDefaultsKey = "use_manual_ip"
    private let serverSetupCompletedKey = "server_setup_completed"
    private let favoritesKey = "saved_favorites"
    private let recentSearchesKey = "recent_searches"

    // MARK: - Published Auth & License State

    @Published var isLicenseAuthenticated: Bool = false
    @Published var isCheckingLicense: Bool = true
    @Published var isActivatingLicense: Bool = false
    @Published var licenseKeyInput: String = ""
    @Published var licenseErrorMessage: String?
    @Published var licenseRemainingDisplay: String = ""

    // MARK: - Published Server Setup & Wi-Fi Connection State

    @Published var hasCompletedServerSetup: Bool = false
    @Published var isConnected: Bool = false
    @Published var isConnecting: Bool = false
    @Published var isAutoDiscovered: Bool = false
    @Published var discoveredServiceName: String?
    @Published var connectionStatusText: String = "جاري البحث عن السيرفر عبر Wi-Fi..."
    @Published var lastNetworkError: String?
    @Published var serverHost: String = ""
    @Published var useManualIP: Bool = false

    // MARK: - Published Location & Spoofing State

    @Published var realCoordinate: CLLocationCoordinate2D?
    @Published var targetCoordinate: CLLocationCoordinate2D = CLLocationCoordinate2D(latitude: 24.7136, longitude: 46.6753)
    @Published var spoofedCoordinate: CLLocationCoordinate2D?
    @Published var routeStartCoordinate: CLLocationCoordinate2D?
    @Published var selectedLocationName: String = "الرياض"

    @Published var mode: SpoofMode = .pin
    @Published var speedKmh: Double = 30.0
    @Published var isSpoofing: Bool = false
    @Published var routeProgress: Double = 0.0
    @Published var routeCompleted: Bool = false
    @Published var joystickVector: CGVector = .zero

    // MARK: - Published Distance Reset Alert State (> 15 km)

    @Published var showResetAlert: Bool = false
    @Published var resetCountdown: Int = 5

    // MARK: - Published Persistence State

    @Published var favorites: [SavedLocation] = []
    @Published var recentSearches: [SavedLocation] = []

    // MARK: - Private Properties

    let deviceID: String
    private let locationManager = CLLocationManager()
    private let networkQueue = DispatchQueue(label: "com.mjro7.sogps.network", qos: .userInitiated)
    private let posixLocale = Locale(identifier: "en_US_POSIX")

    private lazy var hmacKey: SymmetricKey = {
        SymmetricKey(data: Data(obfuscatedHMACSecret.map { $0 ^ hmacMask }))
    }()

    private var browser: NWBrowser?
    private var connection: NWConnection?
    private var discoveredEndpoint: NWEndpoint?
    private var pendingCommand: String?
    private var reconnectWorkItem: DispatchWorkItem?
    private var heartbeatTimer: Timer?

    private var movementTimer: Timer?
    private var resetTimer: Timer?
    private var hasUserSelectedTarget: Bool = false
    private var totalRouteDistanceMeters: Double = 0.0

    // MARK: - Computed Properties

    var appDisplayName: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String) ?? "R6X9"
    }

    var activeDisplayCoordinate: CLLocationCoordinate2D {
        spoofedCoordinate ?? targetCoordinate
    }

    var distanceKm: Double {
        guard let real = realCoordinate else { return 0.0 }
        let realLoc = CLLocation(latitude: real.latitude, longitude: real.longitude)
        let targetLoc = CLLocation(latitude: activeDisplayCoordinate.latitude, longitude: activeDisplayCoordinate.longitude)
        return realLoc.distance(from: targetLoc) / 1000.0
    }

    var formattedCoordinates: String {
        let coord = activeDisplayCoordinate
        return String(format: "%.6f, %.6f", locale: posixLocale, coord.latitude, coord.longitude)
    }

    var formattedDistanceKm: String {
        String(format: "%.2f", locale: posixLocale, distanceKm)
    }

    var isCurrentTargetFavorite: Bool {
        isFavorite(coordinate: targetCoordinate)
    }

    // MARK: - Lifecycle

    override init() {
        if let vendorID = UIDevice.current.identifierForVendor?.uuidString, !vendorID.isEmpty {
            self.deviceID = vendorID
            UserDefaults.standard.set(vendorID, forKey: deviceIDDefaultsKey)
        } else if let stored = UserDefaults.standard.string(forKey: deviceIDDefaultsKey), !stored.isEmpty {
            self.deviceID = stored
        } else {
            let created = UUID().uuidString
            self.deviceID = created
            UserDefaults.standard.set(created, forKey: deviceIDDefaultsKey)
        }

        super.init()
        loadPersistedState()
        configureLocationManager()
        verifyStoredLicenseOnLaunch()
    }

    deinit {
        heartbeatTimer?.invalidate()
        movementTimer?.invalidate()
        resetTimer?.invalidate()
        reconnectWorkItem?.cancel()
        browser?.cancel()
        connection?.cancel()
    }

    // MARK: - Step 1: License Key Authentication

    func pasteLicenseFromClipboard() {
        if let clip = UIPasteboard.general.string {
            licenseKeyInput = clip.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        }
    }

    func copyDeviceID() {
        UIPasteboard.general.string = deviceID
    }

    func verifyStoredLicenseOnLaunch() {
        let savedKey = (UserDefaults.standard.string(forKey: licenseKeyDefaultsKey) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .uppercased()

        guard !savedKey.isEmpty else {
            DispatchQueue.main.async {
                self.isCheckingLicense = false
                self.isLicenseAuthenticated = false
            }
            return
        }

        licenseKeyInput = savedKey
        isCheckingLicense = true
        licenseErrorMessage = nil

        sendSignedLicenseRequest(endpoint: "/api/verify", key: savedKey) { [weak self] result in
            guard let self = self else { return }
            DispatchQueue.main.async {
                self.isCheckingLicense = false
                switch result {
                case .success(let resp):
                    if resp.valid {
                        self.completeLicenseLogin(key: savedKey, response: resp)
                    } else {
                        UserDefaults.standard.removeObject(forKey: self.licenseKeyDefaultsKey)
                        self.isLicenseAuthenticated = false
                        self.licenseErrorMessage = resp.message ?? "انتهت صلاحية مفتاح التفعيل أو تم إلغاؤه."
                    }
                case .failure(let err):
                    self.isLicenseAuthenticated = false
                    self.licenseErrorMessage = err.localizedDescription
                }
            }
        }
    }

    func activateLicenseKey() {
        let cleaned = licenseKeyInput
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .uppercased()

        guard !cleaned.isEmpty else {
            licenseErrorMessage = "يرجى إدخال مفتاح التفعيل أولاً."
            return
        }

        isActivatingLicense = true
        licenseErrorMessage = nil

        sendSignedLicenseRequest(endpoint: "/api/activate", key: cleaned) { [weak self] result in
            guard let self = self else { return }
            DispatchQueue.main.async {
                self.isActivatingLicense = false
                switch result {
                case .success(let resp):
                    if resp.valid {
                        UserDefaults.standard.set(cleaned, forKey: self.licenseKeyDefaultsKey)
                        self.completeLicenseLogin(key: cleaned, response: resp)
                    } else {
                        self.isLicenseAuthenticated = false
                        self.licenseErrorMessage = resp.message ?? "مفتاح التفعيل غير صالح."
                    }
                case .failure(let err):
                    self.isLicenseAuthenticated = false
                    self.licenseErrorMessage = err.localizedDescription
                }
            }
        }
    }

    func logoutLicense() {
        stopSpoofing()
        heartbeatTimer?.invalidate()
        heartbeatTimer = nil
        connection?.cancel()
        connection = nil
        browser?.cancel()
        browser = nil
        isConnected = false
        isLicenseAuthenticated = false
        hasCompletedServerSetup = false
        UserDefaults.standard.removeObject(forKey: licenseKeyDefaultsKey)
        UserDefaults.standard.set(false, forKey: serverSetupCompletedKey)
        licenseErrorMessage = nil
    }

    private func completeLicenseLogin(key: String, response: LicenseAPIResponse) {
        licenseKeyInput = key
        licenseErrorMessage = nil
        licenseRemainingDisplay = formatRemaining(seconds: response.remaining_seconds ?? 0)
        isLicenseAuthenticated = true
        startLicenseHeartbeat(key: key)

        // Immediately start Bonjour discovery over Wi-Fi for Step 2 (Server Setup) or Map
        startBonjourDiscovery()
        if hasCompletedServerSetup && (!serverHost.isEmpty || discoveredEndpoint != nil) {
            connectToActiveEndpoint()
        }
    }

    private func startLicenseHeartbeat(key: String) {
        heartbeatTimer?.invalidate()
        heartbeatTimer = Timer.scheduledTimer(withTimeInterval: 300.0, repeats: true) { [weak self] _ in
            guard let self = self, self.isLicenseAuthenticated else { return }
            self.sendSignedLicenseRequest(endpoint: "/api/verify", key: key) { result in
                DispatchQueue.main.async {
                    if case .success(let resp) = result {
                        if resp.valid {
                            self.licenseRemainingDisplay = self.formatRemaining(seconds: resp.remaining_seconds ?? 0)
                        } else {
                            self.logoutLicense()
                            self.licenseErrorMessage = resp.message ?? "تم إيقاف الاشتراك أو انتهت صلاحيته."
                        }
                    }
                }
            }
        }
    }

    private func sendSignedLicenseRequest(
        endpoint: String,
        key: String,
        completion: @escaping (Result<LicenseAPIResponse, Error>) -> Void
    ) {
        guard let url = URL(string: "\(licenseServerURL)\(endpoint)") else {
            completion(.failure(SimpleError("رابط خادم التفعيل غير صالح.")))
            return
        }

        let payload = LicenseAPIRequest(key: key, device_id: deviceID)
        guard let bodyData = try? JSONEncoder().encode(payload) else {
            completion(.failure(SimpleError("تعذر تجهيز بيانات التحقق.")))
            return
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = bodyData
        request.timeoutInterval = 15.0

        let timestamp = String(Int(Date().timeIntervalSince1970))
        let nonce = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let signature = computeHMAC(timestamp: timestamp, nonce: nonce, body: bodyData)

        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(timestamp, forHTTPHeaderField: "X-R6X9-Timestamp")
        request.setValue(nonce, forHTTPHeaderField: "X-R6X9-Nonce")
        request.setValue(signature, forHTTPHeaderField: "X-R6X9-Signature")
        request.setValue(licenseBundleHeader, forHTTPHeaderField: "X-R6X9-Bundle")

        URLSession.shared.dataTask(with: request) { [weak self] data, response, error in
            guard let self = self else { return }
            if let error = error {
                completion(.failure(SimpleError("تعذر الاتصال بخادم التفعيل: \(error.localizedDescription)")))
                return
            }

            guard let httpResp = response as? HTTPURLResponse, let data = data else {
                completion(.failure(SimpleError("استجابة غير صالحة من خادم التفعيل.")))
                return
            }

            guard self.verifyResponseHMAC(data: data, response: httpResp) else {
                completion(.failure(SimpleError("فشل التحقق من توقيع خادم التفعيل.")))
                return
            }

            do {
                let decoded = try JSONDecoder().decode(LicenseAPIResponse.self, from: data)
                completion(.success(decoded))
            } catch {
                completion(.failure(SimpleError("تعذر قراءة استجابة خادم التفعيل.")))
            }
        }.resume()
    }

    private func computeHMAC(timestamp: String, nonce: String, body: Data) -> String {
        var canonical = Data("\(timestamp).\(nonce).".utf8)
        canonical.append(body)
        let mac = HMAC<SHA256>.authenticationCode(for: canonical, using: hmacKey)
        return mac.map { String(format: "%02x", $0) }.joined()
    }

    private func verifyResponseHMAC(data: Data, response: HTTPURLResponse) -> Bool {
        guard let ts = response.value(forHTTPHeaderField: "X-R6X9-Timestamp"),
              let nonce = response.value(forHTTPHeaderField: "X-R6X9-Nonce"),
              let sig = response.value(forHTTPHeaderField: "X-R6X9-Signature")?.lowercased(),
              let tsVal = TimeInterval(ts),
              abs(Date().timeIntervalSince1970 - tsVal) <= hmacReplayWindowSeconds else {
            return false
        }
        let expected = computeHMAC(timestamp: ts, nonce: nonce, body: data)
        let lhs = Array(expected.utf8)
        let rhs = Array(sig.utf8)
        guard lhs.count == rhs.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<lhs.count { diff |= lhs[i] ^ rhs[i] }
        return diff == 0
    }

    private func formatRemaining(seconds: Int) -> String {
        guard seconds > 0 else { return "" }
        let days = seconds / 86400
        let hours = (seconds % 86400) / 3600
        if days > 0 {
            return "\(days) يوم و \(hours) ساعة"
        }
        let minutes = (seconds % 3600) / 60
        return "\(hours) ساعة و \(minutes) دقيقة"
    }

    // MARK: - Step 2: Server Setup & Wi-Fi Bridge Connection

    func sanitizeServerHost(_ rawInput: String) -> String {
        var cleaned = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.lowercased().hasPrefix("http://") {
            cleaned = String(cleaned.dropFirst(7))
        } else if cleaned.lowercased().hasPrefix("https://") {
            cleaned = String(cleaned.dropFirst(8))
        }
        if let slashIdx = cleaned.firstIndex(of: "/") {
            cleaned = String(cleaned[..<slashIdx])
        }
        if let colonIdx = cleaned.firstIndex(of: ":") {
            cleaned = String(cleaned[..<colonIdx])
        }
        return cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func saveServerAndConnect(_ rawInput: String) {
        let host = sanitizeServerHost(rawInput)
        serverHost = host
        UserDefaults.standard.set(host, forKey: serverHostDefaultsKey)

        if !host.isEmpty {
            useManualIP = true
            UserDefaults.standard.set(true, forKey: useManualIPDefaultsKey)
            connectToActiveEndpoint()
        } else {
            enableAutoDiscovery()
        }
    }

    func enableAutoDiscovery() {
        useManualIP = false
        UserDefaults.standard.set(false, forKey: useManualIPDefaultsKey)
        connection?.cancel()
        connection = nil
        isConnected = false

        if discoveredEndpoint != nil {
            connectToActiveEndpoint()
        } else {
            connectionStatusText = "جاري البحث عن السيرفر عبر Wi-Fi..."
            startBonjourDiscovery()
        }
    }

    func proceedToMapAfterServerSave() {
        hasCompletedServerSetup = true
        UserDefaults.standard.set(true, forKey: serverSetupCompletedKey)
    }

    func reopenServerSetup() {
        hasCompletedServerSetup = false
        UserDefaults.standard.set(false, forKey: serverSetupCompletedKey)
    }

    func reconnect() {
        reconnectWorkItem?.cancel()
        if !useManualIP && discoveredEndpoint == nil {
            startBonjourDiscovery()
        }
        connectToActiveEndpoint()
    }

    func startBonjourDiscovery() {
        browser?.cancel()
        browser = nil

        let parameters = NWParameters.tcp
        parameters.includePeerToPeer = true
        let descriptor = NWBrowser.Descriptor.bonjour(type: bonjourType, domain: bonjourDomain)
        let newBrowser = NWBrowser(for: descriptor, using: parameters)

        newBrowser.stateUpdateHandler = { [weak self] state in
            DispatchQueue.main.async {
                guard let self = self else { return }
                switch state {
                case .failed(let error):
                    self.lastNetworkError = error.localizedDescription
                    if !self.isConnected && !self.useManualIP {
                        self.connectionStatusText = "تعذر البحث التلقائي"
                    }
                case .ready:
                    if !self.isConnected && !self.useManualIP {
                        self.connectionStatusText = "جاري البحث عن السيرفر عبر Wi-Fi..."
                    }
                default:
                    break
                }
            }
        }

        newBrowser.browseResultsChangedHandler = { [weak self] results, _ in
            guard let self = self else { return }
            if let first = results.first {
                let serviceName: String
                if case .service(let name, _, _, _) = first.endpoint {
                    serviceName = name
                } else {
                    serviceName = "SOGPS-Bridge"
                }

                DispatchQueue.main.async {
                    let endpointChanged = self.discoveredEndpoint != first.endpoint
                    self.discoveredEndpoint = first.endpoint
                    self.discoveredServiceName = serviceName
                    self.isAutoDiscovered = true

                    if !self.useManualIP && (!self.isConnected || endpointChanged) {
                        self.connectToActiveEndpoint()
                    }
                }
            } else {
                DispatchQueue.main.async {
                    self.discoveredEndpoint = nil
                    self.discoveredServiceName = nil
                    self.isAutoDiscovered = false
                    if !self.useManualIP && !self.isConnected {
                        if !self.serverHost.isEmpty {
                            self.connectToActiveEndpoint()
                        } else {
                            self.connectionStatusText = "جاري البحث عن السيرفر عبر Wi-Fi..."
                        }
                    }
                }
            }
        }

        browser = newBrowser
        newBrowser.start(queue: networkQueue)
    }

    private func resolveActiveEndpoint() -> (endpoint: NWEndpoint, label: String)? {
        if useManualIP, !serverHost.isEmpty, let port = NWEndpoint.Port(rawValue: bridgePort) {
            return (.hostPort(host: NWEndpoint.Host(serverHost), port: port), serverHost)
        }
        if let discovered = discoveredEndpoint {
            return (discovered, discoveredServiceName ?? "تلقائي")
        }
        if !serverHost.isEmpty, let port = NWEndpoint.Port(rawValue: bridgePort) {
            return (.hostPort(host: NWEndpoint.Host(serverHost), port: port), serverHost)
        }
        return nil
    }

    private func connectToActiveEndpoint() {
        reconnectWorkItem?.cancel()
        connection?.stateUpdateHandler = nil
        connection?.cancel()
        connection = nil

        guard let target = resolveActiveEndpoint() else {
            DispatchQueue.main.async {
                self.isConnected = false
                self.isConnecting = false
                self.connectionStatusText = "غير متصل (أدخل عنوان السيرفر)"
            }
            return
        }

        let usingManual = useManualIP || discoveredEndpoint == nil
        let targetLabel = target.label

        DispatchQueue.main.async {
            self.isConnecting = true
            self.lastNetworkError = nil
            self.connectionStatusText = "جاري الاتصال بالسيرفر..."
        }

        let tcpOptions = NWProtocolTCP.Options()
        tcpOptions.enableKeepalive = true
        tcpOptions.keepaliveIdle = 10
        tcpOptions.connectionTimeout = 6
        let params = NWParameters(tls: nil, tcp: tcpOptions)

        let newConnection = NWConnection(to: target.endpoint, using: params)
        connection = newConnection

        newConnection.stateUpdateHandler = { [weak self, weak newConnection] state in
            guard let self = self, let activeConn = newConnection else { return }
            DispatchQueue.main.async {
                guard self.connection === activeConn else { return }
                switch state {
                case .ready:
                    self.isConnecting = false
                    self.isConnected = true
                    self.lastNetworkError = nil
                    self.connectionStatusText = usingManual ? "متصل: \(targetLabel)" : "متصل تلقائياً عبر Wi-Fi"
                    if !self.hasCompletedServerSetup {
                        self.hasCompletedServerSetup = true
                        UserDefaults.standard.set(true, forKey: self.serverSetupCompletedKey)
                    }
                    self.flushPendingCommand()
                    self.startReceiveLoop(on: activeConn)

                case .waiting(let error):
                    self.isConnecting = false
                    self.isConnected = false
                    self.lastNetworkError = error.localizedDescription
                    self.connectionStatusText = "بانتظار السيرفر..."

                case .failed(let error):
                    self.isConnecting = false
                    self.isConnected = false
                    self.lastNetworkError = error.localizedDescription
                    self.connectionStatusText = "تعذر الاتصال بالسيرفر"
                    self.scheduleReconnect()

                case .cancelled:
                    self.isConnecting = false
                    self.isConnected = false

                default:
                    break
                }
            }
        }

        newConnection.start(queue: networkQueue)
    }

    private func startReceiveLoop(on activeConnection: NWConnection) {
        activeConnection.receive(minimumIncompleteLength: 1, maximumLength: 1024) { [weak self, weak activeConnection] _, _, isComplete, error in
            guard let self = self, let conn = activeConnection else { return }
            if isComplete || error != nil {
                DispatchQueue.main.async {
                    guard self.connection === conn else { return }
                    self.isConnected = false
                    self.connectionStatusText = "انقطع الاتصال"
                    self.scheduleReconnect()
                }
                return
            }
            self.startReceiveLoop(on: conn)
        }
    }

    private func scheduleReconnect() {
        reconnectWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            if self.isLicenseAuthenticated && !self.isConnected {
                self.connectToActiveEndpoint()
            }
        }
        reconnectWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: item)
    }

    func sendSetCommand(coordinate: CLLocationCoordinate2D) {
        let lat = String(format: "%.6f", locale: posixLocale, coordinate.latitude)
        let lon = String(format: "%.6f", locale: posixLocale, coordinate.longitude)
        sendRawCommand("SET|\(lat)|\(lon)\n")
    }

    func sendClearCommand() {
        sendRawCommand("CLEAR|0|0\n")
    }

    private func sendRawCommand(_ command: String) {
        guard let activeConn = connection, isConnected else {
            pendingCommand = command
            if connection == nil {
                connectToActiveEndpoint()
            }
            return
        }

        let data = Data(command.utf8)
        activeConn.send(content: data, completion: .contentProcessed { [weak self] error in
            guard let self = self, let error = error else { return }
            DispatchQueue.main.async {
                self.lastNetworkError = error.localizedDescription
                self.isConnected = false
                self.pendingCommand = command
                self.connectionStatusText = "إعادة الاتصال..."
                self.scheduleReconnect()
            }
        })
    }

    private func flushPendingCommand() {
        guard let command = pendingCommand else { return }
        pendingCommand = nil
        sendRawCommand(command)
    }

    // MARK: - Location Setup

    private func configureLocationManager() {
        locationManager.delegate = self
        locationManager.desiredAccuracy = kCLLocationAccuracyBest
        locationManager.distanceFilter = kCLDistanceFilterNone
        locationManager.requestWhenInUseAuthorization()
        locationManager.startUpdatingLocation()
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        switch manager.authorizationStatus {
        case .authorizedWhenInUse, .authorizedAlways:
            manager.startUpdatingLocation()
        case .notDetermined:
            manager.requestWhenInUseAuthorization()
        default:
            break
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let latest = locations.last else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.realCoordinate = latest.coordinate
            if !self.hasUserSelectedTarget && !self.isSpoofing {
                self.targetCoordinate = latest.coordinate
                self.selectedLocationName = "موقعي الحالي"
            }
        }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        // Retain last known real location on transient CoreLocation error.
    }

    // MARK: - Target & Spoofing Mode Controls

    func selectTarget(_ coordinate: CLLocationCoordinate2D, name: String? = nil) {
        hasUserSelectedTarget = true
        targetCoordinate = coordinate
        if let name = name, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            selectedLocationName = name
        } else {
            selectedLocationName = String(
                format: "%.5f, %.5f",
                locale: posixLocale,
                coordinate.latitude,
                coordinate.longitude
            )
        }

        if isSpoofing {
            switch mode {
            case .pin:
                spoofedCoordinate = coordinate
                sendSetCommand(coordinate: coordinate)
            case .route:
                beginRouteSimulation(from: spoofedCoordinate ?? realCoordinate ?? coordinate, to: coordinate)
            case .joystick:
                spoofedCoordinate = coordinate
                sendSetCommand(coordinate: coordinate)
            }
        }
    }

    func handleModeChange(to newMode: SpoofMode) {
        mode = newMode
        guard isSpoofing else {
            if newMode != .route {
                routeStartCoordinate = nil
                routeProgress = 0.0
                routeCompleted = false
            }
            if newMode != .joystick {
                joystickVector = .zero
            }
            return
        }

        movementTimer?.invalidate()
        movementTimer = nil
        routeCompleted = false

        switch newMode {
        case .pin:
            joystickVector = .zero
            routeStartCoordinate = nil
            routeProgress = 0.0
            let current = spoofedCoordinate ?? targetCoordinate
            targetCoordinate = current
            spoofedCoordinate = current
            sendSetCommand(coordinate: current)

        case .route:
            joystickVector = .zero
            let start = spoofedCoordinate ?? realCoordinate ?? targetCoordinate
            beginRouteSimulation(from: start, to: targetCoordinate)

        case .joystick:
            routeStartCoordinate = nil
            routeProgress = 0.0
            let current = spoofedCoordinate ?? targetCoordinate
            spoofedCoordinate = current
            targetCoordinate = current
            sendSetCommand(coordinate: current)
            startJoystickTimer()
        }
    }

    func toggleSpoofing() {
        if isSpoofing {
            stopSpoofing()
        } else {
            startSpoofing()
        }
    }

    func startSpoofing() {
        checkDistanceAndTriggerResetAlert()
        movementTimer?.invalidate()
        movementTimer = nil
        routeCompleted = false
        isSpoofing = true

        switch mode {
        case .pin:
            routeStartCoordinate = nil
            routeProgress = 0.0
            spoofedCoordinate = targetCoordinate
            sendSetCommand(coordinate: targetCoordinate)

        case .route:
            let start = spoofedCoordinate ?? realCoordinate ?? targetCoordinate
            beginRouteSimulation(from: start, to: targetCoordinate)

        case .joystick:
            routeStartCoordinate = nil
            routeProgress = 0.0
            let anchor = spoofedCoordinate ?? targetCoordinate
            spoofedCoordinate = anchor
            targetCoordinate = anchor
            sendSetCommand(coordinate: anchor)
            startJoystickTimer()
        }
    }

    func stopSpoofing() {
        movementTimer?.invalidate()
        movementTimer = nil
        isSpoofing = false
        routeCompleted = false
        routeProgress = 0.0
        routeStartCoordinate = nil
        joystickVector = .zero
        spoofedCoordinate = nil
        sendClearCommand()
    }

    // MARK: - Distance Alert (> 15 km)

    private func checkDistanceAndTriggerResetAlert() {
        guard let real = realCoordinate else { return }
        let realLoc = CLLocation(latitude: real.latitude, longitude: real.longitude)
        let destLoc = CLLocation(latitude: targetCoordinate.latitude, longitude: targetCoordinate.longitude)
        let distKm = realLoc.distance(from: destLoc) / 1000.0

        if distKm > resetDistanceThresholdKm {
            startResetCountdownAlert()
        }
    }

    private func startResetCountdownAlert() {
        resetTimer?.invalidate()
        resetCountdown = 5
        showResetAlert = true

        resetTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] timer in
            guard let self = self else {
                timer.invalidate()
                return
            }
            if self.resetCountdown > 1 {
                self.resetCountdown -= 1
            } else {
                timer.invalidate()
                self.resetTimer = nil
                self.resetCountdown = 0
                self.showResetAlert = false
            }
        }
    }

    func dismissResetAlert() {
        resetTimer?.invalidate()
        resetTimer = nil
        showResetAlert = false
    }

    // MARK: - Route Interpolation

    private func beginRouteSimulation(from start: CLLocationCoordinate2D, to destination: CLLocationCoordinate2D) {
        movementTimer?.invalidate()
        movementTimer = nil

        routeStartCoordinate = start
        spoofedCoordinate = start
        routeProgress = 0.0
        routeCompleted = false

        let startLoc = CLLocation(latitude: start.latitude, longitude: start.longitude)
        let destLoc = CLLocation(latitude: destination.latitude, longitude: destination.longitude)
        totalRouteDistanceMeters = startLoc.distance(from: destLoc)

        sendSetCommand(coordinate: start)

        if totalRouteDistanceMeters < 1.0 {
            spoofedCoordinate = destination
            routeProgress = 1.0
            routeCompleted = true
            sendSetCommand(coordinate: destination)
            return
        }

        let tickInterval: TimeInterval = 0.5
        movementTimer = Timer.scheduledTimer(withTimeInterval: tickInterval, repeats: true) { [weak self] _ in
            self?.stepRoute(dt: tickInterval)
        }
    }

    private func stepRoute(dt: TimeInterval) {
        guard isSpoofing, mode == .route else {
            movementTimer?.invalidate()
            movementTimer = nil
            return
        }

        let current = spoofedCoordinate ?? routeStartCoordinate ?? targetCoordinate
        let destination = targetCoordinate

        let currentLoc = CLLocation(latitude: current.latitude, longitude: current.longitude)
        let destLoc = CLLocation(latitude: destination.latitude, longitude: destination.longitude)
        let remainingMeters = currentLoc.distance(from: destLoc)

        let metersPerSecond = max(speedKmh, 1.0) * 1000.0 / 3600.0
        let stepMeters = metersPerSecond * dt

        if remainingMeters <= stepMeters || remainingMeters < 1.0 {
            spoofedCoordinate = destination
            routeProgress = 1.0
            routeCompleted = true
            sendSetCommand(coordinate: destination)
            movementTimer?.invalidate()
            movementTimer = nil
            return
        }

        let fraction = stepMeters / remainingMeters
        let nextLat = current.latitude + (destination.latitude - current.latitude) * fraction
        let nextLon = current.longitude + (destination.longitude - current.longitude) * fraction
        let nextCoord = CLLocationCoordinate2D(latitude: nextLat, longitude: nextLon)

        spoofedCoordinate = nextCoord
        if totalRouteDistanceMeters > 0 {
            let covered = max(0.0, totalRouteDistanceMeters - (remainingMeters - stepMeters))
            routeProgress = min(1.0, covered / totalRouteDistanceMeters)
        }
        sendSetCommand(coordinate: nextCoord)
    }

    // MARK: - Joystick Movement

    private func startJoystickTimer() {
        movementTimer?.invalidate()
        let tickInterval: TimeInterval = 0.4
        movementTimer = Timer.scheduledTimer(withTimeInterval: tickInterval, repeats: true) { [weak self] _ in
            self?.stepJoystick(dt: tickInterval)
        }
    }

    private func stepJoystick(dt: TimeInterval) {
        guard isSpoofing, mode == .joystick else {
            movementTimer?.invalidate()
            movementTimer = nil
            return
        }

        let dx = Double(joystickVector.dx)
        let dy = Double(joystickVector.dy)
        let magnitude = hypot(dx, dy)
        guard magnitude > 0.05 else { return }

        let current = spoofedCoordinate ?? targetCoordinate
        let metersPerSecond = max(speedKmh, 1.0) * 1000.0 / 3600.0
        let maxStepMeters = metersPerSecond * dt

        let northMeters = dy * maxStepMeters
        let eastMeters = dx * maxStepMeters

        let metersPerDegreeLat = 111_320.0
        let cosLat = max(0.01, cos(current.latitude * .pi / 180.0))
        let metersPerDegreeLon = 111_320.0 * cosLat

        let rawLat = current.latitude + (northMeters / metersPerDegreeLat)
        let rawLon = current.longitude + (eastMeters / metersPerDegreeLon)

        let clampedLat = min(89.9, max(-89.9, rawLat))
        var wrappedLon = rawLon
        if wrappedLon > 180.0 { wrappedLon -= 360.0 }
        if wrappedLon < -180.0 { wrappedLon += 360.0 }

        let nextCoord = CLLocationCoordinate2D(latitude: clampedLat, longitude: wrappedLon)
        spoofedCoordinate = nextCoord
        targetCoordinate = nextCoord
        sendSetCommand(coordinate: nextCoord)
    }

    // MARK: - Persistence (Server, Favorites, Recent Searches)

    private func loadPersistedState() {
        serverHost = UserDefaults.standard.string(forKey: serverHostDefaultsKey) ?? ""
        useManualIP = UserDefaults.standard.bool(forKey: useManualIPDefaultsKey)
        hasCompletedServerSetup = UserDefaults.standard.bool(forKey: serverSetupCompletedKey)

        if let favData = UserDefaults.standard.data(forKey: favoritesKey),
           let decodedFavs = try? JSONDecoder().decode([SavedLocation].self, from: favData) {
            favorites = decodedFavs
        }

        if let recentData = UserDefaults.standard.data(forKey: recentSearchesKey),
           let decodedRecents = try? JSONDecoder().decode([SavedLocation].self, from: recentData) {
            recentSearches = decodedRecents
        }
    }

    private func persistFavorites() {
        if let encoded = try? JSONEncoder().encode(favorites) {
            UserDefaults.standard.set(encoded, forKey: favoritesKey)
        }
    }

    private func persistRecentSearches() {
        if let encoded = try? JSONEncoder().encode(recentSearches) {
            UserDefaults.standard.set(encoded, forKey: recentSearchesKey)
        }
    }

    func isFavorite(coordinate: CLLocationCoordinate2D) -> Bool {
        favorites.contains { saved in
            abs(saved.latitude - coordinate.latitude) < 0.0002 &&
            abs(saved.longitude - coordinate.longitude) < 0.0002
        }
    }

    func toggleFavoriteForCurrentTarget(customName: String? = nil) {
        let coord = targetCoordinate
        if let existingIndex = favorites.firstIndex(where: {
            abs($0.latitude - coord.latitude) < 0.0002 &&
            abs($0.longitude - coord.longitude) < 0.0002
        }) {
            favorites.remove(at: existingIndex)
            persistFavorites()
            return
        }

        let trimmedName = customName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let resolvedName = trimmedName.isEmpty ? selectedLocationName : trimmedName
        let subtitle = String(format: "%.5f, %.5f", locale: posixLocale, coord.latitude, coord.longitude)
        let entry = SavedLocation(
            name: resolvedName,
            subtitle: subtitle,
            latitude: coord.latitude,
            longitude: coord.longitude
        )
        favorites.insert(entry, at: 0)
        persistFavorites()
    }

    func removeFavorite(_ item: SavedLocation) {
        favorites.removeAll { $0.id == item.id }
        persistFavorites()
    }

    func addRecentSearch(name: String, subtitle: String, coordinate: CLLocationCoordinate2D) {
        recentSearches.removeAll {
            $0.name == name ||
            (abs($0.latitude - coordinate.latitude) < 0.0002 &&
             abs($0.longitude - coordinate.longitude) < 0.0002)
        }
        let item = SavedLocation(
            name: name,
            subtitle: subtitle,
            latitude: coordinate.latitude,
            longitude: coordinate.longitude
        )
        recentSearches.insert(item, at: 0)
        if recentSearches.count > 20 {
            recentSearches = Array(recentSearches.prefix(20))
        }
        persistRecentSearches()
    }

    func removeRecentSearch(_ item: SavedLocation) {
        recentSearches.removeAll { $0.id == item.id }
        persistRecentSearches()
    }

    func clearRecentSearches() {
        recentSearches.removeAll()
        persistRecentSearches()
    }

    // MARK: - Coordinate Parsing Utility

    static func parseCoordinates(from input: String) -> CLLocationCoordinate2D? {
        let digitMap: [Character: Character] = [
            "٠": "0", "١": "1", "٢": "2", "٣": "3", "٤": "4",
            "٥": "5", "٦": "6", "٧": "7", "٨": "8", "٩": "9",
            "۰": "0", "۱": "1", "۲": "2", "۳": "3", "۴": "4",
            "۵": "5", "۶": "6", "۷": "7", "۸": "8", "۹": "9"
        ]

        let normalized = String(input.map { digitMap[$0] ?? $0 })
            .replacingOccurrences(of: "،", with: ",")
            .replacingOccurrences(of: ";", with: ",")
            .replacingOccurrences(of: "(", with: "")
            .replacingOccurrences(of: ")", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let parts: [String]
        if normalized.contains(",") {
            parts = normalized
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        } else {
            parts = normalized
                .split(whereSeparator: { $0.isWhitespace })
                .map { String($0) }
        }

        guard parts.count == 2,
              let lat = Double(parts[0]),
              let lon = Double(parts[1]),
              (-90.0...90.0).contains(lat),
              (-180.0...180.0).contains(lon) else {
            return nil
        }

        return CLLocationCoordinate2D(latitude: lat, longitude: lon)
    }
}

private struct SimpleError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
