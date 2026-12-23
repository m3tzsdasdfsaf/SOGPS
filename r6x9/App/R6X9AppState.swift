//
//  R6X9AppState.swift
//  r6x9
//

import Combine
import CoreLocation
import Foundation
import MapKit
import SwiftUI

/// Central `@MainActor` coordinator for `r6x9`.
///
/// Uses Virtual MFi-v3 / iAP2 (`AccessoryLocationManager`) exclusively, with zero
/// `.mobiledevicepairing` or RSD/DVT dependencies. Keeps `r6x9Tunnel` continuously alive
/// across coordinate changes so switching locations never drops the tunnel or resets iAP2.
@MainActor
public final class R6X9AppState: ObservableObject {
    private enum PrefKeys {
        static let steppedTransition = "r6x9.pref.steppedTransition"
        static let stepDistanceKm = "r6x9.pref.stepDistanceKm"
        static let microJitter = "r6x9.pref.microJitter"
    }

    public let selectedEngine: R6X9EngineType = .virtualAccessory
    @Published public var selectedSourceMode: R6X9SourceMode = .staticPoint
    @Published public var targetCoordinate: R6X9Coordinate
    @Published public var activeCoordinate: R6X9Coordinate
    @Published public var pendingCoordinate: R6X9Coordinate?
    @Published public var destinationCoordinate: R6X9Coordinate?
    @Published public var isPickingDestination: Bool = false
    @Published public var isSimulating: Bool = false
    @Published public var isPreparingSimulation: Bool = false
    @Published public var statusBannerMessage: String?
    @Published public var isWaypointDropMode: Bool = false

    @Published public var steppedTransitionEnabled: Bool {
        didSet {
            UserDefaults.standard.set(steppedTransitionEnabled, forKey: PrefKeys.steppedTransition)
            accessoryManager.steppedTransitionEnabled = steppedTransitionEnabled
        }
    }
    @Published public var stepDistanceKm: Double {
        didSet {
            UserDefaults.standard.set(stepDistanceKm, forKey: PrefKeys.stepDistanceKm)
            accessoryManager.stepDistanceKm = stepDistanceKm
        }
    }
    @Published public var microJitterEnabled: Bool {
        didSet {
            UserDefaults.standard.set(microJitterEnabled, forKey: PrefKeys.microJitter)
            accessoryManager.microJitterEnabled = microJitterEnabled
        }
    }

    public let accessoryManager: AccessoryLocationManager
    public let tunnelManager: R6X9TunnelManager
    public let backgroundAudio: R6X9BackgroundAudioKeeper

    public let routeEngine: R6X9RouteEngine
    public let joystickDriver: R6X9JoystickDriver
    public let randomMovement: R6X9RandomMovement
    public let scheduleManager: R6X9ScheduleManager
    public let savedLocations: R6X9SavedLocationsStore
    public lazy var bluetoothManager: R6X9BluetoothManager = R6X9BluetoothManager()

    private var pendingTunnelStopTask: Task<Void, Never>?
    private var cancellables = Set<AnyCancellable>()

    public init() {
        let initial = R6X9SharedDefaults.shared.lastCoordinate
        self.targetCoordinate = initial
        self.activeCoordinate = initial

        let accMgr = AccessoryLocationManager()
        self.accessoryManager = accMgr
        self.tunnelManager = R6X9TunnelManager()
        self.backgroundAudio = R6X9BackgroundAudioKeeper()

        let defaults = UserDefaults.standard
        // Purge any legacy engine-selection keys from older builds so On-Device Pairing can never be restored
        defaults.removeObject(forKey: "r6x9.pref.engine")
        defaults.removeObject(forKey: "r6x9.selectedEngine")
        defaults.removeObject(forKey: "selectedEngine")

        let stepped = defaults.object(forKey: PrefKeys.steppedTransition) == nil ? true : defaults.bool(forKey: PrefKeys.steppedTransition)
        let savedStepKm = defaults.double(forKey: PrefKeys.stepDistanceKm)
        let stepKm = savedStepKm >= 1.0 ? min(50.0, savedStepKm) : 5.0
        let jitter = defaults.bool(forKey: PrefKeys.microJitter)

        self.steppedTransitionEnabled = stepped
        self.stepDistanceKm = stepKm
        self.microJitterEnabled = jitter
        accMgr.steppedTransitionEnabled = stepped
        accMgr.stepDistanceKm = stepKm
        accMgr.microJitterEnabled = jitter

        self.routeEngine = R6X9RouteEngine()
        self.joystickDriver = R6X9JoystickDriver(initialCoordinate: initial)
        self.randomMovement = R6X9RandomMovement(anchor: initial)
        self.scheduleManager = R6X9ScheduleManager()
        self.savedLocations = R6X9SavedLocationsStore()

        bindCoordinateSources()
        forwardChildPublishers()
        observeAuthorizationRevocation()

        R6X9DiscordLogger.shared.log(
            .app,
            "r6x9 launched | engine=\(selectedEngine.rawValue) | mfiReady=\(accMgr.isMFiReady)",
            urgent: true
        )
    }

