import Foundation
import CoreLocation
import Combine
import CoreGraphics
import CryptoKit
import NetworkExtension
import UIKit

// MARK: - Models

enum SpoofWorkflowPhase: Equatable {
    case idle
    case connectingVPN
    case sendingCommand(String)
    case disconnectingVPN
    case success(String)
    case error(String)

    var isBusy: Bool {
        switch self {
        case .connectingVPN, .sendingCommand, .disconnectingVPN:
            return true
        default:
            return false
        }
    }

    var displayMessage: String {
        switch self {
        case .idle:
            return ""
        case .connectingVPN:
            return "1/3 جاري تشغيل نفق الـ VPN والاتصال بالسيرفر..."
        case .sendingCommand(let text):
            return "2/3 \(text)"
        case .disconnectingVPN:
            return "3/3 تم التأكيد! جاري فصل الـ VPN لإخفاء الأيقونة..."
        case .success(let text):
            return text
        case .error(let text):
            return text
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

// MARK: - API Payloads

private struct LicenseAuthRequest: Encodable {
    let key: String
    let device_id: String
}

private struct LicenseAuthResponse: Decodable {
    let valid: Bool
    let status: String
    let remaining_seconds: Int?
    let expires_at: String?
    let message: String?
}

private struct LocationSetRequest: Encodable {
    let license_key: String
    let lat: Double
    let lng: Double
    let device_id: String
    let pairing_udid: String
}

private struct LocationClearRequest: Encodable {
    let license_key: String
    let device_id: String
    let pairing_udid: String
}

private struct LocationActionResponse: Decodable {
    let status: String
    let message: String?
}

// MARK: - LocationBridgeManager (Connect -> Set Location -> Auto Disconnect VPN)

final class LocationBridgeManager: NSObject, ObservableObject, CLLocationManagerDelegate {
    // MARK: - Constants

    private let defaultVPSServerURL = "http://185.227.69.163:5050"
    private let defaultTunnelPort = 51820
    private let hmacReplayWindowSeconds: TimeInterval = 300.0

    // Shared HMAC-SHA256 secret (XOR 0x5A) matching vps_server/server.py & license_server/server.py
    private let hmacMask: UInt8 = 0x5A
    private let obfuscatedSecret: [UInt8] = [
        0x08, 0x6C, 0x02, 0x63, 0x05, 0x09, 0x69, 0x39,
        0x2F, 0x28, 0x69, 0x05, 0x12, 0x37, 0x3B, 0x39,
        0x05, 0x11, 0x69, 0x23, 0x05, 0x68, 0x6A, 0x68,
        0x6C, 0x05, 0x7B, 0x63, 0x22, 0x79, 0x6D, 0x2A,
        0x0B, 0x68, 0x37, 0x0C, 0x62, 0x20, 0x16, 0x6E,
        0x2D, 0x11
    ]

    private let licenseKeyStorageKey = "saved_license_key"
    private let deviceIDStorageKey = "saved_device_id"
    private let vpsURLStorageKey = "saved_vps_server_url"
    private let pairingUDIDStorageKey = "saved_pairing_udid"
    private let tunnelPortStorageKey = "saved_tunnel_port"
    private let favoritesKey = "saved_favorites"
    private let recentSearchesKey = "recent_searches"

    // MARK: - Published Auth & VPS State

    @Published var isLicenseAuthenticated: Bool = false
    @Published var isCheckingLicense: Bool = true
    @Published var isActivatingLicense: Bool = false
    @Published var licenseKeyInput: String = ""
    @Published var licenseErrorMessage: String?
    @Published var licenseRemainingDisplay: String = ""

    @Published var vpsServerURL: String = "http://185.227.69.163:5050"
    @Published var pairingUDID: String = ""
    @Published var tunnelPort: Int = 51820

    // MARK: - Published VPN & Workflow State

    @Published var vpnStatus: NEVPNStatus = .disconnected
    @Published var vpnStatusText: String = "VPN مفصول (مخفي)"
    @Published var workflowPhase: SpoofWorkflowPhase = .idle

    // MARK: - Published Map & Location State

    @Published var realCoordinate: CLLocationCoordinate2D?
    @Published var targetCoordinate: CLLocationCoordinate2D = CLLocationCoordinate2D(latitude: 24.7136, longitude: 46.6753)
    @Published var spoofedCoordinate: CLLocationCoordinate2D?
    @Published var selectedLocationName: String = "الرياض"
    @Published var isSpoofing: Bool = false

    // MARK: - Published Persistence State

    @Published var favorites: [SavedLocation] = []
    @Published var recentSearches: [SavedLocation] = []

    // MARK: - Private Properties

    let deviceID: String
    private let vpnController = VPNTunnelController()
    private let locationManager = CLLocationManager()
    private let posixLocale = Locale(identifier: "en_US_POSIX")
    private var cancellables = Set<AnyCancellable>()
    private var hasUserSelectedTarget = false

    private lazy var hmacKey: SymmetricKey = {
        SymmetricKey(data: Data(obfuscatedSecret.map { $0 ^ hmacMask }))
    }()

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
            UserDefaults.standard.set(vendorID, forKey: deviceIDStorageKey)
        } else if let savedID = UserDefaults.standard.string(forKey: deviceIDStorageKey), !savedID.isEmpty {
            self.deviceID = savedID
        } else {
            let created = UUID().uuidString
            self.deviceID = created
            UserDefaults.standard.set(created, forKey: deviceIDStorageKey)
        }

        super.init()
        loadPersistedState()
        bindVPNController()
        configureLocationManager()
        verifyStoredLicenseOnLaunch()
    }

    private func bindVPNController() {
        vpnController.$status
            .receive(on: DispatchQueue.main)
            .sink { [weak self] newStatus in
                guard let self = self else { return }
                self.vpnStatus = newStatus
                self.vpnStatusText = self.vpnController.statusLabel
            }
            .store(in: &cancellables)
    }

    // MARK: - License Key Login & Verification

    func pasteLicenseFromClipboard() {
        if let text = UIPasteboard.general.string {
            licenseKeyInput = text.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        }
    }

    func copyDeviceID() {
        UIPasteboard.general.string = deviceID
    }

    func verifyStoredLicenseOnLaunch() {
        let savedKey = (UserDefaults.standard.string(forKey: licenseKeyStorageKey) ?? "")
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

        sendSignedPOST(
            endpoint: "/api/verify",
            payload: LicenseAuthRequest(key: savedKey, device_id: deviceID),
            responseType: LicenseAuthResponse.self
        ) { [weak self] result in
            guard let self = self else { return }
            DispatchQueue.main.async {
                self.isCheckingLicense = false
                switch result {
                case .success(let resp):
                    if resp.valid {
                        self.licenseRemainingDisplay = self.formatRemaining(seconds: resp.remaining_seconds ?? 0)
                        self.isLicenseAuthenticated = true
                    } else {
                        UserDefaults.standard.removeObject(forKey: self.licenseKeyStorageKey)
                        self.isLicenseAuthenticated = false
                        self.licenseErrorMessage = resp.message ?? "انتهت صلاحية المفتاح أو تم إلغاؤه."
                    }
                case .failure(let err):
                    self.isLicenseAuthenticated = false
                    self.licenseErrorMessage = err.localizedDescription
                }
            }
        }
    }

    func activateLicenseKey() {
        let cleaned = licenseKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !cleaned.isEmpty else {
            licenseErrorMessage = "يرجى إدخال مفتاح الترخيص أولاً."
            return
        }

        isActivatingLicense = true
        licenseErrorMessage = nil

        sendSignedPOST(
            endpoint: "/api/activate",
            payload: LicenseAuthRequest(key: cleaned, device_id: deviceID),
            responseType: LicenseAuthResponse.self
        ) { [weak self] result in
            guard let self = self else { return }
            DispatchQueue.main.async {
                self.isActivatingLicense = false
                switch result {
                case .success(let resp):
                    if resp.valid {
                        UserDefaults.standard.set(cleaned, forKey: self.licenseKeyStorageKey)
                        self.licenseKeyInput = cleaned
                        self.licenseRemainingDisplay = self.formatRemaining(seconds: resp.remaining_seconds ?? 0)
                        self.isLicenseAuthenticated = true
                    } else {
                        self.isLicenseAuthenticated = false
                        self.licenseErrorMessage = resp.message ?? "مفتاح الترخيص غير صالح."
                    }
                case .failure(let err):
                    self.isLicenseAuthenticated = false
                    self.licenseErrorMessage = err.localizedDescription
                }
            }
        }
    }

    func logoutLicense() {
        vpnController.disconnectImmediately()
        isLicenseAuthenticated = false
        isSpoofing = false
        spoofedCoordinate = nil
        workflowPhase = .idle
        UserDefaults.standard.removeObject(forKey: licenseKeyStorageKey)
    }

    // MARK: - VPS Server Configuration

    func saveVPSConfiguration(url: String, pairingUDID: String, tunnelPort: Int) {
        let normalizedURL = normalizeBaseURL(url)
        let cleanedUDID = pairingUDID.trimmingCharacters(in: .whitespacesAndNewlines)
        let validPort = (1...65535).contains(tunnelPort) ? tunnelPort : defaultTunnelPort

        vpsServerURL = normalizedURL
        self.pairingUDID = cleanedUDID
        self.tunnelPort = validPort

        UserDefaults.standard.set(normalizedURL, forKey: vpsURLStorageKey)
        UserDefaults.standard.set(cleanedUDID, forKey: pairingUDIDStorageKey)
        UserDefaults.standard.set(validPort, forKey: tunnelPortStorageKey)
    }

    // MARK: - Core Workflow: Connect VPN -> Set Location -> Auto Disconnect VPN

    func setLocationWithAutoVPN() {
        guard !workflowPhase.isBusy else { return }
        let key = activeLicenseKey()
        guard !key.isEmpty else {
            workflowPhase = .error("مفتاح الترخيص مفقود — أعد تسجيل الدخول.")
            return
        }

        let target = targetCoordinate
        let host = extractHost(from: vpsServerURL)

        workflowPhase = .connectingVPN

        vpnController.connectTemporarily(serverHost: host, tunnelPort: tunnelPort) { [weak self] vpnResult in
            guard let self = self else { return }
            DispatchQueue.main.async {
                var usedTunnel = false
                switch vpnResult {
                case .success:
                    usedTunnel = true
                case .failure(let vpnErr):
                    // If running unsigned without NetworkExtension entitlement, still allow direct VPS request
                    if case VPNTunnelError.entitlementUnavailable = vpnErr {
                        usedTunnel = false
                    } else {
                        self.vpnController.disconnectImmediately()
                        self.workflowPhase = .error(vpnErr.localizedDescription)
                        return
                    }
                }

                self.workflowPhase = .sendingCommand("جاري إرسال الإحداثيات وتثبيت الموقع...")

                let body = LocationSetRequest(
                    license_key: key,
                    lat: target.latitude,
                    lng: target.longitude,
                    device_id: self.deviceID,
                    pairing_udid: self.pairingUDID
                )

                self.sendSignedPOST(
                    endpoint: "/api/location/set",
                    payload: body,
                    responseType: LocationActionResponse.self
                ) { apiResult in
                    DispatchQueue.main.async {
                        // Always disconnect VPN immediately after server response so VPN icon vanishes!
                        self.workflowPhase = .disconnectingVPN
                        self.vpnController.disconnectImmediately()

                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                            switch apiResult {
                            case .success(let resp):
                                if resp.status.lowercased() == "ok" {
                                    self.isSpoofing = true
                                    self.spoofedCoordinate = target
                                    let note = usedTunnel
                                        ? "تم تثبيت الموقع وفصل الـ VPN تلقائياً ✅"
                                        : "تم تثبيت الموقع عبر السيرفر بنجاح ✅"
                                    self.showCompletedPhase(note)
                                } else {
                                    self.workflowPhase = .error(resp.message ?? "فشل تثبيت الموقع على السيرفر.")
                                }
                            case .failure(let err):
                                self.workflowPhase = .error(err.localizedDescription)
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Core Workflow: Connect VPN -> Clear Location -> Auto Disconnect VPN

    func clearLocationWithAutoVPN() {
        guard !workflowPhase.isBusy else { return }
        let key = activeLicenseKey()
        guard !key.isEmpty else {
            workflowPhase = .error("مفتاح الترخيص مفقود — أعد تسجيل الدخول.")
            return
        }

        let host = extractHost(from: vpsServerURL)
        workflowPhase = .connectingVPN

        vpnController.connectTemporarily(serverHost: host, tunnelPort: tunnelPort) { [weak self] vpnResult in
            guard let self = self else { return }
            DispatchQueue.main.async {
                if case .failure(let vpnErr) = vpnResult {
                    if case VPNTunnelError.entitlementUnavailable = vpnErr {
                        // Proceed directly if unsigned without NE entitlement
                    } else {
                        self.vpnController.disconnectImmediately()
                        self.workflowPhase = .error(vpnErr.localizedDescription)
                        return
                    }
                }

                self.workflowPhase = .sendingCommand("جاري إلغاء المحاكاة والعودة للموقع الحقيقي...")

                let body = LocationClearRequest(
                    license_key: key,
                    device_id: self.deviceID,
                    pairing_udid: self.pairingUDID
                )

                self.sendSignedPOST(
                    endpoint: "/api/location/clear",
                    payload: body,
                    responseType: LocationActionResponse.self
                ) { apiResult in
                    DispatchQueue.main.async {
                        self.workflowPhase = .disconnectingVPN
                        self.vpnController.disconnectImmediately()

                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                            switch apiResult {
                            case .success(let resp):
                                if resp.status.lowercased() == "ok" {
                                    self.isSpoofing = false
                                    self.spoofedCoordinate = nil
                                    self.showCompletedPhase("تم إلغاء المحاكاة وفصل الـ VPN بنجاح ✅")
                                } else {
                                    self.workflowPhase = .error(resp.message ?? "فشل إلغاء المحاكاة.")
                                }
                            case .failure(let err):
                                self.workflowPhase = .error(err.localizedDescription)
                            }
                        }
                    }
                }
            }
        }
    }

    func dismissWorkflowStatus() {
        if !workflowPhase.isBusy {
            workflowPhase = .idle
        }
    }

    private func showCompletedPhase(_ message: String) {
        workflowPhase = .success(message)
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) { [weak self] in
            if case .success(let current) = self?.workflowPhase, current == message {
                self?.workflowPhase = .idle
            }
        }
    }

    // MARK: - Signed HTTP Networking

    private func activeLicenseKey() -> String {
        let stored = UserDefaults.standard.string(forKey: licenseKeyStorageKey) ?? licenseKeyInput
        return stored.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
    }

    private func normalizeBaseURL(_ raw: String) -> String {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        if trimmed.isEmpty { return defaultVPSServerURL }
        if !trimmed.lowercased().hasPrefix("http://") && !trimmed.lowercased().hasPrefix("https://") {
            trimmed = "http://\(trimmed)"
        }
        return trimmed
    }

    private func extractHost(from urlString: String) -> String {
        let normalized = normalizeBaseURL(urlString)
        if let components = URLComponents(string: normalized), let host = components.host, !host.isEmpty {
            return host
        }
        return "185.227.69.163"
    }

    private func sendSignedPOST<Req: Encodable, Resp: Decodable>(
        endpoint: String,
        payload: Req,
        responseType: Resp.Type,
        completion: @escaping (Result<Resp, Error>) -> Void
    ) {
        let base = normalizeBaseURL(vpsServerURL)
        guard let url = URL(string: "\(base)\(endpoint)") else {
            completion(.failure(SimpleError("رابط السيرفر غير صحيح.")))
            return
        }

        guard let bodyData = try? JSONEncoder().encode(payload) else {
            completion(.failure(SimpleError("تعذر تجهيز بيانات الطلب.")))
            return
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = bodyData
        request.timeoutInterval = 18.0
        request.allowsCellularAccess = true

        let timestamp = String(Int(Date().timeIntervalSince1970))
        let nonce = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let signature = computeHMAC(timestamp: timestamp, nonce: nonce, body: bodyData)

        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(timestamp, forHTTPHeaderField: "X-R6X9-Timestamp")
        request.setValue(nonce, forHTTPHeaderField: "X-R6X9-Nonce")
        request.setValue(signature, forHTTPHeaderField: "X-R6X9-Signature")
        request.setValue(Bundle.main.bundleIdentifier ?? "com.mjro7.sogps", forHTTPHeaderField: "X-R6X9-Bundle")

        URLSession.shared.dataTask(with: request) { [weak self] data, response, error in
            guard let self = self else { return }
            if let error = error {
                completion(.failure(SimpleError("تعذر الاتصال بالسيرفر: \(error.localizedDescription)")))
                return
            }

            guard let httpResp = response as? HTTPURLResponse, let data = data else {
                completion(.failure(SimpleError("استجابة غير صالحة من السيرفر.")))
                return
            }

            guard self.verifyResponseHMAC(data: data, response: httpResp) else {
                completion(.failure(SimpleError("فشل التحقق من توقيع الأمان للسيرفر.")))
                return
            }

            do {
                let decoded = try JSONDecoder().decode(Resp.self, from: data)
                completion(.success(decoded))
            } catch {
                completion(.failure(SimpleError("تعذر قراءة رد السيرفر (\(httpResp.statusCode)).")))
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

    // MARK: - CoreLocation Setup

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
    }

    // MARK: - Persistence

    private func loadPersistedState() {
        let savedURL = UserDefaults.standard.string(forKey: vpsURLStorageKey) ?? ""
        vpsServerURL = savedURL.isEmpty ? defaultVPSServerURL : savedURL
        pairingUDID = UserDefaults.standard.string(forKey: pairingUDIDStorageKey) ?? ""
        let savedPort = UserDefaults.standard.integer(forKey: tunnelPortStorageKey)
        tunnelPort = savedPort > 0 ? savedPort : defaultTunnelPort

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
