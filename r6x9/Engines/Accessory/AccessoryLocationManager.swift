//
//  AccessoryLocationManager.swift
//  r6x9
//

import Combine
import CoreLocation
import Foundation
import UIKit
import os

public enum R6X9AccessoryError: LocalizedError {
    case mfiCredentialsUnavailable(String)
    case authenticationFailed(String)
    case transportUnavailable(String)
    case authorizationRequired(String)

    public var errorDescription: String? {
        switch self {
        case .mfiCredentialsUnavailable(let detail):
            return "MFi-v3 credentials unavailable: \(detail)"
        case .authenticationFailed(let detail):
            return detail
        case .transportUnavailable(let detail):
            return detail
        case .authorizationRequired(let detail):
            return detail
        }
    }
}

public struct R6X9AccessorySessionSnapshot: Equatable, Sendable {
    public var isRunning: Bool = false
    public var linkReady: Bool = false
    public var identified: Bool = false
    public var authenticated: Bool = false
    public var activeSentences: [UInt16] = []
    public var packetsAcknowledged: UInt64 = 0
    public var lastError: String? = nil
}

/// Real bidirectional CoreAccessories (`ACCTransportClient`) + iAP2 + MFi-v3 + NMEA-0183 session.
///
/// Streams steady **4–5 Hz (`0.20s` / ~36–40 frames per 8s)** high-quality `$GPGGA`/`$GPRMC`
/// (`Fix=1`, `12–16 sats`, `HDOP 0.6–0.9`, live advancing UTC, dynamic course/speed).
/// Seamless in-session target updates never close the transport or `r6x9Tunnel`.
public final class R6X9RealAccessorySession: @unchecked Sendable {
    public let sessionID = UUID()

    private let queue = DispatchQueue(label: "com.r6x9.accessory.iap2.session", qos: .userInitiated)
    private let stateLock = NSLock()
    private let sleepCondition = NSCondition()
    private let logger = Logger(subsystem: R6X9Constants.appBundleIdentifier, category: "R6X9RealAccessory")

    /// Steady 5 Hz emission interval (`0.20s`, ~36–40 frames / 8s).
    private static let steadyIntervalSeconds: TimeInterval = 0.20

    private var target: R6X9AccessoryTarget
    private var microJitterEnabled: Bool
    private var coreLocationConfirmed: Bool = false
    private var fallbackRealLocation: R6X9Coordinate?

    private var cancelled: Bool = false
    private var wakeReconnectRequested: Bool = false
    private var fastBurstUntil: TimeInterval = 0
    private var lastEmittedUTCEpoch: TimeInterval = 0
    private var activeLink: R6X9RealIAP2Link?
    private var activeSocket: RLStreamSocket?
    private var activeTransport: RLVirtualAccessoryTransport?

    public var onSnapshot: (@Sendable (R6X9AccessorySessionSnapshot) -> Void)?
    public var onSentencesEmitted: (@Sendable ([String], Bool) -> Void)?
    public var onAuthenticated: (@Sendable () -> Void)?
    public var onLocationSubscribed: (@Sendable () -> Void)?
    public var onLocationStopped: (@Sendable () -> Void)?

    public init(initialTarget: R6X9AccessoryTarget, microJitterEnabled: Bool) {
        self.target = initialTarget
        self.microJitterEnabled = microJitterEnabled
    }

    private static var monotonicNow: TimeInterval {
        ProcessInfo.processInfo.systemUptime
    }

    private func nextMonotonicUTCDate() -> Date {
        let now = Date().timeIntervalSince1970
        let next = now > lastEmittedUTCEpoch ? now : (lastEmittedUTCEpoch + 0.01)
        lastEmittedUTCEpoch = next
        return Date(timeIntervalSince1970: next)
    }

    public func setFallbackRealLocation(_ coord: R6X9Coordinate?) {
        stateLock.lock()
        fallbackRealLocation = coord
        stateLock.unlock()
    }

    public func setMicroJitterEnabled(_ enabled: Bool) {
        stateLock.lock()
        microJitterEnabled = enabled
        stateLock.unlock()
    }

    public func markCoreLocationConfirmed(_ confirmed: Bool) {
        stateLock.lock()
        coreLocationConfirmed = confirmed
        stateLock.unlock()
    }

    public func currentEmittedCoordinate() -> R6X9Coordinate {
        stateLock.lock()
        defer { stateLock.unlock() }
        return target.r6x9Coordinate
    }

    /// Updates the live emitted NMEA target (coordinate + `$GPRMC` speed/course) seamlessly
    /// inside the active iAP2 session without Void/RST teardown.
    public func setEmittedTarget(_ newTarget: R6X9AccessoryTarget, burstSeconds: TimeInterval = 8.0) {
        stateLock.lock()
        target = newTarget
        if burstSeconds > 0 {
            fastBurstUntil = max(fastBurstUntil, Self.monotonicNow + burstSeconds)
        }
        let sock = activeSocket
        stateLock.unlock()
        sock?.nudge()
    }

    public func triggerFastBurst(seconds: TimeInterval = 15.0) {
        stateLock.lock()
        fastBurstUntil = max(fastBurstUntil, Self.monotonicNow + max(1.0, seconds))
        let sock = activeSocket
        stateLock.unlock()
        sock?.nudge()
    }