    private func observeAuthorizationRevocation() {
        NotificationCenter.default.publisher(for: R6X9SecurityVault.authorizationRevokedNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    await self.forceLockoutStop()
                }
            }
            .store(in: &cancellables)
    }

    public func forceLockoutStop() async {
        pendingTunnelStopTask?.cancel()
        pendingTunnelStopTask = nil
        stopAllCoordinateSources()
        pendingCoordinate = nil
        await accessoryManager.stopSimulation()
        backgroundAudio.stop()
        tunnelManager.stopTunnel()
        isSimulating = false
    }

    public var currentEngine: R6X9LocationEngineProtocol {
        accessoryManager
    }

    public var isConnectingOrPreparing: Bool {
        isPreparingSimulation || accessoryManager.status == .connecting
    }

    public var distanceFromRealLocationMeters: Double? {
        guard let real = accessoryManager.lastKnownRealLocation else { return nil }
        let inspect = pendingCoordinate ?? activeCoordinate
        return real.distance(to: inspect)
    }

    public func selectCoordinate(
        _ coordinate: CLLocationCoordinate2D,
        triggerBurst: Bool = true,
        deferIfSimulating: Bool = false
    ) {
        let r6x9Coord = R6X9Coordinate(coordinate, altitude: targetCoordinate.altitude)

        if isPickingDestination {
            setDestination(coordinate)
            return
        }

        if selectedSourceMode == .routePlayback && isWaypointDropMode {
            routeEngine.addWaypoint(r6x9Coord)
            if routeEngine.waypoints.count == 1 {
                targetCoordinate = r6x9Coord
                activeCoordinate = r6x9Coord
            }
            return
        }

        if isSimulating && deferIfSimulating && selectedSourceMode == .staticPoint {
            pendingCoordinate = r6x9Coord
            return
        }

        applyTargetSeamlessly(r6x9Coord, fastSwitch: triggerBurst)
    }

    public func confirmPendingCoordinate() {
        guard let pending = pendingCoordinate else { return }
        applyTargetSeamlessly(pending, fastSwitch: true)
    }

    public func cancelPendingCoordinate() {
        pendingCoordinate = nil
    }

    public func applyManualCoordinate(latitude: Double, longitude: Double, altitude: Double) {
        let coord = R6X9Coordinate(latitude: latitude, longitude: longitude, altitude: altitude)
        applyTargetSeamlessly(coord, fastSwitch: true)
    }

    /// Updates coordinates immediately inside the existing MFi session without stopping MFi or restarting `r6x9Tunnel`.
    private func applyTargetSeamlessly(_ coord: R6X9Coordinate, fastSwitch: Bool) {
        pendingCoordinate = nil
        targetCoordinate = coord
        activeCoordinate = coord
        R6X9SharedDefaults.shared.lastCoordinate = coord
        randomMovement.updateAnchor(coord)
        joystickDriver.syncAnchor(coord)

        if let dest = destinationCoordinate, !isSimulating {
            Task { [weak self] in
                await self?.routeEngine.configureTwoPointTrip(from: coord, to: dest)
            }
        }

        if isSimulating {
            pendingTunnelStopTask?.cancel()
            pendingTunnelStopTask = nil
            ensureTunnelInBackgroundIfNeeded()
            accessoryManager.updateTarget(
                coord,
                speedMetersPerSecond: 0.0,
                headingDegrees: 0.0,
                fastSwitch: fastSwitch
            )
        }
    }

    // MARK: - Two-Point Realistic Travel Controls (Point A -> Point B)

    public func beginPickingDestination() {
        pendingCoordinate = nil
        isPickingDestination = true
    }

    public func cancelPickingDestination() {
        isPickingDestination = false
    }

    public func setDestination(_ coordinate: CLLocationCoordinate2D) {
        let dest = R6X9Coordinate(coordinate, altitude: targetCoordinate.altitude)
        destinationCoordinate = dest
        isPickingDestination = false
        pendingCoordinate = nil
        selectedSourceMode = .routePlayback

        let start = activeCoordinate
        Task { [weak self] in
            guard let self else { return }
            await self.routeEngine.configureTwoPointTrip(from: start, to: dest)
            if self.isSimulating {
                self.routeEngine.start()
            }
        }
    }

    public func clearDestination() {
        isPickingDestination = false
        destinationCoordinate = nil
        routeEngine.clearWaypoints()
        if selectedSourceMode == .routePlayback {
            selectedSourceMode = .staticPoint
        }
    }

    public func selectVehicle(_ vehicle: R6X9VehicleType) {
        routeEngine.vehicleType = vehicle
        routeEngine.targetSpeedKmh = vehicle.defaultSpeedKmh
    }

    public func selectPathMode(_ mode: R6X9RoutePathMode) {
        guard routeEngine.pathMode != mode else { return }
        routeEngine.pathMode = mode
        if let dest = destinationCoordinate {
            let start = isSimulating ? activeCoordinate : targetCoordinate
            Task { [weak self] in
                await self?.routeEngine.configureTwoPointTrip(from: start, to: dest)
            }
        }
    }

    public func updateSpeedKmh(_ kmh: Double) {
        routeEngine.targetSpeedKmh = min(R6X9RouteEngine.maxSpeedKmh, max(R6X9RouteEngine.minSpeedKmh, kmh))
    }

    public func switchSourceMode(to newMode: R6X9SourceMode) {
        guard newMode != selectedSourceMode else { return }
        stopAllCoordinateSources()
        pendingCoordinate = nil
        selectedSourceMode = newMode
        isWaypointDropMode = (newMode == .routePlayback && destinationCoordinate == nil && routeEngine.waypoints.count < 2)

        if newMode == .joystick {
            joystickDriver.syncAnchor(activeCoordinate)
        }

        if isSimulating {
            startActiveCoordinateSource()
        }
    }

    // MARK: - One-Tap Start / Seamless Move / Stop (Tunnel Stays Warm Across Moves)

    public func toggleSimulation() async {
        if isSimulating {
            if pendingCoordinate != nil {
                // User picked a new pin while simulating — move seamlessly without stopping MFi or VPN!
                confirmPendingCoordinate()
                return
            }
            await stopSimulation()
        } else {
            await startSimulation()
        }
    }

    public func startSimulation() async {
        // Fail-Closed Gate: never open r6x9Tunnel or Virtual MFi GPS without verified server-signed authorization
        guard R6X9SecurityVault.verifyActiveSessionAuthorization() else {
            await forceLockoutStop()
            NotificationCenter.default.post(name: R6X9SecurityVault.authorizationRevokedNotification, object: nil)
            return
        }

        guard !isPreparingSimulation else { return }
        statusBannerMessage = nil
        pendingTunnelStopTask?.cancel()
        pendingTunnelStopTask = nil

        if let pending = pendingCoordinate {
            targetCoordinate = pending
            activeCoordinate = pending
            pendingCoordinate = nil
        }

        // If Virtual MFi is ALREADY running, update seamlessly in-place (never restart MFi or VPN).
        if isSimulating && accessoryManager.isSimulating {
            ensureTunnelInBackgroundIfNeeded()
            accessoryManager.updateTarget(
                activeCoordinate,
                speedMetersPerSecond: 0.0,
                headingDegrees: 0.0,
                fastSwitch: true
            )
            return
        }

        isPreparingSimulation = true
        defer { isPreparingSimulation = false }

        // 1. Only connect r6x9Tunnel if it is NOT already connected — never tear down/restart a live tunnel.
        if tunnelManager.connectionState != .connected {
            let tunnelReady = await tunnelManager.ensureConnected(timeoutSeconds: 4.5)
            if tunnelReady {
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
        }

        // 2. Start the Virtual MFi-v3 / iAP2 external GPS session exclusively
        R6X9DiscordLogger.shared.log(
            .app,
            "Start Simulation | engine=\(selectedEngine.rawValue) | mfiReady=\(accessoryManager.isMFiReady) | target=\(activeCoordinate.formattedString)",
            urgent: true
        )
        do {
            try await accessoryManager.startSimulation(at: activeCoordinate)
            isSimulating = true
            startActiveCoordinateSource()
        } catch {
            isSimulating = false
            statusBannerMessage = error.localizedDescription
            R6X9DiscordLogger.shared.logError("startSimulation(Virtual Accessory)", error.localizedDescription)
        }
    }

    public func stopSimulation() async {
        stopAllCoordinateSources()
        pendingCoordinate = nil
        await accessoryManager.stopSimulation()
        backgroundAudio.stop()
        isSimulating = false

        // Keep r6x9Tunnel warm for 20s in case the user is immediately moving to another coordinate;
        // if still idle after 20s, gracefully shut the tunnel down.
        pendingTunnelStopTask?.cancel()
        pendingTunnelStopTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 20_000_000_000)
            guard !Task.isCancelled, let self, !self.isSimulating else { return }
            self.tunnelManager.stopTunnel()
        }
    }

    private func ensureTunnelInBackgroundIfNeeded() {
        guard tunnelManager.connectionState != .connected && tunnelManager.connectionState != .connecting else { return }
        Task { [weak self] in
            _ = await self?.tunnelManager.ensureConnected(timeoutSeconds: 4.0)
        }
    }

    private func startActiveCoordinateSource() {
        stopAllCoordinateSources()
        switch selectedSourceMode {
        case .staticPoint:
            accessoryManager.updateTarget(
                targetCoordinate,
                speedMetersPerSecond: 0.0,
                headingDegrees: 0.0,
                fastSwitch: true
            )
        case .routePlayback:
            if routeEngine.activePath.count >= 2 || routeEngine.waypoints.count >= 2 {
                routeEngine.start()
            } else {
                accessoryManager.updateTarget(targetCoordinate, speedMetersPerSecond: 0.0, headingDegrees: 0.0, fastSwitch: true)
            }
        case .joystick:
            joystickDriver.syncAnchor(activeCoordinate)
            joystickDriver.start()
        case .randomJitter:
            randomMovement.updateAnchor(targetCoordinate)
            randomMovement.start()
        case .scheduled:
            if !scheduleManager.rules.isEmpty {
                scheduleManager.start()
            }
        }
    }

    private func stopAllCoordinateSources() {
        routeEngine.stop()
        joystickDriver.stop()
        randomMovement.stop()
        scheduleManager.stop()
    }

    private func bindCoordinateSources() {
        let handler: (R6X9CoordinateUpdate) -> Void = { [weak self] update in
            guard let self else { return }
            self.activeCoordinate = update.coordinate
            R6X9SharedDefaults.shared.lastCoordinate = update.coordinate
            if self.isSimulating {
                self.accessoryManager.updateTarget(
                    update.coordinate,
                    speedMetersPerSecond: update.speedMetersPerSecond,
                    headingDegrees: update.headingDegrees,
                    fastSwitch: update.triggerFastSwitch
                )
            }
        }

        routeEngine.onCoordinateUpdate = handler
        joystickDriver.onCoordinateUpdate = handler
        randomMovement.onCoordinateUpdate = handler
        scheduleManager.onCoordinateUpdate = handler
    }

    private func forwardChildPublishers() {
        accessoryManager.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)

        tunnelManager.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)

        routeEngine.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)

        joystickDriver.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)

        randomMovement.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)

        scheduleManager.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)

        savedLocations.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
    }
}
