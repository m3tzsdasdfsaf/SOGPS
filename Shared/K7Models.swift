import CoreLocation
import Foundation

// MARK: - Coordinate Model

public struct K7Coordinate: Codable, Hashable, Sendable {
    public var latitude: Double
    public var longitude: Double
    public var altitude: Double

    public init(latitude: Double, longitude: Double, altitude: Double = 18.0) {
        self.latitude = latitude
        self.longitude = longitude
        self.altitude = altitude
    }

    public init(_ clCoordinate: CLLocationCoordinate2D, altitude: Double = 18.0) {
        self.latitude = clCoordinate.latitude
        self.longitude = clCoordinate.longitude
        self.altitude = altitude
    }

    public var clCoordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }

    public func distance(to other: K7Coordinate) -> CLLocationDistance {
        let a = CLLocation(latitude: latitude, longitude: longitude)
        let b = CLLocation(latitude: other.latitude, longitude: other.longitude)
        return a.distance(from: b)
    }

    public func bearing(to other: K7Coordinate) -> Double {
        let lat1 = latitude * .pi / 180.0
        let lon1 = longitude * .pi / 180.0
        let lat2 = other.latitude * .pi / 180.0
        let lon2 = other.longitude * .pi / 180.0
        let dLon = lon2 - lon1
        let y = sin(dLon) * cos(lat2)
        let x = cos(lat1) * sin(lat2) - sin(lat1) * cos(lat2) * cos(dLon)
        let radians = atan2(y, x)
        let degrees = radians * 180.0 / .pi
        return (degrees + 360.0).truncatingRemainder(dividingBy: 360.0)
    }

    public func offset(distanceMeters: Double, bearingDegrees: Double) -> K7Coordinate {
        let earthRadius = 6_371_000.0
        let angularDistance = distanceMeters / earthRadius
        let bearingRad = bearingDegrees * .pi / 180.0
        let lat1 = latitude * .pi / 180.0
        let lon1 = longitude * .pi / 180.0

        let lat2 = asin(
            sin(lat1) * cos(angularDistance) +
            cos(lat1) * sin(angularDistance) * cos(bearingRad)
        )
        let lon2 = lon1 + atan2(
            sin(bearingRad) * sin(angularDistance) * cos(lat1),
            cos(angularDistance) - sin(lat1) * sin(lat2)
        )

        return K7Coordinate(
            latitude: lat2 * 180.0 / .pi,
            longitude: lon2 * 180.0 / .pi,
            altitude: altitude
        )
    }

    public var formattedString: String {
        String(format: "%.6f, %.6f", latitude, longitude)
    }
}

// MARK: - Simulation Engine Types

public enum K7EngineType: String, CaseIterable, Identifiable, Codable, Sendable {
    case virtualAccessory = "Virtual Accessory"
    case onDevicePairing = "On-Device Pairing"

    public var id: String { rawValue }

    public var shortTitle: String {
        switch self {
        case .virtualAccessory: return "iAP2 / NMEA"
        case .onDevicePairing: return "RSD / XPC"
        }
    }

    public var subtitle: String {
        switch self {
        case .virtualAccessory:
            return "External GPS accessory emulation (isProducedByAccessory = true)"
        case .onDevicePairing:
            return "Local Bonjour pairing & developer location injection"
        }
    }

    public var systemImage: String {
        switch self {
        case .virtualAccessory: return "antenna.radiowaves.left.and.right"
        case .onDevicePairing: return "link.circle.fill"
        }
    }
}

// MARK: - Coordinate Source Modes

public enum K7SourceMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case staticPoint = "Static"
    case routePlayback = "Route"
    case randomJitter = "Jitter"
    case scheduled = "Schedule"

    public var id: String { rawValue }

    public var systemImage: String {
        switch self {
        case .staticPoint: return "mappin.and.ellipse"
        case .routePlayback: return "point.topleft.down.curvedto.point.bottomright.up"
        case .randomJitter: return "waveform.path.ecg"
        case .scheduled: return "clock.arrow.2.circlepath"
        }
    }
}

// MARK: - Travel Modes for K7RouteEngine

