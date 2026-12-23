//
//  R6X9StepTransitionDriver.swift
//  r6x9
//

import CoreLocation
import Foundation

public struct R6X9StepTransitionProgress: Equatable, Sendable {
    public let currentCoordinate: R6X9Coordinate
    public let destination: R6X9Coordinate
    public let currentStep: Int
    public let totalSteps: Int
    public let remainingDistanceMeters: Double
    public let totalDistanceMeters: Double
    public let isActive: Bool

    public var fractionCompleted: Double {
        guard totalSteps > 0 else { return isActive ? 0.0 : 1.0 }
        return min(1.0, max(0.0, Double(currentStep) / Double(totalSteps)))
    }
}

/// Thread-safe Great-Circle SLERP interpolator engineered for iOS `CLNmeaScreener`:
///
/// - **Local / Regional jumps (`<= 150 km`)**: Steps strictly in `<= 10 km` hops (default 5 km)
///   so no single hop exceeds `CLNmeaScreener`'s 15 km plausibility threshold.
/// - **Long-distance / Intercontinental jumps (`> 150 km`)**:
///   1. **Safe Breakout Stage**: 4 sub-10 km hops (`+2.5`, `+6.5`, `+12.0`, `+19.5 km`) along the
///      Great Circle to detach `locationd` cleanly from local Wi-Fi/Cell BSSIDs.
///   2. **Geodesic Bridge + Soft Landing**: Smooth S-curve Great-Circle steps ending with
///      decelerated landing hops (`-12 km`, `-4 km`, `destination` at `0.0 knots`).
/// - **Forward-Only Resume**: `resumeForward(from:to:...)` only advances from the last accepted
///   step toward the destination and never rewinds coordinates back to the distant real origin.
public final class R6X9StepTransitionDriver: @unchecked Sendable {
    private let lock = NSLock()
    private var waypoints: [R6X9AccessoryTarget] = []
    private var currentIndex: Int = 0
    private var stepIntervalSeconds: TimeInterval = 0.55
    private var lastStepAdvanceTime: TimeInterval?
    private var totalDistanceMeters: Double = 0.0
    private var destination: R6X9Coordinate = R6X9Coordinate(latitude: 0, longitude: 0)
    private var arrivedDestination: R6X9Coordinate?
    private var active: Bool = false

    private static let safeLocalMaxHopMeters: Double = 10_000.0
    private static let longHaulThresholdMeters: Double = 150_000.0
    private static let longHaulBridgeSteps: Int = 24

    public init() {}

    /// `true` while a multi-step transition is actively walking toward `destination`.
    public var isTransitioning: Bool {
        isActive()
    }

    /// Returns the coordinate of the currently active step (or `nil` if no transition is active).
    public func currentStepCoordinate() -> R6X9Coordinate? {
        lock.lock()
        defer { lock.unlock() }
        guard active, waypoints.indices.contains(currentIndex) else { return nil }
        return waypoints[currentIndex].r6x9Coordinate
    }

    /// Returns the most recently completed destination anchor (reset on every completion).
    public func lastArrivedDestination() -> R6X9Coordinate? {
        lock.lock()
        defer { lock.unlock() }
        return arrivedDestination
    }

