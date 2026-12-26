//
//  AccessoryLocationManager.swift
//  r6x9
//

import Combine
import CoreLocation
import ExternalAccessory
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
    public var droppedInvalidFrames: UInt64 = 0
    public var lastError: String? = nil
    public var sessionState: String = "idle"
    public var lastSuccessfulTransmissionAt: Date? = nil
    public var lastTransportEvent: String? = nil
    public var reconnectCount: Int = 0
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
    private var sessionLoopExited: Bool = true
    private var isSessionOfficiallySubscribed: Bool = false
    // Note: `fastBurstUntil` was audited and removed from timing because `steadyIntervalSeconds` (0.20s / 5 Hz)
    // exclusively governed `pollSlice` and `due`; public compatibility properties remain as safe no-ops.
    private var lastEmittedUTCEpoch: TimeInterval = 0
    private var lastEmittedMonotonicUptime: TimeInterval = 0
    private var lastEmittedFrameReference: R6X9NMEAFrameReference?
    private var emittedFrameSequence: UInt64 = 0
    private var activeTrajectory: R6X9StepTransitionTrajectory?
    private var activeTrajectoryStartedAt: TimeInterval?
    private var lastEmittedTrajectoryStep: Int = 0
    private var pendingKinematicAnchorReset: Bool = false
    private var lastTargetUpdatedAt: TimeInterval = 0
    private var activeLink: R6X9RealIAP2Link?
    private var activeSocket: RLStreamSocket?
    private var activeTransport: RLVirtualAccessoryTransport?

    public var onSnapshot: (@Sendable (R6X9AccessorySessionSnapshot) -> Void)?
    public var onSentencesEmitted: (@Sendable ([String], Bool, UInt64, Date) -> Void)?
    public var onFrameDiagnostics: (@Sendable (R6X9NMEAFrameDiagnostics) -> Void)?
    public var onTrajectoryProgress: (@Sendable (UUID, R6X9StepTransitionProgress?) -> Void)?
    public var onLifecycleEvent: (@Sendable (String, Bool) -> Void)?
    public var onAuthenticated: (@Sendable () -> Void)?
    public var onLocationSubscribed: (@Sendable () -> Void)?
    public var onLocationStopped: (@Sendable () -> Void)?

    public init(initialTarget: R6X9AccessoryTarget, microJitterEnabled: Bool) {
        self.target = initialTarget
        self.microJitterEnabled = microJitterEnabled
        self.lastTargetUpdatedAt = Self.monotonicNow
    }

    private static var monotonicNow: TimeInterval {
        ProcessInfo.processInfo.systemUptime
    }

    private struct CandidateUTCTimestamp {
        let date: Date
        let epoch: TimeInterval
        let monotonicNow: TimeInterval
        let requiresEpochReanchor: Bool
    }

    /// Computes a candidate UTC timestamp without mutating `lastEmittedUTCEpoch` or `lastEmittedMonotonicUptime`.
    /// Callers commit those values only after frame validation and transport send succeed.
    private func computeCandidateUTCTimestamp(
        nowWall: TimeInterval = Date().timeIntervalSince1970,
        nowMono: TimeInterval = R6X9RealAccessorySession.monotonicNow
    ) -> CandidateUTCTimestamp {
        stateLock.lock()
        defer { stateLock.unlock() }
        if lastEmittedUTCEpoch <= 0 || lastEmittedMonotonicUptime <= 0 {
            return CandidateUTCTimestamp(
                date: Date(timeIntervalSince1970: nowWall),
                epoch: nowWall,
                monotonicNow: nowMono,
                requiresEpochReanchor: false
            )
        }
        let minNext = R6X9AccessoryNMEA.nextDistinctCentisecondEpoch(after: lastEmittedUTCEpoch)
        let monoDt = max(0.01, nowMono - lastEmittedMonotonicUptime)
        let expectedWall = lastEmittedUTCEpoch + monoDt
        if nowWall >= minNext {
            let chosen: TimeInterval
            if nowWall >= expectedWall - 0.25 {
                // Immediately tracks real UTC wall clock (including after >5s iOS sleep or forward NTP jump).
                chosen = nowWall
            } else {
                chosen = min(expectedWall, nowWall + 1.0)
            }
            return CandidateUTCTimestamp(
                date: Date(timeIntervalSince1970: chosen),
                epoch: chosen,
                monotonicNow: nowMono,
                requiresEpochReanchor: false
            )
        } else if (minNext - nowWall) <= 4.5 {
            // Small backward NTP slew (<= 4.5s): preserve strict monotonicity while staying within 5.0s freshness window.
            return CandidateUTCTimestamp(
                date: Date(timeIntervalSince1970: minNext),
                epoch: minNext,
                monotonicNow: nowMono,
                requiresEpochReanchor: false
            )
        } else {
            // Large backward manual clock jump (> 4.5s): re-anchor epoch & kinematic reference cleanly to new wall clock.
            return CandidateUTCTimestamp(
                date: Date(timeIntervalSince1970: nowWall),
                epoch: nowWall,
                monotonicNow: nowMono,
                requiresEpochReanchor: true
            )
        }
    }

    private func nextMonotonicUTCDate() -> Date {
        computeCandidateUTCTimestamp().date
    }

    public func isCurrentlySubscribed() -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return isSessionOfficiallySubscribed && !cancelled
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
        return lastEmittedFrameReference?.coordinate ?? target.r6x9Coordinate
    }

    /// Updates the live emitted NMEA target (coordinate + `$GPRMC` speed/course) seamlessly
    /// inside the active iAP2 session without Void/RST teardown.
    /// `burstSeconds` is kept solely for signature stability; cadence remains fixed at 5 Hz (`0.20s`).
    public func setEmittedTarget(
        _ newTarget: R6X9AccessoryTarget,
        burstSeconds: TimeInterval = 0.0,
        resetKinematicAnchor: Bool = false
    ) {
        _ = burstSeconds
        stateLock.lock()
        activeTrajectory = nil
        activeTrajectoryStartedAt = nil
        lastEmittedTrajectoryStep = 0
        target = newTarget
        lastTargetUpdatedAt = Self.monotonicNow
        if resetKinematicAnchor {
            pendingKinematicAnchorReset = true
        }
        let sock = activeSocket
        stateLock.unlock()
        sock?.nudge()
    }

    /// Arms a continuous, kinematically bounded 7-stage Great-Circle trajectory evaluated at every 5 Hz tick.
    /// Returns `false` if the session is cancelled or no longer subscribed (`0xFFFA`), preventing check-then-act races.
    public func hasActiveTrajectory() -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return activeTrajectory != nil
    }

    @discardableResult
    public func startStepTrajectory(
        _ trajectory: R6X9StepTransitionTrajectory,
        minStageDurationSeconds: TimeInterval = R6X9StepTransitionDriver.stepDurationSeconds,
        reanchorToOrigin: Bool = false
    ) -> Bool {
        stateLock.lock()
        guard !cancelled, isSessionOfficiallySubscribed else {
            stateLock.unlock()
            return false
        }
        var effectiveTrajectory = trajectory
        if reanchorToOrigin {
            lastEmittedFrameReference = nil
            pendingKinematicAnchorReset = true
        } else if let prev = lastEmittedFrameReference {
            let drift = prev.coordinate.distance(to: trajectory.origin)
            if drift > 0.5 && drift <= 250.0 {
                let preservedSpeed = trajectory.peakSpeedMps > 0
                    ? trajectory.peakSpeedMps
                    : R6X9StepTransitionDriver.glideSpeedMetersPerSecond(forTotalDistanceMeters: trajectory.totalDistanceMeters)
                if let reanchored = R6X9StepTransitionDriver.makeSegmentTrajectory(
                    id: trajectory.id,
                    from: prev.coordinate,
                    to: trajectory.destination,
                    glideSpeedMps: preservedSpeed
                ) {
                    effectiveTrajectory = reanchored
                }
            }
        }
        activeTrajectory = effectiveTrajectory
        activeTrajectoryStartedAt = nil
        lastEmittedTrajectoryStep = 0
        if !reanchorToOrigin {
            pendingKinematicAnchorReset = false
        }
        target = R6X9AccessoryTarget(
            latitude: effectiveTrajectory.origin.latitude,
            longitude: effectiveTrajectory.origin.longitude,
            altitude: effectiveTrajectory.origin.altitude,
            speedKnots: 0.0,
            courseDegrees: R6X9AccessoryNMEA.normalizeCourseDegrees(effectiveTrajectory.origin.bearing(to: effectiveTrajectory.destination))
        )
        lastTargetUpdatedAt = Self.monotonicNow
        let sock = activeSocket
        stateLock.unlock()
        sock?.nudge()
        return true
    }

    public func cancelStepTrajectory() {
        stateLock.lock()
        activeTrajectory = nil
        activeTrajectoryStartedAt = nil
        lastEmittedTrajectoryStep = 0
        stateLock.unlock()
    }

    /// Retained for API stability; emission cadence is locked to steady 5 Hz (`0.20s`).
    public func triggerFastBurst(seconds: TimeInterval = 0.0) {
        _ = seconds
    }

    public func start(mfiSigner: RLMFiSigner) {
        stateLock.lock()
        cancelled = false
        isSessionOfficiallySubscribed = false
        lastEmittedUTCEpoch = 0
        lastEmittedMonotonicUptime = 0
        lastEmittedFrameReference = nil
        emittedFrameSequence = 0
        activeTrajectory = nil
        activeTrajectoryStartedAt = nil
        lastEmittedTrajectoryStep = 0
        pendingKinematicAnchorReset = false
        stateLock.unlock()

        sleepCondition.lock()
        sessionLoopExited = false
        sleepCondition.unlock()

        queue.async { [weak self] in
            guard let self else { return }
            defer {
                self.sleepCondition.lock()
                self.sessionLoopExited = true
                self.sleepCondition.broadcast()
                self.sleepCondition.unlock()
            }
            var snap = R6X9AccessorySessionSnapshot(isRunning: true, sessionState: "connecting_transport")
            self.onSnapshot?(snap)
            self.onLifecycleEvent?("Session starting (connecting virtual accessory transport)", false)

            var shouldReconnect = true
            var consecutiveFailures = 0

            while shouldReconnect && !self.isCancelled() {
                self.sleepCondition.lock()
                self.wakeReconnectRequested = false
                self.sleepCondition.unlock()

                var reconnectDelay: TimeInterval = 0.4
                do {
                    let transport = try RLVirtualAccessoryTransport(eventHandler: { [weak self] event, fields in
                        guard let self else { return }
                        let fieldSummary = fields.keys.sorted().map { "\($0)=\(fields[$0] ?? "")" }.joined(separator: ",")
                        let isUrgent = event.contains("rejected")
                            || event.contains("failed")
                            || event.contains("error")
                            || event.contains("closed")
                        let detail = fieldSummary.isEmpty ? event : "\(event) {\(fieldSummary)}"
                        self.onLifecycleEvent?("Transport event: \(detail)", isUrgent)
                    })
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
                        snap.sessionState = "stopped"
                        self.onLifecycleEvent?("Session completed cleanly | txFrames=\(count)", false)
                        shouldReconnect = false
                    case .fatal(let message):
                        snap.lastError = message
                        snap.sessionState = "fatal"
                        self.onLifecycleEvent?("Session FATAL: \(message)", true)
                        shouldReconnect = false
                    case .recoverable(let message, let sentAny, let count):
                        snap.packetsAcknowledged = count
                        snap.lastError = message
                        snap.reconnectCount += 1
                        snap.sessionState = "reconnecting"
                        self.onSnapshot?(snap)
                        if sentAny {
                            consecutiveFailures = 0
                            reconnectDelay = 0.45
                        } else {
                            consecutiveFailures += 1
                            reconnectDelay = min(12.0, 0.45 * pow(2.0, Double(min(consecutiveFailures - 1, 5))))
                        }
                        self.onLifecycleEvent?(
                            String(
                                format: "Session DROP (recoverable #%d) | sentAny=%@ | txFrames=%llu | retryIn=%.2fs | err=%@",
                                snap.reconnectCount,
                                sentAny ? "true" : "false",
                                count,
                                reconnectDelay,
                                message
                            ),
                            true
                        )
                    }
                } catch {
                    let nsErr = error as NSError
                    let isPermanent = (nsErr.domain == "dev.reloc.virtual-accessory" && nsErr.code == 2)
                    consecutiveFailures += 1
                    snap.lastError = error.localizedDescription
                    snap.sessionState = isPermanent ? "fatal" : "reconnecting"
                    self.onSnapshot?(snap)
                    if isPermanent {
                        self.onLifecycleEvent?("Transport FATAL error: \(error.localizedDescription)", true)
                        shouldReconnect = false
                    } else {
                        snap.reconnectCount += 1
                        reconnectDelay = min(12.0, 0.45 * pow(2.0, Double(min(consecutiveFailures - 1, 5))))
                        self.onLifecycleEvent?(
                            String(
                                format: "Transport error (retry #%d in %.2fs): %@",
                                snap.reconnectCount,
                                reconnectDelay,
                                error.localizedDescription
                            ),
                            true
                        )
                    }
                }

                if shouldReconnect && !self.isCancelled() {
                    self.sleepCancellable(reconnectDelay)
                }
            }

            snap.isRunning = false
            if snap.sessionState != "fatal" {
                snap.sessionState = "stopped"
            }
            self.onSnapshot?(snap)
            self.onLifecycleEvent?("Session loop exited | state=\(snap.sessionState) | txFrames=\(snap.packetsAcknowledged)", false)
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

        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.60) { [weak self] in
            self?.forceCloseTransports()
        }
    }

    private func hasSessionLoopExited() -> Bool {
        sleepCondition.lock()
        defer { sleepCondition.unlock() }
        return sessionLoopExited
    }

    /// Requests session stop and waits until the socket loop exits (or `maxWaitSeconds` elapses)
    /// so back-to-back restarts never open two overlapping virtual transports.
    public func stopAndWait(maxWaitSeconds: TimeInterval = 0.90) async {
        stop()
        let deadline = Self.monotonicNow + max(0.05, maxWaitSeconds)
        var forcedClose = false
        let forceAt = Self.monotonicNow + min(0.55, maxWaitSeconds * 0.7)
        while Self.monotonicNow < deadline {
            if hasSessionLoopExited() { return }
            if !forcedClose && Self.monotonicNow >= forceAt {
                forcedClose = true
                forceCloseTransports()
            }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        forceCloseTransports()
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
            shouldCancel: { [weak self] in self?.isCancelled() ?? true },
            emit: { [weak self] event, fields in
                let info = fields.keys.sorted().map { "\($0)=\(fields[$0] ?? "")" }.joined(separator: ",")
                let urgent = (event == "retransmit")
                self?.onLifecycleEvent?("iAP2 link \(event)\(info.isEmpty ? "" : " {\(info)}")", urgent)
            }
        )

        stateLock.lock()
        activeLink = link
        activeSocket = socket
        coreLocationConfirmed = false
        stateLock.unlock()

        defer {
            link.close()
            stateLock.lock()
            isSessionOfficiallySubscribed = false
            activeTrajectory = nil
            activeTrajectoryStartedAt = nil
            activeLink = nil
            activeSocket = nil
            stateLock.unlock()
        }

        do {
            try link.handshake()
            snapshot.linkReady = true
            snapshot.sessionState = "handshake_ready"
            onSnapshot?(snapshot)
            onLifecycleEvent?("iAP2 handshake_ready", false)

            let authDeadline = Self.monotonicNow + 12.0
            var activeSentences = Set<UInt16>()
            var lastSent: [UInt16: TimeInterval] = [:]
            var lastPacketSnapshotAt: TimeInterval = 0
            var consecutiveBlockedFrames: Int = 0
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
                        snapshot.sessionState = "identified"
                        onSnapshot?(snapshot)
                        onLifecycleEvent?("iAP2 IdentificationAccepted (0x1D02)", false)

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
                        snapshot.sessionState = "authenticated"
                        onSnapshot?(snapshot)
                        onLifecycleEvent?("iAP2 MFi AuthenticationSucceeded (0xAA05)", false)
                        onAuthenticated?()

                    case 0xAA04: // AuthenticationFailed
                        throw R6X9RealIAP2Error.protocolError("MFi-v3 authentication rejected by iOS (0xAA04)")

                    case 0xFFFA: // StartLocationInformation
                        activeSentences = Set(
                            fields.compactMap { field -> UInt16? in
                                guard field.data.isEmpty else { return nil }
                                switch field.identifier {
                                case 1, 11, 17: return 1 // GPGGA
                                case 2, 12, 18: return 2 // GPRMC
                                default: return nil
                                }
                            }
                        )
                        if activeSentences.isEmpty {
                            activeSentences = [1, 2]
                        }
                        lastSent.removeAll()
                        consecutiveBlockedFrames = 0
                        stateLock.lock()
                        isSessionOfficiallySubscribed = snapshot.linkReady && snapshot.identified && snapshot.authenticated && !activeSentences.isEmpty
                        lastEmittedFrameReference = nil
                        lastEmittedUTCEpoch = 0
                        lastEmittedMonotonicUptime = 0
                        emittedFrameSequence = 0
                        activeTrajectoryStartedAt = nil
                        lastEmittedTrajectoryStep = 0
                        pendingKinematicAnchorReset = false
                        stateLock.unlock()
                        snapshot.activeSentences = activeSentences.sorted()
                        snapshot.sessionState = "streaming"
                        onSnapshot?(snapshot)
                        onLifecycleEvent?("iAP2 StartLocationInformation (0xFFFA) | sentences=\(snapshot.activeSentences)", true)
                        onLocationSubscribed?()

                    case 0xFFFC: // StopLocationInformation
                        activeSentences.removeAll()
                        consecutiveBlockedFrames = 0
                        stateLock.lock()
                        isSessionOfficiallySubscribed = false
                        activeTrajectory = nil
                        activeTrajectoryStartedAt = nil
                        lastEmittedTrajectoryStep = 0
                        lastEmittedFrameReference = nil
                        lastEmittedUTCEpoch = 0
                        lastEmittedMonotonicUptime = 0
                        pendingKinematicAnchorReset = false
                        stateLock.unlock()
                        snapshot.activeSentences = []
                        snapshot.sessionState = "location_stopped"
                        onSnapshot?(snapshot)
                        onLifecycleEvent?("iAP2 StopLocationInformation (0xFFFC) — NMEA emission PAUSED", true)
                        onLocationStopped?()

                    default:
                        break
                    }
                }

                let subscriptionActive = snapshot.linkReady && snapshot.identified && snapshot.authenticated && !activeSentences.isEmpty
                if subscriptionActive && !isCancelled() {
                    let tickNow = Self.monotonicNow
                    let due = activeSentences.sorted().filter { id in
                        let last = lastSent[id] ?? -.infinity
                        return tickNow - last >= Self.steadyIntervalSeconds
                    }

                    if !due.isEmpty {
                        let wallNowDate = Date()
                        stateLock.lock()
                        let confirmed = coreLocationConfirmed
                        let jitterOn = microJitterEnabled
                        let rawTarget = target
                        var prevRef = lastEmittedFrameReference
                        var prevEpochSnapshot: TimeInterval? = lastEmittedUTCEpoch > 0 ? lastEmittedUTCEpoch : nil
                        let trajectory = activeTrajectory
                        var trajStartedAt = activeTrajectoryStartedAt
                        let anchorResetRequested = pendingKinematicAnchorReset
                        let targetUpdatedAtSnapshot = lastTargetUpdatedAt
                        let nextFrameSeq = emittedFrameSequence &+ 1
                        stateLock.unlock()

                        let candidateUTC = computeCandidateUTCTimestamp(
                            nowWall: wallNowDate.timeIntervalSince1970,
                            nowMono: tickNow
                        )
                        var isAnchorReset = anchorResetRequested
                        if candidateUTC.requiresEpochReanchor {
                            onLifecycleEvent?("NMEA UTC backward clock jump >4.5s — re-anchoring epoch & kinematic frame", true)
                            prevRef = nil
                            prevEpochSnapshot = nil
                            isAnchorReset = true
                        }
                        let utcDate = candidateUTC.date
                        let utcEpoch = candidateUTC.epoch
                        let actualIntervalSeconds = prevRef.map { max(0.0, tickNow - $0.monotonicUptime) } ?? 0.0
                        let utcIntervalSeconds = prevRef.map { max(0.0, utcEpoch - $0.utcEpoch) } ?? 0.0
                        let subscriptionStateDesc = "subscribed(link=\(snapshot.linkReady),ident=\(snapshot.identified),auth=\(snapshot.authenticated),sentences=\(activeSentences.sorted()))"

                        var emitTarget = rawTarget
                        var pendingTrajStartCommit: TimeInterval? = nil
                        var committedTrajectoryStep: Int = 0
                        var shouldSettleStoppedMovingTarget = false
                        var trajectoryProgressUpdate: R6X9StepTransitionProgress? = nil
                        var completedTrajectory: R6X9StepTransitionTrajectory? = nil
                        var shouldEmitProgressUpdate = false

                        if let traj = trajectory {
                            isAnchorReset = false
                            if prevRef == nil {
                                // Emit stationary origin anchor as Frame #1 and commit start timestamp after send
                                emitTarget = R6X9AccessoryTarget(
                                    latitude: traj.origin.latitude,
                                    longitude: traj.origin.longitude,
                                    altitude: traj.origin.altitude,
                                    speedKnots: 0.0,
                                    courseDegrees: R6X9AccessoryNMEA.normalizeCourseDegrees(traj.origin.bearing(to: traj.destination))
                                )
                                pendingTrajStartCommit = tickNow
                                committedTrajectoryStep = 0
                                shouldEmitProgressUpdate = true
                                trajectoryProgressUpdate = R6X9StepTransitionProgress(
                                    trajectoryID: traj.id,
                                    currentCoordinate: traj.origin,
                                    destination: traj.destination,
                                    currentStep: 1,
                                    totalSteps: traj.totalSteps,
                                    remainingDistanceMeters: traj.totalDistanceMeters,
                                    totalDistanceMeters: traj.totalDistanceMeters,
                                    headingDegrees: emitTarget.courseDegrees,
                                    isActive: true,
                                    continuousFraction: 0.0
                                )
                            } else {
                                let startUptime: TimeInterval
                                if let existingStart = trajStartedAt {
                                    startUptime = existingStart
                                } else {
                                    startUptime = max(prevRef!.monotonicUptime, tickNow - Self.steadyIntervalSeconds)
                                    trajStartedAt = startUptime
                                    pendingTrajStartCommit = startUptime
                                }
                                let elapsed = max(0.0, tickNow - startUptime)
                                let sample = traj.sample(atElapsedSeconds: elapsed)
                                let dtForSpeed = max(0.01, utcIntervalSeconds > 0 ? utcIntervalSeconds : actualIntervalSeconds)
                                let stepMeters = prevRef!.coordinate.distance(to: sample.coordinate)
                                let rawSpeedMps = stepMeters / dtForSpeed
                                isAnchorReset = false
                                let derivedSpeedKnots = min(
                                    R6X9AccessoryNMEA.maxValidNMEASpeedKnots,
                                    rawSpeedMps * R6X9AccessoryNMEA.knotsPerMeterPerSecond
                                )
                                let derivedCourse = stepMeters >= 0.05
                                    ? R6X9AccessoryNMEA.normalizeCourseDegrees(prevRef!.coordinate.bearing(to: sample.coordinate))
                                    : R6X9AccessoryNMEA.normalizeCourseDegrees(sample.instantaneousCourseDegrees)
                                committedTrajectoryStep = sample.isCompleted ? 0 : sample.currentStep
                                emitTarget = R6X9AccessoryTarget(
                                    latitude: sample.coordinate.latitude,
                                    longitude: sample.coordinate.longitude,
                                    altitude: sample.coordinate.altitude,
                                    speedKnots: derivedSpeedKnots,
                                    courseDegrees: derivedCourse
                                )
                                shouldEmitProgressUpdate = true
                                if sample.isCompleted {
                                    completedTrajectory = traj
                                    trajectoryProgressUpdate = nil
                                } else {
                                    trajectoryProgressUpdate = R6X9StepTransitionProgress(
                                        trajectoryID: traj.id,
                                        currentCoordinate: sample.coordinate,
                                        destination: traj.destination,
                                        currentStep: sample.currentStep,
                                        totalSteps: sample.totalSteps,
                                        remainingDistanceMeters: sample.remainingDistanceMeters,
                                        totalDistanceMeters: traj.totalDistanceMeters,
                                        headingDegrees: derivedCourse,
                                        isActive: true,
                                        continuousFraction: sample.fractionCompleted
                                    )
                                }
                            }
                        } else if isAnchorReset {
                            emitTarget.speedKnots = 0.0
                            emitTarget.courseDegrees = R6X9AccessoryNMEA.normalizeCourseDegrees(emitTarget.courseDegrees)
                        } else if rawTarget.speedKnots > 0.05 {
                            if let prev = prevRef {
                                let dtForMotion = max(0.01, utcIntervalSeconds > 0 ? utcIntervalSeconds : actualIntervalSeconds)
                                let sinceTargetUpdate = max(0.0, tickNow - targetUpdatedAtSnapshot)
                                let maxCoastAge: TimeInterval = rawTarget.speedKnots <= 2.5 ? 1.15 : 0.38
                                let courseNorm = R6X9AccessoryNMEA.normalizeCourseDegrees(rawTarget.courseDegrees)
                                var nextCoord = prev.coordinate
                                if sinceTargetUpdate <= maxCoastAge {
                                    let speedMps = rawTarget.speedKnots / R6X9AccessoryNMEA.knotsPerMeterPerSecond
                                    let projected = rawTarget.r6x9Coordinate.offset(
                                        distanceMeters: speedMps * sinceTargetUpdate,
                                        bearingDegrees: courseNorm
                                    )
                                    let projDist = prev.coordinate.distance(to: projected)
                                    // Avoid stepping backward when a moving source decelerates or overshoots slightly.
                                    if projDist >= 0.02 && R6X9AccessoryNMEA.shortestAngularDifferenceDegrees(prev.coordinate.bearing(to: projected), courseNorm) > 90.0 {
                                        nextCoord = prev.coordinate
                                    } else {
                                        nextCoord = projected
                                    }
                                } else {
                                    // Moving source stopped sending updates: hold smoothly at prev without reversing to rawTarget.
                                    nextCoord = prev.coordinate
                                    shouldSettleStoppedMovingTarget = true
                                }
                                let movedMeters = prev.coordinate.distance(to: nextCoord)
                                let derivedSpeedKnots = min(
                                    R6X9AccessoryNMEA.maxValidNMEASpeedKnots,
                                    (movedMeters / dtForMotion) * R6X9AccessoryNMEA.knotsPerMeterPerSecond
                                )
                                let derivedCourse = movedMeters >= 0.05
                                    ? R6X9AccessoryNMEA.normalizeCourseDegrees(prev.coordinate.bearing(to: nextCoord))
                                    : courseNorm
                                emitTarget = R6X9AccessoryTarget(
                                    latitude: nextCoord.latitude,
                                    longitude: nextCoord.longitude,
                                    altitude: nextCoord.altitude,
                                    speedKnots: derivedSpeedKnots,
                                    courseDegrees: derivedCourse
                                )
                            } else {
                                emitTarget.speedKnots = 0.0
                                emitTarget.courseDegrees = R6X9AccessoryNMEA.normalizeCourseDegrees(rawTarget.courseDegrees)
                            }
                        } else {
                            if let prev = prevRef {
                                let dtForMotion = max(0.01, utcIntervalSeconds > 0 ? utcIntervalSeconds : actualIntervalSeconds)
                                let rawDist = prev.coordinate.distance(to: rawTarget.r6x9Coordinate)
                                let maxPlausibleStep = (R6X9AccessoryNMEA.maxValidNMEASpeedKnots / R6X9AccessoryNMEA.knotsPerMeterPerSecond) * dtForMotion * 0.98
                                if !jitterOn && rawDist >= 0.15 && rawDist <= maxPlausibleStep {
                                    emitTarget.speedKnots = min(
                                        R6X9AccessoryNMEA.maxValidNMEASpeedKnots,
                                        (rawDist / dtForMotion) * R6X9AccessoryNMEA.knotsPerMeterPerSecond
                                    )
                                    emitTarget.courseDegrees = R6X9AccessoryNMEA.normalizeCourseDegrees(
                                        prev.coordinate.bearing(to: rawTarget.r6x9Coordinate)
                                    )
                                } else if rawDist > maxPlausibleStep {
                                    emitTarget.speedKnots = 0.0
                                    emitTarget.courseDegrees = R6X9AccessoryNMEA.normalizeCourseDegrees(emitTarget.courseDegrees)
                                } else {
                                    if jitterOn && emitTarget.speedKnots < 0.05 {
                                        emitTarget = R6X9AccessoryNMEA.applyMicroJitter(to: emitTarget, radiusMeters: 0.20)
                                    }
                                    emitTarget.speedKnots = 0.0
                                    emitTarget.courseDegrees = R6X9AccessoryNMEA.normalizeCourseDegrees(emitTarget.courseDegrees)
                                }
                            } else {
                                if jitterOn && emitTarget.speedKnots < 0.05 {
                                    emitTarget = R6X9AccessoryNMEA.applyMicroJitter(to: emitTarget, radiusMeters: 0.20)
                                }
                                emitTarget.speedKnots = 0.0
                                emitTarget.courseDegrees = R6X9AccessoryNMEA.normalizeCourseDegrees(emitTarget.courseDegrees)
                            }
                        }

                        var frame = telemetryProfile.synthesize(
                            for: emitTarget,
                            confirmed: confirmed,
                            microJitterEnabled: jitterOn && trajectory == nil
                        )
                        if trajectory == nil && !isAnchorReset && jitterOn && emitTarget.speedKnots < 0.05,
                           let prev = prevRef {
                            let jitterDist = prev.coordinate.distance(to: frame.location.r6x9Coordinate)
                            if jitterDist >= 0.05 {
                                frame.location.courseDegrees = R6X9AccessoryNMEA.normalizeCourseDegrees(
                                    prev.coordinate.bearing(to: frame.location.r6x9Coordinate)
                                )
                            }
                        }

                        func handleRejectedFrame(_ baseLogMessage: String) {
                            snapshot.droppedInvalidFrames &+= 1
                            let throttledAt = Self.monotonicNow
                            for id in due { lastSent[id] = throttledAt }
                            consecutiveBlockedFrames += 1
                            var logMessage = baseLogMessage
                            if consecutiveBlockedFrames >= 3 {
                                consecutiveBlockedFrames = 0
                                stateLock.lock()
                                pendingKinematicAnchorReset = true
                                stateLock.unlock()
                                logMessage += " [auto-reanchoring next tick]"
                            }
                            onSnapshot?(snapshot)
                            onLifecycleEvent?(logMessage, true)
                        }

                        if case .failure(let validationErr) = R6X9AccessoryNMEA.validateTarget(
                            frame.location,
                            at: utcDate,
                            previousEpoch: prevEpochSnapshot,
                            now: wallNowDate
                        ) {
                            handleRejectedFrame("NMEA VALIDATION ERROR: \(validationErr.localizedDescription)")
                            continue
                        }

                        let allSentences = R6X9AccessoryNMEA.locationSentences(
                            for: frame.location,
                            at: utcDate,
                            hdop: frame.hdop,
                            fixQuality: 1,
                            satellites: frame.satellites,
                            geoidSeparation: frame.geoidSeparation
                        )
                        let outgoing = due.compactMap { allSentences[$0] }
                        guard !outgoing.isEmpty else { continue }

                        let allValidChecksums = outgoing.allSatisfy { R6X9AccessoryNMEA.verifySentenceChecksum($0) }
                        guard allValidChecksums else {
                            handleRejectedFrame("NMEA CHECKSUM ERROR: malformed sentence skipped")
                            continue
                        }

                        let distFromPrev = prevRef.map { $0.coordinate.distance(to: frame.location.r6x9Coordinate) } ?? 0.0
                        let impliedKnots = (prevRef != nil && utcIntervalSeconds > 0.0)
                            ? (distFromPrev / utcIntervalSeconds) * R6X9AccessoryNMEA.knotsPerMeterPerSecond
                            : 0.0
                        let diagnostics = R6X9NMEAFrameDiagnostics(
                            frameIndex: nextFrameSeq,
                            utcTimestamp: utcDate,
                            nmeaUTCClock: R6X9AccessoryNMEA.utcClockString(for: utcDate),
                            distanceFromPreviousMeters: distFromPrev,
                            declaredSpeedKnots: frame.location.speedKnots,
                            impliedSpeedKnots: impliedKnots,
                            declaredCourseDegrees: frame.location.courseDegrees,
                            actualIntervalSeconds: actualIntervalSeconds,
                            utcIntervalSeconds: utcIntervalSeconds,
                            subscriptionState: subscriptionStateDesc,
                            isSubscribed: subscriptionActive,
                            isAnchorReset: isAnchorReset
                        )

                        if case .failure(let integrityErr) = R6X9AccessoryNMEA.validateFrameConsistency(
                            target: frame.location,
                            utcDate: utcDate,
                            previousFrame: prevRef,
                            actualIntervalSeconds: actualIntervalSeconds,
                            isSubscribed: subscriptionActive,
                            subscriptionState: subscriptionStateDesc,
                            fixQuality: 1,
                            satellites: frame.satellites,
                            hdop: frame.hdop,
                            outgoingSentences: outgoing,
                            isAnchorReset: isAnchorReset,
                            now: wallNowDate
                        ) {
                            handleRejectedFrame("NMEA FRAME BLOCKED: \(integrityErr.localizedDescription) | \(diagnostics.formattedSummary)")
                            continue
                        }

                        let msg = try R6X9AccessoryNMEA.locationMessage(sentences: outgoing)
                        try link.send(msg)
                        consecutiveBlockedFrames = 0
                        let sentAt = Self.monotonicNow
                        let txWallDate = Date()
                        for id in due {
                            let nextBase = lastSent[id].map { $0 + Self.steadyIntervalSeconds } ?? tickNow
                            lastSent[id] = (sentAt - nextBase) < Self.steadyIntervalSeconds ? nextBase : sentAt
                        }
                        stateLock.lock()
                        lastEmittedUTCEpoch = utcEpoch
                        lastEmittedMonotonicUptime = tickNow
                        emittedFrameSequence = nextFrameSeq
                        lastEmittedFrameReference = R6X9NMEAFrameReference(
                            coordinate: frame.location.r6x9Coordinate,
                            utcEpoch: utcEpoch,
                            monotonicUptime: tickNow,
                            speedKnots: frame.location.speedKnots,
                            courseDegrees: frame.location.courseDegrees
                        )
                        if let startCommit = pendingTrajStartCommit,
                           activeTrajectory?.id == trajectory?.id,
                           activeTrajectoryStartedAt == nil {
                            activeTrajectoryStartedAt = startCommit
                        }
                        if isAnchorReset {
                            pendingKinematicAnchorReset = false
                        }
                        lastEmittedTrajectoryStep = trajectory != nil ? committedTrajectoryStep : 0
                        if shouldSettleStoppedMovingTarget && activeTrajectory == nil {
                            target = R6X9AccessoryTarget(
                                latitude: frame.location.latitude,
                                longitude: frame.location.longitude,
                                altitude: frame.location.altitude,
                                speedKnots: 0.0,
                                courseDegrees: frame.location.courseDegrees
                            )
                            lastTargetUpdatedAt = sentAt
                        }
                        if let doneTraj = completedTrajectory, activeTrajectory?.id == doneTraj.id {
                            activeTrajectory = nil
                            activeTrajectoryStartedAt = nil
                            target = R6X9AccessoryTarget(
                                latitude: doneTraj.destination.latitude,
                                longitude: doneTraj.destination.longitude,
                                altitude: doneTraj.destination.altitude,
                                speedKnots: 0.0,
                                courseDegrees: frame.location.courseDegrees
                            )
                            lastTargetUpdatedAt = sentAt
                        }
                        stateLock.unlock()

                        snapshot.packetsAcknowledged &+= 1
                        snapshot.lastSuccessfulTransmissionAt = txWallDate
                        if (sentAt - lastPacketSnapshotAt) >= 1.0 {
                            lastPacketSnapshotAt = sentAt
                            onSnapshot?(snapshot)
                        }
                        onFrameDiagnostics?(diagnostics)
                        if shouldEmitProgressUpdate, let trajID = trajectory?.id {
                            onTrajectoryProgress?(trajID, trajectoryProgressUpdate)
                        }
                        if nextFrameSeq == 1 || isAnchorReset || completedTrajectory != nil || (nextFrameSeq % 20 == 0) {
                            onLifecycleEvent?("NMEA DIAG: \(diagnostics.formattedSummary)", completedTrajectory != nil)
                        }
                        onSentencesEmitted?(outgoing, false, snapshot.packetsAcknowledged, txWallDate)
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
        onLifecycleEvent?("iAP2 flushVoidAndReset (closing session)", false)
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
private final class R6X9SessionGenerationBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: UInt64 = 0

    func current() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    @discardableResult
    func advance() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        value &+= 1
        return value
    }
}

