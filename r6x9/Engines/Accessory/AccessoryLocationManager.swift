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
/// Hardened for continuous 4.5–5 Hz NMEA streaming (~36–40 frames per 8s) with zero 1 Hz drop-off,
/// seamless live coordinate updates (never emits Void/RST mid-session), unlimited distance support
/// (>15 km via Great-Circle SLERP stepping), and automatic anti-snapback recovery.
public final class R6X9RealAccessorySession: @unchecked Sendable {
    public let sessionID = UUID()

    private let queue = DispatchQueue(label: "com.r6x9.accessory.iap2.session", qos: .userInitiated)
    private let stateLock = NSLock()
    private let sleepCondition = NSCondition()
    private let logger = Logger(subsystem: R6X9Constants.appBundleIdentifier, category: "R6X9RealAccessory")

    /// Sustained 4 Hz steady cadence (~32–34 frames / 8s) — prevents `locationd` fusion from
    /// outvoting the external GPS accessory after the initial acquisition window.
    private static let steadyIntervalSeconds: TimeInterval = 0.24
    /// High-priority 5 Hz anti-snapback burst cadence (~40 frames / 8s).
    private static let burstIntervalSeconds: TimeInterval = 0.20

    private var target: R6X9AccessoryTarget
    private let stepDriver = R6X9StepTransitionDriver()
    private var microJitterEnabled: Bool
    private var coreLocationConfirmed: Bool = false
    private var fallbackRealLocation: R6X9Coordinate?

    private var cancelled: Bool = false
    private var wakeReconnectRequested: Bool = false
    private var pendingReconnectReason: String?
    private var fastBurstUntil: TimeInterval = 0
    private var activeLink: R6X9RealIAP2Link?
    private var activeSocket: RLStreamSocket?
    private var activeTransport: RLVirtualAccessoryTransport?

    public var onSnapshot: (@Sendable (R6X9AccessorySessionSnapshot) -> Void)?
    public var onSentencesEmitted: (@Sendable ([String], Bool) -> Void)?
    public var onStepProgress: (@Sendable (R6X9StepTransitionProgress) -> Void)?
    public var onAuthenticated: (@Sendable () -> Void)?
    public var onLocationSubscribed: (@Sendable () -> Void)?
    public var onLocationStopped: (@Sendable () -> Void)?

    public init(
        initialTarget: R6X9AccessoryTarget,
        stepOrigin: R6X9Coordinate?,
        stepDistanceMeters: Double,
        stepIntervalSeconds: TimeInterval,
        microJitterEnabled: Bool
    ) {
        self.target = initialTarget
        self.microJitterEnabled = microJitterEnabled
        if let origin = stepOrigin {
            _ = stepDriver.configure(
                from: origin,
                to: initialTarget.r6x9Coordinate,
                stepDistanceMeters: stepDistanceMeters,
                stepIntervalSeconds: stepIntervalSeconds
            )
        }
    }

    private static var monotonicNow: TimeInterval {
        ProcessInfo.processInfo.systemUptime
    }

