import Combine
import CoreLocation
import Foundation
import MapKit
import SwiftUI

/// Central `@MainActor` application coordinator connecting UI state, smart coordinate
/// sources, Engine A (`AccessoryLocationManager`), Engine B (`DeviceLocationEngine`),
/// Engine C (`K7TunnelManager`), and silent background audio keep-alive.
@MainActor
public final class K7AppState: ObservableObject {
    @Published public var selectedEngine: K7EngineType = .onDevicePairing
    @Published public var selectedSourceMode: K7SourceMode = .staticPoint
    @Published public var targetCoordinate: K7Coordinate
    @Published public var activeCoordinate: K7Coordinate
    @Published public var isSimulating: Bool = false
    @Published public var statusBannerMessage: String?

    /// When enabled in Route mode, tapping the map appends waypoints directly to `K7RouteEngine`.
    @Published public var isWaypointDropMode: Bool = false

    // Engines & Services
    public let accessoryManager: AccessoryLocationManager
    public let deviceEngine: DeviceLocationEngine
    public let tunnelManager: K7TunnelManager
    public let backgroundAudio: K7BackgroundAudioKeeper

    // Smart Coordinate Sources
    public let routeEngine: K7RouteEngine
    public let randomMovement: K7RandomMovement
    public let scheduleManager: K7ScheduleManager

    private var cancellables = Set<AnyCancellable>()

    public init() {
        let initial = K7SharedDefaults.shared.lastCoordinate
        self.targetCoordinate = initial
        self.activeCoordinate = initial

        self.accessoryManager = AccessoryLocationManager()
        self.deviceEngine = DeviceLocationEngine()
        self.tunnelManager = K7TunnelManager()
        self.backgroundAudio = K7BackgroundAudioKeeper()

        self.routeEngine = K7RouteEngine()
        self.randomMovement = K7RandomMovement(anchor: initial)
        self.scheduleManager = K7ScheduleManager()

        bindCoordinateSources()
        forwardChildPublishers()
    }

    public var currentEngine: K7LocationEngineProtocol {
        switch selectedEngine {
        case .virtualAccessory:
            return accessoryManager
        case .onDevicePairing:
            return deviceEngine
        }
    }

    // MARK: - Pin Selection & Simulation Control

    public func selectCoordinate(_ coordinate: CLLocationCoordinate2D, triggerBurst: Bool = true) {
        let k7Coord = K7Coordinate(coordinate, altitude: targetCoordinate.altitude)

        if selectedSourceMode == .routePlayback && isWaypointDropMode {
            routeEngine.addWaypoint(k7Coord)
            if routeEngine.waypoints.count == 1 {
                targetCoordinate = k7Coord
                activeCoordinate = k7Coord
            }
            return
        }

        targetCoordinate = k7Coord
        activeCoordinate = k7Coord
        K7SharedDefaults.shared.lastCoordinate = k7Coord
        randomMovement.updateAnchor(k7Coord)

        if isSimulating {
            currentEngine.updateTarget(
                k7Coord,
                speedMetersPerSecond: 0.0,
                headingDegrees: 0.0,
                fastSwitch: triggerBurst
            )
        }
    }

    public func switchEngine(to newEngine: K7EngineType) async {
        guard newEngine != selectedEngine else { return }
        let wasSimulating = isSimulating
        if wasSimulating {
            await currentEngine.stopSimulation()
        }
        selectedEngine = newEngine
        if wasSimulating {
            await startSimulation()
        }
    }

    public func switchSourceMode(to newMode: K7SourceMode) {
        guard newMode != selectedSourceMode else { return }
        stopAllCoordinateSources()
        selectedSourceMode = newMode
        isWaypointDropMode = (newMode == .routePlayback && routeEngine.waypoints.count < 2)

        if isSimulating {
            startActiveCoordinateSource()
        }
    }

    public func toggleSimulation() async {
        if isSimulating {
            await stopSimulation()
        } else {
            await startSimulation()
        }
    }

    public func startSimulation() async {
        statusBannerMessage = nil
        backgroundAudio.start()

        // Engine B (iOS 17-26 RSD/DVT) requires K7Tunnel loopback (10.7.0.1 <-> 10.7.0.3) to be active.
        if selectedEngine == .onDevicePairing && tunnelManager.connectionState != .connected {
            await tunnelManager.startTunnel()
            for _ in 0..<20 {
                if tunnelManager.connectionState == .connected { break }
                try? await Task.sleep(nanoseconds: 150_000_000)
            }
        }

        do {
            try await currentEngine.startSimulation(at: activeCoordinate)
            isSimulating = true
            startActiveCoordinateSource()
        } catch {
            isSimulating = false
            backgroundAudio.stop()
            statusBannerMessage = error.localizedDescription
        }
    }

    public func stopSimulation() async {
        stopAllCoordinateSources()
        await currentEngine.stopSimulation()
        backgroundAudio.stop()
        isSimulating = false
    }

    // MARK: - Coordinate Source Lifecycle

    private func startActiveCoordinateSource() {
        stopAllCoordinateSources()
        switch selectedSourceMode {
        case .staticPoint:
            currentEngine.updateTarget(
                targetCoordinate,
                speedMetersPerSecond: 0.0,
                headingDegrees: 0.0,
                fastSwitch: true
            )
        case .routePlayback:
            if routeEngine.waypoints.count >= 2 {
                routeEngine.start()
            } else {
                statusBannerMessage = "Add at least 2 waypoints on the map to start route playback."
            }
        case .randomJitter:
            randomMovement.updateAnchor(targetCoordinate)
            randomMovement.start()
        case .scheduled:
            if !scheduleManager.rules.isEmpty {
                scheduleManager.start()
            } else {
                statusBannerMessage = "Add at least one schedule rule to enable scheduled switching."
            }
        }
    }

    private func stopAllCoordinateSources() {
        routeEngine.stop()
        randomMovement.stop()
        scheduleManager.stop()
    }

    private func bindCoordinateSources() {
        let handler: (K7CoordinateUpdate) -> Void = { [weak self] update in
            guard let self else { return }
            self.activeCoordinate = update.coordinate
            K7SharedDefaults.shared.lastCoordinate = update.coordinate
            if self.isSimulating {
                self.currentEngine.updateTarget(
                    update.coordinate,
                    speedMetersPerSecond: update.speedMetersPerSecond,
                    headingDegrees: update.headingDegrees,
                    fastSwitch: update.triggerFastSwitch
                )
            }
        }

        routeEngine.onCoordinateUpdate = handler
        randomMovement.onCoordinateUpdate = handler
        scheduleManager.onCoordinateUpdate = handler
    }

    private func forwardChildPublishers() {
        accessoryManager.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)

        deviceEngine.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)

        deviceEngine.pairing.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)

        tunnelManager.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)

        routeEngine.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)

        randomMovement.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)

        scheduleManager.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
    }
}