@MainActor
public final class AccessoryLocationManager: NSObject, ObservableObject, R6X9LocationEngineProtocol {
    public let engineType: R6X9EngineType = .virtualAccessory

    @Published public private(set) var status: R6X9EngineStatus = .idle
    @Published public private(set) var statusDetail: String = "Virtual MFi/iAP2 Standby"
    @Published public private(set) var linkState: R6X9IAP2LinkState = .disconnected
    @Published public private(set) var latestNMEASentences: [String] = []
    @Published public private(set) var framesSent: UInt64 = 0
    @Published public private(set) var droppedInvalidFrames: UInt64 = 0
    @Published public private(set) var latestFrameDiagnostics: R6X9NMEAFrameDiagnostics? = nil
    public private(set) var recentFrameDiagnostics: [R6X9NMEAFrameDiagnostics] = []
    /// Retained for API stability; emission cadence is strictly steady 5 Hz (`0.20s`).
    @Published public private(set) var isFastBursting: Bool = false

    @Published public private(set) var isMFiReady: Bool = false
    @Published public private(set) var mfiStatusSummary: String = ""
    @Published public private(set) var isAuthenticated: Bool = false
    @Published public private(set) var isSubscribedByLocationd: Bool = false
    @Published public private(set) var accessoryConnectionState: R6X9AccessoryConnectionState = .unavailable
    @Published public private(set) var locationSourceState: R6X9LocationSourceState = .noValidSource
    @Published public private(set) var lastTransmittedCoordinate: R6X9Coordinate? = nil
    @Published public private(set) var lastReceivedCoordinate: R6X9Coordinate? = nil
    @Published public private(set) var officialEAAccessoryCount: Int = 0
    @Published public private(set) var accessorySessionState: String = "idle"
    @Published public private(set) var lastSuccessfulTransmissionAt: Date? = nil
    @Published public private(set) var accessoryReconnectCount: Int = 0
    @Published public private(set) var lastLocationCallbackTimestamp: Date? = nil
    @Published public private(set) var lastLocationHorizontalAccuracy: Double? = nil
    @Published public private(set) var lastLocationVerticalAccuracy: Double? = nil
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
    /// Temporary A/B test flag: disabled by default so `> 15 km` uses continuous single-session adaptive glide.
    @Published public var forceDirectSessionForLongJump: Bool = false
    /// Configurable adaptive segment length (`2–5 km`, default `3.5 km`) for long-distance transitions.
    @Published public var adaptiveStepSegmentKm: Double = 3.5
    @Published public var stepDistanceKm: Double = 15.0
    @Published public var stepIntervalSeconds: Double = 1.5
    @Published public var microJitterEnabled: Bool = false {
        didSet { activeSession?.setMicroJitterEnabled(microJitterEnabled) }
    }