    public func start(mfiSigner: RLMFiSigner) {
        stateLock.lock()
        cancelled = false
        stateLock.unlock()

        queue.async { [weak self] in
            guard let self else { return }
            var snap = R6X9AccessorySessionSnapshot(isRunning: true)
            self.onSnapshot?(snap)

            var shouldReconnect = true
            var consecutiveFailures = 0

            while shouldReconnect && !self.isCancelled() {
                self.sleepCondition.lock()
                self.wakeReconnectRequested = false
                self.sleepCondition.unlock()

                var reconnectDelay: TimeInterval = 0.4
                do {
                    let transport = try RLVirtualAccessoryTransport(eventHandler: nil)
                    self.stateLock.lock()
                    self.activeTransport = transport
                    let isStopping = self.cancelled
                    self.stateLock.unlock()

                    defer {
                        transport.close()
                        self.stateLock.lock()
                        self.activeTransport = nil
                        self.stateLock.unlock()
                    }

                    if isStopping { break }

                    let outcome = self.runOnSocket(
                        socket: transport.socket,
                        mfiSigner: mfiSigner,
                        initialSnapshot: snap
                    )
                    switch outcome {
                    case .completed(let count):
                        snap.packetsAcknowledged = count
                        shouldReconnect = false
                    case .fatal(let message):
                        snap.lastError = message
                        shouldReconnect = false
                    case .recoverable(let message, let sentAny, let count):
                        snap.packetsAcknowledged = count
                        snap.lastError = message
                        self.onSnapshot?(snap)
                        if sentAny {
                            consecutiveFailures = 0
                            reconnectDelay = 0.45
                        } else {
                            consecutiveFailures += 1
                            reconnectDelay = min(12.0, 0.45 * pow(2.0, Double(min(consecutiveFailures - 1, 5))))
                        }
                    }
                } catch {
                    let nsErr = error as NSError
                    let isPermanent = (nsErr.domain == "dev.reloc.virtual-accessory" && nsErr.code == 2)
                    consecutiveFailures += 1
                    snap.lastError = error.localizedDescription
                    self.onSnapshot?(snap)
                    if isPermanent {
                        shouldReconnect = false
                    } else {
                        reconnectDelay = min(12.0, 0.45 * pow(2.0, Double(min(consecutiveFailures - 1, 5))))
                    }
                }

                if shouldReconnect && !self.isCancelled() {
                    self.sleepCancellable(reconnectDelay)
                }
            }

            snap.isRunning = false
            self.onSnapshot?(snap)
        }
    }

    public func stop() {
        stateLock.lock()
        cancelled = true
        let sock = activeSocket
        let hasLink = (activeLink != nil)
        stateLock.unlock()

        sleepCondition.lock()
        wakeReconnectRequested = true
        sleepCondition.broadcast()
        sleepCondition.unlock()
        sock?.nudge()

        if !hasLink {
            forceCloseTransports()
            return
        }

        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.85) { [weak self] in
            self?.forceCloseTransports()
        }
    }

    private func forceCloseTransports() {
        stateLock.lock()
        let link = activeLink
        let transport = activeTransport
        stateLock.unlock()
        link?.close()
        transport?.close()
    }

    private func isCancelled() -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return cancelled
    }

    private func sleepCancellable(_ seconds: TimeInterval) {
        let targetDate = Date().addingTimeInterval(max(0.05, seconds))
        sleepCondition.lock()
        defer { sleepCondition.unlock() }
        while !isCancelled() && !wakeReconnectRequested && Date() < targetDate {
            _ = sleepCondition.wait(until: targetDate)
        }
        wakeReconnectRequested = false
    }

    private enum RunOutcome {
        case completed(UInt64)
        case recoverable(String, Bool, UInt64)
        case fatal(String)
    }

    private func runOnSocket(
        socket: RLStreamSocket,
        mfiSigner: RLMFiSigner,
        initialSnapshot: R6X9AccessorySessionSnapshot
    ) -> RunOutcome {
        var snapshot = initialSnapshot
        snapshot.isRunning = true
        let startPackets = snapshot.packetsAcknowledged
        onSnapshot?(snapshot)

        let link = R6X9RealIAP2Link(
            socket: socket,
            shouldCancel: { [weak self] in self?.isCancelled() ?? true }
        )

        stateLock.lock()
        activeLink = link
        activeSocket = socket
        coreLocationConfirmed = false
        stateLock.unlock()

        defer {
            link.close()
            stateLock.lock()
            activeLink = nil
            activeSocket = nil
            stateLock.unlock()
        }

        do {
            try link.handshake()
            snapshot.linkReady = true
            onSnapshot?(snapshot)

            let authDeadline = Self.monotonicNow + 12.0
            var activeSentences = Set<UInt16>()
            var lastSent: [UInt16: TimeInterval] = [:]
            var lastPacketSnapshotAt: TimeInterval = 0
            var telemetryProfile = R6X9NMEATelemetryProfile()

            while !isCancelled() {
                let now = Self.monotonicNow
                if !(snapshot.authenticated && snapshot.identified) && now >= authDeadline {
                    throw R6X9RealIAP2Error.timeout("iAP2 identification / MFi authentication timed out")
                }

                let pollSlice: TimeInterval
                if !(snapshot.authenticated && snapshot.identified) {
                    pollSlice = min(0.4, max(0.01, authDeadline - now))
                } else if !activeSentences.isEmpty {
                    let nextDue = activeSentences.map { id -> TimeInterval in
                        let last = lastSent[id] ?? -.infinity
                        return last.isFinite ? (last + Self.steadyIntervalSeconds) : now
                    }.min() ?? (now + Self.steadyIntervalSeconds)
                    pollSlice = min(Self.steadyIntervalSeconds, max(0.01, nextDue - now))
                } else {
                    pollSlice = 0.4
                }

                if let message = try link.receive(timeout: pollSlice) {
                    let fields = try RLIAP2Parameter.parseParameters(from: message.body)
                    switch message.identifier {
                    case 0x1D00: // StartIdentification
                        let idMsg = try R6X9AccessoryNMEA.identificationMessage()
                        try link.send(idMsg)

                    case 0x1D02: // IdentificationAccepted
                        snapshot.identified = true
                        onSnapshot?(snapshot)

                    case 0x1D03: // IdentificationRejected
                        throw R6X9RealIAP2Error.protocolError("iOS rejected virtual GPS identification (0x1D03)")

                    case 0xAA00: // RequestAuthenticationCertificate
                        let certBody = RLIAP2Parameter.encode(0, data: mfiSigner.certificateContainerData)
                        try link.send(RLIAP2Message(identifier: 0xAA01, body: certBody))

                    case 0xAA02: // RequestAuthenticationChallengeResponse
                        let challenges = fields.filter { $0.identifier == 0 }.map(\.data)
                        guard let challenge = challenges.first, challenges.count == 1 else {
                            throw R6X9RealIAP2Error.protocolError("Invalid MFi challenge payload")
                        }
                        let signature = try mfiSigner.signChallenge(challenge)
                        let sigBody = RLIAP2Parameter.encode(0, data: signature)
                        try link.send(RLIAP2Message(identifier: 0xAA03, body: sigBody))

                    case 0xAA05: // AuthenticationSucceeded
                        snapshot.authenticated = true
                        snapshot.lastError = nil
                        onSnapshot?(snapshot)
                        onAuthenticated?()

                    case 0xAA04: // AuthenticationFailed
                        throw R6X9RealIAP2Error.protocolError("MFi-v3 authentication rejected by iOS (0xAA04)")

                    case 0xFFFA: // StartLocationInformation
                        activeSentences = Set(
                            fields
                                .filter { ($0.identifier == 1 || $0.identifier == 2) && $0.data.isEmpty }
                                .map(\.identifier)
                        )
                        if activeSentences.isEmpty {
                            activeSentences = [1, 2]
                        }
                        lastSent.removeAll()
                        triggerFastBurst(seconds: 20.0)
                        snapshot.activeSentences = activeSentences.sorted()
                        onSnapshot?(snapshot)
                        onLocationSubscribed?()

                    case 0xFFFC: // StopLocationInformation
                        activeSentences.removeAll()
                        snapshot.activeSentences = []
                        onSnapshot?(snapshot)
                        onLocationStopped?()

                    default:
                        break
                    }
                }

                if snapshot.identified && snapshot.authenticated && !activeSentences.isEmpty && !isCancelled() {
                    stateLock.lock()
                    let burstActive = Self.monotonicNow < fastBurstUntil
                    let confirmed = coreLocationConfirmed
                    let jitterOn = microJitterEnabled
                    let rawTarget = target
                    stateLock.unlock()

                    let tickNow = Self.monotonicNow
                    let due = activeSentences.sorted().filter { id in
                        let last = lastSent[id] ?? -.infinity
                        return tickNow - last >= Self.steadyIntervalSeconds
                    }

                    if !due.isEmpty {
                        var emitTarget = rawTarget
                        if emitTarget.speedKnots < 0.05 {
                            let radius = jitterOn ? 0.65 : 0.18
                            emitTarget = R6X9AccessoryNMEA.applyMicroJitter(to: emitTarget, radiusMeters: radius)
                        }

                        let frame = telemetryProfile.synthesize(
                            for: emitTarget,
                            confirmed: confirmed,
                            microJitterEnabled: jitterOn
                        )
                        let utcDate = nextMonotonicUTCDate()
                        let allSentences = R6X9AccessoryNMEA.locationSentences(
                            for: frame.location,
                            at: utcDate,
                            hdop: frame.hdop,
                            fixQuality: 1,
                            satellites: frame.satellites,
                            geoidSeparation: frame.geoidSeparation
                        )
                        let outgoing = due.compactMap { allSentences[$0] }
                        if !outgoing.isEmpty {
                            let msg = try R6X9AccessoryNMEA.locationMessage(sentences: outgoing)
                            try link.send(msg)
                            let sentAt = Self.monotonicNow
                            for id in due { lastSent[id] = sentAt }
                            snapshot.packetsAcknowledged &+= 1
                            if (sentAt - lastPacketSnapshotAt) >= 1.0 {
                                lastPacketSnapshotAt = sentAt
                                onSnapshot?(snapshot)
                            }
                            onSentencesEmitted?(outgoing, burstActive)
                        }
                    }
                }
            }

            if snapshot.authenticated {
                flushVoidAndReset(link: link, activeSentences: activeSentences)
            }
            return .completed(snapshot.packetsAcknowledged)
        } catch {
            if isCancelled() {
                return .completed(snapshot.packetsAcknowledged)
            }
            let message = error.localizedDescription
            let isFatal = message.contains("0xAA04") || message.contains("0x1D03")
            if isFatal {
                return .fatal(message)
            }
            let sentAny = snapshot.packetsAcknowledged > startPackets
            return .recoverable(message, sentAny, snapshot.packetsAcknowledged)
        }
    }

    private func flushVoidAndReset(link: R6X9RealIAP2Link, activeSentences: Set<UInt16>) {
        if !activeSentences.isEmpty {
            let voidMap = R6X9AccessoryNMEA.voidLocationSentences(at: nextMonotonicUTCDate())
            let voidList = activeSentences.sorted().compactMap { voidMap[$0] }
            if !voidList.isEmpty, let voidMsg = try? R6X9AccessoryNMEA.locationMessage(sentences: voidList) {
                link.sendBestEffort(voidMsg, timeout: 0.2)
            }
        }
        link.sendReset()
        Thread.sleep(forTimeInterval: 0.05)
    }
}

