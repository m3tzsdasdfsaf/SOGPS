import Combine
import CoreLocation
import Foundation
import os

// MARK: - Virtual Accessory Session

/// Encapsulates a single active iAP2/NMEA accessory streaming session, including
/// steady-state telemetry emission and fast-burst Kalman filter reset acceleration.
public final class K7AccessoryLocationSession: @unchecked Sendable {
    public let sessionID = UUID()

    private let lock = NSLock()
    private let streamQueue = DispatchQueue(label: "com.k7location.accessory.stream", qos: .userInitiated)
    private let link: K7IAP2Link
    private let synthesizer: K7TelemetrySynthesizer
    private let logger = Logger(subsystem: K7Constants.appBundleIdentifier, category: "K7AccessorySession")

    private var streamTimer: DispatchSourceTimer?
    private var nudgeTimer: DispatchSourceTimer?

    /// Flag indicating a fresh coordinate jump requiring Kalman filter convergence reset.
    private var _pendingKalmanReset: Bool = false
    private var fastBurstRemaining: Int = 0

    private var targetCoordinate: K7Coordinate
    private var targetSpeedMPS: Double = 0.0
    private var targetHeadingDegrees: Double = 0.0
    private var isActive: Bool = false

    public var onSentencesEmitted: (@Sendable ([String], K7TelemetrySample, Bool) -> Void)?

    public var pendingKalmanReset: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _pendingKalmanReset
    }

    public init(
        initialCoordinate: K7Coordinate,
        link: K7IAP2Link,
        synthesizer: K7TelemetrySynthesizer = K7TelemetrySynthesizer()
    ) {
        self.targetCoordinate = initialCoordinate
        self.link = link
        self.synthesizer = synthesizer
    }

    public func start() async throws {
        synthesizer.resetPhase()
        try await link.connectAndAuthenticate()

        lock.lock()
        isActive = true
        _pendingKalmanReset = true
        lock.unlock()

        startSteadyStreamTimer()
        triggerFastBurst()
        logger.info("K7AccessoryLocationSession started (\(self.sessionID.uuidString, privacy: .public)).")
    }

    public func updateTarget(
        _ coordinate: K7Coordinate,
        speedMetersPerSecond: Double,
        headingDegrees: Double,
        triggerBurst: Bool
    ) {
        lock.lock()
        let previous = targetCoordinate
        targetCoordinate = coordinate
        targetSpeedMPS = speedMetersPerSecond
        targetHeadingDegrees = headingDegrees
        let jumpedFar = previous.distance(to: coordinate) > 25.0
        lock.unlock()

        if triggerBurst || jumpedFar {
            triggerFastBurst()
        }
    }

    /// Rapidly pushes a burst of micro-nudged NMEA frames (14 frames at 75ms cadence)
    /// to overcome iOS `locationd` Kalman smoothing when starting or jumping pins.
    public func triggerFastBurst() {
        lock.lock()
        guard isActive else {
            lock.unlock()
            return
        }
        _pendingKalmanReset = true
        fastBurstRemaining = 14
        lock.unlock()

        streamQueue.async { [weak self] in
            self?.scheduleNudgeTimer()
        }
    }

    /// Called by `AccessoryLocationManager` once `CLLocationManager` confirms `locationd`
    /// has adopted the simulated coordinate within convergence tolerance.
    public func markConverged() {
        lock.lock()
        _pendingKalmanReset = false
        fastBurstRemaining = 0
        lock.unlock()

        streamQueue.async { [weak self] in
            self?.nudgeTimer?.cancel()
            self?.nudgeTimer = nil
        }
    }

    public func stop() {
        lock.lock()
        isActive = false
        _pendingKalmanReset = false
        fastBurstRemaining = 0
        lock.unlock()

        streamQueue.async { [weak self] in
            self?.streamTimer?.cancel()
            self?.streamTimer = nil
            self?.nudgeTimer?.cancel()
            self?.nudgeTimer = nil
        }
        link.disconnect()
        logger.info("K7AccessoryLocationSession stopped.")
    }

    // MARK: - Timers & Frame Dispatch

    private func startSteadyStreamTimer() {
        streamQueue.async { [weak self] in
            guard let self else { return }
            self.streamTimer?.cancel()
            let timer = DispatchSource.makeTimerSource(queue: self.streamQueue)
            timer.schedule(deadline: .now(), repeating: .milliseconds(1_000), leeway: .milliseconds(25))
            timer.setEventHandler { [weak self] in
                self?.emitFrame(isBurst: false)
            }
            self.streamTimer = timer
            timer.resume()
        }
    }

    private func scheduleNudgeTimer() {
        nudgeTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: streamQueue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(75), leeway: .milliseconds(10))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let remaining = self.fastBurstRemaining
            let active = self.isActive
            if remaining > 0 {
                self.fastBurstRemaining -= 1
            }
            self.lock.unlock()

            guard active, remaining > 0 else {
                self.nudgeTimer?.cancel()
                self.nudgeTimer = nil
                return
            }
            self.emitFrame(isBurst: true)
        }
        nudgeTimer = timer
        timer.resume()
    }

    private func emitFrame(isBurst: Bool) {
        lock.lock()
        guard isActive else {
            lock.unlock()
            return
        }
        let coord = targetCoordinate
        let speed = targetSpeedMPS
        let heading = targetHeadingDegrees
        let kalmanReset = _pendingKalmanReset || isBurst
        lock.unlock()

        let sample = synthesizer.synthesize(
            target: coord,
            speedMetersPerSecond: speed,
            headingDegrees: heading,
            applyKalmanNudge: kalmanReset
        )
        let sentences = K7NMEAGenerator.generateSentenceBlock(from: sample)
        let payload = Data((sentences.joined(separator: "\r\n") + "\r\n").utf8)

        do {
            try link.sendNMEAPayload(payload)
            onSentencesEmitted?(sentences, sample, isBurst)
        } catch {
            logger.error("Failed to transmit NMEA frame: \(error.localizedDescription)")
        }
    }
}

