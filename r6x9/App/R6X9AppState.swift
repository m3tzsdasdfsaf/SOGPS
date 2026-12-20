import Combine
import CoreLocation
import Foundation
import MapKit
import SwiftUI

/// Central `@MainActor` coordinator for `r6x9` connecting smart coordinate sources,
/// On-Device RemotePairing + RSD/DVT (`DeviceLocationEngine`), Virtual Accessory
/// (`AccessoryLocationManager`), `r6x9Tunnel`, and background audio keep-alive.
@MainActor
public final class R6X9AppState: ObservableObject {
    @Published public var selectedEngine: R6X9EngineType = .onDevicePairing
    @Published public var selectedSourceMode: R6X9SourceMode = .staticPoint
    @Published public var targetCoordinate: R6X9Coordinate
    @Published public var activeCoordinate: R6X9Coordinate
    @Published public var isSimulating: Bool = false
    @Published public var statusBannerMessage: String?
    @Published public var isWaypointDropMode: Bool = false

    public let accessoryManager: AccessoryLocationManager
    public let deviceEngine: DeviceLocationEngine
    public let tunnelManager: R6X9TunnelManager
    public let backgroundAudio: R6X9BackgroundAudioKeeper

    public let routeEngine: R6X9RouteEngine
    public let randomMovement: R6X9RandomMovement
    public let scheduleManager: R6X9ScheduleManager
    public let savedLocations: R6X9SavedLocationsStore

    private var cancellables = Set<AnyCancellable>()

    public init() {
        let initial = R6X9SharedDefaults.shared.lastCoordinate
        self.targetCoordinate = initial
        self.activeCoordinate = initial

        self.accessoryManager = AccessoryLocationManager()
        self.deviceEngine = DeviceLocationEngine()
        self.tunnelManager = R6X9TunnelManager()
        self.backgroundAudio = R6X9BackgroundAudioKeeper()

        self.routeEngine = R6X9RouteEngine()
        self.randomMovement = R6X9RandomMovement(anchor: initial)
        self.scheduleManager = R6X9ScheduleManager()
        self.savedLocations = R6X9SavedLocationsStore()

        bindCoordinateSources()
        forwardChildPublishers()

        R6X9DiscordLogger.shared.log(
            .app,
            "r6x9 launched | appID=\(R6X9Constants.resolvedAppBundleIdentifier) | tunnelExtID=\(R6X9Constants.resolvedTunnelBundleIdentifier)",
            urgent: true
        )
    }

    public var currentEngine: R6X9LocationEngineProtocol {
        switch selectedEngine {
        case .onDevicePairing:
            return deviceEngine
        case .virtualAccessory:
            return accessoryManager
        }
    }

    public func pairThisDevice() async {
        await deviceEngine.pairing.pairThisDevice(
            tunnelManager: tunnelManager,
            backgroundAudio: backgroundAudio
        )
    }

    public func selectCoordinate(_ coordinate: CLLocationCoordinate2D, triggerBurst: Bool = true) {
        let r6x9Coord = R6X9Coordinate(coordinate, altitude: targetCoordinate.altitude)

        if selectedSourceMode == .routePlayback && isWaypointDropMode {
            routeEngine.addWaypoint(r6x9Coord)
            if routeEngine.waypoints.count == 1 {
                targetCoordinate = r6x9Coord
                activeCoordinate = r6x9Coord
            }
            return
        }

        targetCoordinate = r6x9Coord
        activeCoordinate = r6x9Coord
        R6X9SharedDefaults.shared.lastCoordinate = r6x9Coord
        randomMovement.updateAnchor(r6x9Coord)

        if isSimulating {
            currentEngine.updateTarget(
                r6x9Coord,
                speedMetersPerSecond: 0.0,
                headingDegrees: 0.0,
                fastSwitch: triggerBurst
            )
        }
    }

    public func switchEngine(to newEngine: R6X9EngineType) async {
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

    public func switchSourceMode(to newMode: R6X9SourceMode) {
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

        if selectedEngine == .onDevicePairing {
            let tunnelReady = await tunnelManager.ensureConnected(timeoutSeconds: 4.0)
            guard tunnelReady else {
                isSimulating = false
                backgroundAudio.stop()
                statusBannerMessage = tunnelManager.lastError ?? R6X9DeviceInteropError.tunnelNotRunning.localizedDescription
                return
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
            R6X9DiscordLogger.shared.logError("startSimulation(\(selectedEngine.rawValue))", error.localizedDescription)
        }
    }

    public func stopSimulation() async {
        stopAllCoordinateSources()
        await currentEngine.stopSimulation()
        backgroundAudio.stop()
        isSimulating = false
    }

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
        let handler: (R6X9CoordinateUpdate) -> Void = { [weak self] update in
            guard let self else { return }
            self.activeCoordinate = update.coordinate
            R6X9SharedDefaults.shared.lastCoordinate = update.coordinate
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

        savedLocations.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
    }
}
