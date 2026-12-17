import Foundation
import CoreLocation
import Network
import Combine
import CoreGraphics
import Darwin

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

enum LocationLockStep: Equatable {
    case awaitingTurnOff
    case countingDown(Int)
    case awaitingTurnOn
    case completed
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
    private let bridgePort: UInt16 = 8765

    static let lastBridgeIPKey = "last_bridge_ip"
    private let favoritesKey = "saved_favorites"
    private let recentSearchesKey = "recent_searches"

    // MARK: - Published Wi-Fi Auto-Connection State

    @Published var isConnected: Bool = false
    @Published var isScanningSubnet: Bool = false
    @Published var connectedBridgeIP: String = ""
    @Published var connectionStatusText: String = "جاري البحث تلقائياً..."
    @Published var statusToastMessage: String?

    // MARK: - Published Location & Mode State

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

    // MARK: - Published Guided Lock Flow State (Button 2)

    @Published var showLockOverlay: Bool = false
    @Published var lockStep: LocationLockStep = .awaitingTurnOff
    @Published var lockCountdownSeconds: Int = 10

    // MARK: - Published Persistence State

    @Published var favorites: [SavedLocation] = []
    @Published var recentSearches: [SavedLocation] = []

    // MARK: - Private Properties

    private let locationManager = CLLocationManager()
    private let directEngine = OnDeviceLocationEngine()
    private let networkQueue = DispatchQueue(label: "com.r6x9.gps.bridge.network", qos: .userInitiated)
    private let scanQueue = DispatchQueue(label: "com.r6x9.gps.bridge.scan", qos: .userInitiated)
    private let posixLocale = Locale(identifier: "en_US_POSIX")

    private var browser: NWBrowser?
    private var connection: NWConnection?
    private var discoveredEndpoint: NWEndpoint?
    private var pendingCommand: String?
    private var reconnectWorkItem: DispatchWorkItem?

    private var scanGeneration: Int = 0
    private var activeScanProbes: [NWConnection] = []

    private var movementTimer: Timer?
    private var lockCountdownTimer: Timer?
    private var locationPollTimer: Timer?
    private var hasUserSelectedTarget: Bool = false
    private var totalRouteDistanceMeters: Double = 0.0

