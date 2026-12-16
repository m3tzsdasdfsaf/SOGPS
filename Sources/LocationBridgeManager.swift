import Foundation
import CoreLocation
import Network
import Combine
import CoreGraphics

enum ConnectionTransportMode: String, CaseIterable, Identifiable {
    case wifiBridge = "wifi"
    case cellular5G = "5g"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .wifiBridge:
            return "التحضير عبر الشبكة (Wi-Fi)"
        case .cellular5G:
            return "التحضير عبر الشريحة (5G/LTE)"
        }
    }

    var shortTitle: String {
        switch self {
        case .wifiBridge:
            return "الشبكة (Wi-Fi)"
        case .cellular5G:
            return "الشريحة (5G)"
        }
    }

    var iconName: String {
        switch self {
        case .wifiBridge:
            return "wifi"
        case .cellular5G:
            return "antenna.radiowaves.left.and.right"
        }
    }
}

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

final class LocationBridgeManager: NSObject, ObservableObject, CLLocationManagerDelegate {
    // MARK: - Constants

    private let bonjourType = "_r6x9._tcp"
    private let bonjourDomain = "local."
    private let wifiBridgePort: UInt16 = 8765
    private let resetDistanceThresholdKm: Double = 15.0

    private let transportModeKey = "r6x9_transport_mode"
    private let wifiManualIPKey = "r6x9_wifi_manual_ip"
    private let wifiUseManualIPKey = "r6x9_wifi_use_manual_ip"
    private let favoritesKey = "saved_favorites"
    private let recentSearchesKey = "recent_searches"

    // MARK: - Published Dual-Mode Transport State

    @Published var transportMode: ConnectionTransportMode = .cellular5G

    // Wi-Fi Bridge State
    @Published var isWifiConnected: Bool = false
    @Published var discoveredBridgeName: String?
    @Published var wifiConnectionStatusText: String = "Wi-Fi • جاري البحث عن الجسر..."
    @Published var wifiLastError: String?
    @Published var wifiManualIP: String = ""
    @Published var wifiUseManualIP: Bool = false

    // Cellular 5G On-Device Engine State
    @Published var isOnDeviceReady: Bool = false
    @Published var onDeviceStatusText: String = "5G • جاري التجهيز..."
    @Published var onDeviceDiagnosticText: String = ""
    @Published var onDeviceNote: String = ""
    @Published var pairingInfo: PairingRecordInfo?

    // Post-Spoof VPN Disconnect Reminder (Cellular 5G Mode)
    @Published var showVPNDisconnectBanner: Bool = false
    let vpnDisconnectMessage = "تم تثبيت الموقع بنجاح! يمكنك الآن إيقاف VPN والدخول لأي تطبيق بدون حظر."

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

    // MARK: - Published Alert State

    @Published var showResetAlert: Bool = false
    @Published var resetCountdown: Int = 5

    // MARK: - Published Persistence State

    @Published var favorites: [SavedLocation] = []
    @Published var recentSearches: [SavedLocation] = []

    // MARK: - Private Properties

    private let locationManager = CLLocationManager()
    private let onDeviceEngine = OnDeviceLocationEngine()
    private let networkQueue = DispatchQueue(label: "com.r6x9.gps.wifi.network", qos: .userInitiated)
    private let posixLocale = Locale(identifier: "en_US_POSIX")
    private var cancellables = Set<AnyCancellable>()

    private var browser: NWBrowser?
    private var wifiConnection: NWConnection?
    private var discoveredEndpoint: NWEndpoint?
    private var pendingWifiCommand: String?
    private var reconnectWorkItem: DispatchWorkItem?

    private var movementTimer: Timer?
    private var resetTimer: Timer?
    private var hasUserSelectedTarget: Bool = false
    private var totalRouteDistanceMeters: Double = 0.0

    // MARK: - Unified Computed Properties

    var isTransportReady: Bool {
        switch transportMode {
        case .wifiBridge:
            return isWifiConnected
        case .cellular5G:
            return isOnDeviceReady
        }
    }