    public var isSimulating: Bool { status == .active }
    public var isTransitioning: Bool { stepTransitionProgress?.isActive == true }
    private var effectiveLongJumpThresholdMeters: Double {
        let km = stepDistanceKm.isFinite ? max(1.0, stepDistanceKm) : 15.0
        return km * 1_000.0
    }
    private var effectiveMinStageDurationSeconds: TimeInterval {
        stepIntervalSeconds.isFinite ? max(0.20, stepIntervalSeconds) : R6X9StepTransitionDriver.stepDurationSeconds
    }
    private var effectiveAdaptiveSegmentMeters: Double {
        let km = adaptiveStepSegmentKm.isFinite ? adaptiveStepSegmentKm : 3.5
        return min(
            R6X9StepTransitionDriver.maxAdaptiveSegmentMeters,
            max(2_000.0, km * 1_000.0)
        )
    }
    /// True only once iAP2 identification, MFi authentication, and `0xFFFA` subscription are all active.
    public var isOfficialSubscriptionComplete: Bool {
        isSimulating
            && isAuthenticated
            && isSubscribedByLocationd
            && accessoryConnectionState == .connected
            && !activeSubscribedSentences.isEmpty
    }
    /// Strict lock check: Green ONLY when session is connected AND CoreLocation reports `isProducedByAccessory && Δ < 100m`.
    public var isVerifiedLocked: Bool {
        isSimulating
            && accessoryConnectionState == .connected
            && !isTransitioning
            && locationSourceState == .accessoryAccepted
            && isProducedByAccessory
            && (convergenceDistanceMeters ?? .infinity) < 100.0
    }
    public var transportBackendName: String { "CoreAccessories iAP2 / MFi-v3" }

    /// Supplied by `R6X9AppState` so `NMEA summary` logs `tunnel=UP/DOWN`.
    public var tunnelStatusProvider: (() -> Bool)?
    /// Fired when a 7-step `StepTransition` finishes at its destination (for Dynamic Island Toast).
    public var onStepTransitionArrived: ((R6X9Coordinate) -> Void)?

    private struct PendingRecoveryAttempt: Equatable {
        let attempt: Int
        let phaseGeneration: UInt64
        let startedUptime: TimeInterval
        let startedWallAt: Date
    }

    private static let postTransitionGraceSeconds: TimeInterval = 12.0
    private static let recoveryOutcomeSettleSeconds: TimeInterval = 2.5
    private static let recoveryAttemptMaxWaitSeconds: TimeInterval = 10.0
    private static let hopSubscriptionTimeoutSeconds: TimeInterval = 6.0
    private static let hopLockTimeoutSeconds: TimeInterval = 8.0
    private static let hopDwellAfterLockSeconds: TimeInterval = 2.0
    private static let hopSwitchPauseNanoseconds: UInt64 = 300_000_000
    private static let waitingSystemLockDiagnosticTimeoutSeconds: TimeInterval = 15.0
    private static let adaptiveSegmentLockTimeoutSeconds: TimeInterval = 8.0
    private static let bootstrapLockTimeoutSeconds: TimeInterval = 8.0
    private static let adaptiveMaxTimeoutsAtMinStep: Int = 2
    private static let adaptiveShortBudgetSeconds: TimeInterval = 420.0
    private static let adaptiveMaxBudgetSeconds: TimeInterval = 2_400.0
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
    private var activeStepTransitionID: UUID? = nil
    private var activeTransitionStartedAt: TimeInterval = 0
    private var activeTransitionDestination: R6X9Coordinate? = nil
    private var lastLoggedTransitionStage: Int = 0
    private var currentTarget: R6X9Coordinate?
    private var hadKnownOriginAtSessionStart: Bool = false
    private var authTimeoutTask: Task<Void, Never>?
    private var nudgeTask: Task<Void, Never>?
    private var recoveryRestartTask: Task<Void, Never>?
    private var subscriptionPulseTask: Task<Void, Never>?
    private var lockWatchdogTask: Task<Void, Never>?
    private var isPreviewingRealLocation: Bool = false
    private var lastAccessoryVerticalAccuracy: Double?
    private var consecutiveVertAccIncreases: Int = 0
    private var lastAccessoryReportedCoord: CLLocationCoordinate2D?
    private var lastStepCompletedAt: TimeInterval = 0
    private var lastSnapbackRecoveryAt: TimeInterval = 0
    private var lastLocationCallbackAt: TimeInterval = 0
    private var lastLocationReceivedWallAt: Date? = nil
    private var lastWatchdogSampleAt: TimeInterval = 0
    private var activeSubscribedSentences: [UInt16] = []
    private var recoveryAttemptsForCurrentTarget: Int = 0
    private var hasUnadoptedHoldForCurrentTarget: Bool = false
    private var loggedHoldRecoveryExhausted: Bool = false
    private var loggedRecoveryHaltedNoAccessory: Bool = false
    private var pendingAttemptOutcomeCheck: Int? = nil
    private var activeRecoveryAttempt: PendingRecoveryAttempt? = nil
    private var activePhaseWallStart: Date = .distantPast
    private var isRecoveryAttemptInFlight: Bool = false
    private var isHopSessionSwitching: Bool = false
    private var isLocationMonitorActive: Bool = false
    private var lastDeltaToEmittedMeters: Double? = nil
    private var lastDeadReckoningFrozen: Bool = false
    private var activeTargetBranchLabel: String = "idle"
    private var activeInitialJumpMeters: Double = 0.0
    private var waitingForSystemLockSince: TimeInterval = 0
    private var loggedWaitingSystemLockTimeout: Bool = false
    private var directLongJumpTask: Task<Void, Never>?
    private var activeDiagnosticModeLabel: String = "DIRECT_LE15KM"
    private var loggedDecisiveOutcomeForTarget: Bool = false
    private var lastCertAuthError: String? = nil
    private var activeSessionReusedForTransition: Bool = true
    private var transitionStartTxAck: UInt64 = 0
    private var transitionStartWallAt: Date? = nil
    private var firstLockElapsedSeconds: TimeInterval? = nil
    private var transitionStepSizesKm: [Double] = []
    private var lastLockedAccessoryCoordinate: R6X9Coordinate? = nil
    private var transitionFailedLockForCurrentTarget: Bool = false
    private let sessionGenerationBox = R6X9SessionGenerationBox()
    private var consecutiveSnapbackReadings: Int = 0

    private nonisolated func currentSessionGeneration() -> UInt64 {
        sessionGenerationBox.current()
    }

    @discardableResult
    private func advanceSessionGeneration() -> UInt64 {
        sessionGenerationBox.advance()
    }
    private var lastLoggedCLProduced: Bool? = nil
    private var lastLoggedCLSimulated: Bool? = nil
    private var lastLoggedCLCallbackAt: TimeInterval = 0
    private var locationCallbackCount: UInt64 = 0
    private let clDateFormatter: DateFormatter = {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = "HH:mm:ss.SSS"
        return fmt
    }()
    private var pendingAuthContinuation: CheckedContinuation<Void, Error>?

    public override init() {
        let loader = R6X9MFiCredentialLoader()
        self.mfiLoader = loader
        self.isMFiReady = loader.isReady
        self.mfiStatusSummary = loader.statusSummary
        self.accessoryConnectionState = loader.isReady ? .disconnected : .unavailable
        super.init()
        configureLocationMonitor()
        locationAuthStatus = clManager.authorizationStatus
        officialEAAccessoryCount = EAAccessoryManager.shared().connectedAccessories.count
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
        if let previousSession = activeSession {
            activeSession = nil
            await previousSession.stopAndWait()
        }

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
        hadKnownOriginAtSessionStart = (origin != nil)
        let jumpMeters = origin?.distance(to: coordinate) ?? 0.0
        let isLongJump = (origin != nil) && jumpMeters > effectiveLongJumpThresholdMeters
        let bypassToDirect = forceDirectSessionForLongJump && isLongJump
        let needsAdaptiveStream = !bypassToDirect && steppedTransitionEnabled && isLongJump
        activeInitialJumpMeters = jumpMeters
        if bypassToDirect {
            activeTargetBranchLabel = "direct_bypass_gt15km"
            activeDiagnosticModeLabel = "DIRECT_BYPASS"
        } else if needsAdaptiveStream {
            activeTargetBranchLabel = "adaptive_stream_gt15km"
            activeDiagnosticModeLabel = "ADAPTIVE_STREAM"
        } else if !steppedTransitionEnabled {
            activeTargetBranchLabel = "direct_step_disabled"
            activeDiagnosticModeLabel = isLongJump ? "DIRECT_BYPASS" : "DIRECT_LE15KM"
        } else if origin == nil {
            activeTargetBranchLabel = "direct_no_origin"
            activeDiagnosticModeLabel = "DIRECT_BYPASS"
        } else {
            activeTargetBranchLabel = "direct_le15km"
            activeDiagnosticModeLabel = "DIRECT_LE15KM"
        }
        loggedDecisiveOutcomeForTarget = false
        lastCertAuthError = nil
        waitingForSystemLockSince = 0
        loggedWaitingSystemLockTimeout = false
        lastDeltaToEmittedMeters = nil
        lastDeadReckoningFrozen = false
        activeSessionReusedForTransition = true
        transitionStartTxAck = 0
        transitionStartWallAt = Date()
        firstLockElapsedSeconds = nil
        transitionStepSizesKm = []
        lastLockedAccessoryCoordinate = nil
        transitionFailedLockForCurrentTarget = false

        _ = advanceSessionGeneration()
        activePhaseWallStart = Date()
        officialEAAccessoryCount = EAAccessoryManager.shared().connectedAccessories.count
        accessoryConnectionState = .connecting
        locationSourceState = .noValidSource
        lastTransmittedCoordinate = nil
        isRecoveryAttemptInFlight = false
        isHopSessionSwitching = false
        loggedRecoveryHaltedNoAccessory = false
        lastLoggedCLProduced = nil
        lastLoggedCLSimulated = nil
        lastLoggedCLCallbackAt = 0
        locationCallbackCount = 0
        lastSuccessfulTransmissionAt = nil
        accessoryReconnectCount = 0
        accessorySessionState = "starting"
        let estSegCount = needsAdaptiveStream ? max(1, Int(ceil(jumpMeters / effectiveAdaptiveSegmentMeters))) : 0
        R6X9DiscordLogger.shared.log(
            .iap2,
            String(
                format: "startSimulation | auth=%d | eaConnectedAccessories=%d | origin=%@ | target=%@ | dist=%.1fkm | branch=%@ | estSegs=%d | tunnel=%@",
                clManager.authorizationStatus.rawValue,
                officialEAAccessoryCount,
                origin?.formattedString ?? "none",
                coordinate.formattedString,
                jumpMeters / 1000.0,
                activeTargetBranchLabel,
                estSegCount,
                (tunnelStatusProvider?() ?? false) ? "UP" : "DOWN"
            )
        )

        // For <=15km keep direct cold-start at target. For >15km bootstrap ONE single session at real origin (0m -> instant acc=true lock) and glide continuously inside it.
        let firstEmitTarget: R6X9AccessoryTarget
        let reservedTransitionID: UUID?
        if needsAdaptiveStream, let startOrigin = origin {
            let tid = UUID()
            reservedTransitionID = tid
            activeStepTransitionID = tid
            activeTransitionDestination = coordinate
            activeTransitionStartedAt = ProcessInfo.processInfo.systemUptime
            lastLoggedTransitionStage = 0
            let initialCourse = R6X9AccessoryNMEA.normalizeCourseDegrees(startOrigin.bearing(to: coordinate))
            activeHeadingDegrees = initialCourse
            stepTransitionProgress = R6X9StepTransitionProgress(
                trajectoryID: tid,
                currentCoordinate: startOrigin,
                destination: coordinate,
                currentStep: 1,
                totalSteps: estSegCount,
                remainingDistanceMeters: jumpMeters,
                totalDistanceMeters: jumpMeters,
                headingDegrees: initialCourse,
                isActive: true,
                continuousFraction: 0.0
            )
            firstEmitTarget = R6X9AccessoryTarget(coordinate: startOrigin)
        } else {
            reservedTransitionID = nil
            firstEmitTarget = R6X9AccessoryTarget(coordinate: coordinate)
        }
        droppedInvalidFrames = 0
        latestFrameDiagnostics = nil
        recentFrameDiagnostics.removeAll()

        do {
            _ = try await openAndAuthenticateAccessorySession(
                initialTarget: firstEmitTarget,
                fallbackOrigin: origin,
                signer: signer
            )

            status = .active
            statusDetail = "MFi External GPS Active"
            R6X9DiscordLogger.shared.log(
                .iap2,
                "Virtual MFi GPS STARTED | target=\(coordinate.formattedString) | branch=\(activeTargetBranchLabel) | estSegs=\(estSegCount)"
            )

            if needsAdaptiveStream, let startOrigin = origin, let tid = reservedTransitionID {
                launchAdaptiveInSessionTransition(
                    from: startOrigin,
                    to: coordinate,
                    transitionID: tid
                )
            } else {
                lastStepCompletedAt = ProcessInfo.processInfo.systemUptime
                waitingForSystemLockSince = lastStepCompletedAt
                loggedWaitingSystemLockTimeout = false
            }
        } catch {
            cancelStepTransition()
            lastCertAuthError = error.localizedDescription
            loggedDecisiveOutcomeForTarget = true
            logDecisiveDiagnostic(result: "AUTH_FAILED", authError: error.localizedDescription)
            if let active = activeSession {
                active.stop()
                activeSession = nil
            }
            stopLocationMonitoring()
            status = .error
            linkState = .disconnected
            statusDetail = error.localizedDescription
            R6X9DiscordLogger.shared.logError("AccessoryLocationManager.startSimulation", error.localizedDescription)
            if isPreviewingRealLocation { startRealLocationPreview() }
            throw error
        }
    }