/// Exclusive Virtual iAP2 / MFi-v3 GPS Engine (`isProducedByAccessory = true`, `isSimulatedBySoftware = false`)
/// with deterministic single-Task 7-step Great-Circle transition (`> 15 km`, 1.5s/step), instant jump (`<= 15 km`),
/// strict verified-lock indicator (`isProducedByAccessory && Δ < 100m`), background `CLBackgroundActivitySession`
/// keep-alive, and 4-reading / 12s-grace Anti-Snapback.
@MainActor
public final class AccessoryLocationManager: NSObject, ObservableObject, R6X9LocationEngineProtocol {
    public let engineType: R6X9EngineType = .virtualAccessory

    @Published public private(set) var status: R6X9EngineStatus = .idle
    @Published public private(set) var statusDetail: String = "Virtual MFi/iAP2 Standby"
    @Published public private(set) var linkState: R6X9IAP2LinkState = .disconnected
    @Published public private(set) var latestNMEASentences: [String] = []
    @Published public private(set) var framesSent: UInt64 = 0
    @Published public private(set) var isFastBursting: Bool = false

    @Published public private(set) var isMFiReady: Bool = false
    @Published public private(set) var mfiStatusSummary: String = ""
    @Published public private(set) var isAuthenticated: Bool = false
    @Published public private(set) var isSubscribedByLocationd: Bool = false
    @Published public private(set) var stepTransitionProgress: R6X9StepTransitionProgress? = nil
    @Published public private(set) var holdRecoveryState: R6X9HoldRecoveryState = .idle
    @Published public private(set) var activeHeadingDegrees: Double = 0.0