    // MARK: - Computed Properties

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
        configureLocationManager()
    }

    deinit {
        movementTimer?.invalidate()
        lockCountdownTimer?.invalidate()
        locationPollTimer?.invalidate()
        reconnectWorkItem?.cancel()
        cancelSubnetScan()
        browser?.cancel()
        connection?.cancel()
    }

    // MARK: - Automatic Discovery Entrypoint (Called when entering main screen)

    func startAutoDiscoveryAndConnect() {
        startBonjourDiscovery()

        let savedIP = UserDefaults.standard.string(forKey: Self.lastBridgeIPKey) ?? ""
        if !savedIP.isEmpty {
            connectedBridgeIP = savedIP
            connectToHost(ip: savedIP) { [weak self] succeeded in
                if !succeeded {
                    self?.startParallelSubnetScan()
                }
            }
        } else {
            startParallelSubnetScan()
        }
    }

    func rescanWiFiBridge() {
        reconnectWorkItem?.cancel()
        cancelSubnetScan()
        connection?.stateUpdateHandler = nil
        connection?.cancel()
        connection = nil
        isConnected = false
        connectionStatusText = "جاري البحث تلقائياً..."
        startAutoDiscoveryAndConnect()
    }

    // MARK: - Bonjour Discovery (_r6x9._tcp)

    private func startBonjourDiscovery() {
        browser?.cancel()
        browser = nil

        let params = NWParameters.tcp
        params.includePeerToPeer = true
        let descriptor = NWBrowser.Descriptor.bonjour(type: bonjourType, domain: bonjourDomain)
        let newBrowser = NWBrowser(for: descriptor, using: params)

        newBrowser.browseResultsChangedHandler = { [weak self] results, _ in
            guard let self = self, let first = results.first else { return }
            DispatchQueue.main.async {
                let endpointChanged = self.discoveredEndpoint != first.endpoint
                self.discoveredEndpoint = first.endpoint
                if !self.isConnected || endpointChanged {
                    self.cancelSubnetScan()
                    self.connectToEndpoint(first.endpoint)
                }
            }
        }

        browser = newBrowser
        newBrowser.start(queue: networkQueue)
    }

    // MARK: - Fast Parallel /24 LAN Subnet Scan on en0 (Port 8765)

    private func startParallelSubnetScan() {
        guard !isConnected else { return }
        guard let wifiIP = currentWiFiIPv4Address() else {
            DispatchQueue.main.async {
                self.isScanningSubnet = false
                if !self.isConnected {
                    self.connectionStatusText = "جاري البحث تلقائياً..."
                }
            }
            return
        }

        let octets = wifiIP.split(separator: ".")
        guard octets.count == 4 else { return }
        let prefix = "\(octets[0]).\(octets[1]).\(octets[2])"
        let selfHost = Int(octets[3]) ?? -1

        cancelSubnetScan()
        scanGeneration += 1
        let currentGen = scanGeneration

        DispatchQueue.main.async {
            self.isScanningSubnet = true
            if !self.isConnected {
                self.connectionStatusText = "جاري البحث تلقائياً..."
            }
        }

        var candidates: [String] = []
        for host in 1...254 where host != selfHost {
            candidates.append("\(prefix).\(host)")
        }

        // Batch concurrent TCP probes (36 at a time, 0.45s timeout) so /24 scan finishes in ~3s safely
        let batchSize = 36
        scanNextBatch(candidates: candidates, startIndex: 0, batchSize: batchSize, generation: currentGen)
    }

    private func scanNextBatch(candidates: [String], startIndex: Int, batchSize: Int, generation: Int) {
        scanQueue.async { [weak self] in
            guard let self = self else { return }
            guard self.scanGeneration == generation, !self.isConnected else { return }

            if startIndex >= candidates.count {
                DispatchQueue.main.async {
                    if self.scanGeneration == generation {
                        self.isScanningSubnet = false
                        if !self.isConnected {
                            self.connectionStatusText = "جاري البحث تلقائياً..."
                            self.scheduleAutoRetry()
                        }
                    }
                }
                return
            }

            let endIndex = min(startIndex + batchSize, candidates.count)
            let slice = Array(candidates[startIndex..<endIndex])
            let group = DispatchGroup()
            var foundIP: String?
            let foundLock = NSLock()

            for ip in slice {
                guard let port = NWEndpoint.Port(rawValue: self.bridgePort) else { continue }
                group.enter()

                let tcpOptions = NWProtocolTCP.Options()
                tcpOptions.connectionTimeout = 1
                let params = NWParameters(tls: nil, tcp: tcpOptions)
                let probe = NWConnection(host: NWEndpoint.Host(ip), port: port, using: params)

                var completed = false
                let doneLock = NSLock()
                let finishProbe: (Bool) -> Void = { matched in
                    doneLock.lock()
                    if completed {
                        doneLock.unlock()
                        return
                    }
                    completed = true
                    doneLock.unlock()

                    probe.stateUpdateHandler = nil
                    probe.cancel()

                    if matched {
                        foundLock.lock()
                        if foundIP == nil {
                            foundIP = ip
                        }
                        foundLock.unlock()
                    }
                    group.leave()
                }

                probe.stateUpdateHandler = { state in
                    switch state {
                    case .ready:
                        finishProbe(true)
                    case .failed, .cancelled:
                        finishProbe(false)
                    default:
                        break
                    }
                }

                self.activeScanProbes.append(probe)
                probe.start(queue: self.scanQueue)

                self.scanQueue.asyncAfter(deadline: .now() + 0.45) {
                    finishProbe(false)
                }
            }

            group.notify(queue: self.scanQueue) { [weak self] in
                guard let self = self, self.scanGeneration == generation else { return }
                self.activeScanProbes.removeAll()

                if let matchedIP = foundIP {
                    DispatchQueue.main.async {
                        self.isScanningSubnet = false
                        self.persistBridgeIP(matchedIP)
                        self.connectToHost(ip: matchedIP, onResult: nil)
                    }
                } else {
                    self.scanNextBatch(
                        candidates: candidates,
                        startIndex: endIndex,
                        batchSize: batchSize,
                        generation: generation
                    )
                }
            }
        }
    }

    private func cancelSubnetScan() {
        scanGeneration += 1
        let probes = activeScanProbes
        activeScanProbes.removeAll()
        for probe in probes {
            probe.stateUpdateHandler = nil
            probe.cancel()
        }
        DispatchQueue.main.async {
            self.isScanningSubnet = false
        }
    }

    private func currentWiFiIPv4Address() -> String? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let firstAddr = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }

        var ptr: UnsafeMutablePointer<ifaddrs>? = firstAddr
        while let current = ptr {
            let interface = current.pointee
            if let sa = interface.ifa_addr,
               sa.pointee.sa_family == UInt8(AF_INET),
               let namePtr = interface.ifa_name {
                let name = String(cString: namePtr)
                if name == "en0" {
                    var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    let res = getnameinfo(
                        sa,
                        socklen_t(sa.pointee.sa_len),
                        &hostname,
                        socklen_t(hostname.count),
                        nil,
                        0,
                        NI_NUMERICHOST
                    )
                    if res == 0 {
                        let ip = String(cString: hostname)
                        if !ip.isEmpty && !ip.hasPrefix("127.") {
                            return ip
                        }
                    }
                }
            }
            ptr = interface.ifa_next
        }
        return nil
    }

    // MARK: - TCP Bridge Connection Management

    private func persistBridgeIP(_ ip: String) {
        let cleaned = ip.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        connectedBridgeIP = cleaned
        UserDefaults.standard.set(cleaned, forKey: Self.lastBridgeIPKey)
    }

    private func connectToHost(ip: String, onResult: ((Bool) -> Void)?) {
        guard let port = NWEndpoint.Port(rawValue: bridgePort) else {
            onResult?(false)
            return
        }
        let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(ip), port: port)
        connectToEndpoint(endpoint, explicitIP: ip, onResult: onResult)
    }

    private func connectToEndpoint(
        _ endpoint: NWEndpoint,
        explicitIP: String? = nil,
        onResult: ((Bool) -> Void)? = nil
    ) {
        reconnectWorkItem?.cancel()
        connection?.stateUpdateHandler = nil
        connection?.cancel()
        connection = nil

        let tcpOptions = NWProtocolTCP.Options()
        tcpOptions.enableKeepalive = true
        tcpOptions.keepaliveIdle = 10
        tcpOptions.connectionTimeout = 3
        let params = NWParameters(tls: nil, tcp: tcpOptions)

        let newConn = NWConnection(to: endpoint, using: params)
        connection = newConn

        var didReportResult = false
        let reportOnce: (Bool) -> Void = { ok in
            guard !didReportResult else { return }
            didReportResult = true
            onResult?(ok)
        }

        newConn.stateUpdateHandler = { [weak self, weak newConn] state in
            guard let self = self, let active = newConn else { return }
            DispatchQueue.main.async {
                guard self.connection === active else { return }
                switch state {
                case .ready:
                    self.isConnected = true
                    self.cancelSubnetScan()
                    if let ip = explicitIP ?? self.extractIPv4(from: active.currentPath?.remoteEndpoint) {
                        self.persistBridgeIP(ip)
                    }
                    self.connectionStatusText = "متصل عبر Wi-Fi"
                    self.flushPendingCommand()
                    self.startReceiveLoop(on: active)
                    reportOnce(true)

                case .waiting, .failed:
                    self.isConnected = false
                    self.connectionStatusText = "جاري البحث تلقائياً..."
                    if onResult != nil {
                        active.cancel()
                        self.connection = nil
                        reportOnce(false)
                    } else {
                        self.scheduleAutoRetry()
                    }

                case .cancelled:
                    self.isConnected = false
                    reportOnce(false)

                default:
                    break
                }
            }
        }

        newConn.start(queue: networkQueue)
    }

    private func extractIPv4(from endpoint: NWEndpoint?) -> String? {
        guard case .hostPort(let host, _) = endpoint else { return nil }
        if case .ipv4(let addr) = host {
            return addr.debugDescription.split(separator: "%").first.map(String.init)
        }
        return nil
    }

    private func startReceiveLoop(on activeConnection: NWConnection) {
        activeConnection.receive(minimumIncompleteLength: 1, maximumLength: 1024) { [weak self, weak activeConnection] _, _, isComplete, error in
            guard let self = self, let conn = activeConnection else { return }
            if isComplete || error != nil {
                DispatchQueue.main.async {
                    guard self.connection === conn else { return }
                    self.isConnected = false
                    self.connectionStatusText = "جاري البحث تلقائياً..."
                    self.scheduleAutoRetry()
                }
                return
            }
            self.startReceiveLoop(on: conn)
        }
    }

    private func scheduleAutoRetry() {
        reconnectWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self = self, !self.isConnected else { return }
            self.startAutoDiscoveryAndConnect()
        }
        reconnectWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0, execute: item)
    }

    private func sendBridgeCoordinate(_ coordinate: CLLocationCoordinate2D, onSent: (() -> Void)? = nil) {
        let lat = String(format: "%.6f", locale: posixLocale, coordinate.latitude)
        let lon = String(format: "%.6f", locale: posixLocale, coordinate.longitude)
        sendRawCommand("SET|\(lat)|\(lon)\n", onSent: onSent)
    }

    private func sendBridgeClear() {
        sendRawCommand("CLEAR|0|0\n", onSent: nil)
    }

    private func sendRawCommand(_ command: String, onSent: (() -> Void)?) {
        guard let activeConn = connection, isConnected else {
            pendingCommand = command
            if connection == nil && !isScanningSubnet {
                startAutoDiscoveryAndConnect()
            }
            return
        }

        let data = Data(command.utf8)
        activeConn.send(content: data, completion: .contentProcessed { [weak self] error in
            guard let self = self else { return }
            DispatchQueue.main.async {
                if error != nil {
                    self.isConnected = false
                    self.pendingCommand = command
                    self.connectionStatusText = "جاري البحث تلقائياً..."
                    self.scheduleAutoRetry()
                } else {
                    onSent?()
                }
            }
        })
    }

    private func flushPendingCommand() {
        guard let cmd = pendingCommand else { return }
        pendingCommand = nil
        sendRawCommand(cmd, onSent: nil)
    }

    // MARK: - Button 1: Change Location via Wi-Fi Bridge

    func applyLocationViaWiFi() {
        movementTimer?.invalidate()
        movementTimer = nil
        routeCompleted = false
        isSpoofing = true

        switch mode {
        case .pin:
            routeStartCoordinate = nil
            routeProgress = 0.0
            spoofedCoordinate = targetCoordinate
            sendBridgeCoordinate(targetCoordinate) { [weak self] in
                self?.showToast("تم تغيير الموقع عبر Wi-Fi بنجاح")
            }
            if !isConnected {
                showToast("جاري الاتصال التلقائي بالجسر لتطبيق الموقع...")
            }

        case .route:
            let start = spoofedCoordinate ?? realCoordinate ?? targetCoordinate
            beginRouteSimulation(from: start, to: targetCoordinate)
            showToast("تم بدء حركة المسار عبر Wi-Fi")

        case .joystick:
            routeStartCoordinate = nil
            routeProgress = 0.0
            let anchor = spoofedCoordinate ?? targetCoordinate
            spoofedCoordinate = anchor
            targetCoordinate = anchor
            sendBridgeCoordinate(anchor) { [weak self] in
                self?.showToast("تم تفعيل التحكم عبر Wi-Fi")
            }
            startJoystickTimer()
        }
    }

    // MARK: - Button 2: Lock Location (Turn Off & On Guided 10s Overlay)

    func beginLocationLockFlow() {
        movementTimer?.invalidate()
        movementTimer = nil
        routeCompleted = false
        isSpoofing = true
        spoofedCoordinate = targetCoordinate

        // Commit via direct CLSimulationManager if available (TrollStore/JB), otherwise via active Wi-Fi bridge
        if !directEngine.applySimulatedLocation(targetCoordinate) {
            sendBridgeCoordinate(targetCoordinate)
        }

        lockCountdownTimer?.invalidate()
        lockCountdownTimer = nil
        lockCountdownSeconds = 10
        lockStep = .awaitingTurnOff
        showLockOverlay = true
        startLocationServicesPolling()
    }

    func confirmLocationServicesTurnedOffManually() {
        guard showLockOverlay, lockStep == .awaitingTurnOff else { return }
        startTenSecondLockCountdown()
    }

    func confirmLocationServicesTurnedOnManually() {
        guard showLockOverlay, lockStep == .awaitingTurnOn else { return }
        completeLocationLockFlow()
    }

    func cancelLocationLockFlow() {
        lockCountdownTimer?.invalidate()
        lockCountdownTimer = nil
        locationPollTimer?.invalidate()
        locationPollTimer = nil
        showLockOverlay = false
    }

    func handleAppBecameActive() {
        if showLockOverlay {
            checkLocationServicesStateForLockFlow()
        }
    }

    private func startLocationServicesPolling() {
        locationPollTimer?.invalidate()
        locationPollTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.checkLocationServicesStateForLockFlow()
        }
        checkLocationServicesStateForLockFlow()
    }

    private func checkLocationServicesStateForLockFlow() {
        guard showLockOverlay else { return }
        let currentStatus = locationManager.authorizationStatus

        DispatchQueue.global(qos: .utility).async { [weak self] in
            let servicesEnabled = CLLocationManager.locationServicesEnabled()
            DispatchQueue.main.async {
                guard let self = self, self.showLockOverlay else { return }
                let isEffectivelyOff = !servicesEnabled || currentStatus == .denied || currentStatus == .restricted
                let isEffectivelyOn = servicesEnabled && (currentStatus == .authorizedWhenInUse || currentStatus == .authorizedAlways)

                switch self.lockStep {
                case .awaitingTurnOff:
                    if isEffectivelyOff {
                        self.startTenSecondLockCountdown()
                    }
                case .awaitingTurnOn:
                    if isEffectivelyOn {
                        self.completeLocationLockFlow()
                    }
                default:
                    break
                }
            }
        }
    }

    private func startTenSecondLockCountdown() {
        lockCountdownTimer?.invalidate()
        lockCountdownSeconds = 10
        lockStep = .countingDown(10)

        lockCountdownTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] timer in
            guard let self = self else {
                timer.invalidate()
                return
            }
            if self.lockCountdownSeconds > 1 {
                self.lockCountdownSeconds -= 1
                self.lockStep = .countingDown(self.lockCountdownSeconds)
            } else {
                timer.invalidate()
                self.lockCountdownTimer = nil
                self.lockCountdownSeconds = 0
                self.lockStep = .awaitingTurnOn
                self.checkLocationServicesStateForLockFlow()
            }
        }
    }

    private func completeLocationLockFlow() {
        lockCountdownTimer?.invalidate()
        lockCountdownTimer = nil
        locationPollTimer?.invalidate()
        locationPollTimer = nil
        lockStep = .completed

        // Re-commit once services are back on to guarantee lock persistence
        if !directEngine.applySimulatedLocation(targetCoordinate) {
            sendBridgeCoordinate(targetCoordinate)
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) { [weak self] in
            guard let self = self, self.lockStep == .completed else { return }
            self.showLockOverlay = false
        }
    }

    func stopSpoofing() {
        movementTimer?.invalidate()
        movementTimer = nil
        cancelLocationLockFlow()
        isSpoofing = false
        routeCompleted = false
        routeProgress = 0.0
        routeStartCoordinate = nil
        joystickVector = .zero
        spoofedCoordinate = nil
        directEngine.clearSimulatedLocation()
        sendBridgeClear()
        showToast("تم إيقاف التزييف والعودة للموقع الحقيقي")
    }

    func showToast(_ message: String) {
        statusToastMessage = message
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { [weak self] in
            if self?.statusToastMessage == message {
                self?.statusToastMessage = nil
            }
        }
    }

    // MARK: - Location Setup & Delegate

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

        if showLockOverlay {
            checkLocationServicesStateForLockFlow()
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
                sendBridgeCoordinate(coordinate)
            case .route:
                beginRouteSimulation(from: spoofedCoordinate ?? realCoordinate ?? coordinate, to: coordinate)
            case .joystick:
                spoofedCoordinate = coordinate
                sendBridgeCoordinate(coordinate)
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
            sendBridgeCoordinate(current)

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
            sendBridgeCoordinate(current)
            startJoystickTimer()
        }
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

        sendBridgeCoordinate(start)

        if totalRouteDistanceMeters < 1.0 {
            spoofedCoordinate = destination
            routeProgress = 1.0
            routeCompleted = true
            sendBridgeCoordinate(destination)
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
            sendBridgeCoordinate(destination)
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
        sendBridgeCoordinate(nextCoord)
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
        sendBridgeCoordinate(nextCoord)
    }

    // MARK: - Favorites & Recent Searches Persistence

    private func loadPersistedState() {
        connectedBridgeIP = UserDefaults.standard.string(forKey: Self.lastBridgeIPKey) ?? ""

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
