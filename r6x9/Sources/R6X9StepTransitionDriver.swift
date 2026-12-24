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
    public let headingDegrees: Double
    public let isActive: Bool

    public var fractionCompleted: Double {
        guard totalSteps > 0 else { return isActive ? 0.0 : 1.0 }
        return min(1.0, max(0.0, Double(currentStep) / Double(totalSteps)))
    }

    public var percentage: Int {
        Int((fractionCompleted * 100.0).rounded())
    }
}

/// Deterministic 7-step Great-Circle SLERP generator for long-distance jumps (`> 15 km`).
/// Uses exact fractions `[0.05, 0.12, 0.25, 0.45, 0.70, 0.88, 1.0]` with live bearing and speed
/// so `$GPRMC` course/speed and map pin heading stay aligned along the geodesic path.
public final class R6X9StepTransitionDriver: @unchecked Sendable {
    public static let longJumpThresholdMeters: Double = 15_000.0
    public static let stepFractions: [Double] = [0.05, 0.12, 0.25, 0.45, 0.70, 0.88, 1.0]
    public static let stepSleepNanoseconds: UInt64 = 1_500_000_000 // 1.5s per step
    public static let stepDurationSeconds: TimeInterval = 1.5

    public init() {}

    /// Estimated seconds for a transition from `origin` to `destination`.
    public static func estimatedTransitionSeconds(distanceMeters: Double) -> Int {
        guard distanceMeters > longJumpThresholdMeters else { return 1 }
        return Int((Double(stepFractions.count - 1) * stepDurationSeconds).rounded())
    }

    /// Validates that a coordinate has finite latitude (`-90...90`), longitude (`-180...180`), and altitude.
    public static func isValidCoordinate(_ coord: R6X9Coordinate) -> Bool {
        coord.latitude.isFinite
            && coord.longitude.isFinite
            && coord.altitude.isFinite
            && (-90.0...90.0).contains(coord.latitude)
            && (-180.0...180.0).contains(coord.longitude)
    }

    /// Generates the 7 Great-Circle waypoints (`[0.05, 0.12, 0.25, 0.45, 0.70, 0.88, 1.0]`)
    /// with geodesic course (`courseDegrees`) and plausible transit speed (`speedKnots`).
    public static func buildSevenStepWaypoints(
        from origin: R6X9Coordinate,
        to destination: R6X9Coordinate
    ) -> [R6X9AccessoryTarget] {
        guard isValidCoordinate(origin), isValidCoordinate(destination) else {
            return []
        }
        var result: [R6X9AccessoryTarget] = []
        result.reserveCapacity(stepFractions.count)

        var prev = origin
        let lastIdx = stepFractions.count - 1
        for (idx, fraction) in stepFractions.enumerated() {
            let isFinal = (idx == lastIdx)
            let latLon: (latitude: Double, longitude: Double)
            if isFinal {
                latLon = (destination.latitude, destination.longitude)
            } else {
                latLon = interpolateGreatCircle(
                    lat1: origin.latitude,
                    lon1: origin.longitude,
                    lat2: destination.latitude,
                    lon2: destination.longitude,
                    fraction: fraction
                )
            }

            let alt = origin.altitude + (destination.altitude - origin.altitude) * fraction
            let nextCoord = R6X9Coordinate(latitude: latLon.latitude, longitude: latLon.longitude, altitude: alt)
            let bearing = prev.bearing(to: nextCoord)
            let hopMeters = prev.distance(to: nextCoord)

            // Smooth plausible transit knots for $GPRMC, settling to 0.0 on final step
            let speedKnots: Double
            if isFinal {
                speedKnots = 0.0
            } else {
                let rawKnots = (hopMeters / stepDurationSeconds) * 1.9438444924406
                speedKnots = min(65.0, max(18.0, rawKnots * 0.05))
            }

            result.append(
                R6X9AccessoryTarget(
                    latitude: nextCoord.latitude,
                    longitude: nextCoord.longitude,
                    altitude: alt,
                    speedKnots: speedKnots,
                    courseDegrees: bearing
                )
            )
            prev = nextCoord
        }
        return result
    }

    public static func interpolateGreatCircle(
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
        if abs(sinOmega) < 1e-6 {
            // Near-antipodal endpoints: rotate along a deterministic orthogonal great-circle axis to avoid NaN.
            var ox = -y1
            var oy = x1
            var oz = 0.0
            let norm = sqrt(ox * ox + oy * oy)
            if norm < 1e-6 {
                ox = 0.0
                oy = -z1
                oz = y1
            } else {
                ox /= norm
                oy /= norm
            }
            let theta = f * omega
            let x = cos(theta) * x1 + sin(theta) * ox
            let y = cos(theta) * y1 + sin(theta) * oy
            let z = cos(theta) * z1 + sin(theta) * oz
            return (atan2(z, hypot(x, y)) * 180.0 / .pi, atan2(y, x) * 180.0 / .pi)
        }
        let a = sin((1.0 - f) * omega) / sinOmega
        let b = sin(f * omega) / sinOmega
        let x = a * x1 + b * x2
        let y = a * y1 + b * y2
        let z = a * z1 + b * z2
        return (atan2(z, hypot(x, y)) * 180.0 / .pi, atan2(y, x) * 180.0 / .pi)
    }
}