    @Published public private(set) var systemReportedLocation: CLLocation?
    @Published public private(set) var lastKnownRealLocation: R6X9Coordinate?
    @Published public private(set) var isProducedByAccessory: Bool = false
    @Published public private(set) var isSimulatedBySoftware: Bool = false
    /// `true` ONLY when `isProducedByAccessory == true && Δ < 100m` (verified system lock).
    @Published public private(set) var isAdoptedByLocationd: Bool = false
    @Published public private(set) var convergenceDistanceMeters: Double?
    @Published public private(set) var locationAuthStatus: CLAuthorizationStatus = .notDetermined

    @Published public var steppedTransitionEnabled: Bool = true
    @Published public var stepDistanceKm: Double = 15.0
    @Published public var stepIntervalSeconds: Double = 1.5
    @Published public var microJitterEnabled: Bool = false {
        didSet { activeSession?.setMicroJitterEnabled(microJitterEnabled) }
    }

    public var isSimulating: Bool { status == .active }
    public var isTransitioning: Bool { stepTransitionProgress?.isActive == true }
    /// Strict lock check: Green ONLY when `isProducedByAccessory && Δ < 100m`.
    public var isVerifiedLocked: Bool {
        isSimulating && !isTransitioning && isProducedByAccessory && (convergenceDistanceMeters ?? .infinity) < 100.0
    }
    public var transportBackendName: String { "CoreAccessories iAP2 / MFi-v3" }

    /// Supplied by `R6X9AppState` so `NMEA summary` logs `tunnel=UP/DOWN`.
    public var tunnelStatusProvider: (() -> Bool)?
    /// Fired when a 7-step `StepTransition` finishes at its destination (for Dynamic Island Toast).
    public var onStepTransitionArrived: ((R6X9Coordinate) -> Void)?

    private static let postTransitionGraceSeconds: TimeInterval = 12.0
    /// Bounded Anti-Snapback HoldRecovery retries with progressive backoff per target.
    private static let maxRecoveryAttemptsPerTarget: Int = 5
    private static let recoveryBackoffSchedule: [TimeInterval] = [15.0, 20.0, 30.0, 45.0, 60.0]
    private static let requiredConsecutiveSnapbackReadings: Int = 4
    private static let snapbackDistanceThresholdMeters: Double = 500.0

    private static func recoveryCooldownSeconds(forAttempt attempt: Int) -> TimeInterval {
        let index = max(0, min(recoveryBackoffSchedule.count - 1, attempt - 1))
        return recoveryBackoffSchedule[index]
    }

    private let mfiLoader: R6X9MFiCredentialLoader
    private let clManager = CLLocationManager()
    private var backgroundActivitySession: AnyObject?
    private var activeSession: R6X9RealAccessorySession?
    private var stepTransitionTask: Task<Void, Never>?
    private var currentTarget: R6X9Coordinate?
    private var authTimeoutTask: Task<Void, Never>?
    private var nudgeTask: Task<Void, Never>?
    private var subscriptionPulseTask: Task<Void, Never>?
    private var lockWatchdogTask: Task<Void, Never>?
    private var isPreviewingRealLocation: Bool = false
    private var lastAccessoryVerticalAccuracy: Double?
    private var consecutiveVertAccIncreases: Int = 0
    private var lastAccessoryReportedCoord: CLLocationCoordinate2D?
    private var lastStepCompletedAt: TimeInterval = 0
    private var lastSnapbackRecoveryAt: TimeInterval = 0
    private var lastLocationCallbackAt: TimeInterval = 0
    private var recoveryAttemptsForCurrentTarget: Int = 0
    private var loggedHoldRecoveryExhausted: Bool = false
    private var consecutiveSnapbackReadings: Int = 0
    private var pendingAuthContinuation: CheckedContinuation<Void, Error>?

    public override init() {
        let loader = R6X9MFiCredentialLoader()
        self.mfiLoader = loader
        self.isMFiReady = loader.isReady
        self.mfiStatusSummary = loader.statusSummary
        super.init()
        configureLocationMonitor()
        locationAuthStatus = clManager.authorizationStatus
    }

    public func startRealLocationPreview() {
        guard !isSimulating else { return }
        isPreviewingRealLocation = true
        let auth = clManager.authorizationStatus
        locationAuthStatus = auth
        if auth == .notDetermined {
            clManager.requestAlwaysAuthorization()
        } else if auth == .authorizedAlways || auth == .authorizedWhenInUse {
            clManager.desiredAccuracy = kCLLocationAccuracyBest
            clManager.startUpdatingLocation()
        }
    }

    public func stopRealLocationPreview() {
        isPreviewingRealLocation = false
        if !isSimulating {
            clManager.stopUpdatingLocation()
        }
    }

    public func requestOneShotRealLocation() {
        guard !isSimulating else { return }
        startRealLocationPreview()
        let auth = clManager.authorizationStatus
        if auth == .authorizedAlways || auth == .authorizedWhenInUse {
            clManager.requestLocation()
        }
    }

