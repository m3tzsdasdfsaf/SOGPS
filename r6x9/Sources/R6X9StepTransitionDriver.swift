//
//  R6X9StepTransitionDriver.swift
//  r6x9
//

import CoreLocation
import Foundation

public struct R6X9StepTransitionProgress: Equatable, Sendable {
    public let trajectoryID: UUID
    public let currentCoordinate: R6X9Coordinate
    public let destination: R6X9Coordinate
    public let currentStep: Int
    public let totalSteps: Int
    public let remainingDistanceMeters: Double
    public let totalDistanceMeters: Double
    public let headingDegrees: Double
    public let isActive: Bool
    private let continuousFraction: Double?

    public init(
        trajectoryID: UUID = UUID(),
        currentCoordinate: R6X9Coordinate,
        destination: R6X9Coordinate,
        currentStep: Int,
        totalSteps: Int,
        remainingDistanceMeters: Double,
        totalDistanceMeters: Double,
        headingDegrees: Double,
        isActive: Bool,
        continuousFraction: Double? = nil
    ) {
        self.trajectoryID = trajectoryID
        self.currentCoordinate = currentCoordinate
        self.destination = destination
        self.currentStep = currentStep
        self.totalSteps = totalSteps
        self.remainingDistanceMeters = remainingDistanceMeters
        self.totalDistanceMeters = totalDistanceMeters
        self.headingDegrees = headingDegrees
        self.isActive = isActive
        self.continuousFraction = continuousFraction
    }

    public var fractionCompleted: Double {
        if let continuousFraction, continuousFraction.isFinite {
            return min(1.0, max(0.0, continuousFraction))
        }
        guard totalSteps > 0 else { return isActive ? 0.0 : 1.0 }
        return min(1.0, max(0.0, Double(currentStep) / Double(totalSteps)))
    }

    public var percentage: Int {
        Int((fractionCompleted * 100.0).rounded())
    }
}

/// Continuous snapshot evaluated along a 7-stage Great-Circle trajectory at any `0.20s` NMEA tick.
public struct R6X9StepTrajectorySample: Equatable, Sendable {
    public let coordinate: R6X9Coordinate
    public let currentStep: Int
    public let totalSteps: Int
    public let fractionCompleted: Double
    public let remainingDistanceMeters: Double
    public let totalDistanceMeters: Double
    public let instantaneousCourseDegrees: Double
    public let isCompleted: Bool
}

/// Deterministic, kinematically bounded 7-stage Great-Circle trajectory (`[0.05, 0.12, 0.25, 0.45, 0.70, 0.88, 1.0]`)
/// whose per-stage durations guarantee peak speed remains below `maxTransitCruiseSpeedMps` (`450.0 m/s`, ~`874.7 kt < 999.9 kt`).
public struct R6X9StepTransitionTrajectory: Equatable, Sendable {
    public let id: UUID
    public let origin: R6X9Coordinate
    public let destination: R6X9Coordinate
    public let totalDistanceMeters: Double
    public let stageFractions: [Double]
    public let stageDurations: [TimeInterval]
    public let cumulativeStageDurations: [TimeInterval]
    public let totalDurationSeconds: TimeInterval

    public var totalSteps: Int { stageFractions.count }

    /// Computes the true Great-Circle arrival tangent azimuth at `destination`.
    public func arrivalTangentCourseDegrees() -> Double {
        guard totalDistanceMeters >= 0.01 else { return 0.0 }
        if totalDistanceMeters >= 1.0 {
            let preLatLon = R6X9StepTransitionDriver.interpolateGreatCircle(
                lat1: origin.latitude,
                lon1: origin.longitude,
                lat2: destination.latitude,
                lon2: destination.longitude,
                fraction: 0.9995
            )
            let preCoord = R6X9Coordinate(
                latitude: preLatLon.latitude,
                longitude: preLatLon.longitude,
                altitude: destination.altitude
            )
            if preCoord.distance(to: destination) >= 0.01 {
                return preCoord.bearing(to: destination)
            }
        }
        return origin.bearing(to: destination)
    }