    @discardableResult
    public func configure(
        from origin: R6X9Coordinate,
        to destination: R6X9Coordinate,
        stepDistanceMeters: Double,
        stepIntervalSeconds: TimeInterval
    ) -> Bool {
        let clampedStep = min(Self.safeLocalMaxHopMeters, max(1_500.0, stepDistanceMeters))
        let clampedInterval = max(0.40, min(2.5, stepIntervalSeconds))
        let totalDist = origin.distance(to: destination)
        guard totalDist.isFinite, totalDist > clampedStep else {
            cancel()
            return false
        }

        let fractions: [Double] = buildGreatCircleFractions(
            totalDistanceMeters: totalDist,
            preferredStepMeters: clampedStep
        )
        guard !fractions.isEmpty else {
            cancel()
            return false
        }

        var generated: [R6X9AccessoryTarget] = []
        generated.reserveCapacity(fractions.count)

        var prev = origin
        let count = fractions.count
        for (idx, fraction) in fractions.enumerated() {
            let isFinal = (idx == count - 1)
            let isPenultimate = (idx == count - 2)
            let coord: (latitude: Double, longitude: Double)
            if isFinal {
                coord = (destination.latitude, destination.longitude)
            } else {
                coord = Self.interpolateGreatCircle(
                    lat1: origin.latitude,
                    lon1: origin.longitude,
                    lat2: destination.latitude,
                    lon2: destination.longitude,
                    fraction: fraction
                )
            }

            let alt = origin.altitude + (destination.altitude - origin.altitude) * fraction
            let nextCoord = R6X9Coordinate(latitude: coord.latitude, longitude: coord.longitude, altitude: alt)
            let bearing = prev.bearing(to: nextCoord)

            let speedKnots: Double
            if isFinal {
                speedKnots = 0.0
            } else if isPenultimate {
                speedKnots = 6.0
            } else if idx < 4 {
                speedKnots = 18.0 + Double(idx) * 6.0
            } else {
                speedKnots = 48.0
            }

            generated.append(
                R6X9AccessoryTarget(
                    latitude: coord.latitude,
                    longitude: coord.longitude,
                    altitude: alt,
                    speedKnots: speedKnots,
                    courseDegrees: isFinal ? 0.0 : bearing
                )
            )
            prev = nextCoord
        }

        lock.lock()
        self.waypoints = generated
        self.currentIndex = 0
        self.stepIntervalSeconds = clampedInterval
        self.lastStepAdvanceTime = nil
        self.totalDistanceMeters = totalDist
        self.destination = destination
        self.active = !generated.isEmpty
        lock.unlock()
        return true
    }

    /// Resumes strictly forward from `lastAcceptedCoordinate` toward `destination`.
    /// Never restarts if a transition is already active or if `lastAcceptedCoordinate` is already near `destination`.
    @discardableResult
    public func resumeForward(
        from lastAcceptedCoordinate: R6X9Coordinate,
        to destination: R6X9Coordinate,
        stepDistanceMeters: Double,
        stepIntervalSeconds: TimeInterval
    ) -> Bool {
        guard !isActive() else { return false }
        let remaining = lastAcceptedCoordinate.distance(to: destination)
        let clampedStep = min(Self.safeLocalMaxHopMeters, max(1_500.0, stepDistanceMeters))
        guard remaining.isFinite, remaining > clampedStep else {
            return false
        }
        return configure(
            from: lastAcceptedCoordinate,
            to: destination,
            stepDistanceMeters: stepDistanceMeters,
            stepIntervalSeconds: stepIntervalSeconds
        )
    }

    private func buildGreatCircleFractions(
        totalDistanceMeters: Double,
        preferredStepMeters: Double
    ) -> [Double] {
        if totalDistanceMeters <= Self.longHaulThresholdMeters {
            let stepCount = max(2, min(30, Int(ceil(totalDistanceMeters / preferredStepMeters))))
            return (1...stepCount).map { Double($0) / Double(stepCount) }
        }

        var distances: [Double] = [2_500.0, 6_500.0, 12_000.0, 19_500.0]

        let bridgeStart = 19_500.0
        let landingOuter = max(bridgeStart + 10_000.0, totalDistanceMeters - 12_000.0)
        let landingInner = max(landingOuter + 2_000.0, totalDistanceMeters - 4_000.0)
        let bridgeSpan = max(0.0, landingOuter - bridgeStart)

        if bridgeSpan > 1_000.0 {
            for i in 1...Self.longHaulBridgeSteps {
                let u = Double(i) / Double(Self.longHaulBridgeSteps)
                let smooth = u * u * (3.0 - 2.0 * u)
                let d = bridgeStart + bridgeSpan * smooth
                if let last = distances.last, d > last + 100.0, d < landingOuter {
                    distances.append(d)
                }
            }
        }

        if let last = distances.last, landingOuter > last + 500.0, landingOuter < totalDistanceMeters {
            distances.append(landingOuter)
        }
        if let last = distances.last, landingInner > last + 500.0, landingInner < totalDistanceMeters {
            distances.append(landingInner)
        }
        distances.append(totalDistanceMeters)

        return distances.map { min(1.0, max(0.0, $0 / totalDistanceMeters)) }
    }