    public func startSimulation(at coordinate: R6X9Coordinate) async throws {
        guard R6X9SecurityVault.verifyActiveSessionAuthorization() else {
            status = .error
            statusDetail = "Activation required"
            NotificationCenter.default.post(name: R6X9SecurityVault.authorizationRevokedNotification, object: nil)
            throw R6X9AccessoryError.authorizationRequired("Server-verified activation is required.")
        }

        guard let signer = mfiLoader.signer else {
            status = .error
            statusDetail = mfiLoader.statusSummary
            throw R6X9AccessoryError.mfiCredentialsUnavailable(mfiLoader.statusSummary)
        }

        if isPreviewingRealLocation {
            clManager.stopUpdatingLocation()
        }

        cancelWatchdogs()
        cancelStepTransition()
        activeSession?.stop()
        activeSession = nil

        status = .connecting
        linkState = .openingChannel
        statusDetail = "Connecting Virtual MFi GPS..."
        currentTarget = coordinate
        isAuthenticated = false
        isSubscribedByLocationd = false
        isAdoptedByLocationd = false
        convergenceDistanceMeters = nil
        resetDeadReckoningTracker()
        resetRecoveryBudgetForNewTarget()

        let cachedCLCoord = clManager.location.map { R6X9Coordinate($0.coordinate, altitude: $0.altitude) }
        let origin = lastKnownRealLocation ?? cachedCLCoord
        let jumpMeters = origin?.distance(to: coordinate) ?? 0.0
        let needsSevenStep = steppedTransitionEnabled && (origin != nil) && jumpMeters > R6X9StepTransitionDriver.longJumpThresholdMeters

        // If >15km, seed session at step 1/7 immediately so the very first NMEA frame starts smoothly along the Great Circle
        let initialWaypoints = needsSevenStep ? R6X9StepTransitionDriver.buildSevenStepWaypoints(from: origin!, to: coordinate) : []
        let firstEmitTarget = initialWaypoints.first ?? R6X9AccessoryTarget(coordinate: coordinate)

        let session = R6X9RealAccessorySession(
            initialTarget: firstEmitTarget,
            microJitterEnabled: microJitterEnabled
        )
        session.setFallbackRealLocation(origin)

        if let stale = pendingAuthContinuation {
            pendingAuthContinuation = nil
            stale.resume(throwing: CancellationError())
        }

        session.onSnapshot = { [weak self] snap in
            Task { @MainActor [weak self] in
                guard let self, self.activeSession?.sessionID == session.sessionID else { return }
                self.framesSent = snap.packetsAcknowledged
                self.isAuthenticated = snap.authenticated
                self.isSubscribedByLocationd = !snap.activeSentences.isEmpty

                if snap.authenticated {
                    self.linkState = snap.activeSentences.isEmpty ? .identifying : .streaming
                    self.authTimeoutTask?.cancel()
                    self.authTimeoutTask = nil
                    if let cont = self.pendingAuthContinuation {
                        self.pendingAuthContinuation = nil
                        cont.resume()
                    }
                } else if snap.linkReady {
                    self.linkState = .mfiAuth
                }

                if let err = snap.lastError, !snap.isRunning {
                    self.status = .error
                    self.statusDetail = err
                    self.linkState = .disconnected
                    self.authTimeoutTask?.cancel()
                    self.authTimeoutTask = nil
                    if let cont = self.pendingAuthContinuation {
                        self.pendingAuthContinuation = nil
                        cont.resume(throwing: R6X9AccessoryError.authenticationFailed(err))
                    }
                }
            }
        }

        session.onSentencesEmitted = { [weak self] sentences, isBurst in
            Task { @MainActor [weak self] in
                guard let self, self.activeSession?.sessionID == session.sessionID else { return }
                self.latestNMEASentences = sentences
                self.isFastBursting = isBurst
                R6X9DiscordLogger.shared.recordNMEAFrame(
                    totalFrames: self.framesSent,
                    isProducedByAccessory: self.isProducedByAccessory,
                    convergenceMeters: self.convergenceDistanceMeters,
                    tunnelIsUp: self.tunnelStatusProvider?() ?? false
                )
            }
        }

        session.onAuthenticated = { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.activeSession?.sessionID == session.sessionID else { return }
                self.handleSessionAuthenticated()
            }
        }