    public func sample(atElapsedSeconds elapsed: TimeInterval) -> R6X9StepTrajectorySample {
        let clampedElapsed = max(0.0, elapsed)
        let lastIdx = max(0, stageFractions.count - 1)
        if stageFractions.isEmpty || totalDurationSeconds <= 0.0 || clampedElapsed >= totalDurationSeconds {
            let finalCourse = arrivalTangentCourseDegrees()
            return R6X9StepTrajectorySample(
                coordinate: destination,
                currentStep: max(1, stageFractions.count),
                totalSteps: max(1, stageFractions.count),
                fractionCompleted: 1.0,
                remainingDistanceMeters: 0.0,
                totalDistanceMeters: totalDistanceMeters,
                instantaneousCourseDegrees: finalCourse,
                isCompleted: true
            )
        }

        var stageIdx = lastIdx
        var stageStartTime = 0.0
        for idx in 0..<stageFractions.count {
            if clampedElapsed < cumulativeStageDurations[idx] {
                stageIdx = idx
                break
            }
            stageStartTime = cumulativeStageDurations[idx]
        }

        let stageStartFrac = stageIdx == 0 ? 0.0 : stageFractions[stageIdx - 1]
        let stageEndFrac = stageFractions[stageIdx]
        let stageDur = max(0.001, stageDurations[stageIdx])
        let localRatio = min(1.0, max(0.0, (clampedElapsed - stageStartTime) / stageDur))
        let frac = stageStartFrac + (stageEndFrac - stageStartFrac) * localRatio

        let latLon = R6X9StepTransitionDriver.interpolateGreatCircle(
            lat1: origin.latitude,
            lon1: origin.longitude,
            lat2: destination.latitude,
            lon2: destination.longitude,
            fraction: frac
        )
        let alt = origin.altitude + (destination.altitude - origin.altitude) * frac
        let coord = R6X9Coordinate(latitude: latLon.latitude, longitude: latLon.longitude, altitude: alt)

        let aheadFrac = min(1.0, frac + 0.0005)
        let aheadLatLon = aheadFrac >= 1.0
            ? (latitude: destination.latitude, longitude: destination.longitude)
            : R6X9StepTransitionDriver.interpolateGreatCircle(
                lat1: origin.latitude,
                lon1: origin.longitude,
                lat2: destination.latitude,
                lon2: destination.longitude,
                fraction: aheadFrac
            )
        let aheadCoord = R6X9Coordinate(latitude: aheadLatLon.latitude, longitude: aheadLatLon.longitude, altitude: alt)
        let course = coord.distance(to: aheadCoord) >= 0.01
            ? coord.bearing(to: aheadCoord)
            : arrivalTangentCourseDegrees()
        let remaining = max(0.0, coord.distance(to: destination))

        return R6X9StepTrajectorySample(
            coordinate: coord,
            currentStep: stageIdx + 1,
            totalSteps: stageFractions.count,
            fractionCompleted: min(1.0, max(0.0, frac)),
            remainingDistanceMeters: remaining,
            totalDistanceMeters: totalDistanceMeters,
            instantaneousCourseDegrees: course,
            isCompleted: false
        )
    }
}

/// Deterministic 7-step Great-Circle SLERP generator for long-distance jumps (`> 15 km`).
/// Uses exact fractions `[0.05, 0.12, 0.25, 0.45, 0.70, 0.88, 1.0]` with kinematically bounded
/// stage durations so 5 Hz `$GPRMC` speed/course stay strictly aligned with frame-to-frame motion.
public final class R6X9StepTransitionDriver: @unchecked Sendable {
    public static let longJumpThresholdMeters: Double = 15_000.0
    public static let stepFractions: [Double] = [0.05, 0.12, 0.25, 0.45, 0.70, 0.88, 1.0]
    public static let stepSleepNanoseconds: UInt64 = 1_500_000_000 // 1.5s minimum per stage
    public static let stepDurationSeconds: TimeInterval = 1.5
    public static let maxValidNMEASpeedKnots: Double = 999.9
    /// Provides a ~12.5% 5 Hz scheduling-jitter margin below the 999.9 kt 3-digit `$GPRMC` speed field ceiling.
    public static let maxTransitCruiseSpeedMps: Double = 450.0
    private static let knotsPerMeterPerSecond: Double = 1.9438444924406
    private static let stageSpeedMultipliers: [Double] = [0.45, 0.65, 0.85, 1.00, 1.00, 0.80, 0.50]

    public init() {}