    public func cancel() {
        lock.lock()
        waypoints.removeAll()
        currentIndex = 0
        lastStepAdvanceTime = nil
        totalDistanceMeters = 0.0
        active = false
        lock.unlock()
    }

    public func isActive() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return active
    }

    public func currentProgress() -> R6X9StepTransitionProgress? {
        lock.lock()
        defer { lock.unlock() }
        guard active, waypoints.indices.contains(currentIndex) else { return nil }
        let cur = waypoints[currentIndex].r6x9Coordinate
        return R6X9StepTransitionProgress(
            currentCoordinate: cur,
            destination: destination,
            currentStep: currentIndex + 1,
            totalSteps: waypoints.count,
            remainingDistanceMeters: cur.distance(to: destination),
            totalDistanceMeters: totalDistanceMeters,
            isActive: true
        )
    }

    public func advance(toMonotonicTime now: TimeInterval) -> (target: R6X9AccessoryTarget, progress: R6X9StepTransitionProgress, didComplete: Bool)? {
        lock.lock()
        defer { lock.unlock() }
        guard active, !waypoints.isEmpty else { return nil }

        if let lastTime = lastStepAdvanceTime {
            if now - lastTime >= stepIntervalSeconds {
                if currentIndex + 1 < waypoints.count {
                    currentIndex += 1
                    lastStepAdvanceTime = now
                }
            }
        } else {
            lastStepAdvanceTime = now
        }

        let current = waypoints[currentIndex]
        let isFinal = (currentIndex >= waypoints.count - 1)
        let curCoord = current.r6x9Coordinate
        let progress = R6X9StepTransitionProgress(
            currentCoordinate: curCoord,
            destination: destination,
            currentStep: currentIndex + 1,
            totalSteps: waypoints.count,
            remainingDistanceMeters: isFinal ? 0.0 : curCoord.distance(to: destination),
            totalDistanceMeters: totalDistanceMeters,
            isActive: !isFinal
        )

        if isFinal {
            active = false
            arrivedDestination = destination
            waypoints.removeAll()
            currentIndex = 0
            lastStepAdvanceTime = nil
            totalDistanceMeters = 0.0
        }
        return (current, progress, isFinal)
    }

    private static func interpolateGreatCircle(
        lat1: Double,
        lon1: Double,
        lat2: Double,
        lon2: Double,
        fraction: Double
    ) -> (latitude: Double, longitude: Double) {
        let f = min(1.0, max(0.0, fraction))
        let phi1 = lat1 * .pi / 180.0
        let lam1 = lon1 * .pi / 180.0
        let phi2 = lat2 * .pi / 180.0
        let lam2 = lon2 * .pi / 180.0

        let x1 = cos(phi1) * cos(lam1), y1 = cos(phi1) * sin(lam1), z1 = sin(phi1)
        let x2 = cos(phi2) * cos(lam2), y2 = cos(phi2) * sin(lam2), z2 = sin(phi2)

        let dot = min(1.0, max(-1.0, x1 * x2 + y1 * y2 + z1 * z2))
        let omega = acos(dot)
        if omega < 1e-6 {
            return (lat1 + (lat2 - lat1) * f, lon1 + (lon2 - lon1) * f)
        }
        let sinOmega = sin(omega)
        let a = sin((1.0 - f) * omega) / sinOmega
        let b = sin(f * omega) / sinOmega
        let x = a * x1 + b * x2
        let y = a * y1 + b * y2
        let z = a * z1 + b * z2
        return (atan2(z, hypot(x, y)) * 180.0 / .pi, atan2(y, x) * 180.0 / .pi)
    }
}