    var activeStatusPillText: String {
        switch transportMode {
        case .wifiBridge:
            return wifiConnectionStatusText
        case .cellular5G:
            return onDeviceStatusText
        }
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
        super.init()
        loadPersistedState()
        bindOnDeviceEngine()
        configureLocationManager()

        if transportMode == .wifiBridge {
            startWifiDiscovery()
            if wifiUseManualIP && !wifiManualIP.isEmpty {
                connectToWifiEndpoint()
            }
        }
    }

    deinit {
        movementTimer?.invalidate()
        resetTimer?.invalidate()
        reconnectWorkItem?.cancel()
        browser?.cancel()
        wifiConnection?.cancel()
    }

    private func bindOnDeviceEngine() {
        onDeviceEngine.$transportMode
            .receive(on: DispatchQueue.main)
            .sink { [weak self] mode in
                guard let self = self else { return }
                self.isOnDeviceReady = mode.isReady
                self.onDeviceStatusText = mode.shortStatusLabel
                self.onDeviceDiagnosticText = mode.technicalDescription
            }
            .store(in: &cancellables)

        onDeviceEngine.$pairingInfo
            .receive(on: DispatchQueue.main)
            .sink { [weak self] info in
                self?.pairingInfo = info
            }
            .store(in: &cancellables)

        onDeviceEngine.$lastEngineNote
            .receive(on: DispatchQueue.main)
            .sink { [weak self] note in
                self?.onDeviceNote = note
            }
            .store(in: &cancellables)
    }

    // MARK: - Dual Mode Switching

    func setTransportMode(_ newMode: ConnectionTransportMode) {
        guard transportMode != newMode else { return }
        transportMode = newMode
        UserDefaults.standard.set(newMode.rawValue, forKey: transportModeKey)

        switch newMode {
        case .wifiBridge:
            showVPNDisconnectBanner = false
            startWifiDiscovery()
            if wifiUseManualIP && !wifiManualIP.isEmpty {
                connectToWifiEndpoint()
            } else if discoveredEndpoint != nil {
                connectToWifiEndpoint()
            }

        case .cellular5G:
            stopWifiNetworking()
            onDeviceEngine.refreshEngine()
        }
    }

    // MARK: - On-Device 5G Pairing Controls (3-Way Input)

