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
/// Uses Virtual MFi-v3 / iAP2 (`AccessoryLocationManager`) exclusively and automatically
/// manages `r6x9Tunnel` anti-snapback DNS/IP shielding in the background on Start/Stop.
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
    public let deviceEngine: DeviceLocationEngine
    public let tunnelManager: R6X9TunnelManager
    public let backgroundAudio: R6X9BackgroundAudioKeeper

    public let routeEngine: R6X9RouteEngine
    public let joystickDriver: R6X9JoystickDriver
    public let randomMovement: R6X9RandomMovement
    public let scheduleManager: R6X9ScheduleManager
    public let savedLocations: R6X9SavedLocationsStore
    public lazy var bluetoothManager: R6X9BluetoothManager = R6X9BluetoothManager()

    private var cancellables = Set<AnyCancellable>()

    public init() {
        let initial = R6X9SharedDefaults.shared.lastCoordinate
        self.targetCoordinate = initial
        self.activeCoordinate = initial

        let accMgr = AccessoryLocationManager()
        self.accessoryManager = accMgr
        self.deviceEngine = DeviceLocationEngine()
        self.tunnelManager = R6X9TunnelManager()
        self.backgroundAudio = R6X9BackgroundAudioKeeper()

        let defaults = UserDefaults.standard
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

        R6X9DiscordLogger.shared.log(
            .app,
            "r6x9 launched | engine=VirtualMFi | mfiReady=\(accMgr.isMFiReady)",
            urgent: true
        )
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

    public func pairThisDevice() async {
        await deviceEngine.pairing.pairThisDevice(
            tunnelManager: tunnelManager,
            backgroundAudio: backgroundAudio
        )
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

        pendingCoordinate = nil
        targetCoordinate = r6x9Coord
        activeCoordinate = r6x9Coord
        R6X9SharedDefaults.shared.lastCoordinate = r6x9Coord
        randomMovement.updateAnchor(r6x9Coord)
        joystickDriver.syncAnchor(r6x9Coord)

        if let dest = destinationCoordinate, !isSimulating {
            Task { [weak self] in
                await self?.routeEngine.configureTwoPointTrip(from: r6x9Coord, to: dest)
            }
        }

        if isSimulating {
            ensureTunnelInBackgroundIfNeeded()
            accessoryManager.updateTarget(
                r6x9Coord,
                speedMetersPerSecond: 0.0,
                headingDegrees: 0.0,
                fastSwitch: triggerBurst
            )
        }
    }

    public func confirmPendingCoordinate() {
        guard let pending = pendingCoordinate else { return }
        pendingCoordinate = nil
        targetCoordinate = pending
        activeCoordinate = pending
        R6X9SharedDefaults.shared.lastCoordinate = pending
        randomMovement.updateAnchor(pending)
        joystickDriver.syncAnchor(pending)
        if isSimulating {
            ensureTunnelInBackgroundIfNeeded()
            accessoryManager.updateTarget(
                pending,
                speedMetersPerSecond: 0.0,
                headingDegrees: 0.0,
                fastSwitch: true
            )
        }
    }

    public func cancelPendingCoordinate() {
        pendingCoordinate = nil
    }

    public func applyManualCoordinate(latitude: Double, longitude: Double, altitude: Double) {
        let coord = R6X9Coordinate(latitude: latitude, longitude: longitude, altitude: altitude)
        pendingCoordinate = nil
        targetCoordinate = coord
        activeCoordinate = coord
        R6X9SharedDefaults.shared.lastCoordinate = coord
        randomMovement.updateAnchor(coord)
        joystickDriver.syncAnchor(coord)
        if isSimulating {
            ensureTunnelInBackgroundIfNeeded()
            accessoryManager.updateTarget(coord, speedMetersPerSecond: 0.0, headingDegrees: 0.0, fastSwitch: true)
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

    @discardableResult
    public func importGPX(from url: URL) -> Bool {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url),
              let parsed = R6X9GPXCodec.parse(data: data),
              let first = parsed.points.first,
              let last = parsed.points.last else {
            return false
        }
        pendingCoordinate = nil
        targetCoordinate = first
        activeCoordinate = first
        destinationCoordinate = last
        selectedSourceMode = .routePlayback
        routeEngine.loadExternalPath(parsed.points)
        if isSimulating {
            routeEngine.start()
        }
        return true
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

    // MARK: - One-Tap Start / Stop with Automatic Silent r6x9Tunnel Shield

    public func toggleSimulation() async {
        if isSimulating {
            await stopSimulation()
        } else {
            await startSimulation()
        }
    }

    public func startSimulation() async {
        guard !isPreparingSimulation else { return }
        statusBannerMessage = nil
        isPreparingSimulation = true
        defer { isPreparingSimulation = false }

        if let pending = pendingCoordinate {
            targetCoordinate = pending
            activeCoordinate = pending
            pendingCoordinate = nil
        }

        // 1. Automatically connect r6x9Tunnel silently before MFi starts so Apple Wi-Fi/Cell
        //    verification domains (gs-loc, gsp*.ls.apple.com) are blocked from the very first packet.
        if tunnelManager.connectionState != .connected {
            let tunnelReady = await tunnelManager.ensureConnected(timeoutSeconds: 4.5)
            if tunnelReady {
                try? await Task.sleep(nanoseconds: 280_000_000)
            }
        }

        // 2. Start the Virtual MFi-v3 / iAP2 external GPS session seamlessly
        do {
            try await accessoryManager.startSimulation(at: activeCoordinate)
            isSimulating = true
            startActiveCoordinateSource()
        } catch {
            isSimulating = false
            tunnelManager.stopTunnel()
            statusBannerMessage = error.localizedDescription
            R6X9DiscordLogger.shared.logError("startSimulation(VirtualMFi)", error.localizedDescription)
        }
    }

    public func stopSimulation() async {
        stopAllCoordinateSources()
        pendingCoordinate = nil
        await accessoryManager.stopSimulation()
        backgroundAudio.stop()
        tunnelManager.stopTunnel()
        isSimulating = false
    }

    private func ensureTunnelInBackgroundIfNeeded() {
        guard tunnelManager.connectionState != .connected else { return }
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