    private func openAndAuthenticateAccessorySession(
        initialTarget: R6X9AccessoryTarget,
        fallbackOrigin: R6X9Coordinate?,
        signer: RLMFiSigner
    ) async throws -> R6X9RealAccessorySession {
        let session = R6X9RealAccessorySession(
            initialTarget: initialTarget,
            microJitterEnabled: microJitterEnabled
        )
        session.setFallbackRealLocation(fallbackOrigin)

        if let stale = pendingAuthContinuation {
            pendingAuthContinuation = nil
            stale.resume(throwing: CancellationError())
        }

        let shortSessionID = String(session.sessionID.uuidString.prefix(8))
        session.onLifecycleEvent = { [weak self] message, urgent in
            Task { @MainActor [weak self] in
                guard let self, self.activeSession?.sessionID == session.sessionID else { return }
                R6X9DiscordLogger.shared.log(.iap2, "[\(shortSessionID)] \(message)", urgent: urgent)
            }
        }

        session.onSnapshot = { [weak self] snap in
            Task { @MainActor [weak self] in
                guard let self, self.activeSession?.sessionID == session.sessionID else { return }
                self.framesSent = snap.packetsAcknowledged
                self.droppedInvalidFrames = snap.droppedInvalidFrames
                self.isAuthenticated = snap.authenticated
                self.activeSubscribedSentences = snap.activeSentences
                self.isSubscribedByLocationd = !snap.activeSentences.isEmpty
                self.accessorySessionState = snap.sessionState
                self.accessoryReconnectCount = snap.reconnectCount
                if let txAt = snap.lastSuccessfulTransmissionAt {
                    self.lastSuccessfulTransmissionAt = txAt
                }

                // Strict honest AccessoryConnectionState transitions
                if snap.sessionState == "fatal" || (!snap.isRunning && snap.lastError != nil) {
                    self.accessoryConnectionState = .error
                    self.cancelHoldRecoveryTasks(reason: "accessory_error")
                } else if !snap.isRunning || snap.sessionState == "location_stopped" || snap.sessionState == "reconnecting" {
                    self.accessoryConnectionState = .disconnected
                    if !self.isHopSessionSwitching {
                        if snap.sessionState == "reconnecting" && self.activeStepTransitionID != nil && self.stepTransitionTask == nil {
                            self.cancelStepTransition()
                        }
                        if self.recoveryRestartTask == nil {
                            self.cancelHoldRecoveryTasks(reason: "accessory_disconnected")
                        }
                    }
                } else if snap.authenticated && snap.identified && !snap.activeSentences.isEmpty {
                    self.accessoryConnectionState = .connected
                    self.loggedRecoveryHaltedNoAccessory = false
                } else {
                    self.accessoryConnectionState = .connecting
                }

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
                    self.accessoryConnectionState = .error
                    self.authTimeoutTask?.cancel()
                    self.authTimeoutTask = nil
                    if let cont = self.pendingAuthContinuation {
                        self.pendingAuthContinuation = nil
                        cont.resume(throwing: R6X9AccessoryError.authenticationFailed(err))
                    }
                }
            }
        }

        session.onSentencesEmitted = { [weak self] sentences, isBurst, totalAck, txDate in
            Task { @MainActor [weak self] in
                guard let self, self.activeSession?.sessionID == session.sessionID else { return }
                self.latestNMEASentences = sentences
                self.isFastBursting = false
                self.framesSent = totalAck
                self.lastSuccessfulTransmissionAt = txDate
                // Track last transmitted coordinate strictly separate from CoreLocation's lastReceivedCoordinate
                self.lastTransmittedCoordinate = self.activeSession?.currentEmittedCoordinate()
                R6X9DiscordLogger.shared.recordNMEAFrame(
                    totalFrames: totalAck,
                    isProducedByAccessory: self.isProducedByAccessory,
                    convergenceMeters: self.convergenceDistanceMeters,
                    tunnelIsUp: self.tunnelStatusProvider?() ?? false,
                    sessionState: self.accessorySessionState,
                    activeSentences: self.activeSubscribedSentences,
                    lastTransmissionAt: txDate,
                    lastCLCallbackAt: self.lastLocationReceivedWallAt
                )
            }
        }

        session.onFrameDiagnostics = { [weak self] diag in
            Task { @MainActor [weak self] in
                guard let self, self.activeSession?.sessionID == session.sessionID else { return }
                self.latestFrameDiagnostics = diag
                self.recentFrameDiagnostics.append(diag)
                if self.recentFrameDiagnostics.count > 60 {
                    self.recentFrameDiagnostics.removeFirst(self.recentFrameDiagnostics.count - 60)
                }
            }
        }

        session.onTrajectoryProgress = { [weak self] trajID, progress in
            Task { @MainActor [weak self] in
                guard let self,
                      self.activeSession?.sessionID == session.sessionID,
                      self.activeStepTransitionID == trajID else { return }
                if let progress {
                    self.activeHeadingDegrees = progress.headingDegrees
                    // Keep overall journey step/total metadata while updating live heading & sub-coordinate at 5 Hz.
                    if let existing = self.stepTransitionProgress, existing.trajectoryID == trajID {
                        let totalDist = max(1.0, existing.totalDistanceMeters)
                        let remToFinal = progress.currentCoordinate.distance(to: existing.destination)
                        let overallFrac = min(1.0, max(0.0, 1.0 - (remToFinal / totalDist)))
                        self.stepTransitionProgress = R6X9StepTransitionProgress(
                            trajectoryID: trajID,
                            currentCoordinate: progress.currentCoordinate,
                            destination: existing.destination,
                            currentStep: existing.currentStep,
                            totalSteps: existing.totalSteps,
                            remainingDistanceMeters: remToFinal,
                            totalDistanceMeters: existing.totalDistanceMeters,
                            headingDegrees: progress.headingDegrees,
                            isActive: true,
                            continuousFraction: overallFrac
                        )
                    } else {
                        self.stepTransitionProgress = progress
                    }
                }
                // Segment completion & strict locked=true arrival reporting are owned exclusively by launchAdaptiveInSessionTransition.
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
                R6X9DiscordLogger.shared.log(
                    .iap2,
                    "AccessoryLocationManager: received 0xFFFC StopLocationInformation while active | framesSent=\(self.framesSent) — halting HoldRecovery",
                    urgent: true
                )
                self.accessoryConnectionState = .disconnected
                self.activeSubscribedSentences = []
                self.isSubscribedByLocationd = false
                self.isAdoptedByLocationd = false
                if !self.isHopSessionSwitching {
                    if self.activeStepTransitionID != nil {
                        R6X9DiscordLogger.shared.log(.iap2, "StepTransition PAUSED/CLEARED on 0xFFFC StopLocationInformation")
                        self.cancelStepTransition()
                    }
                    if self.recoveryRestartTask == nil {
                        self.cancelHoldRecoveryTasks(reason: "accessory_location_stopped")
                    }
                }
                self.activeSession?.markCoreLocationConfirmed(false)
            }
        }

        activeSession = session
        session.start(mfiSigner: signer)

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
        return session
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

        // Do not let background continuous source ticks (joystick/route/jitter) wipe an active long-jump transition.
        if !fastSwitch && isTransitioning {
            return
        }

        let thresholdMeters = effectiveLongJumpThresholdMeters
        if jumpMeters > thresholdMeters {
            if forceDirectSessionForLongJump {
                cancelStepTransition()
                directLongJumpTask?.cancel()
                directLongJumpTask = nil
                activeTargetBranchLabel = "direct_bypass_gt15km"
                activeDiagnosticModeLabel = "DIRECT_BYPASS"
                activeInitialJumpMeters = jumpMeters
                resetRecoveryBudgetForNewTarget()
                _ = advanceSessionGeneration()
                activePhaseWallStart = Date()
                loggedDecisiveOutcomeForTarget = false
                lastCertAuthError = nil
                openDirectSessionForLongJump(to: coordinate, fallbackOrigin: liveOrigin)
                return
            }
            if steppedTransitionEnabled {
                if let existingDest = activeTransitionDestination,
                   stepTransitionTask != nil,
                   existingDest.distance(to: coordinate) < 10.0 {
                    return
                }
                let startFrom = lastLockedAccessoryCoordinate
                    ?? (isProducedByAccessory ? lastReceivedCoordinate : nil)
                    ?? liveOrigin
                activeTargetBranchLabel = "adaptive_stream_gt15km"
                activeDiagnosticModeLabel = "ADAPTIVE_STREAM"
                activeInitialJumpMeters = startFrom.distance(to: coordinate)
                activeSessionReusedForTransition = (activeSession != nil)
                transitionStartTxAck = framesSent
                transitionStartWallAt = Date()
                firstLockElapsedSeconds = isProducedByAccessory ? 0.0 : nil
                transitionStepSizesKm = []
                transitionFailedLockForCurrentTarget = false
                resetRecoveryBudgetForNewTarget()
                _ = advanceSessionGeneration()
                activePhaseWallStart = Date()
                loggedDecisiveOutcomeForTarget = false
                lastCertAuthError = nil
                launchAdaptiveInSessionTransition(from: startFrom, to: coordinate)
                return
            }
        }