// MARK: - AccessoryLocationManager

/// Engine A coordinator managing `K7AccessoryLocationSession`, `CarKitAccessoryServer`,
/// and internal `CLLocationManager` convergence verification (`isProducedByAccessory`).
@MainActor
public final class AccessoryLocationManager: NSObject, ObservableObject, K7LocationEngineProtocol {
    public let engineType: K7EngineType = .virtualAccessory

    @Published public private(set) var status: K7EngineStatus = .idle
    @Published public private(set) var statusDetail: String = "Virtual iAP2/NMEA Standby"
    @Published public private(set) var linkState: K7IAP2LinkState = .disconnected
    @Published public private(set) var latestNMEASentences: [String] = []
    @Published public private(set) var latestTelemetry: K7TelemetrySample?
    @Published public private(set) var framesSent: UInt64 = 0
    @Published public private(set) var isFastBursting: Bool = false

    // System convergence telemetry from CoreLocation
    @Published public private(set) var systemReportedLocation: CLLocation?
    @Published public private(set) var isProducedByAccessory: Bool = false
    @Published public private(set) var isAdoptedByLocationd: Bool = false
    @Published public private(set) var convergenceDistanceMeters: Double?

    // CarKit Bonjour server state
    @Published public private(set) var carKitServerRunning: Bool = false
    @Published public private(set) var carKitPort: UInt16 = 0
    @Published public private(set) var carKitClients: Int = 0

    public var isSimulating: Bool {
        status == .active
    }

    public var transportBackendName: String {
        bridge.backendName
    }

    private let bridge: K7CoreAccessoriesBridge
    private let link: K7IAP2Link
    private let carKitServer: CarKitAccessoryServer
    private let clManager = CLLocationManager()
    private var activeSession: K7AccessoryLocationSession?
    private var currentTarget: K7Coordinate?

    public override init() {
        let bridge = K7CoreAccessoriesBridge()
        let carKit = CarKitAccessoryServer()
        bridge.mirrorSink = { data in
            carKit.broadcastFrame(data)
        }
        self.bridge = bridge
        self.carKitServer = carKit
        self.link = K7IAP2Link(bridge: bridge)
        super.init()

        configureLocationMonitor()
        configureCallbacks()
    }

    public func requestLocationAuthorization() {
        clManager.requestAlwaysAuthorization()
    }