    /// Computes per-stage durations so peak transit speed stays below `maxTransitCruiseSpeedMps`.
    /// Returns zero-duration stages for sub-0.5m distances so identical endpoints complete immediately.
    public static func computeStageDurations(
        totalDistanceMeters: Double,
        minStageDurationSeconds: TimeInterval = stepDurationSeconds
    ) -> [TimeInterval] {
        guard totalDistanceMeters.isFinite && totalDistanceMeters >= 0.5 else {
            return Array(repeating: 0.0, count: stepFractions.count)
        }
        let floorDuration = minStageDurationSeconds.isFinite
            ? max(0.20, minStageDurationSeconds)
            : stepDurationSeconds
        var durations: [TimeInterval] = []
        durations.reserveCapacity(stepFractions.count)
        var prevFrac = 0.0
        for (idx, frac) in stepFractions.enumerated() {
            let deltaFrac = max(0.0, frac - prevFrac)
            prevFrac = frac
            let stageMeters = totalDistanceMeters * deltaFrac
            let multiplier = idx < stageSpeedMultipliers.count ? stageSpeedMultipliers[idx] : 1.0
            let maxStageSpeed = max(1.0, maxTransitCruiseSpeedMps * multiplier)
            let minKinematicSeconds = stageMeters / maxStageSpeed
            durations.append(max(floorDuration, minKinematicSeconds))
        }
        return durations
    }

    /// Builds a continuous, kinematically bounded 7-stage Great-Circle trajectory.
    public static func makeTrajectory(
        id: UUID = UUID(),
        from origin: R6X9Coordinate,
        to destination: R6X9Coordinate,
        minStageDurationSeconds: TimeInterval = stepDurationSeconds
    ) -> R6X9StepTransitionTrajectory? {
        guard isValidCoordinate(origin), isValidCoordinate(destination) else {
            return nil
        }
        let totalDistance = origin.distance(to: destination)
        let durations = computeStageDurations(
            totalDistanceMeters: totalDistance,
            minStageDurationSeconds: minStageDurationSeconds
        )
        var cumulative: [TimeInterval] = []
        cumulative.reserveCapacity(durations.count)
        var running = 0.0
        for d in durations {
            running += d
            cumulative.append(running)
        }
        return R6X9StepTransitionTrajectory(
            id: id,
            origin: origin,
            destination: destination,
            totalDistanceMeters: totalDistance,
            stageFractions: stepFractions,
            stageDurations: durations,
            cumulativeStageDurations: cumulative,
            totalDurationSeconds: running
        )
    }

    /// Estimated seconds for a kinematically bounded transition over `distanceMeters`.
    public static func estimatedTransitionSeconds(
        distanceMeters: Double,
        thresholdMeters: Double = longJumpThresholdMeters,
        minStageDurationSeconds: TimeInterval = stepDurationSeconds
    ) -> Int {
        guard distanceMeters.isFinite, distanceMeters > thresholdMeters else { return 1 }
        let totalSeconds = computeStageDurations(
            totalDistanceMeters: distanceMeters,
            minStageDurationSeconds: minStageDurationSeconds
        ).reduce(0.0, +)
        return max(1, Int(totalSeconds.rounded()))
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
    /// with geodesic course (`courseDegrees`) and stage-consistent speed (`speedKnots = hopMeters / stageDuration`).
    public static func buildSevenStepWaypoints(
        from origin: R6X9Coordinate,
        to destination: R6X9Coordinate,
        minStageDurationSeconds: TimeInterval = stepDurationSeconds
    ) -> [R6X9AccessoryTarget] {
        guard isValidCoordinate(origin), isValidCoordinate(destination) else {
            return []
        }
        let totalDistance = origin.distance(to: destination)
        let durations = computeStageDurations(
            totalDistanceMeters: totalDistance,
            minStageDurationSeconds: minStageDurationSeconds
        )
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
            let hopMeters = prev.distance(to: nextCoord)
            let bearing = hopMeters >= 0.01 ? prev.bearing(to: nextCoord) : 0.0
            let speedKnots: Double
            if totalDistance < 0.5 || durations[idx] <= 0.0 {
                speedKnots = 0.0
            } else {
                speedKnots = min(maxValidNMEASpeedKnots, (hopMeters / durations[idx]) * knotsPerMeterPerSecond)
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
                let poleNorm = max(1e-9, hypot(oy, oz))
                oy /= poleNorm
                oz /= poleNorm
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