    func importPairingFromTextAsync(_ text: String, completion: @escaping (Result<PairingRecordInfo, Error>) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            do {
                let record = try self.onDeviceEngine.importPairingFromText(text)
                DispatchQueue.main.async {
                    completion(.success(record))
                }
            } catch {
                DispatchQueue.main.async {
                    completion(.failure(error))
                }
            }
        }
    }

    func importPairingFileAsync(from url: URL, completion: @escaping (Result<PairingRecordInfo, Error>) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            do {
                let record = try self.onDeviceEngine.importPairingFile(from: url)
                DispatchQueue.main.async {
                    completion(.success(record))
                }
            } catch {
                DispatchQueue.main.async {
                    completion(.failure(error))
                }
            }
        }
    }

    func autoScanDocumentsPairing(onAutoImported: ((PairingRecordInfo) -> Void)? = nil) {
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self = self else { return }
            if let imported = self.onDeviceEngine.autoImportFromDocumentsFolderIfPresent() {
                DispatchQueue.main.async {
                    onAutoImported?(imported)
                }
            }
        }
    }

    func removePairingFile() {
        onDeviceEngine.removePairingFile()
    }

    func refreshOnDeviceEngine() {
        onDeviceEngine.refreshEngine()
    }

    func dismissVPNDisconnectBanner() {
        showVPNDisconnectBanner = false
    }

    // MARK: - Wi-Fi Bridge Bonjour & Manual LAN IP

    func startWifiDiscovery() {
        browser?.cancel()
        browser = nil

        let params = NWParameters.tcp
        params.includePeerToPeer = true
        let descriptor = NWBrowser.Descriptor.bonjour(type: bonjourType, domain: bonjourDomain)
        let newBrowser = NWBrowser(for: descriptor, using: params)

        newBrowser.stateUpdateHandler = { [weak self] state in
            DispatchQueue.main.async {
                guard let self = self else { return }
                switch state {
                case .failed(let error):
                    self.wifiLastError = error.localizedDescription
                    if !self.isWifiConnected && !self.wifiUseManualIP {
                        self.wifiConnectionStatusText = "Wi-Fi • تعذر البحث التلقائي"
                    }
                case .ready:
                    if !self.isWifiConnected && !self.wifiUseManualIP {
                        self.wifiConnectionStatusText = "Wi-Fi • جاري البحث عن الجسر..."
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
                    serviceName = "R6X9-Bridge"
                }

                DispatchQueue.main.async {
                    let changed = self.discoveredEndpoint != first.endpoint
                    self.discoveredEndpoint = first.endpoint
                    self.discoveredBridgeName = serviceName

                    if self.transportMode == .wifiBridge && !self.wifiUseManualIP && (!self.isWifiConnected || changed) {
                        self.connectToWifiEndpoint()
                    }
                }
            } else {
                DispatchQueue.main.async {
                    self.discoveredEndpoint = nil
                    self.discoveredBridgeName = nil
                    if self.transportMode == .wifiBridge && !self.wifiUseManualIP && !self.isWifiConnected {
                        if !self.wifiManualIP.isEmpty {
                            self.connectToWifiEndpoint()
                        } else {
                            self.wifiConnectionStatusText = "Wi-Fi • جاري البحث عن الجسر..."
                        }
                    }
                }
            }
        }

        browser = newBrowser
        newBrowser.start(queue: networkQueue)
    }

    func saveWifiManualIP(_ ip: String) {
        let cleaned = ip.trimmingCharacters(in: .whitespacesAndNewlines)
        wifiManualIP = cleaned
        UserDefaults.standard.set(cleaned, forKey: wifiManualIPKey)

        if !cleaned.isEmpty {
            wifiUseManualIP = true
            UserDefaults.standard.set(true, forKey: wifiUseManualIPKey)
            if transportMode == .wifiBridge {
                connectToWifiEndpoint()
            }
        } else {
            enableWifiAutoDiscovery()
        }
    }

    func enableWifiAutoDiscovery() {
        wifiUseManualIP = false
        UserDefaults.standard.set(false, forKey: wifiUseManualIPKey)
        wifiConnection?.cancel()
        wifiConnection = nil
        isWifiConnected = false

        if transportMode == .wifiBridge {
            if discoveredEndpoint != nil {
                connectToWifiEndpoint()
            } else {
                wifiConnectionStatusText = "Wi-Fi • جاري البحث عن الجسر..."
                startWifiDiscovery()
            }
        }
    }

    func reconnectWifi() {
        reconnectWorkItem?.cancel()
        if !wifiUseManualIP && discoveredEndpoint == nil {
            startWifiDiscovery()
        }
        connectToWifiEndpoint()
    }

    private func stopWifiNetworking() {
        reconnectWorkItem?.cancel()
        browser?.cancel()
        browser = nil
        wifiConnection?.stateUpdateHandler = nil
        wifiConnection?.cancel()
        wifiConnection = nil
        isWifiConnected = false
    }

    private func resolveWifiEndpoint() -> (endpoint: NWEndpoint, label: String)? {
        if wifiUseManualIP, !wifiManualIP.isEmpty, let port = NWEndpoint.Port(rawValue: wifiBridgePort) {
            return (.hostPort(host: NWEndpoint.Host(wifiManualIP), port: port), wifiManualIP)
        }
        if let discovered = discoveredEndpoint {
            return (discovered, discoveredBridgeName ?? "تلقائي")
        }
        if !wifiManualIP.isEmpty, let port = NWEndpoint.Port(rawValue: wifiBridgePort) {
            return (.hostPort(host: NWEndpoint.Host(wifiManualIP), port: port), wifiManualIP)
        }
        return nil
    }

    private func connectToWifiEndpoint() {
        reconnectWorkItem?.cancel()
        wifiConnection?.stateUpdateHandler = nil
        wifiConnection?.cancel()
        wifiConnection = nil

        guard let target = resolveWifiEndpoint() else {
            DispatchQueue.main.async {
                self.isWifiConnected = false
                self.wifiConnectionStatusText = "Wi-Fi • بانتظار الجسر أو IP"
            }
            return
        }

        let usingManual = wifiUseManualIP || discoveredEndpoint == nil
        let targetLabel = target.label

        DispatchQueue.main.async {
            self.wifiConnectionStatusText = "Wi-Fi • جاري الاتصال..."
        }

        let tcpOptions = NWProtocolTCP.Options()
        tcpOptions.enableKeepalive = true
        tcpOptions.keepaliveIdle = 10
        tcpOptions.connectionTimeout = 6
        let params = NWParameters(tls: nil, tcp: tcpOptions)

        let conn = NWConnection(to: target.endpoint, using: params)
        wifiConnection = conn

        conn.stateUpdateHandler = { [weak self, weak conn] state in
            guard let self = self, let active = conn else { return }
            DispatchQueue.main.async {
                guard self.wifiConnection === active else { return }
                switch state {
                case .ready:
                    self.isWifiConnected = true
                    self.wifiLastError = nil
                    self.wifiConnectionStatusText = usingManual ? "Wi-Fi متصل: \(targetLabel)" : "Wi-Fi • متصل تلقائياً"
                    self.flushPendingWifiCommand()
                    self.startWifiReceiveLoop(on: active)

                case .waiting(let error):
                    self.isWifiConnected = false
                    self.wifiLastError = error.localizedDescription
                    self.wifiConnectionStatusText = "Wi-Fi • بانتظار الجسر..."

                case .failed(let error):
                    self.isWifiConnected = false
                    self.wifiLastError = error.localizedDescription
                    self.wifiConnectionStatusText = "Wi-Fi • انقطع الاتصال"
                    self.scheduleWifiReconnect()

                case .cancelled:
                    self.isWifiConnected = false

                default:
                    break
                }
            }
        }

        conn.start(queue: networkQueue)
    }

    private func startWifiReceiveLoop(on activeConnection: NWConnection) {
        activeConnection.receive(minimumIncompleteLength: 1, maximumLength: 1024) { [weak self, weak activeConnection] _, _, isComplete, error in
            guard let self = self, let conn = activeConnection else { return }
            if isComplete || error != nil {
                DispatchQueue.main.async {
                    guard self.wifiConnection === conn else { return }
                    self.isWifiConnected = false
                    self.wifiConnectionStatusText = "Wi-Fi • انقطع الاتصال"
                    self.scheduleWifiReconnect()
                }
                return
            }
            self.startWifiReceiveLoop(on: conn)
        }
    }

    private func scheduleWifiReconnect() {
        guard transportMode == .wifiBridge else { return }
        reconnectWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            if self.transportMode == .wifiBridge && !self.isWifiConnected {
                self.connectToWifiEndpoint()
            }
        }
        reconnectWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: item)
    }

    private func sendWifiRawCommand(_ command: String) {
        guard let activeConn = wifiConnection, isWifiConnected else {
            pendingWifiCommand = command
            if wifiConnection == nil {
                connectToWifiEndpoint()
            }
            return
        }

        let data = Data(command.utf8)
        activeConn.send(content: data, completion: .contentProcessed { [weak self] error in
            guard let self = self, let error = error else { return }
            DispatchQueue.main.async {
                self.wifiLastError = error.localizedDescription
                self.isWifiConnected = false
                self.pendingWifiCommand = command
                self.wifiConnectionStatusText = "Wi-Fi • إعادة الاتصال..."
                self.scheduleWifiReconnect()
            }
        })
    }

    private func flushPendingWifiCommand() {
        guard let cmd = pendingWifiCommand else { return }
        pendingWifiCommand = nil
        sendWifiRawCommand(cmd)
    }

    // MARK: - Unified Dispatch (Wi-Fi Bridge vs Cellular 5G)

    private func dispatchSimulatedCoordinate(_ coordinate: CLLocationCoordinate2D, triggerVPNReminder: Bool) {
        switch transportMode {
        case .wifiBridge:
            let lat = String(format: "%.6f", locale: posixLocale, coordinate.latitude)
            let lon = String(format: "%.6f", locale: posixLocale, coordinate.longitude)
            sendWifiRawCommand("SET|\(lat)|\(lon)\n")

        case .cellular5G:
            onDeviceEngine.applySimulatedLocation(coordinate) { [weak self] in
                guard let self = self, triggerVPNReminder, self.isSpoofing else { return }
                self.showVPNDisconnectBanner = true
            }
        }
    }

    private func dispatchClearSimulation() {
        switch transportMode {
        case .wifiBridge:
            sendWifiRawCommand("CLEAR|0|0\n")
        case .cellular5G:
            onDeviceEngine.clearSimulatedLocation()
        }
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
        // Keep last known real coordinate on transient CoreLocation errors.
    }

    // MARK: - Target & Mode Controls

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
                dispatchSimulatedCoordinate(coordinate, triggerVPNReminder: true)
            case .route:
                beginRouteSimulation(from: spoofedCoordinate ?? realCoordinate ?? coordinate, to: coordinate)
            case .joystick:
                spoofedCoordinate = coordinate
                dispatchSimulatedCoordinate(coordinate, triggerVPNReminder: false)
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
            dispatchSimulatedCoordinate(current, triggerVPNReminder: true)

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
            dispatchSimulatedCoordinate(current, triggerVPNReminder: false)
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
            dispatchSimulatedCoordinate(targetCoordinate, triggerVPNReminder: true)

        case .route:
            let start = spoofedCoordinate ?? realCoordinate ?? targetCoordinate
            beginRouteSimulation(from: start, to: targetCoordinate)

        case .joystick:
            routeStartCoordinate = nil
            routeProgress = 0.0
            let anchor = spoofedCoordinate ?? targetCoordinate
            spoofedCoordinate = anchor
            targetCoordinate = anchor
            dispatchSimulatedCoordinate(anchor, triggerVPNReminder: true)
            startJoystickTimer()
        }
    }

    func stopSpoofing() {
        movementTimer?.invalidate()
        movementTimer = nil
        isSpoofing = false
        showVPNDisconnectBanner = false
        routeCompleted = false
        routeProgress = 0.0
        routeStartCoordinate = nil
        joystickVector = .zero
        spoofedCoordinate = nil
        dispatchClearSimulation()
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

        dispatchSimulatedCoordinate(start, triggerVPNReminder: true)

        if totalRouteDistanceMeters < 1.0 {
            spoofedCoordinate = destination
            routeProgress = 1.0
            routeCompleted = true
            dispatchSimulatedCoordinate(destination, triggerVPNReminder: true)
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
            dispatchSimulatedCoordinate(destination, triggerVPNReminder: true)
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
        dispatchSimulatedCoordinate(nextCoord, triggerVPNReminder: false)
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
        dispatchSimulatedCoordinate(nextCoord, triggerVPNReminder: false)
    }

    // MARK: - Persistence (Transport, Manual LAN IP, Favorites, Recents)

    private func loadPersistedState() {
        if let rawMode = UserDefaults.standard.string(forKey: transportModeKey),
           let savedMode = ConnectionTransportMode(rawValue: rawMode) {
            transportMode = savedMode
        }

        wifiManualIP = UserDefaults.standard.string(forKey: wifiManualIPKey) ?? ""
        wifiUseManualIP = UserDefaults.standard.bool(forKey: wifiUseManualIPKey)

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