    public func startSimulation(at coordinate: K7Coordinate) async throws {
        status = .connecting
        statusDetail = "Initializing Virtual iAP2 Accessory..."
        currentTarget = coordinate
        isAdoptedByLocationd = false

        carKitServer.start()
        startLocationMonitoring()

        let session = K7AccessoryLocationSession(initialCoordinate: coordinate, link: link)
        session.onSentencesEmitted = { [weak self] sentences, sample, isBurst in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.latestNMEASentences = sentences
                self.latestTelemetry = sample
                self.framesSent = self.link.framesTransmitted
                self.isFastBursting = isBurst
            }
        }

        do {
            try await session.start()
            activeSession = session
            status = .active
            statusDetail = "Streaming NMEA-0183 (\(bridge.backendName))"
        } catch {
            status = .error
            statusDetail = "iAP2 Error: \(error.localizedDescription)"
            carKitServer.stop()
            throw error
        }
    }

    public func updateTarget(
        _ coordinate: K7Coordinate,
        speedMetersPerSecond: Double,
        headingDegrees: Double,
        fastSwitch: Bool
    ) {
        currentTarget = coordinate
        if fastSwitch {
            isAdoptedByLocationd = false
        }
        activeSession?.updateTarget(
            coordinate,
            speedMetersPerSecond: speedMetersPerSecond,
            headingDegrees: headingDegrees,
            triggerBurst: fastSwitch
        )
    }

    public func triggerFastBurst() {
        isFastBursting = true
        activeSession?.triggerFastBurst()
    }

    public func stopSimulation() async {
        activeSession?.stop()
        activeSession = nil
        carKitServer.stop()
        clManager.stopUpdatingLocation()
        status = .idle
        statusDetail = "Virtual iAP2/NMEA Standby"
        isFastBursting = false
        isAdoptedByLocationd = false
    }

    // MARK: - Private Setup

    private func configureLocationMonitor() {
        clManager.delegate = self
        clManager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        clManager.distanceFilter = kCLDistanceFilterNone
        clManager.pausesLocationUpdatesAutomatically = false
    }

    private func startLocationMonitoring() {
        let auth = clManager.authorizationStatus
        if auth == .notDetermined {
            clManager.requestAlwaysAuthorization()
        }
        if auth == .authorizedAlways {
            clManager.allowsBackgroundLocationUpdates = true
        }
        clManager.startUpdatingLocation()
    }

    private func configureCallbacks() {
        link.onStateChanged = { [weak self] newState in
            Task { @MainActor [weak self] in
                self?.linkState = newState
            }
        }

        carKitServer.onStatusChange = { [weak self] running, port, clients in
            Task { @MainActor [weak self] in
                self?.carKitServerRunning = running
                self?.carKitPort = port
                self?.carKitClients = clients
            }
        }
    }

    private func evaluateConvergence(with location: CLLocation) {
        systemReportedLocation = location
        isProducedByAccessory = location.sourceInformation?.isProducedByAccessory ?? false

        guard let target = currentTarget else { return }
        let targetCL = CLLocation(latitude: target.latitude, longitude: target.longitude)
        let errorMeters = location.distance(from: targetCL)
        convergenceDistanceMeters = errorMeters

        if errorMeters <= 20.0 {
            if !isAdoptedByLocationd {
                isAdoptedByLocationd = true
                activeSession?.markConverged()
                isFastBursting = false
            }
        } else if isSimulating && errorMeters > 100.0 && activeSession?.pendingKalmanReset == false {
            // Possible snapback detected — re-trigger Kalman burst to recapture locationd
            activeSession?.triggerFastBurst()
        }
    }
}

extension AccessoryLocationManager: CLLocationManagerDelegate {
    public nonisolated func locationManager(
        _ manager: CLLocationManager,
        didUpdateLocations locations: [CLLocation]
    ) {
        guard let latest = locations.last else { return }
        Task { @MainActor [weak self] in
            self?.evaluateConvergence(with: latest)
        }
    }

    public nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let auth = manager.authorizationStatus
        Task { @MainActor [weak self] in
            guard let self else { return }
            if auth == .authorizedAlways {
                self.clManager.allowsBackgroundLocationUpdates = true
            }
            if self.isSimulating {
                self.clManager.startUpdatingLocation()
            }
        }
    }
}
