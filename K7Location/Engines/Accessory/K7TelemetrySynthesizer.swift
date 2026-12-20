import Foundation

/// Synthesizes realistic, time-varying GPS telemetry so downstream consumers never
/// observe frozen coordinates, flat altitudes, or static satellite constellations.
public final class K7TelemetrySynthesizer: @unchecked Sendable {
    private let lock = NSLock()
    private var startTime: Date = Date()
    private var tickCount: UInt64 = 0
    private var currentHeading: Double = 0.0
    private var lastBaseCoordinate: K7Coordinate?

    /// Subtle micro-jitter radius in meters (realistic CEP scatter when stationary).
    public var microJitterMeters: Double = 0.65

    /// Base GPS constellation PRNs simulated in view.
    private let basePRNs: [Int] = [2, 5, 7, 10, 13, 16, 20, 21, 24, 27, 30, 32]

    public init() {}

    public func resetPhase() {
        lock.lock()
        defer { lock.unlock() }
        startTime = Date()
        tickCount = 0
    }

    public func synthesize(
        target: K7Coordinate,
        speedMetersPerSecond: Double,
        headingDegrees: Double?,
        applyKalmanNudge: Bool = false
    ) -> K7TelemetrySample {
        lock.lock()
        defer { lock.unlock() }

        tickCount &+= 1
        let now = Date()
        let elapsed = now.timeIntervalSince(startTime)

        // Compute heading if not explicitly supplied
        if let headingDegrees, headingDegrees.isFinite {
            currentHeading = (headingDegrees + 360.0).truncatingRemainder(dividingBy: 360.0)
        } else if let prev = lastBaseCoordinate, prev.distance(to: target) > 0.2 {
            currentHeading = prev.bearing(to: target)
        }
        lastBaseCoordinate = target

        // Apply subtle CEP micro-jitter or Kalman reset micro-nudge
        let jitterRadius: Double
        if applyKalmanNudge {
            // Alternating sub-meter orthogonal micro-nudges force locationd Kalman filter reset
            jitterRadius = 1.15
        } else {
            jitterRadius = microJitterMeters * Double.random(in: 0.25...1.0)
        }
        let jitterBearing = applyKalmanNudge
            ? Double((tickCount % 4) * 90)
            : Double.random(in: 0.0..<360.0)

        var jittered = target.offset(distanceMeters: jitterRadius, bearingDegrees: jitterBearing)

        // Realistic barometric + ellipsoidal altitude oscillation (±1.4m smooth wave + tiny noise)
        let altitudeWave = sin(elapsed * 0.23) * 1.1 + cos(elapsed * 0.07) * 0.45
        let altitudeNoise = Double.random(in: -0.18...0.18)
        jittered.altitude = max(-50.0, target.altitude + altitudeWave + altitudeNoise)

        // Dynamic satellite count between 8 and 12 with realistic elevation/azimuth/SNR drift
        let visibleCount = 8 + Int((sin(elapsed * 0.09) + 1.0) * 2.0) // 8...12
        let clampedCount = max(8, min(basePRNs.count, visibleCount))

        var satellites: [K7SatelliteInfo] = []
        satellites.reserveCapacity(clampedCount)

        for i in 0..<clampedCount {
            let prn = basePRNs[i]
            let phase = elapsed * 0.015 + Double(i) * 0.62
            let elevation = Int(max(12.0, min(85.0, 46.0 + sin(phase) * 32.0)))
            let azimuth = Int((Double(i * 31) + elapsed * 0.4).truncatingRemainder(dividingBy: 360.0))
            let snrBase = 34.0 + sin(phase * 1.7) * 8.0 + Double.random(in: -2.0...2.0)
            let snr = Int(max(22.0, min(49.0, snrBase)))
            satellites.append(K7SatelliteInfo(prn: prn, elevation: elevation, azimuth: azimuth, snr: snr))
        }

        // HDOP inversely correlated with satellite count
        let baseHDOP = 1.35 - (Double(clampedCount - 8) * 0.11)
        let hdop = max(0.65, min(1.80, baseHDOP + Double.random(in: -0.06...0.06)))

        // Subtle speed micro-variation when moving
        let effectiveSpeed: Double
        if speedMetersPerSecond > 0.05 {
            effectiveSpeed = max(0.0, speedMetersPerSecond + Double.random(in: -0.08...0.08))
        } else {
            effectiveSpeed = Double.random(in: 0.0...0.06)
        }

        return K7TelemetrySample(
            timestamp: now,
            coordinate: jittered,
            speedMetersPerSecond: effectiveSpeed,
            headingDegrees: currentHeading,
            hdop: hdop,
            geoidSeparation: 36.4,
            satellites: satellites
        )
    }
}