public enum K7TravelMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case walking = "Walking"
    case cycling = "Cycling"
    case driving = "Driving"

    public var id: String { rawValue }

    /// Realistic cruising speed in meters per second.
    public var speedMetersPerSecond: Double {
        switch self {
        case .walking: return 1.45   // ~5.2 km/h
        case .cycling: return 5.50   // ~19.8 km/h
        case .driving: return 14.50  // ~52.2 km/h
        }
    }

    public var speedKmh: Double {
        speedMetersPerSecond * 3.6
    }

    public var systemImage: String {
        switch self {
        case .walking: return "figure.walk"
        case .cycling: return "bicycle"
        case .driving: return "car.fill"
        }
    }
}

// MARK: - Route Waypoint

public struct K7RouteWaypoint: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public var name: String
    public var coordinate: K7Coordinate

    public init(id: UUID = UUID(), name: String, coordinate: K7Coordinate) {
        self.id = id
        self.name = name
        self.coordinate = coordinate
    }
}

// MARK: - Schedule Rule

public struct K7ScheduleRule: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public var label: String
    public var coordinate: K7Coordinate
    public var hour: Int
    public var minute: Int
    public var isEnabled: Bool

    public init(
        id: UUID = UUID(),
        label: String,
        coordinate: K7Coordinate,
        hour: Int,
        minute: Int,
        isEnabled: Bool = true
    ) {
        self.id = id
        self.label = label
        self.coordinate = coordinate
        self.hour = max(0, min(23, hour))
        self.minute = max(0, min(59, minute))
        self.isEnabled = isEnabled
    }

    public var formattedTime: String {
        String(format: "%02d:%02d", hour, minute)
    }

    public var minutesSinceMidnight: Int {
        hour * 60 + minute
    }
}

// MARK: - Telemetry Sample (NMEA / GPS Synthesis)

public struct K7SatelliteInfo: Hashable, Sendable {
    public let prn: Int
    public let elevation: Int
    public let azimuth: Int
    public let snr: Int

    public init(prn: Int, elevation: Int, azimuth: Int, snr: Int) {
        self.prn = prn
        self.elevation = elevation
        self.azimuth = azimuth
        self.snr = snr
    }
}

public struct K7TelemetrySample: Sendable {
    public let timestamp: Date
    public let coordinate: K7Coordinate
    public let speedMetersPerSecond: Double
    public let headingDegrees: Double
    public let hdop: Double
    public let geoidSeparation: Double
    public let satellites: [K7SatelliteInfo]

    public var speedKnots: Double {
        speedMetersPerSecond * 1.943844
    }

    public var satelliteCount: Int {
        satellites.count
    }

    public init(
        timestamp: Date = Date(),
        coordinate: K7Coordinate,
        speedMetersPerSecond: Double,
        headingDegrees: Double,
        hdop: Double,
        geoidSeparation: Double,
        satellites: [K7SatelliteInfo]
    ) {
        self.timestamp = timestamp
        self.coordinate = coordinate
        self.speedMetersPerSecond = speedMetersPerSecond
        self.headingDegrees = headingDegrees
        self.hdop = hdop
        self.geoidSeparation = geoidSeparation
        self.satellites = satellites
    }
}

// MARK: - Tunnel Status & Logs (Shared with K7Tunnel)

public struct K7TunnelLogEntry: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public let timestamp: Date
    public let action: String
    public let target: String

    public init(id: UUID = UUID(), timestamp: Date = Date(), action: String, target: String) {
        self.id = id
        self.timestamp = timestamp
        self.action = action
        self.target = target
    }
}

public struct K7TunnelStats: Codable, Sendable {
    public var isRunning: Bool
    public var dnsBlockedCount: Int
    public var ipBlockedCount: Int
    public var dnsForwardedCount: Int
    public var resolvedBlockedIPCount: Int
    public var lastUpdated: Date

    public init(
        isRunning: Bool = false,
        dnsBlockedCount: Int = 0,
        ipBlockedCount: Int = 0,
        dnsForwardedCount: Int = 0,
        resolvedBlockedIPCount: Int = 0,
        lastUpdated: Date = Date()
    ) {
        self.isRunning = isRunning
        self.dnsBlockedCount = dnsBlockedCount
        self.ipBlockedCount = ipBlockedCount
        self.dnsForwardedCount = dnsForwardedCount
        self.resolvedBlockedIPCount = resolvedBlockedIPCount
        self.lastUpdated = lastUpdated
    }
}