        // <= threshold (or stepped transitions disabled): seamless update inside same session
        if fastSwitch {
            cancelStepTransition()
            resetRecoveryBudgetForNewTarget()
            _ = advanceSessionGeneration()
            activePhaseWallStart = Date()
            activeTargetBranchLabel = steppedTransitionEnabled ? "direct_le15km" : "direct_step_disabled"
            activeDiagnosticModeLabel = jumpMeters > thresholdMeters ? "DIRECT_BYPASS" : "DIRECT_LE15KM"
            activeInitialJumpMeters = jumpMeters
            lastStepCompletedAt = ProcessInfo.processInfo.systemUptime
            waitingForSystemLockSince = lastStepCompletedAt
            loggedWaitingSystemLockTimeout = false
            loggedDecisiveOutcomeForTarget = false
            lastCertAuthError = nil
        }
        let target = R6X9AccessoryTarget(
            coordinate: coordinate,
            speedMetersPerSecond: speedMetersPerSecond,
            headingDegrees: headingDegrees
        )
        let shouldResetAnchor = fastSwitch || (jumpMeters > 100.0)
        activeSession?.setEmittedTarget(target, burstSeconds: 0.0, resetKinematicAnchor: shouldResetAnchor)
    }

    /// Opens ONE clean direct MFi/iAP2 session straight at `destination` (A/B bypass mode for `> 15 km`).
    private func openDirectSessionForLongJump(to destination: R6X9Coordinate, fallbackOrigin: R6X9Coordinate) {
        directLongJumpTask?.cancel()
        directLongJumpTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.directLongJumpTask = nil }
            guard let signer = self.mfiLoader.signer else {
                self.lastCertAuthError = "MFi signer unavailable"
                self.loggedDecisiveOutcomeForTarget = true
                self.logDecisiveDiagnostic(result: "AUTH_FAILED", authError: "MFi signer unavailable")
                return
            }
            R6X9DiscordLogger.shared.log(
                .iap2,
                String(
                    format: "DirectLongJump ARMED | mode=DIRECT_BYPASS | dist=%.1fkm | tunnel=%@ | target=%@",
                    self.activeInitialJumpMeters / 1000.0,
                    (self.tunnelStatusProvider?() ?? false) ? "UP" : "DOWN",
                    destination.formattedString
                ),
                urgent: true
            )
            do {
                try await self.openFreshHopSession(at: destination, fallbackOrigin: fallbackOrigin, signer: signer)
                guard !Task.isCancelled, self.isSimulating else { return }
                let nowUp = ProcessInfo.processInfo.systemUptime
                self.lastStepCompletedAt = nowUp
                self.waitingForSystemLockSince = nowUp
                self.loggedWaitingSystemLockTimeout = false
                self.consecutiveSnapbackReadings = 0
                R6X9DiscordLogger.shared.log(
                    .iap2,
                    "DirectLongJump SESSION_OPENED | mode=DIRECT_BYPASS | target=\(destination.formattedString)"
                )
            } catch {
                if !Task.isCancelled {
                    self.lastCertAuthError = error.localizedDescription
                    self.loggedDecisiveOutcomeForTarget = true
                    self.logDecisiveDiagnostic(result: "AUTH_FAILED", authError: error.localizedDescription)
                }
            }
        }
    }

    /// Cleanly tears down the previous virtual accessory session and opens a fresh MFi/iAP2 session
    /// stationary at `hop` (`speedKnots = 0.0`) so CoreLocation never sees a mid-stream `[anchor]` teleport.
    private func openFreshHopSession(
        at hop: R6X9Coordinate,
        fallbackOrigin: R6X9Coordinate,
        signer: RLMFiSigner
    ) async throws {
        isHopSessionSwitching = true
        defer { isHopSessionSwitching = false }

        if let prev = activeSession {
            activeSession = nil
            await prev.stopAndWait()
        }
        isAuthenticated = false
        isSubscribedByLocationd = false
        activeSubscribedSentences = []
        isProducedByAccessory = false
        isAdoptedByLocationd = false
        locationSourceState = .noValidSource
        lastReceivedCoordinate = nil
        lastDeltaToEmittedMeters = nil
        accessoryConnectionState = .connecting
        linkState = .openingChannel
        accessorySessionState = "hop_switching"

        try await Task.sleep(nanoseconds: Self.hopSwitchPauseNanoseconds)
        guard !Task.isCancelled, isSimulating else {
            throw CancellationError()
        }

        _ = try await openAndAuthenticateAccessorySession(
            initialTarget: R6X9AccessoryTarget(coordinate: hop),
            fallbackOrigin: fallbackOrigin,
            signer: signer
        )
        _ = advanceSessionGeneration()
        activePhaseWallStart = Date()
    }

    /// Single-session adaptive Great-Circle transition driver for `> 15 km` targets.
    /// Keeps ONE continuous `iAP2` streaming session alive throughout the journey (never closing/reopening between steps),
    /// glides smoothly in `2–5 km` segments with physically consistent NMEA speed/course/UTC, halves segment size
    /// automatically on `HopLock TIMEOUT` from the last CoreLocation-accepted coordinate, and reports
    /// `StepTransition COMPLETED` strictly ONLY when `locked == true` at the final destination.
    private func launchAdaptiveInSessionTransition(
        from origin: R6X9Coordinate,
        to destination: R6X9Coordinate,
        transitionID: UUID = UUID()
    ) {
        if activeStepTransitionID != transitionID {
            cancelStepTransition()
        }

        let shortID = String(transitionID.uuidString.prefix(8))
        let totalDist = origin.distance(to: destination)
        let sessionIDAtStart = activeSession?.sessionID
        let shortSessID = sessionIDAtStart.map { String($0.uuidString.prefix(8)) } ?? "none"
        let baseSegmentMeters = effectiveAdaptiveSegmentMeters
        let baseGlideSpeedMps = R6X9StepTransitionDriver.glideSpeedMetersPerSecond(forTotalDistanceMeters: totalDist)
        let estSegCount = max(1, Int(ceil(totalDist / baseSegmentMeters)))
        let transitionStartUptime = ProcessInfo.processInfo.systemUptime

        activeStepTransitionID = transitionID
        activeTransitionDestination = destination
        activeTransitionStartedAt = transitionStartUptime
        lastLoggedTransitionStage = 0
        waitingForSystemLockSince = 0
        loggedWaitingSystemLockTimeout = false
        transitionFailedLockForCurrentTarget = false

        let initialCourse = R6X9AccessoryNMEA.normalizeCourseDegrees(origin.bearing(to: destination))
        activeHeadingDegrees = initialCourse
        stepTransitionProgress = R6X9StepTransitionProgress(
            trajectoryID: transitionID,
            currentCoordinate: origin,
            destination: destination,
            currentStep: 1,
            totalSteps: estSegCount,
            remainingDistanceMeters: totalDist,
            totalDistanceMeters: totalDist,
            headingDegrees: initialCourse,
            isActive: true,
            continuousFraction: 0.0
        )

        R6X9DiscordLogger.shared.log(
            .iap2,
            String(
                format: "StepTransition ARMED | id=%@ | mode=ADAPTIVE_STREAM | session=%@ (reused=%@) | seg=%.1fkm | speed=%.1fkt(%.1fm/s) | ramp=%.1fs | estSegs=%d | dist=%.1fkm | tunnel=%@ | origin=%@ | target=%@",
                shortID,
                shortSessID,
                activeSessionReusedForTransition ? "true" : "false",
                baseSegmentMeters / 1000.0,
                baseGlideSpeedMps * R6X9AccessoryNMEA.knotsPerMeterPerSecond,
                baseGlideSpeedMps,
                R6X9StepTransitionDriver.defaultSegmentRampSeconds,
                estSegCount,
                totalDist / 1000.0,
                (tunnelStatusProvider?() ?? false) ? "UP" : "DOWN",
                origin.formattedString,
                destination.formattedString
            )
        )

        stepTransitionTask = Task { @MainActor [weak self] in
            guard let self else { return }

            // Phase 0: wait for official 0xFFFA subscription inside the single live session (max 6s)
            let subDeadline = ProcessInfo.processInfo.systemUptime + Self.hopSubscriptionTimeoutSeconds
            while !self.isOfficialSubscriptionComplete {
                guard !Task.isCancelled, self.isSimulating, self.activeStepTransitionID == transitionID else {
                    R6X9DiscordLogger.shared.log(.iap2, "StepTransition ABORTED | id=\(shortID) | reason=cancelled_waiting_subscription")
                    return
                }
                if ProcessInfo.processInfo.systemUptime >= subDeadline {
                    R6X9DiscordLogger.shared.log(
                        .iap2,
                        "HopLock SUB_TIMEOUT | phase=bootstrap | id=\(shortID) | session=\(shortSessID) | accState=\(self.accessorySessionState)",
                        urgent: true
                    )
                    break
                }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }

            // Bootstrap lock at origin (0m from real location) MUST succeed before starting segment #1
            var bootstrapLocked = (self.isProducedByAccessory && self.locationSourceState == .accessoryAccepted)
            if !bootstrapLocked {
                let bootStart = ProcessInfo.processInfo.systemUptime
                let bootDeadline = bootStart + Self.bootstrapLockTimeoutSeconds
                while ProcessInfo.processInfo.systemUptime < bootDeadline {
                    guard !Task.isCancelled, self.isSimulating, self.activeStepTransitionID == transitionID else {
                        R6X9DiscordLogger.shared.log(.iap2, "StepTransition ABORTED | id=\(shortID) | reason=cancelled_bootstrap_lock")
                        return
                    }
                    if self.isProducedByAccessory,
                       self.locationSourceState == .accessoryAccepted,
                       let rx = self.lastReceivedCoordinate {
                        bootstrapLocked = true
                        self.lastLockedAccessoryCoordinate = rx
                        let bootElapsed = max(0.0, ProcessInfo.processInfo.systemUptime - bootStart)
                        if self.firstLockElapsedSeconds == nil, let startWall = self.transitionStartWallAt {
                            self.firstLockElapsedSeconds = max(0.0, Date().timeIntervalSince(startWall))
                        }
                        let hAccStr = self.lastLocationHorizontalAccuracy.map { String(format: "%.1fm", $0) } ?? "n/a"
                        R6X9DiscordLogger.shared.log(
                            .iap2,
                            String(
                                format: "HopLock BOOTSTRAP_LOCKED | id=%@ | session=%@ | Δorigin=%.1fm | hAcc=%@ | elapsed=%.1fs",
                                shortID,
                                shortSessID,
                                rx.distance(to: origin),
                                hAccStr,
                                bootElapsed
                            )
                        )
                        break
                    }
                    try? await Task.sleep(nanoseconds: 150_000_000)
                }
            } else if self.lastLockedAccessoryCoordinate == nil, let rx = self.lastReceivedCoordinate {
                self.lastLockedAccessoryCoordinate = rx
            }

            var currentAnchor = self.lastLockedAccessoryCoordinate ?? origin
            var currentStepMeters = baseSegmentMeters
            var currentGlideSpeedMps = baseGlideSpeedMps
            var stepNum = 0
            var consecutiveTimeoutsAtMinStep = 0
            var lockedAtFinal = false
            var needsReanchorFromStepDown = false
            var failureReason: String? = nil

            let budgetSeconds = min(
                Self.adaptiveMaxBudgetSeconds,
                max(Self.adaptiveShortBudgetSeconds, (totalDist / currentGlideSpeedMps) * 1.8 + 120.0)
            )
            var overallDeadline = transitionStartUptime + budgetSeconds

            if !bootstrapLocked {
                R6X9DiscordLogger.shared.log(
                    .iap2,
                    "HopLock BOOTSTRAP_TIMEOUT | id=\(shortID) | session=\(shortSessID) | waited=\(Int(Self.bootstrapLockTimeoutSeconds))s | clSrc=\(self.locationSourceState.rawValue) | acc=\(self.isProducedByAccessory) | sub=\(self.isSubscribedByLocationd) | txFrames=\(self.framesSent)",
                    urgent: true
                )
                failureReason = "bootstrap_lock_timeout"
            }

            while bootstrapLocked && currentAnchor.distance(to: destination) > 50.0 {
                guard !Task.isCancelled, self.isSimulating, self.activeStepTransitionID == transitionID else {
                    R6X9DiscordLogger.shared.log(.iap2, "StepTransition ABORTED | id=\(shortID) | reason=cancelled")
                    return
                }
                guard let liveSession = self.activeSession, liveSession.sessionID == sessionIDAtStart else {
                    failureReason = "session_lost"
                    break
                }
                if ProcessInfo.processInfo.systemUptime >= overallDeadline {
                    failureReason = "time_budget_exceeded(\(Int(budgetSeconds))s)"
                    break
                }

                let remaining = currentAnchor.distance(to: destination)
                let segMeters = min(remaining, currentStepMeters)
                let isFinalSeg = (remaining <= currentStepMeters + 50.0)
                let segTarget: R6X9Coordinate
                if isFinalSeg {
                    segTarget = destination
                } else {
                    let frac = min(1.0, max(0.0, segMeters / max(1.0, remaining)))
                    let latLon = R6X9StepTransitionDriver.interpolateGreatCircle(
                        lat1: currentAnchor.latitude,
                        lon1: currentAnchor.longitude,
                        lat2: destination.latitude,
                        lon2: destination.longitude,
                        fraction: frac
                    )
                    let alt = currentAnchor.altitude + (destination.altitude - currentAnchor.altitude) * frac
                    segTarget = R6X9Coordinate(latitude: latLon.latitude, longitude: latLon.longitude, altitude: alt)
                }

                guard let segTraj = R6X9StepTransitionDriver.makeSegmentTrajectory(
                    id: transitionID,
                    from: currentAnchor,
                    to: segTarget,
                    glideSpeedMps: currentGlideSpeedMps
                ) else {
                    failureReason = "invalid_segment_trajectory"
                    break
                }

                stepNum += 1
                self.transitionStepSizesKm.append(segMeters / 1000.0)
                let estTotalSteps = max(stepNum, stepNum + Int(ceil(max(0.0, remaining - segMeters) / currentStepMeters)))
                let segCourse = R6X9AccessoryNMEA.normalizeCourseDegrees(currentAnchor.bearing(to: segTarget))
                self.activeHeadingDegrees = segCourse
                self.lastLoggedTransitionStage = stepNum
                self.stepTransitionProgress = R6X9StepTransitionProgress(
                    trajectoryID: transitionID,
                    currentCoordinate: currentAnchor,
                    destination: destination,
                    currentStep: stepNum,
                    totalSteps: estTotalSteps,
                    remainingDistanceMeters: remaining,
                    totalDistanceMeters: max(1.0, totalDist),
                    headingDegrees: segCourse,
                    isActive: true,
                    continuousFraction: min(1.0, max(0.0, 1.0 - (remaining / max(1.0, totalDist))))
                )

                R6X9DiscordLogger.shared.log(
                    .iap2,
                    String(
                        format: "StepTransition step %d/%d | id=%@ | session=%@ (reused=true) | seg=%.2fkm | speed=%.1fkt(%.1fm/s) | ramp=%.1fs | est=%.1fs | rem=%.1fkm | tunnel=%@",
                        stepNum,
                        estTotalSteps,
                        shortID,
                        shortSessID,
                        segMeters / 1000.0,
                        currentGlideSpeedMps * R6X9AccessoryNMEA.knotsPerMeterPerSecond,
                        currentGlideSpeedMps,
                        segTraj.rampSeconds,
                        segTraj.totalDurationSeconds,
                        remaining / 1000.0,
                        (self.tunnelStatusProvider?() ?? false) ? "UP" : "DOWN"
                    )
                )

                guard liveSession.startStepTrajectory(segTraj, reanchorToOrigin: needsReanchorFromStepDown) else {
                    failureReason = "trajectory_not_subscribed"
                    break
                }
                needsReanchorFromStepDown = false

                // Wait for the smooth 5 Hz segment glide (including ramp-up/down) to finish BEFORE starting the 8s HopLock window.
                let glideDeadline = ProcessInfo.processInfo.systemUptime + segTraj.totalDurationSeconds + max(5.0, segTraj.totalDurationSeconds * 0.25)
                while liveSession.hasActiveTrajectory() && ProcessInfo.processInfo.systemUptime < glideDeadline {
                    guard !Task.isCancelled, self.isSimulating, self.activeStepTransitionID == transitionID else {
                        R6X9DiscordLogger.shared.log(.iap2, "StepTransition ABORTED | id=\(shortID) | reason=cancelled_gliding")
                        return
                    }
                    guard self.activeSession?.sessionID == sessionIDAtStart else {
                        failureReason = "session_lost_mid_glide"
                        break
                    }
                    try? await Task.sleep(nanoseconds: 150_000_000)
                }
                if failureReason != nil { break }

                // Verify genuine fresh CoreLocation lock at segTarget (up to 8.0s)
                let settleStart = Date()
                let lockDeadline = ProcessInfo.processInfo.systemUptime + Self.adaptiveSegmentLockTimeoutSeconds
                let lockToleranceMeters: Double = isFinalSeg ? 100.0 : 250.0
                var segLocked = false
                while ProcessInfo.processInfo.systemUptime < lockDeadline {
                    guard !Task.isCancelled, self.isSimulating, self.activeStepTransitionID == transitionID else {
                        R6X9DiscordLogger.shared.log(.iap2, "StepTransition ABORTED | id=\(shortID) | reason=cancelled_waiting_seg_lock")
                        return
                    }
                    if self.isProducedByAccessory,
                       self.locationSourceState == .accessoryAccepted,
                       let rx = self.lastReceivedCoordinate,
                       let ts = self.lastLocationCallbackTimestamp,
                       ts >= settleStart.addingTimeInterval(-1.5),
                       rx.distance(to: segTarget) < lockToleranceMeters {
                        segLocked = true
                        consecutiveTimeoutsAtMinStep = 0
                        self.lastLockedAccessoryCoordinate = rx
                        currentAnchor = segTarget
                        if self.firstLockElapsedSeconds == nil, let startWall = self.transitionStartWallAt {
                            self.firstLockElapsedSeconds = max(0.0, Date().timeIntervalSince(startWall))
                        }
                        let dSeg = rx.distance(to: segTarget)
                        let dFinal = rx.distance(to: destination)
                        let hAccStr = self.lastLocationHorizontalAccuracy.map { String(format: "%.1fm", $0) } ?? "n/a"
                        R6X9DiscordLogger.shared.log(
                            .iap2,
                            String(
                                format: "HopLock LOCKED | step %d/%d | id=%@ | session=%@ | seg=%.2fkm | Δseg=%.1fm | Δfinal=%.1fm | hAcc=%@ | tunnel=%@",
                                stepNum,
                                estTotalSteps,
                                shortID,
                                shortSessID,
                                segMeters / 1000.0,
                                dSeg,
                                dFinal,
                                hAccStr,
                                (self.tunnelStatusProvider?() ?? false) ? "UP" : "DOWN"
                            )
                        )
                        if isFinalSeg {
                            lockedAtFinal = true
                        } else {
                            let dwellEnd = ProcessInfo.processInfo.systemUptime + 1.0
                            while ProcessInfo.processInfo.systemUptime < dwellEnd {
                                guard !Task.isCancelled, self.isSimulating, self.activeStepTransitionID == transitionID else {
                                    return
                                }
                                try? await Task.sleep(nanoseconds: 200_000_000)
                            }
                        }
                        break
                    }
                    try? await Task.sleep(nanoseconds: 150_000_000)
                }

                if lockedAtFinal {
                    break
                }

                if !segLocked {
                    let dSegStr = self.lastReceivedCoordinate.map { String(format: "%.1fm", $0.distance(to: segTarget)) } ?? "none"
                    let dFinalStr = self.lastReceivedCoordinate.map { String(format: "%.1fm", $0.distance(to: destination)) } ?? "none"
                    R6X9DiscordLogger.shared.log(
                        .iap2,
                        "HopLock TIMEOUT | step \(stepNum)/\(estTotalSteps) | id=\(shortID) | session=\(shortSessID) | seg=\(String(format: "%.2f", segMeters / 1000.0))km | clSrc=\(self.locationSourceState.rawValue) | acc=\(self.isProducedByAccessory) | Δseg=\(dSegStr) | Δfinal=\(dFinalStr) | tunnel=\((self.tunnelStatusProvider?() ?? false) ? "UP" : "DOWN") | txFrames=\(self.framesSent)",
                        urgent: true
                    )

                    let safeOrigin = self.lastLockedAccessoryCoordinate ?? origin
                    let canHalveStep = currentStepMeters > R6X9StepTransitionDriver.minAdaptiveSegmentMeters + 100.0
                    let canHalveSpeed = currentGlideSpeedMps > R6X9StepTransitionDriver.minAdaptiveGlideSpeedMps + 2.0
                    if canHalveStep || canHalveSpeed {
                        let nextStep = max(R6X9StepTransitionDriver.minAdaptiveSegmentMeters, currentStepMeters * 0.5)
                        let nextSpeed = max(R6X9StepTransitionDriver.minAdaptiveGlideSpeedMps, currentGlideSpeedMps * 0.5)
                        R6X9DiscordLogger.shared.log(
                            .iap2,
                            String(
                                format: "HopLock STEP_DOWN | id=%@ | session=%@ | seg=%.2fkm->%.2fkm | speed=%.1fkt(%.1fm/s)->%.1fkt(%.1fm/s) | retrying from lastLocked=%@",
                                shortID,
                                shortSessID,
                                currentStepMeters / 1000.0,
                                nextStep / 1000.0,
                                currentGlideSpeedMps * R6X9AccessoryNMEA.knotsPerMeterPerSecond,
                                currentGlideSpeedMps,
                                nextSpeed * R6X9AccessoryNMEA.knotsPerMeterPerSecond,
                                nextSpeed,
                                safeOrigin.formattedString
                            ),
                            urgent: true
                        )
                        currentStepMeters = nextStep
                        currentGlideSpeedMps = nextSpeed
                        consecutiveTimeoutsAtMinStep = 0
                        let remAfterStepDown = safeOrigin.distance(to: destination)
                        let neededDeadline = ProcessInfo.processInfo.systemUptime + (remAfterStepDown / currentGlideSpeedMps) * 1.8 + 120.0
                        overallDeadline = min(transitionStartUptime + Self.adaptiveMaxBudgetSeconds, max(overallDeadline, neededDeadline))
                    } else {
                        consecutiveTimeoutsAtMinStep += 1
                        if consecutiveTimeoutsAtMinStep >= Self.adaptiveMaxTimeoutsAtMinStep {
                            failureReason = String(
                                format: "min_step_speed_lock_timeout(%.2fkm@%.1fm/s)",
                                currentStepMeters / 1000.0,
                                currentGlideSpeedMps
                            )
                            break
                        }
                    }

                    // Re-anchor safely inside the SAME live session without ever jumping to the final target
                    liveSession.setEmittedTarget(
                        R6X9AccessoryTarget(coordinate: safeOrigin),
                        burstSeconds: 0.0,
                        resetKinematicAnchor: true
                    )
                    currentAnchor = safeOrigin
                    needsReanchorFromStepDown = true
                    let pauseEnd = ProcessInfo.processInfo.systemUptime + 1.2
                    while ProcessInfo.processInfo.systemUptime < pauseEnd {
                        guard !Task.isCancelled, self.isSimulating, self.activeStepTransitionID == transitionID else {
                            return
                        }
                        try? await Task.sleep(nanoseconds: 200_000_000)
                    }
                }
            }

            guard !Task.isCancelled, self.isSimulating, self.activeStepTransitionID == transitionID else { return }

            let startedAt = self.activeTransitionStartedAt
            let finishedAt = ProcessInfo.processInfo.systemUptime
            let elapsed = startedAt > 0 ? max(0.0, finishedAt - startedAt) : 0.0
            self.stepTransitionTask = nil
            self.activeStepTransitionID = nil
            self.activeTransitionDestination = nil
            self.activeTransitionStartedAt = 0
            self.lastLoggedTransitionStage = 0
            self.stepTransitionProgress = nil

            if lockedAtFinal {
                _ = self.advanceSessionGeneration()
                self.activePhaseWallStart = Date()
                self.lastStepCompletedAt = finishedAt
                self.consecutiveSnapbackReadings = 0
                self.waitingForSystemLockSince = 0
                self.loggedWaitingSystemLockTimeout = false
                self.transitionFailedLockForCurrentTarget = false
                if let attemptInfo = self.activeRecoveryAttempt {
                    self.activeRecoveryAttempt = PendingRecoveryAttempt(
                        attempt: attemptInfo.attempt,
                        phaseGeneration: self.currentSessionGeneration(),
                        startedUptime: finishedAt,
                        startedWallAt: Date()
                    )
                }
                R6X9DiscordLogger.shared.log(
                    .iap2,
                    String(
                        format: "StepTransition COMPLETED | arrived at %@ | id=%@ | session=%@ (reused=true) | steps=%d | locked=true | elapsed=%.1fs",
                        destination.formattedString,
                        shortID,
                        shortSessID,
                        stepNum,
                        elapsed
                    )
                )
                if !self.loggedDecisiveOutcomeForTarget {
                    self.loggedDecisiveOutcomeForTarget = true
                    self.logDecisiveDiagnostic(result: "CL_LOCKED")
                }
                self.onStepTransitionArrived?(destination)
            } else {
                self.transitionFailedLockForCurrentTarget = true
                let safeHold = self.lastLockedAccessoryCoordinate ?? origin
                self.activeSession?.setEmittedTarget(
                    R6X9AccessoryTarget(coordinate: safeHold),
                    burstSeconds: 0.0,
                    resetKinematicAnchor: true
                )
                self.holdRecoveryState = .noValidSource(reason: "step_transition_failed_lock_timeout")
                let lastLockedStr = self.lastLockedAccessoryCoordinate?.formattedString ?? "none"
                let remFinalStr = self.lastLockedAccessoryCoordinate.map { String(format: "%.1fm", $0.distance(to: destination)) } ?? String(format: "%.1fm", origin.distance(to: destination))
                R6X9DiscordLogger.shared.log(
                    .iap2,
                    String(
                        format: "StepTransition FAILED_LOCK_TIMEOUT | id=%@ | session=%@ (reused=true) | lastLocked=%@ | remainingDelta=%@ | stepsAttempted=%d | finalStepKm=%.2f | elapsed=%.1fs | reason=%@",
                        shortID,
                        shortSessID,
                        lastLockedStr,
                        remFinalStr,
                        stepNum,
                        currentStepMeters / 1000.0,
                        elapsed,
                        failureReason ?? "lock_timeout"
                    ),
                    urgent: true
                )
                self.loggedDecisiveOutcomeForTarget = true
                self.logDecisiveDiagnostic(result: "CL_UNADOPTED")
            }
        }
    }

    /// Single-owner Hop-and-Lock driver (retained as helper when explicitly invoked).
    /// Opens a fresh virtual MFi/iAP2 session at each `<= 11.5 km` hop (zero mid-stream `[anchor]` jumps),
    /// waits for official `0xFFFA` subscription + real CoreLocation lock (`isProducedByAccessory && Δhop < 100m`),
    /// dwells briefly so `locationd` anchors, and proceeds deterministically without ever hanging.
    private func launchHopAndLockTransition(
        from origin: R6X9Coordinate,
        to destination: R6X9Coordinate,
        hops: [R6X9Coordinate],
        existingFirstHopSessionReady: Bool,
        transitionID: UUID = UUID()
    ) {
        guard !hops.isEmpty else { return }
        if !existingFirstHopSessionReady {
            cancelStepTransition()
        }

        let shortID = String(transitionID.uuidString.prefix(8))
        let totalDist = origin.distance(to: destination)
        activeStepTransitionID = transitionID
        activeTransitionDestination = destination
        activeTransitionStartedAt = ProcessInfo.processInfo.systemUptime
        lastLoggedTransitionStage = 0
        waitingForSystemLockSince = 0
        loggedWaitingSystemLockTimeout = false

        let initialCourse = R6X9AccessoryNMEA.normalizeCourseDegrees(origin.bearing(to: hops[0]))
        activeHeadingDegrees = initialCourse
        stepTransitionProgress = R6X9StepTransitionProgress(
            trajectoryID: transitionID,
            currentCoordinate: hops[0],
            destination: destination,
            currentStep: 1,
            totalSteps: hops.count,
            remainingDistanceMeters: hops.count == 1 ? 0.0 : hops[0].distance(to: destination),
            totalDistanceMeters: totalDist,
            headingDegrees: initialCourse,
            isActive: true,
            continuousFraction: 0.0
        )

        R6X9DiscordLogger.shared.log(
            .iap2,
            String(
                format: "StepTransition ARMED | id=%@ | mode=HOP_AND_LOCK | steps=%d | dist=%.1fkm | firstHopReady=%@ | tunnel=%@ | origin=%@ | target=%@",
                shortID,
                hops.count,
                totalDist / 1000.0,
                existingFirstHopSessionReady ? "true" : "false",
                (tunnelStatusProvider?() ?? false) ? "UP" : "DOWN",
                origin.formattedString,
                destination.formattedString
            )
        )

        stepTransitionTask = Task { @MainActor [weak self] in
            guard let self else { return }
            guard let signer = self.mfiLoader.signer else {
                if self.activeStepTransitionID == transitionID {
                    self.cancelStepTransition()
                }
                R6X9DiscordLogger.shared.log(.iap2, "StepTransition ABORTED | id=\(shortID) | reason=mfi_signer_unavailable")
                return
            }

            var consecutiveHopTimeouts = 0
            var lastAnchorCoord = origin
            var hopsCompleted = 0
            var lockedAtFinal = false
            var openedEarlyDirectFinal = false

            for (idx, hop) in hops.enumerated() {
                guard !Task.isCancelled, self.isSimulating, self.activeStepTransitionID == transitionID else {
                    R6X9DiscordLogger.shared.log(.iap2, "StepTransition ABORTED | id=\(shortID) | reason=cancelled")
                    return
                }

                let hopNum = idx + 1
                let isFinalHop = (hopNum == hops.count)
                let hopDist = lastAnchorCoord.distance(to: hop)
                let course = hopDist >= 0.05
                    ? R6X9AccessoryNMEA.normalizeCourseDegrees(lastAnchorCoord.bearing(to: hop))
                    : self.activeHeadingDegrees
                self.activeHeadingDegrees = course
                self.lastLoggedTransitionStage = hopNum
                self.stepTransitionProgress = R6X9StepTransitionProgress(
                    trajectoryID: transitionID,
                    currentCoordinate: hop,
                    destination: destination,
                    currentStep: hopNum,
                    totalSteps: hops.count,
                    remainingDistanceMeters: isFinalHop ? 0.0 : hop.distance(to: destination),
                    totalDistanceMeters: totalDist,
                    headingDegrees: course,
                    isActive: true,
                    continuousFraction: Double(idx) / Double(max(1, hops.count))
                )

                if idx > 0 || !existingFirstHopSessionReady {
                    do {
                        try await self.openFreshHopSession(at: hop, fallbackOrigin: lastAnchorCoord, signer: signer)
                    } catch {
                        if Task.isCancelled || !self.isSimulating || self.activeStepTransitionID != transitionID {
                            R6X9DiscordLogger.shared.log(.iap2, "StepTransition ABORTED | id=\(shortID) | reason=cancelled_during_hop_open")
                            return
                        }
                        R6X9DiscordLogger.shared.log(
                            .iap2,
                            "HopLock OPEN_FAILED | hop \(hopNum)/\(hops.count) | id=\(shortID) | err=\(error.localizedDescription)",
                            urgent: true
                        )
                        hopsCompleted = hopNum
                        break
                    }
                }

                let hopWallStart = Date()
                let tunnelStr = (self.tunnelStatusProvider?() ?? false) ? "UP" : "DOWN"
                R6X9DiscordLogger.shared.log(
                    .iap2,
                    String(
                        format: "StepTransition step %d/%d | id=%@ | hopDist=%.1fkm | coord=%@ | rem=%.1fkm | tunnel=%@",
                        hopNum,
                        hops.count,
                        shortID,
                        hopDist / 1000.0,
                        hop.formattedString,
                        hop.distance(to: destination) / 1000.0,
                        tunnelStr
                    )
                )

                // Phase A: await official 0xFFFA subscription (bounded at 6.0s)
                let subDeadline = ProcessInfo.processInfo.systemUptime + Self.hopSubscriptionTimeoutSeconds
                while !self.isOfficialSubscriptionComplete {
                    guard !Task.isCancelled, self.isSimulating, self.activeStepTransitionID == transitionID else {
                        R6X9DiscordLogger.shared.log(.iap2, "StepTransition ABORTED | id=\(shortID) | reason=cancelled_waiting_subscription")
                        return
                    }
                    if ProcessInfo.processInfo.systemUptime >= subDeadline {
                        R6X9DiscordLogger.shared.log(
                            .iap2,
                            "HopLock SUB_TIMEOUT | hop \(hopNum)/\(hops.count) | id=\(shortID) | waited=\(Int(Self.hopSubscriptionTimeoutSeconds))s | accState=\(self.accessorySessionState)",
                            urgent: true
                        )
                        break
                    }
                    try? await Task.sleep(nanoseconds: 100_000_000)
                }

                // Phase B: await genuine CoreLocation adoption for THIS hop (bounded at 8.0s)
                let lockDeadline = ProcessInfo.processInfo.systemUptime + Self.hopLockTimeoutSeconds
                var hopLocked = false
                while ProcessInfo.processInfo.systemUptime < lockDeadline {
                    guard !Task.isCancelled, self.isSimulating, self.activeStepTransitionID == transitionID else {
                        R6X9DiscordLogger.shared.log(.iap2, "StepTransition ABORTED | id=\(shortID) | reason=cancelled_waiting_hop_lock")
                        return
                    }
                    if self.isProducedByAccessory,
                       self.locationSourceState == .accessoryAccepted,
                       let rx = self.lastReceivedCoordinate,
                       let ts = self.lastLocationCallbackTimestamp,
                       ts >= hopWallStart.addingTimeInterval(-0.25),
                       rx.distance(to: hop) < 100.0 {
                        hopLocked = true
                        consecutiveHopTimeouts = 0
                        hopsCompleted = hopNum
                        lastAnchorCoord = hop
                        let dHop = rx.distance(to: hop)
                        let dFinal = rx.distance(to: destination)
                        R6X9DiscordLogger.shared.log(
                            .iap2,
                            String(
                                format: "HopLock LOCKED | hop %d/%d | id=%@ | Δhop=%.1fm | Δfinal=%.1fm | tunnel=%@",
                                hopNum,
                                hops.count,
                                shortID,
                                dHop,
                                dFinal,
                                (self.tunnelStatusProvider?() ?? false) ? "UP" : "DOWN"
                            )
                        )
                        if isFinalHop {
                            lockedAtFinal = true
                        } else {
                            let dwellEnd = ProcessInfo.processInfo.systemUptime + Self.hopDwellAfterLockSeconds
                            while ProcessInfo.processInfo.systemUptime < dwellEnd {
                                guard !Task.isCancelled, self.isSimulating, self.activeStepTransitionID == transitionID else {
                                    return
                                }
                                try? await Task.sleep(nanoseconds: 200_000_000)
                            }
                        }
                        break
                    }
                    try? await Task.sleep(nanoseconds: 150_000_000)
                }

                if !hopLocked {
                    consecutiveHopTimeouts += 1
                    hopsCompleted = hopNum
                    let dHopStr = self.lastReceivedCoordinate.map { String(format: "%.1fm", $0.distance(to: hop)) } ?? "none"
                    let dFinalStr = self.lastReceivedCoordinate.map { String(format: "%.1fm", $0.distance(to: destination)) } ?? "none"
                    R6X9DiscordLogger.shared.log(
                        .iap2,
                        "HopLock TIMEOUT | hop \(hopNum)/\(hops.count) | id=\(shortID) | hopDist=\(String(format: "%.1f", hopDist / 1000.0))km | clSrc=\(self.locationSourceState.rawValue) | acc=\(self.isProducedByAccessory) | Δhop=\(dHopStr) | Δfinal=\(dFinalStr) | tunnel=\((self.tunnelStatusProvider?() ?? false) ? "UP" : "DOWN") | txFrames=\(self.framesSent)",
                        urgent: true
                    )
                    if !isFinalHop && consecutiveHopTimeouts >= 2 {
                        R6X9DiscordLogger.shared.log(
                            .iap2,
                            "HopLock EARLY_FINAL | id=\(shortID) | reason=2_consecutive_hop_timeouts — opening direct fresh session at final target",
                            urgent: true
                        )
                        openedEarlyDirectFinal = true
                        break
                    }
                }
            }

            if openedEarlyDirectFinal, !Task.isCancelled, self.isSimulating, self.activeStepTransitionID == transitionID {
                do {
                    try await self.openFreshHopSession(at: destination, fallbackOrigin: lastAnchorCoord, signer: signer)
                } catch {
                    if !Task.isCancelled {
                        R6X9DiscordLogger.shared.log(
                            .iap2,
                            "HopLock EARLY_FINAL_OPEN_FAILED | id=\(shortID) | err=\(error.localizedDescription)",
                            urgent: true
                        )
                    }
                }
            }

            guard !Task.isCancelled, self.isSimulating, self.activeStepTransitionID == transitionID else { return }

            let startedAt = self.activeTransitionStartedAt
            self.stepTransitionTask = nil
            self.activeStepTransitionID = nil
            self.activeTransitionDestination = nil
            self.activeTransitionStartedAt = 0
            self.lastLoggedTransitionStage = 0
            self.stepTransitionProgress = nil
            _ = self.advanceSessionGeneration()
            self.activePhaseWallStart = Date()
            self.lastStepCompletedAt = ProcessInfo.processInfo.systemUptime
            self.consecutiveSnapbackReadings = 0
            self.waitingForSystemLockSince = lockedAtFinal ? 0 : self.lastStepCompletedAt
            self.loggedWaitingSystemLockTimeout = false
            if let attemptInfo = self.activeRecoveryAttempt {
                self.activeRecoveryAttempt = PendingRecoveryAttempt(
                    attempt: attemptInfo.attempt,
                    phaseGeneration: self.currentSessionGeneration(),
                    startedUptime: self.lastStepCompletedAt,
                    startedWallAt: Date()
                )
            }
            let elapsed = startedAt > 0 ? max(0.0, self.lastStepCompletedAt - startedAt) : 0.0
            R6X9DiscordLogger.shared.log(
                .iap2,
                String(
                    format: "StepTransition COMPLETED | arrived at %@ | id=%@ | hops=%d/%d | locked=%@ | elapsed=%.1fs",
                    destination.formattedString,
                    shortID,
                    hopsCompleted,
                    hops.count,
                    lockedAtFinal ? "true" : "false",
                    elapsed
                )
            )
            self.onStepTransitionArrived?(destination)
        }
    }

    private func cancelStepTransition() {
        activeSession?.cancelStepTrajectory()
        activeStepTransitionID = nil
        activeTransitionDestination = nil
        activeTransitionStartedAt = 0
        lastLoggedTransitionStage = 0
        stepTransitionTask?.cancel()
        stepTransitionTask = nil
        stepTransitionProgress = nil
    }

    private func cancelHoldRecoveryTasks(reason: String) {
        nudgeTask?.cancel()
        nudgeTask = nil
        recoveryRestartTask?.cancel()
        recoveryRestartTask = nil
        isRecoveryAttemptInFlight = false
        pendingAttemptOutcomeCheck = nil
        activeRecoveryAttempt = nil
        consecutiveSnapbackReadings = 0
        holdRecoveryState = .noValidSource(reason: reason)
    }

    public func triggerFastBurst() {
        // Audited: cadence is fixed at steady 5 Hz (`0.20s`); retained as safe no-op for API stability.
        isFastBursting = false
    }

    public func stopSimulation() async {
        cancelWatchdogs()
        cancelStepTransition()
        if let pending = pendingAuthContinuation {
            pendingAuthContinuation = nil
            pending.resume(throwing: CancellationError())
        }
        let txCoordStr = lastTransmittedCoordinate?.formattedString ?? "none"
        let rxCoordStr = lastReceivedCoordinate?.formattedString ?? "none"
        let finalCLSrcStr = locationSourceState.rawValue
        let finalFramesSent = framesSent

        if let previousSession = activeSession {
            activeSession = nil
            await previousSession.stopAndWait()
        }
        stopLocationMonitoring()

        status = .idle
        linkState = .disconnected
        statusDetail = "Virtual MFi/iAP2 Standby"
        _ = advanceSessionGeneration()
        activePhaseWallStart = Date()
        isAuthenticated = false
        isSubscribedByLocationd = false
        accessoryConnectionState = isMFiReady ? .disconnected : .unavailable
        locationSourceState = .noValidSource
        isProducedByAccessory = false
        isSimulatedBySoftware = false
        lastTransmittedCoordinate = nil
        lastReceivedCoordinate = nil
        hadKnownOriginAtSessionStart = false
        accessorySessionState = "idle"
        lastSuccessfulTransmissionAt = nil
        accessoryReconnectCount = 0
        isFastBursting = false
        droppedInvalidFrames = 0
        latestFrameDiagnostics = nil
        recentFrameDiagnostics.removeAll()
        isAdoptedByLocationd = false
        convergenceDistanceMeters = nil
        cancelHoldRecoveryTasks(reason: "stopped")
        holdRecoveryState = .idle
        loggedHoldRecoveryExhausted = false
        loggedRecoveryHaltedNoAccessory = false
        activeSubscribedSentences = []
        lastLocationReceivedWallAt = nil
        lastWatchdogSampleAt = 0
        isHopSessionSwitching = false
        lastDeltaToEmittedMeters = nil
        lastDeadReckoningFrozen = false
        activeTargetBranchLabel = "idle"
        activeDiagnosticModeLabel = "DIRECT_LE15KM"
        activeInitialJumpMeters = 0.0
        waitingForSystemLockSince = 0
        loggedWaitingSystemLockTimeout = false
        loggedDecisiveOutcomeForTarget = false
        lastCertAuthError = nil
        activeSessionReusedForTransition = true
        transitionStartTxAck = 0
        transitionStartWallAt = nil
        firstLockElapsedSeconds = nil
        transitionStepSizesKm = []
        lastLockedAccessoryCoordinate = nil
        transitionFailedLockForCurrentTarget = false
        resetDeadReckoningTracker()
        R6X9DiscordLogger.shared.log(
            .iap2,
            "Virtual MFi GPS STOPPED | txAckFrames=\(finalFramesSent) | lastTX=\(txCoordStr) | lastRX=\(rxCoordStr) | finalCLSrc=\(finalCLSrcStr)"
        )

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

                // Bounded diagnostic when stuck in "بانتظار تثبيت النظام"
                if !self.isTransitioning && !self.isVerifiedLocked {
                    let diagNow = ProcessInfo.processInfo.systemUptime
                    if self.waitingForSystemLockSince <= 0 {
                        self.waitingForSystemLockSince = diagNow
                    }
                    if !self.loggedWaitingSystemLockTimeout,
                       (diagNow - self.waitingForSystemLockSince) >= Self.waitingSystemLockDiagnosticTimeoutSeconds {
                        self.loggedWaitingSystemLockTimeout = true
                        self.logWaitingSystemLockDiagnostic(elapsedSeconds: diagNow - self.waitingForSystemLockSince)
                    }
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
                if let attemptInfo = self.activeRecoveryAttempt {
                    let isPostTransitionAttempt = self.lastStepCompletedAt > 0
                        && abs(attemptInfo.startedUptime - self.lastStepCompletedAt) < 0.5
                    let maxWait = isPostTransitionAttempt
                        ? max(Self.recoveryAttemptMaxWaitSeconds, Self.postTransitionGraceSeconds)
                        : Self.recoveryAttemptMaxWaitSeconds
                    if (now - attemptInfo.startedUptime) >= maxWait {
                        R6X9DiscordLogger.shared.log(
                            .iap2,
                            String(
                                format: "HoldRecovery attempt %d/%d UNADOPTED | linkStreaming=%@ linkAckFrames=%llu | Δ=%.1fm (watchdog_outcome_timeout)",
                                attemptInfo.attempt,
                                Self.maxRecoveryAttemptsPerTarget,
                                self.isSubscribedByLocationd ? "true" : "false",
                                self.framesSent,
                                delta
                            )
                        )
                        self.activeRecoveryAttempt = nil
                        self.pendingAttemptOutcomeCheck = nil
                        self.isRecoveryAttemptInFlight = false
                        self.consecutiveSnapbackReadings = 0
                        self.hasUnadoptedHoldForCurrentTarget = true
                        self.lastWatchdogSampleAt = now
                    }
                    continue
                }
                let lastSampleRef = max(self.lastLocationCallbackAt, self.lastWatchdogSampleAt)
                if self.lastLocationCallbackAt > 0 && (now - lastSampleRef) >= 5.0 {
                    self.lastWatchdogSampleAt = now
                    self.processSnapbackSample(
                        produced: false,
                        deltaToFinal: delta,
                        finalTarget: finalTarget,
                        now: now,
                        sampleOrigin: "watchdog"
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
            guard !isLocationMonitorActive else { return }
            isLocationMonitorActive = true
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
        guard !isTransitioning, accessoryConnectionState == .connected else {
            activeRecoveryAttempt = nil
            pendingAttemptOutcomeCheck = nil
            isRecoveryAttemptInFlight = false
            return
        }
        if renewSession, !isProducedByAccessory, #available(iOS 17.0, *), UIApplication.shared.applicationState != .background {
            (backgroundActivitySession as? CLBackgroundActivitySession)?.invalidate()
            backgroundActivitySession = CLBackgroundActivitySession()
        }
        clManager.desiredAccuracy = kCLLocationAccuracyBest
        nudgeTask?.cancel()
        nudgeTask = Task { @MainActor [weak self] in
            defer {
                if let self, self.activeRecoveryAttempt == nil {
                    self.isRecoveryAttemptInFlight = false
                }
            }
            try? await Task.sleep(nanoseconds: 120_000_000)
            guard !Task.isCancelled, let self, self.isSimulating else { return }
            self.clManager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
            self.clManager.startUpdatingLocation()
        }
    }

    private func resetRecoveryBudgetForNewTarget() {
        recoveryRestartTask?.cancel()
        recoveryRestartTask = nil
        directLongJumpTask?.cancel()
        directLongJumpTask = nil
        recoveryAttemptsForCurrentTarget = 0
        hasUnadoptedHoldForCurrentTarget = false
        loggedHoldRecoveryExhausted = false
        loggedRecoveryHaltedNoAccessory = false
        isRecoveryAttemptInFlight = false
        pendingAttemptOutcomeCheck = nil
        activeRecoveryAttempt = nil
        holdRecoveryState = .idle
        lastSnapbackRecoveryAt = 0
        lastStepCompletedAt = 0
        waitingForSystemLockSince = 0
        loggedWaitingSystemLockTimeout = false
        loggedDecisiveOutcomeForTarget = false
        lastCertAuthError = nil
        transitionFailedLockForCurrentTarget = false
        lastDeltaToEmittedMeters = nil
        lastDeadReckoningFrozen = false
        consecutiveSnapbackReadings = 0
        isAdoptedByLocationd = false
        convergenceDistanceMeters = nil
    }

    private func currentSystemFallbackOrigin(fallback: R6X9Coordinate) -> R6X9Coordinate {
        if !isProducedByAccessory, let rx = lastReceivedCoordinate {
            return rx
        }
        if let real = lastKnownRealLocation {
            return real
        }
        if let sys = systemReportedLocation {
            return R6X9Coordinate(sys.coordinate, altitude: sys.altitude)
        }
        return fallback
    }

    /// Restarts the virtual MFi/iAP2 accessory session cleanly (without touching `r6x9Tunnel`)
    /// using either Hop-and-Lock (`useHopAndLock = true`) or a single fresh session directly at `destination`.
    private func restartAccessorySessionForRecovery(
        from recoveryOrigin: R6X9Coordinate,
        to destination: R6X9Coordinate,
        attempt: Int,
        reason: String,
        useHopAndLock: Bool
    ) {
        nudgeTask?.cancel()
        nudgeTask = nil
        subscriptionPulseTask?.cancel()
        subscriptionPulseTask = nil
        cancelStepTransition()
        recoveryRestartTask?.cancel()

        recoveryRestartTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.recoveryRestartTask = nil }
            guard let signer = self.mfiLoader.signer else {
                self.activeRecoveryAttempt = nil
                self.pendingAttemptOutcomeCheck = nil
                self.isRecoveryAttemptInFlight = false
                return
            }

            let goal = self.currentTarget ?? destination
            let shouldUseHops = useHopAndLock
                && self.steppedTransitionEnabled
                && recoveryOrigin.distance(to: goal) > self.effectiveLongJumpThresholdMeters
            let modeLabel = shouldUseHops ? "SESSION_RESTART_HOP_LOCK" : "SESSION_RESTART_DIRECT"

            R6X9DiscordLogger.shared.log(
                .iap2,
                "Anti-Snapback HoldRecovery (attempt \(attempt)/\(Self.maxRecoveryAttemptsPerTarget) | mode=\(modeLabel) | reason=\(reason)) | restarting virtual MFi session from CL origin=\(recoveryOrigin.formattedString) -> target=\(goal.formattedString)",
                urgent: true
            )

            if shouldUseHops {
                do {
                    try await self.openFreshHopSession(at: recoveryOrigin, fallbackOrigin: recoveryOrigin, signer: signer)
                } catch {
                    if !Task.isCancelled {
                        R6X9DiscordLogger.shared.logWarning(
                            "HoldRecovery",
                            "Adaptive session restart attempt \(attempt) failed: \(error.localizedDescription)",
                            category: .iap2
                        )
                        self.activeRecoveryAttempt = nil
                        self.pendingAttemptOutcomeCheck = nil
                        self.isRecoveryAttemptInFlight = false
                    }
                    return
                }
                guard !Task.isCancelled, self.isSimulating else { return }
                self.activeTargetBranchLabel = "adaptive_stream_gt15km"
                self.activeDiagnosticModeLabel = "ADAPTIVE_STREAM"
                self.activeSessionReusedForTransition = true
                self.transitionStartTxAck = self.framesSent
                self.transitionStartWallAt = Date()
                self.firstLockElapsedSeconds = nil
                self.transitionStepSizesKm = []
                self.transitionFailedLockForCurrentTarget = false
                self.launchAdaptiveInSessionTransition(from: recoveryOrigin, to: goal)
                return
            }

            self.isHopSessionSwitching = true
            defer { self.isHopSessionSwitching = false }

            if let staleSession = self.activeSession {
                self.activeSession = nil
                await staleSession.stopAndWait()
            }

            self.isAuthenticated = false
            self.isSubscribedByLocationd = false
            self.activeSubscribedSentences = []
            self.isProducedByAccessory = false
            self.isAdoptedByLocationd = false
            self.locationSourceState = .noValidSource
            self.lastReceivedCoordinate = nil
            self.lastDeltaToEmittedMeters = nil
            self.accessoryConnectionState = .connecting
            self.linkState = .openingChannel
            self.accessorySessionState = "restarting_recovery"

            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled, self.isSimulating else { return }

            do {
                _ = try await self.openAndAuthenticateAccessorySession(
                    initialTarget: R6X9AccessoryTarget(coordinate: goal),
                    fallbackOrigin: recoveryOrigin,
                    signer: signer
                )
                guard !Task.isCancelled, self.isSimulating else { return }
                let nowUp = ProcessInfo.processInfo.systemUptime
                let gen = self.advanceSessionGeneration()
                self.activePhaseWallStart = Date()
                self.lastStepCompletedAt = nowUp
                self.waitingForSystemLockSince = nowUp
                self.loggedWaitingSystemLockTimeout = false
                self.activeRecoveryAttempt = PendingRecoveryAttempt(
                    attempt: attempt,
                    phaseGeneration: gen,
                    startedUptime: nowUp,
                    startedWallAt: Date()
                )
            } catch {
                if !Task.isCancelled {
                    R6X9DiscordLogger.shared.logWarning(
                        "HoldRecovery",
                        "Session restart attempt \(attempt) failed: \(error.localizedDescription)",
                        category: .iap2
                    )
                    self.activeRecoveryAttempt = nil
                    self.pendingAttemptOutcomeCheck = nil
                    self.isRecoveryAttemptInFlight = false
                }
            }
        }
    }

    private func stopLocationMonitoring() {
        isLocationMonitorActive = false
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
        recoveryRestartTask?.cancel()
        recoveryRestartTask = nil
        directLongJumpTask?.cancel()
        directLongJumpTask = nil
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

    private func evaluateConvergence(with location: CLLocation, batchCount: Int = 1, generation: UInt64? = nil) {
        if let generation, isSimulating && generation != currentSessionGeneration() {
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        lastLocationCallbackAt = now
        lastLocationReceivedWallAt = Date()
        lastLocationCallbackTimestamp = location.timestamp
        lastLocationHorizontalAccuracy = location.horizontalAccuracy
        lastLocationVerticalAccuracy = location.verticalAccuracy
        locationCallbackCount &+= 1
        systemReportedLocation = location

        // Reject invalid or severely stale CoreLocation fixes — never drive HoldRecovery off bad data.
        let fixAgeSeconds = abs(location.timestamp.timeIntervalSinceNow)
        if location.horizontalAccuracy < 0 || fixAgeSeconds > 15.0 {
            locationSourceState = .noValidSource
            isAdoptedByLocationd = false
            isProducedByAccessory = false
            isSimulatedBySoftware = false
            activeSession?.markCoreLocationConfirmed(false)
            if isSimulating {
                holdRecoveryState = .noValidSource(reason: location.horizontalAccuracy < 0 ? "invalid_hAcc" : "stale_fix")
                R6X9DiscordLogger.shared.logCoreLocationCallback(
                    String(format: "CL callback #%llu INVALID/STALE ignored | hAcc=%.1fm age=%.1fs", locationCallbackCount, location.horizontalAccuracy, fixAgeSeconds)
                )
            }
            return
        }

        let produced = location.sourceInformation?.isProducedByAccessory ?? false
        let simulated = location.sourceInformation?.isSimulatedBySoftware ?? false
        let previousSourceState = locationSourceState
        isProducedByAccessory = produced
        isSimulatedBySoftware = simulated
        lastReceivedCoordinate = R6X9Coordinate(location.coordinate, altitude: location.altitude)
        let newSourceState: R6X9LocationSourceState = produced ? .accessoryAccepted : (simulated ? .simulatedSoftware : .systemFallback)
        locationSourceState = newSourceState
        if produced && newSourceState == .accessoryAccepted {
            lastLockedAccessoryCoordinate = lastReceivedCoordinate
            if firstLockElapsedSeconds == nil, let startWall = transitionStartWallAt {
                firstLockElapsedSeconds = max(0.0, Date().timeIntervalSince(startWall))
            }
        }
        if newSourceState != previousSourceState {
            let nmeaSummary = latestFrameDiagnostics?.formattedSummary ?? "none"
            R6X9DiscordLogger.shared.logCoreLocationCallback(
                "CL SOURCE TRANSITION: \(previousSourceState.rawValue) -> \(newSourceState.rawValue) | acc=\(produced) sim=\(simulated) | droppedFrames=\(droppedInvalidFrames) | lastNMEA=[\(nmeaSummary)]",
                urgent: true
            )
        }

        if !produced && !simulated {
            let real = R6X9Coordinate(location.coordinate, altitude: location.altitude)
            lastKnownRealLocation = real
            activeSession?.setFallbackRealLocation(real)
            if isSimulating && !hadKnownOriginAtSessionStart {
                hadKnownOriginAtSessionStart = true
                if steppedTransitionEnabled,
                   !forceDirectSessionForLongJump,
                   activeStepTransitionID == nil,
                   stepTransitionTask == nil,
                   !isRecoveryAttemptInFlight,
                   recoveryRestartTask == nil,
                   !isHopSessionSwitching,
                   !isAdoptedByLocationd,
                   let goal = currentTarget,
                   real.distance(to: goal) > effectiveLongJumpThresholdMeters {
                    activeTargetBranchLabel = "adaptive_stream_gt15km"
                    activeDiagnosticModeLabel = "ADAPTIVE_STREAM"
                    activeInitialJumpMeters = real.distance(to: goal)
                    activeSessionReusedForTransition = (activeSession != nil)
                    transitionStartTxAck = framesSent
                    transitionStartWallAt = Date()
                    firstLockElapsedSeconds = nil
                    transitionStepSizesKm = []
                    transitionFailedLockForCurrentTarget = false
                    R6X9DiscordLogger.shared.log(
                        .iap2,
                        "Cold-start real location acquired (\(real.formattedString)) — arming single-session adaptive glide to \(goal.formattedString)"
                    )
                    launchAdaptiveInSessionTransition(from: real, to: goal)
                }
            }
        }

        let referenceCoord = stepTransitionProgress?.currentCoordinate ?? currentTarget
        guard isSimulating, let expected = referenceCoord else { return }
        let emittedCoord = activeSession?.currentEmittedCoordinate() ?? expected
        let deltaToEmitted = location.distance(from: CLLocation(latitude: emittedCoord.latitude, longitude: emittedCoord.longitude))
        lastDeltaToEmittedMeters = deltaToEmitted
        let finalTarget = currentTarget ?? expected
        let deltaToFinal = location.distance(from: CLLocation(latitude: finalTarget.latitude, longitude: finalTarget.longitude))
        convergenceDistanceMeters = deltaToFinal

        let sourceChanged = (lastLoggedCLProduced != produced) || (lastLoggedCLSimulated != simulated)
        let firstCallback = (lastLoggedCLProduced == nil)
        let nearPostTransition = (lastStepCompletedAt > 0 && (now - lastStepCompletedAt) <= 15.0)
        if sourceChanged || firstCallback || batchCount > 1 || (!produced && deltaToFinal > 500.0) || nearPostTransition || (now - lastLoggedCLCallbackAt) >= 5.0 {
            lastLoggedCLProduced = produced
            lastLoggedCLSimulated = simulated
            lastLoggedCLCallbackAt = now
            let tsStr = clDateFormatter.string(from: location.timestamp)
            let ageStr = String(format: "%.2f", abs(location.timestamp.timeIntervalSinceNow))
            let srcLabel = produced ? "accessory" : (simulated ? "simulated" : "system")
            let txAgeStr: String
            if let lastTx = lastSuccessfulTransmissionAt {
                txAgeStr = String(format: "%.2f", max(0.0, Date().timeIntervalSince(lastTx)))
            } else {
                txAgeStr = "n/a"
            }
            R6X9DiscordLogger.shared.logCoreLocationCallback(
                String(
                    format: "CL callback #%llu (batch=%d) | ts=%@ age=%@s | src=%@ (acc=%@, sim=%@) | hAcc=%.1fm vAcc=%.1fm spd=%.1fm/s | Δemit=%.1fm Δfinal=%.1fm | accState=%@ sub=%@ txFrames=%llu lastTxAge=%@s",
                    locationCallbackCount,
                    batchCount,
                    tsStr,
                    ageStr,
                    srcLabel,
                    produced ? "true" : "false",
                    simulated ? "true" : "false",
                    location.horizontalAccuracy,
                    location.verticalAccuracy,
                    location.speed,
                    deltaToEmitted,
                    deltaToFinal,
                    accessorySessionState,
                    isSubscribedByLocationd ? "true" : "false",
                    framesSent,
                    txAgeStr
                ),
                urgent: sourceChanged
            )
        }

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
        lastDeadReckoningFrozen = isDeadReckoningFrozen

        // 1. Disable Anti-Snapback completely while transition Task is running
        if isTransitioning {
            consecutiveSnapbackReadings = 0
            isAdoptedByLocationd = false
            return
        }

        // Ignore delayed/cached CoreLocation fixes timestamped before the current hold phase began.
        if location.timestamp < activePhaseWallStart.addingTimeInterval(-0.25) {
            return
        }

        // Strict verified lock: Green & .success haptic ONLY when isProducedByAccessory && Δ < 100m
        let isFresh = abs(location.timestamp.timeIntervalSinceNow) < 10.0
        let verifiedLock = produced && isFresh && !isDeadReckoningFrozen && deltaToFinal < 100.0
        if verifiedLock {
            if let attemptInfo = activeRecoveryAttempt {
                // Pre-attempt cached fix must not falsely resolve the active recovery attempt as SUCCEEDED.
                guard attemptInfo.phaseGeneration == currentSessionGeneration(),
                      location.timestamp >= attemptInfo.startedWallAt.addingTimeInterval(-0.05) else {
                    return
                }
                R6X9DiscordLogger.shared.log(
                    .iap2,
                    String(
                        format: "HoldRecovery attempt %d/%d SUCCEEDED — CoreLocation adopted accessory | Δ=%.1fm",
                        attemptInfo.attempt,
                        Self.maxRecoveryAttemptsPerTarget,
                        deltaToFinal
                    )
                )
                activeRecoveryAttempt = nil
                pendingAttemptOutcomeCheck = nil
                isRecoveryAttemptInFlight = false
            } else if holdRecoveryState != .idle {
                R6X9DiscordLogger.shared.log(
                    .iap2,
                    String(format: "HoldRecovery cleared — verified lock restored | Δ=%.1fm", deltaToFinal)
                )
            }
            let wasLocked = isAdoptedByLocationd
            consecutiveSnapbackReadings = 0
            recoveryAttemptsForCurrentTarget = 0
            hasUnadoptedHoldForCurrentTarget = false
            loggedHoldRecoveryExhausted = false
            holdRecoveryState = .idle
            waitingForSystemLockSince = 0
            loggedWaitingSystemLockTimeout = false
            isAdoptedByLocationd = true
            activeSession?.markCoreLocationConfirmed(true)
            isFastBursting = false
            if !loggedDecisiveOutcomeForTarget {
                loggedDecisiveOutcomeForTarget = true
                logDecisiveDiagnostic(result: "CL_LOCKED")
            }
            if !wasLocked {
                R6X9Theme.hapticSuccess()
            }
            return
        } else {
            if waitingForSystemLockSince <= 0 {
                waitingForSystemLockSince = now
            }
            isAdoptedByLocationd = false
            activeSession?.markCoreLocationConfirmed(false)
            if let attemptInfo = activeRecoveryAttempt {
                let elapsedUptime = now - attemptInfo.startedUptime
                let isPostTransitionAttempt = lastStepCompletedAt > 0
                    && abs(attemptInfo.startedUptime - lastStepCompletedAt) < 0.5
                let settleSeconds = isPostTransitionAttempt
                    ? Self.postTransitionGraceSeconds
                    : Self.recoveryOutcomeSettleSeconds
                let postSettleTimestamp = attemptInfo.startedWallAt.addingTimeInterval(settleSeconds - 0.25)
                if !produced,
                   attemptInfo.phaseGeneration == currentSessionGeneration(),
                   elapsedUptime >= settleSeconds,
                   location.timestamp >= postSettleTimestamp {
                    R6X9DiscordLogger.shared.log(
                        .iap2,
                        String(
                            format: "HoldRecovery attempt %d/%d UNADOPTED | linkStreaming=%@ linkAckFrames=%llu | clSrc=%@ Δ=%.1fm (CoreLocation selected non-accessory source)",
                            attemptInfo.attempt,
                            Self.maxRecoveryAttemptsPerTarget,
                            isSubscribedByLocationd ? "true" : "false",
                            framesSent,
                            simulated ? "simulated" : "system",
                            deltaToFinal
                        )
                    )
                    activeRecoveryAttempt = nil
                    pendingAttemptOutcomeCheck = nil
                    isRecoveryAttemptInFlight = false
                    consecutiveSnapbackReadings = 0
                    hasUnadoptedHoldForCurrentTarget = true
                }
                // Never double-count the outcome-resolving callback or accumulate samples while an attempt is unresolved.
                return
            }
        }

        processSnapbackSample(
            produced: produced,
            deltaToFinal: deltaToFinal,
            finalTarget: finalTarget,
            now: now,
            sampleOrigin: "callback"
        )
    }

    /// Evaluates snapback after the 12s post-transition grace period; triggers bounded HoldRecovery
    /// retries (max 5 per target with progressive backoff 15/20/30/45/60s) once 4 consecutive
    /// `!produced && Δ > 500m` samples occur. Tracks link-ACK vs CoreLocation adoption outcome.
    private func processSnapbackSample(
        produced: Bool,
        deltaToFinal: Double,
        finalTarget: R6X9Coordinate,
        now: TimeInterval,
        sampleOrigin: String
    ) {
        // 0. Never run HoldRecovery if accessory session is disconnected/unavailable/error.
        guard accessoryConnectionState == .connected && isSubscribedByLocationd else {
            consecutiveSnapbackReadings = 0
            isRecoveryAttemptInFlight = false
            pendingAttemptOutcomeCheck = nil
            let reason = "accessory_\(accessoryConnectionState.rawValue)"
            holdRecoveryState = .noValidSource(reason: reason)
            if !loggedRecoveryHaltedNoAccessory {
                loggedRecoveryHaltedNoAccessory = true
                R6X9DiscordLogger.shared.log(
                    .iap2,
                    "HoldRecovery HALTED | reason=\(reason) | sub=\(isSubscribedByLocationd) (no active accessory session)"
                )
            }
            return
        }
        loggedRecoveryHaltedNoAccessory = false

        // 1. Prevent overlapping HoldRecovery attempts or false recovery after explicit StepTransition FAILED_LOCK_TIMEOUT.
        guard !transitionFailedLockForCurrentTarget else {
            consecutiveSnapbackReadings = 0
            return
        }
        guard !isRecoveryAttemptInFlight && activeRecoveryAttempt == nil && pendingAttemptOutcomeCheck == nil else {
            return
        }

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
                    "Anti-Snapback HoldRecovery EXHAUSTED (\(recoveryAttemptsForCurrentTarget)/\(Self.maxRecoveryAttemptsPerTarget)) | accState=\(accessorySessionState) sub=\(isSubscribedByLocationd) linkAckFrames=\(framesSent) | halting retries until target changes or lock recovers"
                )
            }
            return
        }

        // Cap false count at requiredConsecutiveSnapbackReadings so cooldown ticks never report "7/4"
        if consecutiveSnapbackReadings < Self.requiredConsecutiveSnapbackReadings {
            consecutiveSnapbackReadings += 1
        }
        if consecutiveSnapbackReadings < Self.requiredConsecutiveSnapbackReadings {
            holdRecoveryState = .monitoring(
                falseCount: consecutiveSnapbackReadings,
                required: Self.requiredConsecutiveSnapbackReadings
            )
            R6X9DiscordLogger.shared.log(
                .iap2,
                String(
                    format: "HoldRecovery sample %d/%d | origin=%@ | src=%@ | Δ=%.1fm",
                    consecutiveSnapbackReadings,
                    Self.requiredConsecutiveSnapbackReadings,
                    sampleOrigin,
                    locationSourceState.rawValue,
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
        pendingAttemptOutcomeCheck = recoveryAttemptsForCurrentTarget
        activeRecoveryAttempt = PendingRecoveryAttempt(
            attempt: recoveryAttemptsForCurrentTarget,
            phaseGeneration: currentSessionGeneration(),
            startedUptime: now,
            startedWallAt: Date()
        )
        isRecoveryAttemptInFlight = true
        holdRecoveryState = .recovering(
            attempt: recoveryAttemptsForCurrentTarget,
            maxAttempts: Self.maxRecoveryAttemptsPerTarget
        )

        let attemptReason = "\(triggerCount)/\(Self.requiredConsecutiveSnapbackReadings)_consecutive_\(locationSourceState.rawValue)_delta_\(Int(deltaToFinal))m"
        R6X9DiscordLogger.shared.log(
            .iap2,
            String(
                format: "Anti-Snapback HoldRecovery (attempt %d/%d | reason=%@ | origin=%@ | cooldown=%.0fs | delta=%.1fm) | holding target=%@",
                recoveryAttemptsForCurrentTarget,
                Self.maxRecoveryAttemptsPerTarget,
                attemptReason,
                sampleOrigin,
                cooldown,
                deltaToFinal,
                finalTarget.formattedString
            )
        )
        let recoveryOrigin = currentSystemFallbackOrigin(fallback: finalTarget)
        if recoveryAttemptsForCurrentTarget >= 2 {
            let useHopAndLock = (recoveryAttemptsForCurrentTarget == 2)
                && !forceDirectSessionForLongJump
                && steppedTransitionEnabled
                && deltaToFinal > effectiveLongJumpThresholdMeters
            restartAccessorySessionForRecovery(
                from: recoveryOrigin,
                to: finalTarget,
                attempt: recoveryAttemptsForCurrentTarget,
                reason: attemptReason,
                useHopAndLock: useHopAndLock
            )
            return
        }

        // Attempt 1: hold in-place inside active session + nudge CoreLocation without restarting session
        let emittedCoord = activeSession?.currentEmittedCoordinate() ?? finalTarget
        let gapFromEmitted = emittedCoord.distance(to: finalTarget)
        let holdTarget = R6X9AccessoryTarget(
            latitude: finalTarget.latitude,
            longitude: finalTarget.longitude,
            altitude: finalTarget.altitude,
            speedKnots: 0.0,
            courseDegrees: activeHeadingDegrees
        )
        activeSession?.setEmittedTarget(
            holdTarget,
            burstSeconds: 0.0,
            resetKinematicAnchor: gapFromEmitted > 50.0
        )
        nudgeCoreLocation(renewSession: true)
    }

    private func diagnoseLockBlockReason() -> String {
        if accessoryConnectionState != .connected {
            return "accessory_not_connected(\(accessoryConnectionState.rawValue))"
        }
        if !isSubscribedByLocationd {
            return "awaiting_0xFFFA_subscription"
        }
        if lastReceivedCoordinate == nil {
            return "no_CL_callback_received"
        }
        if locationSourceState == .systemFallback {
            return "systemFallback_rejected_or_snapped_back"
        }
        if locationSourceState == .simulatedSoftware {
            return "simulated_software_override"
        }
        if lastDeadReckoningFrozen {
            return "dead_reckoning_frozen"
        }
        if let delta = convergenceDistanceMeters, delta >= 100.0 {
            return String(format: "delta_exceeds_100m(%.1fm)", delta)
        }
        return "awaiting_fresh_accessory_fix"
    }

    private func logWaitingSystemLockDiagnostic(elapsedSeconds: TimeInterval) {
        let distKm = activeInitialJumpMeters / 1000.0
        let tunnelStr = (tunnelStatusProvider?() ?? false) ? "UP" : "DOWN"
        let transitionStr = stepTransitionProgress.map { "\($0.currentStep)/\($0.totalSteps)" } ?? "none"
        let deltaFinalStr = convergenceDistanceMeters.map { String(format: "%.1fm", $0) } ?? "none"
        let deltaEmitStr = lastDeltaToEmittedMeters.map { String(format: "%.1fm", $0) } ?? "none"
        R6X9DiscordLogger.shared.log(
            .iap2,
            String(
                format: "WaitingSystemLock TIMEOUT (%.1fs) | dist=%.1fkm | branch=%@ | tunnel=%@ | transition=%@ (taskActive=%@) | remainingDelta=%@ | Δemit=%@ | clSrc=%@ (acc=%@) | reason=%@",
                elapsedSeconds,
                distKm,
                activeTargetBranchLabel,
                tunnelStr,
                transitionStr,
                stepTransitionTask != nil ? "true" : "false",
                deltaFinalStr,
                deltaEmitStr,
                locationSourceState.rawValue,
                isProducedByAccessory ? "true" : "false",
                diagnoseLockBlockReason()
            ),
            urgent: true
        )
        if !loggedDecisiveOutcomeForTarget {
            loggedDecisiveOutcomeForTarget = true
            logDecisiveDiagnostic(result: "CL_UNADOPTED")
        }
    }

    private func logDecisiveDiagnostic(result: String, authError: String? = nil) {
        let certAuthStr: String
        if result == "AUTH_FAILED" || authError != nil {
            let detail = authError ?? lastCertAuthError ?? "auth_failed"
            certAuthStr = "FAIL(\(detail))"
        } else if isAuthenticated {
            certAuthStr = "PASS"
        } else {
            certAuthStr = "FAIL(\(lastCertAuthError ?? "not_authenticated"))"
        }
        let shortSessID = activeSession.map { String($0.sessionID.uuidString.prefix(8)) } ?? "none"
        let sizesStr = transitionStepSizesKm.prefix(12).map { String(format: "%.2f", $0) }.joined(separator: ",")
        let distKm = activeInitialJumpMeters / 1000.0
        let tunnelStr = (tunnelStatusProvider?() ?? false) ? "UP" : "DOWN"
        let hAccStr = lastLocationHorizontalAccuracy.map { String(format: "%.1fm", $0) } ?? "n/a"
        let deltaEmitStr = lastDeltaToEmittedMeters.map { String(format: "%.1fm", $0) } ?? "none"
        let deltaFinalStr = convergenceDistanceMeters.map { String(format: "%.1fm", $0) } ?? "none"
        let txDelta = framesSent >= transitionStartTxAck ? (framesSent - transitionStartTxAck) : framesSent
        let firstLockStr = firstLockElapsedSeconds.map { String(format: "%.1fs", $0) } ?? "none"
        R6X9DiscordLogger.shared.log(
            .iap2,
            String(
                format: "DIAG_RESULT | session=%@ (reused=%@) | steps=%d (sizesKm=[%@]) | certAuth=%@ | iap2Subscribed=%@ | dist=%.1fkm | mode=%@ | tunnel=%@ | acc=%@ | hAcc=%@ | clSrc=%@ | Δemit=%@ | Δfinal=%@ | txAckDelta=+%llu | firstLock=%@ | result=%@",
                shortSessID,
                activeSessionReusedForTransition ? "true" : "false",
                transitionStepSizesKm.count,
                sizesStr,
                certAuthStr,
                isSubscribedByLocationd ? "true" : "false",
                distKm,
                activeDiagnosticModeLabel,
                tunnelStr,
                isProducedByAccessory ? "true" : "false",
                hAccStr,
                locationSourceState.rawValue,
                deltaEmitStr,
                deltaFinalStr,
                txDelta,
                firstLockStr,
                result
            ),
            urgent: true
        )
    }
}

extension AccessoryLocationManager: CLLocationManagerDelegate {
    public nonisolated func locationManager(
        _ manager: CLLocationManager,
        didUpdateLocations locations: [CLLocation]
    ) {
        guard let latest = locations.last else { return }
        let batchCount = locations.count
        let latestProduced = latest.sourceInformation?.isProducedByAccessory ?? false
        let mixedSources = locations.contains { ($0.sourceInformation?.isProducedByAccessory ?? false) != latestProduced }
        if mixedSources && batchCount > 1 {
            let flags = locations.map { ($0.sourceInformation?.isProducedByAccessory ?? false) ? "acc" : "sys" }.joined(separator: ",")
            R6X9DiscordLogger.shared.logCoreLocationCallback("CL batch (\(batchCount)) mixed sources: [\(flags)]", urgent: true)
        }
        let capturedGeneration = currentSessionGeneration()
        Task { @MainActor [weak self] in
            self?.evaluateConvergence(with: latest, batchCount: batchCount, generation: capturedGeneration)
        }
    }

    public nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let auth = manager.authorizationStatus
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.locationAuthStatus = auth
            if auth == .authorizedAlways || auth == .authorizedWhenInUse {
                if self.status == .active || self.status == .connecting {
                    self.startLocationMonitoring()
                } else if self.isPreviewingRealLocation {
                    self.clManager.desiredAccuracy = kCLLocationAccuracyBest
                    self.clManager.startUpdatingLocation()
                }
            }
        }
    }

    public nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        R6X9DiscordLogger.shared.logCoreLocationCallback(
            "CLLocationManager didFailWithError: \(error.localizedDescription)"
        )
    }
}