    public func initialStepProgress() -> R6X9StepTransitionProgress? {
        stepDriver.currentProgress()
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

    public var isTransitioning: Bool {
        stepDriver.isTransitioning
    }

    public func currentStepCoordinate() -> R6X9Coordinate? {
        stepDriver.currentStepCoordinate()
    }

    public func currentComparisonCoordinate() -> R6X9Coordinate {
        if let stepCoord = stepDriver.currentStepCoordinate() {
            return stepCoord
        }
        stateLock.lock()
        defer { stateLock.unlock() }
        return target.r6x9Coordinate
    }

    /// Seamlessly updates target coordinates inside the active iAP2 session without ever sending
    /// Void NMEA or RST packets (preventing `locationd` from dropping external GPS authority).
    public func updateTarget(
        _ newTarget: R6X9AccessoryTarget,
        steppedEnabled: Bool,
        stepDistanceMeters: Double,
        stepIntervalSeconds: TimeInterval,
        triggerBurst: Bool
    ) {
        stateLock.lock()
        let prev = target
        target = newTarget
        let sock = activeSocket
        stateLock.unlock()

        let jumpDist = prev.r6x9Coordinate.distance(to: newTarget.r6x9Coordinate)
        let triggerThreshold = min(max(1_500.0, stepDistanceMeters), 10_000.0)
        var armedStep = false
        if (steppedEnabled || jumpDist > 15_000.0) && jumpDist > triggerThreshold {
            let origin = stepDriver.currentProgress()?.currentCoordinate ?? prev.r6x9Coordinate
            armedStep = stepDriver.configure(
                from: origin,
                to: newTarget.r6x9Coordinate,
                stepDistanceMeters: stepDistanceMeters,
                stepIntervalSeconds: stepIntervalSeconds
            )
        } else {
            stepDriver.cancel()
        }

        if armedStep, let progress = stepDriver.currentProgress() {
            onStepProgress?(progress)
            triggerFastBurst(seconds: 25.0)
            R6X9DiscordLogger.shared.log(
                .iap2,
                String(format: "StepTransition ARMED (live switch) | steps=%d | dist=%.1fkm", progress.totalSteps, progress.totalDistanceMeters / 1000.0)
            )
        } else if triggerBurst || jumpDist > 20.0 {
            triggerFastBurst(seconds: jumpDist > 1_000.0 ? 20.0 : 12.0)
        }

        sock?.nudge()
    }

    /// Resumes strictly forward from `anchor` toward `destination`.
    /// Never restarts while a `StepTransition` is already active.
    @discardableResult
    public func startForwardStepRecovery(
        from anchor: R6X9Coordinate,
        to destination: R6X9Coordinate,
        stepDistanceMeters: Double,
        stepIntervalSeconds: TimeInterval
    ) -> Bool {
        guard !stepDriver.isTransitioning else { return false }
        let armed = stepDriver.resumeForward(
            from: anchor,
            to: destination,
            stepDistanceMeters: stepDistanceMeters,
            stepIntervalSeconds: stepIntervalSeconds
        )
        if armed {
            if let prog = stepDriver.currentProgress() {
                onStepProgress?(prog)
            }
            triggerFastBurst(seconds: 20.0)
        }
        return armed
    }

    public func triggerFastBurst(seconds: TimeInterval = 15.0) {
        stateLock.lock()
        fastBurstUntil = max(fastBurstUntil, Self.monotonicNow + max(1.0, seconds))
        let sock = activeSocket
        stateLock.unlock()
        sock?.nudge()
    }

    public func requestSoftReconnect(reason: String) {
        stateLock.lock()
        pendingReconnectReason = reason
        let sock = activeSocket
        stateLock.unlock()
        sock?.nudge()
    }

    public func start(mfiSigner: RLMFiSigner) {
        stateLock.lock()
        cancelled = false
        pendingReconnectReason = nil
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
                    case .reconnect(let count):
                        snap.packetsAcknowledged = count
                        consecutiveFailures = 0
                        reconnectDelay = 0.35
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

        stepDriver.cancel()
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
        case reconnect(UInt64)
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
            var minIntervals: [UInt16: TimeInterval] = [:]
            var telemetryProfile = R6X9NMEATelemetryProfile()

            while !isCancelled() {
                stateLock.lock()
                let reconnectReason = pendingReconnectReason
                pendingReconnectReason = nil
                stateLock.unlock()

                if reconnectReason != nil {
                    if snapshot.authenticated {
                        flushVoidAndReset(link: link, activeSentences: activeSentences)
                    }
                    return .reconnect(snapshot.packetsAcknowledged)
                }

                let now = Self.monotonicNow
                if !(snapshot.authenticated && snapshot.identified) && now >= authDeadline {
                    throw R6X9RealIAP2Error.timeout("iAP2 identification / MFi authentication timed out")
                }

                let pollSlice: TimeInterval
                if !(snapshot.authenticated && snapshot.identified) {
                    pollSlice = min(0.4, max(0.01, authDeadline - now))
                } else if !activeSentences.isEmpty {
                    stateLock.lock()
                    let burstActive = now < fastBurstUntil
                    stateLock.unlock()

                    let targetInterval = burstActive ? Self.burstIntervalSeconds : Self.steadyIntervalSeconds
                    let nextDue = activeSentences.map { id -> TimeInterval in
                        let last = lastSent[id] ?? -.infinity
                        let minReq = min(minIntervals[id] ?? 0.20, 0.25)
                        let required = max(targetInterval, minReq)
                        return last.isFinite ? (last + required) : now
                    }.min() ?? (now + Self.steadyIntervalSeconds)
                    pollSlice = min(0.25, max(0.01, nextDue - now))
                } else {
                    pollSlice = 0.5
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
                        minIntervals.removeAll()
                        for field in fields where (field.identifier == 0x8001 || field.identifier == 0x8002) && field.data.count == 4 {
                            let ms = field.data.withUnsafeBytes { ptr -> UInt32 in
                                UInt32(bigEndian: ptr.loadUnaligned(as: UInt32.self))
                            }
                            minIntervals[field.identifier - 0x8000] = max(0.20, min(0.25, Double(ms) / 1000.0))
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
                    let targetInterval = burstActive ? Self.burstIntervalSeconds : Self.steadyIntervalSeconds
                    let due = activeSentences.sorted().filter { id in
                        let last = lastSent[id] ?? -.infinity
                        let minReq = min(minIntervals[id] ?? 0.20, 0.25)
                        let required = max(targetInterval, minReq)
                        return tickNow - last >= required
                    }

                    if !due.isEmpty {
                        var emitTarget = rawTarget
                        if let stepResult = stepDriver.advance(toMonotonicTime: tickNow) {
                            emitTarget = stepResult.target
                            if stepResult.didComplete {
                                stateLock.lock()
                                target = stepResult.target
                                stateLock.unlock()
                                triggerFastBurst(seconds: 20.0)
                            }
                            onStepProgress?(stepResult.progress)
                        } else if confirmed && emitTarget.speedKnots < 0.05 {
                            // Subtle continuous micro-variation prevents @ClxADL dead-reckoning freeze
                            // while keeping reported accuracy tight around the exact target.
                            let radius = jitterOn ? 0.65 : 0.18
                            emitTarget = R6X9AccessoryNMEA.applyMicroJitter(to: emitTarget, radiusMeters: radius)
                        }

                        let frame = telemetryProfile.synthesize(
                            for: emitTarget,
                            confirmed: confirmed,
                            microJitterEnabled: jitterOn
                        )
                        let allSentences = R6X9AccessoryNMEA.locationSentences(
                            for: frame.location,
                            hdop: frame.hdop,
                            fixQuality: 2,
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
                            onSnapshot?(snapshot)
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
            let voidMap = R6X9AccessoryNMEA.voidLocationSentences()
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
/// with programmatic `locationd` priority recovery (no manual iOS Settings toggle needed).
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
    @Published public private(set) var stepTransitionProgress: R6X9StepTransitionProgress?

    @Published public private(set) var systemReportedLocation: CLLocation?
    @Published public private(set) var lastKnownRealLocation: R6X9Coordinate?
    @Published public private(set) var isProducedByAccessory: Bool = false
    @Published public private(set) var isSimulatedBySoftware: Bool = false
    @Published public private(set) var isAdoptedByLocationd: Bool = false
    @Published public private(set) var convergenceDistanceMeters: Double?
    @Published public private(set) var locationAuthStatus: CLAuthorizationStatus = .notDetermined

    @Published public var steppedTransitionEnabled: Bool = true
    @Published public var stepDistanceKm: Double = 5.0
    @Published public var stepIntervalSeconds: Double = 0.55
    @Published public var microJitterEnabled: Bool = false {
        didSet { activeSession?.setMicroJitterEnabled(microJitterEnabled) }
    }

    public var isSimulating: Bool { status == .active }
    public var isTransitioning: Bool {
        (stepTransitionProgress?.isActive == true) || (activeSession?.isTransitioning == true)
    }
    public var transportBackendName: String { "CoreAccessories iAP2 / MFi-v3" }

    private static let recoveryCooldownSeconds: TimeInterval = 45.0
    /// Mandatory 12-second Grace Period after `StepTransition COMPLETED` during which Anti-Snapback is blocked.
    private static let postStepGraceSeconds: TimeInterval = 12.0
    private static let maxRecoveriesPerTarget: Int = 2
    /// Require 4 consecutive non-accessory readings (~10–12s) with Δ > 500m before treating as true snapback.
    private static let requiredConsecutiveSnapbackReadings: Int = 4
    private static let snapbackDistanceThresholdMeters: Double = 500.0

    private let mfiLoader: R6X9MFiCredentialLoader
    private let clManager = CLLocationManager()
    private var backgroundActivitySession: AnyObject?
    private var activeSession: R6X9RealAccessorySession?
    private var currentTarget: R6X9Coordinate?
    private var subscriptionPulseTask: Task<Void, Never>?
    private var lockWatchdogTask: Task<Void, Never>?
    private var isPreviewingRealLocation: Bool = false
    private var lastAccessoryVerticalAccuracy: Double?
    private var consecutiveVertAccIncreases: Int = 0
    private var lastAccessoryReportedCoord: CLLocationCoordinate2D?
    private var lastAcceptedStepCoordinate: R6X9Coordinate?
    private var lastSnapbackRecoveryAt: TimeInterval = 0
    private var lastStepCompletedAt: TimeInterval = 0
    private var recoveryAttemptsForCurrentTarget: Int = 0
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

    /// Starts lightweight real-GPS preview while simulation is idle so the map displays the user's true position.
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
        // Fail-Closed Cryptographic License Gate: never start MFi transport without verified server-signed Keychain session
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

        // Pause idle real-GPS polling briefly before MFi auth completes so internal GNSS doesn't fight acquisition.
        if isPreviewingRealLocation {
            clManager.stopUpdatingLocation()
        }

        cancelWatchdogs()
        activeSession?.stop()
        activeSession = nil

        status = .connecting
        linkState = .openingChannel
        statusDetail = "Connecting Virtual MFi GPS..."
        currentTarget = coordinate
        isAuthenticated = false
        isSubscribedByLocationd = false
        isAdoptedByLocationd = false
        resetDeadReckoningTracker()
        resetRecoveryBudgetForNewTarget()

        let cachedCLCoord = clManager.location.map { R6X9Coordinate($0.coordinate, altitude: $0.altitude) }
        let fallbackOrigin = lastKnownRealLocation
            ?? systemReportedLocation.map { R6X9Coordinate($0.coordinate, altitude: $0.altitude) }
            ?? cachedCLCoord
            ?? currentTarget
        let jumpAtStart = fallbackOrigin?.distance(to: coordinate) ?? 0.0
        let shouldStepOnStart = (steppedTransitionEnabled || jumpAtStart > 15_000.0) && fallbackOrigin != nil
        let originForStep: R6X9Coordinate? = shouldStepOnStart ? fallbackOrigin : nil

        let initialTarget = R6X9AccessoryTarget(coordinate: coordinate)
        let session = R6X9RealAccessorySession(
            initialTarget: initialTarget,
            stepOrigin: originForStep,
            stepDistanceMeters: stepDistanceKm * 1000.0,
            stepIntervalSeconds: stepIntervalSeconds,
            microJitterEnabled: microJitterEnabled
        )
        session.setFallbackRealLocation(lastKnownRealLocation ?? cachedCLCoord)
        stepTransitionProgress = session.initialStepProgress()
        if let initialStep = stepTransitionProgress {
            R6X9DiscordLogger.shared.log(
                .iap2,
                String(format: "StepTransition ARMED (start) | steps=%d | dist=%.1fkm", initialStep.totalSteps, initialStep.totalDistanceMeters / 1000.0)
            )
        }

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
                    convergenceMeters: self.convergenceDistanceMeters
                )
            }
        }

        session.onStepProgress = { [weak self] progress in
            Task { @MainActor [weak self] in
                guard let self, self.activeSession?.sessionID == session.sessionID else { return }
                if progress.isActive {
                    self.stepTransitionProgress = progress
                } else {
                    self.stepTransitionProgress = nil
                    self.lastStepCompletedAt = ProcessInfo.processInfo.systemUptime
                    // Immediately reset reference anchor to the arrived destination so Anti-Snapback
                    // can NEVER rewind to an old intermediate step (e.g. 65.9 km behind).
                    self.lastAcceptedStepCoordinate = progress.destination
                    self.consecutiveSnapbackReadings = 0
                    R6X9DiscordLogger.shared.log(
                        .iap2,
                        "StepTransition COMPLETED | arrived at \(progress.destination.formattedString) | anchor reset"
                    )
                }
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
                // Programmatically re-trigger 0xFFFA subscription without user intervention
                self.nudgeCoreLocation(renewSession: true)
            }
        }

        activeSession = session
        session.start(mfiSigner: signer)

        do {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                self.pendingAuthContinuation = cont
                Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 8_000_000_000)
                    guard let self, let pending = self.pendingAuthContinuation else { return }
                    self.pendingAuthContinuation = nil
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

            status = .active
            statusDetail = "MFi External GPS Active"
            R6X9DiscordLogger.shared.log(.iap2, "Virtual MFi GPS STARTED | target=\(coordinate.formattedString)")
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
        // Fail-Closed runtime check: if Keychain license was deleted/tampered mid-session, lock down immediately
        guard R6X9SecurityVault.verifyActiveSessionAuthorization() else {
            Task { @MainActor [weak self] in
                await self?.stopSimulation()
                NotificationCenter.default.post(name: R6X9SecurityVault.authorizationRevokedNotification, object: nil)
            }
            return
        }

        let movedFar = currentTarget.map { $0.distance(to: coordinate) > 50.0 } ?? true
        currentTarget = coordinate
        if fastSwitch || movedFar {
            resetRecoveryBudgetForNewTarget()
        }
        let target = R6X9AccessoryTarget(
            coordinate: coordinate,
            speedMetersPerSecond: speedMetersPerSecond,
            headingDegrees: headingDegrees
        )
        activeSession?.updateTarget(
            target,
            steppedEnabled: steppedTransitionEnabled && fastSwitch,
            stepDistanceMeters: stepDistanceKm * 1000.0,
            stepIntervalSeconds: stepIntervalSeconds,
            triggerBurst: fastSwitch
        )
    }

    public func triggerFastBurst() {
        isFastBursting = true
        activeSession?.triggerFastBurst(seconds: 15.0)
    }

    public func stopSimulation() async {
        cancelWatchdogs()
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
        stepTransitionProgress = nil
        resetDeadReckoningTracker()
        R6X9DiscordLogger.shared.log(.iap2, "Virtual MFi GPS STOPPED | frames=\(framesSent)")

        // Resume showing user's real location cleanly on the map once stopped
        if isPreviewingRealLocation {
            try? await Task.sleep(nanoseconds: 500_000_000)
            startRealLocationPreview()
        }
    }

    // MARK: - Programmatic CoreLocation Priority & Anti-Snapback Watchdog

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
                try? await Task.sleep(nanoseconds: attempt == 1 ? 1_200_000_000 : 1_800_000_000)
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
            // Continuous programmatic priority maintenance + Fail-Closed license integrity watchdog
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 6_000_000_000)
                guard !Task.isCancelled, let self, self.isSimulating else { return }

                if !R6X9SecurityVault.verifyActiveSessionAuthorization() {
                    await self.stopSimulation()
                    NotificationCenter.default.post(name: R6X9SecurityVault.authorizationRevokedNotification, object: nil)
                    return
                }

                if self.isTransitioning { continue }
                let now = ProcessInfo.processInfo.systemUptime
                if (now - self.lastStepCompletedAt) < Self.postStepGraceSeconds { continue }

                if !self.isAdoptedByLocationd {
                    self.activeSession?.triggerFastBurst(seconds: 12.0)
                    if (now - self.lastSnapbackRecoveryAt) >= Self.recoveryCooldownSeconds {
                        self.nudgeCoreLocation(renewSession: false)
                    }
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

    /// Programmatically re-elevates `locationd`'s external-accessory GPS priority without dropping
    /// the iAP2 link or switching to `NearestTenMeters` (which would trigger Wi-Fi/Cell fusion).
    private func nudgeCoreLocation(renewSession: Bool) {
        let auth = clManager.authorizationStatus
        guard auth == .authorizedAlways || auth == .authorizedWhenInUse else {
            startLocationMonitoring()
            return
        }
        // Never disturb an active external-GPS lock or an in-progress stepped transition
        guard !isTransitioning else { return }
        if renewSession, !isProducedByAccessory, #available(iOS 17.0, *), UIApplication.shared.applicationState != .background {
            (backgroundActivitySession as? CLBackgroundActivitySession)?.invalidate()
            backgroundActivitySession = CLBackgroundActivitySession()
        }
        clManager.desiredAccuracy = kCLLocationAccuracyBest
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
            guard let self, self.isSimulating else { return }
            self.clManager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
            self.clManager.startUpdatingLocation()
        }
    }

    private func resetRecoveryBudgetForNewTarget() {
        recoveryAttemptsForCurrentTarget = 0
        lastAcceptedStepCoordinate = nil
        lastSnapbackRecoveryAt = 0
        lastStepCompletedAt = 0
        consecutiveSnapbackReadings = 0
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

        // Measure delta against the CURRENTLY EMITTED STEP (not the distant final destination)
        let currentStepCoord = stepTransitionProgress?.currentCoordinate
            ?? activeSession?.currentStepCoordinate()
            ?? currentTarget
        guard isSimulating, let expected = currentStepCoord else { return }
        let errorMeters = location.distance(from: CLLocation(latitude: expected.latitude, longitude: expected.longitude))
        convergenceDistanceMeters = errorMeters

        let isFresh = abs(location.timestamp.timeIntervalSinceNow) < 10.0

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

            // Monotonically ratchet the furthest accepted step toward the final destination
            if isFresh, !isDeadReckoningFrozen, let dest = currentTarget {
                let accepted = R6X9Coordinate(location.coordinate, altitude: location.altitude)
                if let prevAccepted = lastAcceptedStepCoordinate {
                    if accepted.distance(to: dest) <= prevAccepted.distance(to: dest) + 500.0 {
                        lastAcceptedStepCoordinate = accepted
                    }
                } else {
                    lastAcceptedStepCoordinate = accepted
                }
            }
        } else {
            resetDeadReckoningTracker()
        }

        // 1. NEVER trigger Anti-Snapback StepRecovery while a StepTransition is actively running
        if isTransitioning {
            consecutiveSnapbackReadings = 0
            if produced && isFresh && !isDeadReckoningFrozen {
                isAdoptedByLocationd = true
                activeSession?.markCoreLocationConfirmed(true)
            }
            return
        }

        // Measure snapback strictly against the current final target once transition has finished
        let finalTarget = currentTarget ?? expected
        let deltaToFinalMeters = location.distance(from: CLLocation(latitude: finalTarget.latitude, longitude: finalTarget.longitude))
        let confirmed = produced && isFresh && !isDeadReckoningFrozen && deltaToFinalMeters <= 150.0

        if confirmed {
            consecutiveSnapbackReadings = 0
            lastAcceptedStepCoordinate = finalTarget
            if !isAdoptedByLocationd {
                isAdoptedByLocationd = true
                activeSession?.markCoreLocationConfirmed(true)
                isFastBursting = false
            }
            return
        }

        // If still produced by accessory or within 500m of final target, do NOT count as snapback
        if produced && !isDeadReckoningFrozen {
            consecutiveSnapbackReadings = 0
            return
        }

        if !produced && deltaToFinalMeters <= Self.snapbackDistanceThresholdMeters {
            consecutiveSnapbackReadings = 0
            return
        }

        let now = ProcessInfo.processInfo.systemUptime

        // 2. Mandatory 12-second Grace Period after StepTransition COMPLETED — never run Anti-Snapback inside it
        if lastStepCompletedAt > 0 && (now - lastStepCompletedAt) < Self.postStepGraceSeconds {
            consecutiveSnapbackReadings = 0
            return
        }

        // 3. Debounce: require 4 consecutive non-accessory readings (~10–12s) with Δ > 500m vs final target
        if !produced && deltaToFinalMeters > Self.snapbackDistanceThresholdMeters {
            consecutiveSnapbackReadings += 1
        } else if isDeadReckoningFrozen {
            consecutiveSnapbackReadings += 1
        } else {
            consecutiveSnapbackReadings = 0
            return
        }

        activeSession?.triggerFastBurst(seconds: 15.0)

        guard consecutiveSnapbackReadings >= Self.requiredConsecutiveSnapbackReadings else {
            return
        }

        isAdoptedByLocationd = false
        activeSession?.markCoreLocationConfirmed(false)

        // 4. Respect 45s cooldown and max 2 recoveries per target
        guard recoveryAttemptsForCurrentTarget < Self.maxRecoveriesPerTarget,
              (now - lastSnapbackRecoveryAt) >= Self.recoveryCooldownSeconds else {
            return
        }

        consecutiveSnapbackReadings = 0
        lastSnapbackRecoveryAt = now
        recoveryAttemptsForCurrentTarget += 1

        // 5. Forward-only recovery: only step forward if lastAcceptedStepCoordinate is genuinely behind destination
        //    (after StepTransition COMPLETED, lastAcceptedStepCoordinate is reset to finalTarget, so it holds steadily).
        if !produced, let dest = currentTarget, let forwardAnchor = lastAcceptedStepCoordinate {
            let remainingMeters = forwardAnchor.distance(to: dest)
            let recoveryThreshold = min(max(1_500.0, stepDistanceKm * 1000.0), 10_000.0)
            if remainingMeters > recoveryThreshold,
               activeSession?.startForwardStepRecovery(
                   from: forwardAnchor,
                   to: dest,
                   stepDistanceMeters: stepDistanceKm * 1000.0,
                   stepIntervalSeconds: stepIntervalSeconds
               ) == true {
                R6X9DiscordLogger.shared.log(
                    .iap2,
                    String(
                        format: "Anti-Snapback ForwardRecovery ARMED (%d/%d) | remaining=%.1fkm",
                        recoveryAttemptsForCurrentTarget,
                        Self.maxRecoveriesPerTarget,
                        remainingMeters / 1000.0
                    )
                )
                return
            }
        }

        // Hold final destination steadily at 4–5 Hz & gently re-assert navigation priority without rewinding
        R6X9DiscordLogger.shared.log(
            .iap2,
            String(
                format: "Anti-Snapback HoldTarget (%d/%d) | delta=%.1fm",
                recoveryAttemptsForCurrentTarget,
                Self.maxRecoveriesPerTarget,
                deltaToFinalMeters
            )
        )
        nudgeCoreLocation(renewSession: isDeadReckoningFrozen || !produced)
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