        session.onLocationSubscribed = { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.activeSession?.sessionID == session.sessionID else { return }
                self.handleLocationSubscribed()
            }
        }

        session.onLocationStopped = { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.activeSession?.sessionID == session.sessionID else { return }
                self.isAdoptedByLocationd = false
                self.activeSession?.markCoreLocationConfirmed(false)
                self.nudgeCoreLocation(renewSession: true)
            }
        }

        activeSession = session
        session.start(mfiSigner: signer)

        do {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                self.pendingAuthContinuation = cont
                self.authTimeoutTask?.cancel()
                let expectedSessionID = session.sessionID
                self.authTimeoutTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 8_000_000_000)
                    guard !Task.isCancelled,
                          let self,
                          self.activeSession?.sessionID == expectedSessionID,
                          let pending = self.pendingAuthContinuation else { return }
                    self.pendingAuthContinuation = nil
                    self.authTimeoutTask = nil
                    if self.isAuthenticated {
                        pending.resume()
                    } else {
                        pending.resume(
                            throwing: R6X9AccessoryError.transportUnavailable(
                                self.statusDetail.isEmpty
                                    ? "Timed out waiting for iAP2 / MFi-v3 authentication."
                                    : self.statusDetail
                            )
                        )
                    }
                }
            }
            self.authTimeoutTask?.cancel()
            self.authTimeoutTask = nil

            status = .active
            statusDetail = "MFi External GPS Active"
            R6X9DiscordLogger.shared.log(.iap2, "Virtual MFi GPS STARTED | target=\(coordinate.formattedString)")

            if needsSevenStep, let startOrigin = origin {
                launchSevenStepTransition(from: startOrigin, to: coordinate)
            } else {
                lastStepCompletedAt = ProcessInfo.processInfo.systemUptime
            }
        } catch {
            session.stop()
            activeSession = nil
            stopLocationMonitoring()
            status = .error
            linkState = .disconnected
            statusDetail = error.localizedDescription
            R6X9DiscordLogger.shared.logError("AccessoryLocationManager.startSimulation", error.localizedDescription)
            if isPreviewingRealLocation { startRealLocationPreview() }
            throw error
        }
    }

    public func updateTarget(
        _ coordinate: R6X9Coordinate,
        speedMetersPerSecond: Double,
        headingDegrees: Double,
        fastSwitch: Bool
    ) {
        guard R6X9SecurityVault.verifyActiveSessionAuthorization() else {
            Task { @MainActor [weak self] in
                await self?.stopSimulation()
                NotificationCenter.default.post(name: R6X9SecurityVault.authorizationRevokedNotification, object: nil)
            }
            return
        }

        let liveOrigin = stepTransitionProgress?.currentCoordinate
            ?? activeSession?.currentEmittedCoordinate()
            ?? currentTarget
            ?? coordinate
        let jumpMeters = liveOrigin.distance(to: coordinate)
        currentTarget = coordinate

        if speedMetersPerSecond > 0.05 {
            activeHeadingDegrees = headingDegrees
        }

        // <= 15 km (or continuous route/joystick ticks, or stepped transitions disabled): instant update inside same session
        if !fastSwitch || !steppedTransitionEnabled || jumpMeters <= R6X9StepTransitionDriver.longJumpThresholdMeters {
            if fastSwitch {
                cancelStepTransition()
                resetRecoveryBudgetForNewTarget()
                lastStepCompletedAt = ProcessInfo.processInfo.systemUptime
            }
            let target = R6X9AccessoryTarget(
                coordinate: coordinate,
                speedMetersPerSecond: speedMetersPerSecond,
                headingDegrees: headingDegrees
            )
            activeSession?.setEmittedTarget(target, burstSeconds: fastSwitch ? 12.0 : 2.0)
            return
        }

        // > 15 km: single deterministic 7-step Great-Circle Task (1.5s between steps, no Δ==0 wait)
        resetRecoveryBudgetForNewTarget()
        launchSevenStepTransition(from: liveOrigin, to: coordinate)
    }

    /// Runs a single cancelable 7-step Great-Circle progression (`[0.05, 0.12, 0.25, 0.45, 0.70, 0.88, 1.0]`)
    /// sleeping 1.5s between steps without ever waiting for `Δ == 0` from CoreLocation.
    private func launchSevenStepTransition(from origin: R6X9Coordinate, to destination: R6X9Coordinate) {
        cancelStepTransition()
        let waypoints = R6X9StepTransitionDriver.buildSevenStepWaypoints(from: origin, to: destination)
        let totalDistance = origin.distance(to: destination)
        guard !waypoints.isEmpty else { return }

        R6X9DiscordLogger.shared.log(
            .iap2,
            String(
                format: "StepTransition ARMED | steps=%d | dist=%.1fkm | origin=%@ | target=%@",
                waypoints.count,
                totalDistance / 1000.0,
                origin.formattedString,
                destination.formattedString
            )
        )

        stepTransitionTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let totalSteps = waypoints.count
            for (idx, wp) in waypoints.enumerated() {
                guard !Task.isCancelled, self.isSimulating else { return }
                let stepNum = idx + 1
                let coord = wp.r6x9Coordinate
                let remainingMeters = stepNum == totalSteps ? 0.0 : coord.distance(to: destination)
                self.activeHeadingDegrees = wp.courseDegrees
                self.stepTransitionProgress = R6X9StepTransitionProgress(
                    currentCoordinate: coord,
                    destination: destination,
                    currentStep: stepNum,
                    totalSteps: totalSteps,
                    remainingDistanceMeters: remainingMeters,
                    totalDistanceMeters: totalDistance,
                    headingDegrees: wp.courseDegrees,
                    isActive: true
                )
                self.activeSession?.setEmittedTarget(wp, burstSeconds: 3.0)
                if stepNum == 1 || stepNum == 4 || stepNum == totalSteps {
                    R6X9DiscordLogger.shared.log(
                        .iap2,
                        String(
                            format: "StepTransition step %d/%d | coord=%@ | rem=%.1fkm",
                            stepNum,
                            totalSteps,
                            coord.formattedString,
                            remainingMeters / 1000.0
                        )
                    )
                }

                if stepNum < totalSteps {
                    do {
                        try await Task.sleep(nanoseconds: R6X9StepTransitionDriver.stepSleepNanoseconds)
                    } catch {
                        return
                    }
                }
            }

            guard !Task.isCancelled, self.isSimulating else { return }
            // Snap cleanly to final destination, reset transition state, and start 12s Anti-Snapback Grace Period
            let finalTarget = R6X9AccessoryTarget(
                latitude: destination.latitude,
                longitude: destination.longitude,
                altitude: destination.altitude,
                speedKnots: 0.0,
                courseDegrees: self.activeHeadingDegrees
            )
            self.activeSession?.setEmittedTarget(finalTarget, burstSeconds: 18.0)
            self.stepTransitionProgress = nil
            self.stepTransitionTask = nil
            self.lastStepCompletedAt = ProcessInfo.processInfo.systemUptime
            self.consecutiveSnapbackReadings = 0
            R6X9DiscordLogger.shared.log(
                .iap2,
                "StepTransition COMPLETED | arrived at \(destination.formattedString)"
            )
            self.onStepTransitionArrived?(destination)
        }
    }

    private func cancelStepTransition() {
        stepTransitionTask?.cancel()
        stepTransitionTask = nil
        stepTransitionProgress = nil
    }

    public func triggerFastBurst() {
        isFastBursting = true
        activeSession?.triggerFastBurst(seconds: 15.0)
    }

    public func stopSimulation() async {
        cancelWatchdogs()
        cancelStepTransition()
        if let pending = pendingAuthContinuation {
            pendingAuthContinuation = nil
            pending.resume(throwing: CancellationError())
        }
        activeSession?.stop()
        activeSession = nil
        stopLocationMonitoring()

        status = .idle
        linkState = .disconnected
        statusDetail = "Virtual MFi/iAP2 Standby"
        isAuthenticated = false
        isSubscribedByLocationd = false
        isFastBursting = false
        isAdoptedByLocationd = false
        convergenceDistanceMeters = nil
        holdRecoveryState = .idle
        loggedHoldRecoveryExhausted = false
        resetDeadReckoningTracker()
        R6X9DiscordLogger.shared.log(.iap2, "Virtual MFi GPS STOPPED | frames=\(framesSent)")

        if isPreviewingRealLocation {
            try? await Task.sleep(nanoseconds: 400_000_000)
            startRealLocationPreview()
        }
    }

    // MARK: - Background Keep-Alive & Anti-Snapback

    private func configureLocationMonitor() {
        clManager.delegate = self
        clManager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        clManager.distanceFilter = kCLDistanceFilterNone
        clManager.activityType = .otherNavigation
        clManager.pausesLocationUpdatesAutomatically = false
    }

    private func handleSessionAuthenticated() {
        startLocationMonitoring()
        subscriptionPulseTask?.cancel()
        subscriptionPulseTask = Task { @MainActor [weak self] in
            for attempt in 1...4 {
                try? await Task.sleep(nanoseconds: attempt == 1 ? 1_000_000_000 : 1_600_000_000)
                guard !Task.isCancelled, let self, self.isSimulating else { return }
                if self.isSubscribedByLocationd { return }
                self.nudgeCoreLocation(renewSession: attempt >= 3)
            }
        }
    }

    private func handleLocationSubscribed() {
        subscriptionPulseTask?.cancel()
        subscriptionPulseTask = nil
        scheduleLockWatchdog()
    }

    private func scheduleLockWatchdog() {
        lockWatchdogTask?.cancel()
        lockWatchdogTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                guard !Task.isCancelled, let self, self.isSimulating else { return }

                // Fail-Closed license check
                if !R6X9SecurityVault.verifyActiveSessionAuthorization() {
                    await self.stopSimulation()
                    NotificationCenter.default.post(name: R6X9SecurityVault.authorizationRevokedNotification, object: nil)
                    return
                }

                // Prevent stationary Wi-Fi CLLocationManager throttling from stalling snapback at 3/4 readings
                guard !self.isTransitioning,
                      !self.isProducedByAccessory,
                      let finalTarget = self.currentTarget,
                      let delta = self.convergenceDistanceMeters,
                      delta > Self.snapbackDistanceThresholdMeters else {
                    continue
                }
                let now = ProcessInfo.processInfo.systemUptime
                if (now - self.lastLocationCallbackAt) >= 5.0 {
                    self.processSnapbackSample(
                        produced: false,
                        deltaToFinal: delta,
                        finalTarget: finalTarget,
                        now: now
                    )
                }
            }
        }
    }

    private func startLocationMonitoring() {
        let auth = clManager.authorizationStatus
        locationAuthStatus = auth
        if auth == .notDetermined {
            clManager.requestAlwaysAuthorization()
        }
        if auth == .authorizedAlways || auth == .authorizedWhenInUse {
            clManager.allowsBackgroundLocationUpdates = true
            clManager.pausesLocationUpdatesAutomatically = false
            clManager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
            if #available(iOS 17.0, *), backgroundActivitySession == nil {
                backgroundActivitySession = CLBackgroundActivitySession()
            }
            clManager.startUpdatingLocation()
        }
    }

    private func nudgeCoreLocation(renewSession: Bool) {
        let auth = clManager.authorizationStatus
        guard auth == .authorizedAlways || auth == .authorizedWhenInUse else {
            startLocationMonitoring()
            return
        }
        guard !isTransitioning else { return }
        if renewSession, !isProducedByAccessory, #available(iOS 17.0, *), UIApplication.shared.applicationState != .background {
            (backgroundActivitySession as? CLBackgroundActivitySession)?.invalidate()
            backgroundActivitySession = CLBackgroundActivitySession()
        }
        clManager.desiredAccuracy = kCLLocationAccuracyBest
        nudgeTask?.cancel()
        nudgeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 120_000_000)
            guard !Task.isCancelled, let self, self.isSimulating else { return }
            self.clManager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
            self.clManager.startUpdatingLocation()
        }
    }

    private func resetRecoveryBudgetForNewTarget() {
        recoveryAttemptsForCurrentTarget = 0
        loggedHoldRecoveryExhausted = false
        holdRecoveryState = .idle
        lastSnapbackRecoveryAt = 0
        lastStepCompletedAt = 0
        consecutiveSnapbackReadings = 0
        isAdoptedByLocationd = false
        convergenceDistanceMeters = nil
    }

    private func stopLocationMonitoring() {
        clManager.stopUpdatingLocation()
        clManager.allowsBackgroundLocationUpdates = false
        if #available(iOS 17.0, *) {
            (backgroundActivitySession as? CLBackgroundActivitySession)?.invalidate()
        }
        backgroundActivitySession = nil
    }

    private func cancelWatchdogs() {
        authTimeoutTask?.cancel()
        authTimeoutTask = nil
        nudgeTask?.cancel()
        nudgeTask = nil
        subscriptionPulseTask?.cancel()
        subscriptionPulseTask = nil
        lockWatchdogTask?.cancel()
        lockWatchdogTask = nil
    }

    private func resetDeadReckoningTracker() {
        lastAccessoryVerticalAccuracy = nil
        consecutiveVertAccIncreases = 0
        lastAccessoryReportedCoord = nil
    }

    private func evaluateConvergence(with location: CLLocation) {
        lastLocationCallbackAt = ProcessInfo.processInfo.systemUptime
        systemReportedLocation = location
        let produced = location.sourceInformation?.isProducedByAccessory ?? false
        let simulated = location.sourceInformation?.isSimulatedBySoftware ?? false
        isProducedByAccessory = produced
        isSimulatedBySoftware = simulated

        if !produced && !simulated {
            let real = R6X9Coordinate(location.coordinate, altitude: location.altitude)
            lastKnownRealLocation = real
            activeSession?.setFallbackRealLocation(real)
        }

        let referenceCoord = stepTransitionProgress?.currentCoordinate ?? currentTarget
        guard isSimulating, let expected = referenceCoord else { return }
        let deltaMeters = location.distance(from: CLLocation(latitude: expected.latitude, longitude: expected.longitude))
        convergenceDistanceMeters = deltaMeters

        var isDeadReckoningFrozen = false
        if produced {
            let moved: Double
            if let prev = lastAccessoryReportedCoord {
                moved = CLLocation(latitude: prev.latitude, longitude: prev.longitude).distance(from: location)
            } else {
                moved = 0.0
            }
            if moved >= 0.8 {
                consecutiveVertAccIncreases = 0
            } else if location.verticalAccuracy >= 0, let prevVert = lastAccessoryVerticalAccuracy {
                if location.verticalAccuracy > prevVert + 0.05 {
                    consecutiveVertAccIncreases += 1
                } else if location.verticalAccuracy < prevVert - 0.1 {
                    consecutiveVertAccIncreases = 0
                }
            }
            lastAccessoryVerticalAccuracy = location.verticalAccuracy >= 0 ? location.verticalAccuracy : nil
            lastAccessoryReportedCoord = location.coordinate
            if consecutiveVertAccIncreases >= 5 && location.verticalAccuracy >= 18.0 {
                isDeadReckoningFrozen = true
            }
        } else {
            resetDeadReckoningTracker()
        }

        // 1. Disable Anti-Snapback completely while 7-step Task is running
        if isTransitioning {
            consecutiveSnapbackReadings = 0
            isAdoptedByLocationd = false
            return
        }

        let finalTarget = currentTarget ?? expected
        let deltaToFinal = location.distance(from: CLLocation(latitude: finalTarget.latitude, longitude: finalTarget.longitude))
        convergenceDistanceMeters = deltaToFinal

        // Strict verified lock: Green & .success haptic ONLY when isProducedByAccessory && Δ < 100m
        let isFresh = abs(location.timestamp.timeIntervalSinceNow) < 10.0
        let verifiedLock = produced && isFresh && !isDeadReckoningFrozen && deltaToFinal < 100.0
        if verifiedLock {
            let wasLocked = isAdoptedByLocationd
            if holdRecoveryState != .idle {
                R6X9DiscordLogger.shared.log(
                    .iap2,
                    String(format: "HoldRecovery cleared — verified lock restored | Δ=%.1fm", deltaToFinal)
                )
            }
            consecutiveSnapbackReadings = 0
            recoveryAttemptsForCurrentTarget = 0
            loggedHoldRecoveryExhausted = false
            holdRecoveryState = .idle
            isAdoptedByLocationd = true
            activeSession?.markCoreLocationConfirmed(true)
            isFastBursting = false
            if !wasLocked {
                R6X9Theme.hapticSuccess()
            }
            return
        } else {
            isAdoptedByLocationd = false
            activeSession?.markCoreLocationConfirmed(false)
        }

        let now = ProcessInfo.processInfo.systemUptime
        processSnapbackSample(
            produced: produced,
            deltaToFinal: deltaToFinal,
            finalTarget: finalTarget,
            now: now
        )
    }

    /// Evaluates snapback after the 12s post-transition grace period; triggers bounded HoldRecovery
    /// retries (max 5 per target with progressive backoff 15/20/30/45/60s) once 4 consecutive
    /// `!produced && Δ > 500m` samples occur.
    private func processSnapbackSample(
        produced: Bool,
        deltaToFinal: Double,
        finalTarget: R6X9Coordinate,
        now: TimeInterval
    ) {
        // 2. Disable Anti-Snapback for 12s after 7-step Task finishes
        if lastStepCompletedAt > 0 {
            let elapsed = now - lastStepCompletedAt
            if elapsed < Self.postTransitionGraceSeconds {
                let remaining = max(1, Int((Self.postTransitionGraceSeconds - elapsed).rounded(.up)))
                holdRecoveryState = .gracePeriod(remainingSeconds: remaining)
                consecutiveSnapbackReadings = 0
                return
            }
        }

        // 3. Re-trigger ONLY if isProducedByAccessory == false for 4 consecutive readings AND Δ > 500m
        guard !produced && deltaToFinal > Self.snapbackDistanceThresholdMeters else {
            consecutiveSnapbackReadings = 0
            if holdRecoveryState != .idle {
                holdRecoveryState = .idle
            }
            return
        }

        // 4. Stop retrying cleanly once target retry cap is reached (no infinite loops)
        if recoveryAttemptsForCurrentTarget >= Self.maxRecoveryAttemptsPerTarget {
            holdRecoveryState = .exhausted(attempts: recoveryAttemptsForCurrentTarget)
            if !loggedHoldRecoveryExhausted {
                loggedHoldRecoveryExhausted = true
                R6X9DiscordLogger.shared.log(
                    .iap2,
                    "Anti-Snapback HoldRecovery EXHAUSTED (\(recoveryAttemptsForCurrentTarget)/\(Self.maxRecoveryAttemptsPerTarget)) | halting retries until target changes or lock recovers"
                )
            }
            return
        }

        consecutiveSnapbackReadings += 1
        activeSession?.triggerFastBurst(seconds: 15.0)
        if consecutiveSnapbackReadings < Self.requiredConsecutiveSnapbackReadings {
            holdRecoveryState = .monitoring(
                falseCount: consecutiveSnapbackReadings,
                required: Self.requiredConsecutiveSnapbackReadings
            )
            R6X9DiscordLogger.shared.log(
                .iap2,
                String(
                    format: "HoldRecovery sample %d/%d | Δ=%.1fm",
                    consecutiveSnapbackReadings,
                    Self.requiredConsecutiveSnapbackReadings,
                    deltaToFinal
                )
            )
            return
        }

        let nextAttempt = recoveryAttemptsForCurrentTarget + 1
        let cooldown = Self.recoveryCooldownSeconds(forAttempt: nextAttempt)
        guard (now - lastSnapbackRecoveryAt) >= cooldown else {
            holdRecoveryState = .monitoring(
                falseCount: consecutiveSnapbackReadings,
                required: Self.requiredConsecutiveSnapbackReadings
            )
            return
        }

        let triggerCount = consecutiveSnapbackReadings
        consecutiveSnapbackReadings = 0
        lastSnapbackRecoveryAt = now
        recoveryAttemptsForCurrentTarget = nextAttempt
        holdRecoveryState = .recovering(
            attempt: recoveryAttemptsForCurrentTarget,
            maxAttempts: Self.maxRecoveryAttemptsPerTarget
        )

        R6X9DiscordLogger.shared.log(
            .iap2,
            String(
                format: "Anti-Snapback HoldRecovery (attempt %d/%d | %d/%d false | cooldown=%.0fs | delta=%.1fm) | holding target=%@",
                recoveryAttemptsForCurrentTarget,
                Self.maxRecoveryAttemptsPerTarget,
                triggerCount,
                Self.requiredConsecutiveSnapbackReadings,
                cooldown,
                deltaToFinal,
                finalTarget.formattedString
            )
        )
        let holdTarget = R6X9AccessoryTarget(
            latitude: finalTarget.latitude,
            longitude: finalTarget.longitude,
            altitude: finalTarget.altitude,
            speedKnots: 0.0,
            courseDegrees: activeHeadingDegrees
        )
        activeSession?.setEmittedTarget(holdTarget, burstSeconds: 20.0)
        nudgeCoreLocation(renewSession: true)
    }
}

extension AccessoryLocationManager: CLLocationManagerDelegate {
    public nonisolated func locationManager(
        _ manager: CLLocationManager,
        didUpdateLocations locations: [CLLocation]
    ) {
        guard let latest = locations.last else { return }
        Task { @MainActor [weak self] in self?.evaluateConvergence(with: latest) }
    }

    public nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let auth = manager.authorizationStatus
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.locationAuthStatus = auth
            if auth == .authorizedAlways || auth == .authorizedWhenInUse {
                if self.isSimulating {
                    self.startLocationMonitoring()
                } else if self.isPreviewingRealLocation {
                    self.clManager.desiredAccuracy = kCLLocationAccuracyBest
                    self.clManager.startUpdatingLocation()
                }
            }
        }
    }

    public nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        // Ignore transient CoreLocation lookup errors.
    }
}
