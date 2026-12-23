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

/// Thread-safe Great-Circle SLERP interpolator that splits long GPS leaps into smooth
/// intermediate hops (e.g. every 5–10 km) before settling on the final destination,
/// reducing the likelihood of iOS `CLNmeaScreener` rejecting sudden long jumps.
public final class R6X9StepTransitionDriver: @unchecked Sendable {
    private let lock = NSLock()
    private var waypoints: [R6X9AccessoryTarget] = []
    private var currentIndex: Int = 0
    private var stepIntervalSeconds: TimeInterval = 1.0
    private var lastStepAdvanceTime: TimeInterval?
    private var totalDistanceMeters: Double = 0.0
    private var destination: R6X9Coordinate = R6X9Coordinate(latitude: 0, longitude: 0)
    private var active: Bool = false

    private static let maxAdaptiveSteps = 40

    public init() {}

    @discardableResult
    public func configure(
        from origin: R6X9Coordinate,
        to destination: R6X9Coordinate,
        stepDistanceMeters: Double,
        stepIntervalSeconds: TimeInterval
    ) -> Bool {
        let clampedStep = max(1_000.0, stepDistanceMeters)
        let clampedInterval = max(0.3, min(10.0, stepIntervalSeconds))
        let totalDist = origin.distance(to: destination)
        guard totalDist.isFinite, totalDist > clampedStep else {
            cancel()
            return false
        }

        let rawStepCount = Int(ceil(totalDist / clampedStep))
        let stepCount = max(2, min(Self.maxAdaptiveSteps, rawStepCount))
        let useProgressiveRamp = rawStepCount > Self.maxAdaptiveSteps

        var generated: [R6X9AccessoryTarget] = []
        generated.reserveCapacity(stepCount)

        var prev = origin
        for i in 1...stepCount {
            let linearT = Double(i) / Double(stepCount)
            let fraction: Double
            if i == stepCount {
                fraction = 1.0
            } else if useProgressiveRamp {
                fraction = 0.25 * linearT + 0.75 * (linearT * linearT)
            } else {
                fraction = linearT
            }

            let coord: (latitude: Double, longitude: Double)
            if i == stepCount {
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
            let hopDist = prev.distance(to: nextCoord)
            let bearing = prev.bearing(to: nextCoord)
            let isFinal = (i == stepCount)
            let rawKnots = (hopDist / max(0.5, clampedInterval)) * 1.9438444924406
            let speedKnots = isFinal ? 0.0 : min(180.0, max(15.0, rawKnots * 0.05))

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
