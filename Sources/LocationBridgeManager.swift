import Foundation
import CoreLocation
import Combine
import CoreGraphics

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

    private let resetDistanceThresholdKm: Double = 15.0
    private let favoritesKey = "saved_favorites"
    private let recentSearchesKey = "recent_searches"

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

    // MARK: - Published On-Device Engine State

    @Published var isEngineReady: Bool = false
    @Published var engineStatusText: String = "جاري تجهيز المحرك..."
    @Published var engineDiagnosticText: String = ""
    @Published var engineNote: String = ""
    @Published var pairingInfo: PairingRecordInfo?

    // MARK: - Published Alert State

    @Published var showResetAlert: Bool = false
    @Published var resetCountdown: Int = 5

    // MARK: - Published Persistence State

    @Published var favorites: [SavedLocation] = []
    @Published var recentSearches: [SavedLocation] = []

    // MARK: - Private Properties

    private let locationManager = CLLocationManager()
    private let onDeviceEngine = OnDeviceLocationEngine()
    private let posixLocale = Locale(identifier: "en_US_POSIX")
    private var cancellables = Set<AnyCancellable>()

    private var movementTimer: Timer?
    private var resetTimer: Timer?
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
        bindOnDeviceEngine()
        configureLocationManager()
    }

    deinit {
        movementTimer?.invalidate()
        resetTimer?.invalidate()
    }

    private func bindOnDeviceEngine() {
        onDeviceEngine.$transportMode
            .receive(on: DispatchQueue.main)
            .sink { [weak self] mode in
                guard let self = self else { return }
                self.isEngineReady = mode.isReady
                self.engineStatusText = mode.shortStatusLabel
                self.engineDiagnosticText = mode.technicalDescription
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
                self?.engineNote = note
            }
            .store(in: &cancellables)
    }

    // MARK: - On-Device Pairing & Engine Actions

    func importPairingFile(from url: URL) throws {
        _ = try onDeviceEngine.importPairingFile(from: url)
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

    func removePairingFile() {
        onDeviceEngine.removePairingFile()
    }

    func refreshOnDeviceEngine() {
        onDeviceEngine.refreshEngine()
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
                onDeviceEngine.applySimulatedLocation(coordinate)
            case .route:
                beginRouteSimulation(from: spoofedCoordinate ?? realCoordinate ?? coordinate, to: coordinate)
            case .joystick:
                spoofedCoordinate = coordinate
                onDeviceEngine.applySimulatedLocation(coordinate)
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
            onDeviceEngine.applySimulatedLocation(current)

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
            onDeviceEngine.applySimulatedLocation(current)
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
            onDeviceEngine.applySimulatedLocation(targetCoordinate)

        case .route:
            let start = spoofedCoordinate ?? realCoordinate ?? targetCoordinate
            beginRouteSimulation(from: start, to: targetCoordinate)

        case .joystick:
            routeStartCoordinate = nil
            routeProgress = 0.0
            let anchor = spoofedCoordinate ?? targetCoordinate
            spoofedCoordinate = anchor
            targetCoordinate = anchor
            onDeviceEngine.applySimulatedLocation(anchor)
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
        onDeviceEngine.clearSimulatedLocation()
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

        onDeviceEngine.applySimulatedLocation(start)

        if totalRouteDistanceMeters < 1.0 {
            spoofedCoordinate = destination
            routeProgress = 1.0
            routeCompleted = true
            onDeviceEngine.applySimulatedLocation(destination)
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
            onDeviceEngine.applySimulatedLocation(destination)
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
        onDeviceEngine.applySimulatedLocation(nextCoord)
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
        onDeviceEngine.applySimulatedLocation(nextCoord)
    }

    // MARK: - Favorites & Recent Searches Persistence

    private func loadPersistedState() {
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
