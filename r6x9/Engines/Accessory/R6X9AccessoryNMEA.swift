//
//  R6X9AccessoryNMEA.swift
//  r6x9
//

import CoreLocation
import Foundation

public struct R6X9AccessoryTarget: Equatable, Sendable {
    public var latitude: Double
    public var longitude: Double
    public var altitude: Double
    public var speedKnots: Double
    public var courseDegrees: Double

    public init(
        latitude: Double,
        longitude: Double,
        altitude: Double = 18.0,
        speedKnots: Double = 0.0,
        courseDegrees: Double = 0.0
    ) {
        self.latitude = latitude
        self.longitude = longitude
        self.altitude = altitude
        self.speedKnots = speedKnots
        self.courseDegrees = courseDegrees
    }

    public init(coordinate: R6X9Coordinate, speedMetersPerSecond: Double = 0.0, headingDegrees: Double = 0.0) {
        self.latitude = coordinate.latitude
        self.longitude = coordinate.longitude
        self.altitude = coordinate.altitude
        self.speedKnots = max(0.0, speedMetersPerSecond) * 1.9438444924406
        self.courseDegrees = headingDegrees
    }

    public var r6x9Coordinate: R6X9Coordinate {
        R6X9Coordinate(latitude: latitude, longitude: longitude, altitude: altitude)
    }
}

public enum R6X9NMEAValidationError: LocalizedError, Equatable, Sendable {
    case nonFiniteCoordinate
    case latitudeOutOfRange(Double)
    case longitudeOutOfRange(Double)
    case altitudeOutOfRange(Double)
    case negativeSpeed(Double)
    case nonFiniteCourse
    case staleTimestamp(ageSeconds: Double)
    case nonMonotonicTimestamp

    public var errorDescription: String? {
        switch self {
        case .nonFiniteCoordinate:
            return "Non-finite coordinate value (NaN/Inf)"
        case .latitudeOutOfRange(let lat):
            return "Latitude out of range (-90...90): \(lat)"
        case .longitudeOutOfRange(let lon):
            return "Longitude out of range (-180...180): \(lon)"
        case .altitudeOutOfRange(let alt):
            return "Altitude out of range (-500...50000): \(alt)"
        case .negativeSpeed(let spd):
            return "Negative speedKnots: \(spd)"
        case .nonFiniteCourse:
            return "Non-finite courseDegrees (NaN/Inf)"
        case .staleTimestamp(let age):
            return String(format: "Stale NMEA timestamp (age=%.2fs)", age)
        case .nonMonotonicTimestamp:
            return "Non-monotonic NMEA timestamp"
        }
    }
}

/// iAP2 Identification (`0x1D01`), TLV-framed LocationInformation (`0xFFFB`), and realistic
/// NMEA-0183 (`$GPGGA` / `$GPRMC`) sentence generator with EGM96 geoid undulation.
public enum R6X9AccessoryNMEA {
    private static let egm96CoarseGrid: [[Double]] = [
        [ 13.6,  13.6,  13.6,  13.6,  13.6,  13.6,  13.6,  13.6,  13.6,  13.6,  13.6,  13.6,  13.6],
        [  6.0,  15.0, -27.0, -46.0, -10.0,  61.0,  48.0,  17.0, -13.0, -35.0, -26.0,  15.0,   6.0],
        [-10.0, -22.0, -36.0, -26.0, -44.0,  33.0,  36.0,  15.0, -21.0, -37.0,  10.0,  32.0, -10.0],
        [ 22.0,  -6.0, -12.0,  12.0,  -8.0,  10.0,  17.0, -13.0, -45.0, -76.0,  55.0,  75.0,  22.0],
        [ 34.0, -12.0, -10.0,   2.0,  18.0,  -4.0,  22.0,  30.0,  23.0, -28.0, -29.0,  27.0,  34.0],
        [-51.0, -56.0, -37.0, -10.0,  19.0,  17.0,  21.0,  26.0,  36.0,   4.0, -23.0, -33.0, -51.0],
        [-29.5, -29.5, -29.5, -29.5, -29.5, -29.5, -29.5, -29.5, -29.5, -29.5, -29.5, -29.5, -29.5],
    ]

    public static func estimatedGeoidSeparation(latitude: Double, longitude: Double) -> Double {
        guard latitude.isFinite, longitude.isFinite else { return 0.0 }
        let clampedLat = min(90.0, max(-90.0, latitude))
        var wrappedLon = ((longitude + 180.0).truncatingRemainder(dividingBy: 360.0) + 360.0)
            .truncatingRemainder(dividingBy: 360.0) - 180.0
        if wrappedLon < -180.0 { wrappedLon = -180.0 }

        let rowPos = (90.0 - clampedLat) / 30.0
        let colPos = (wrappedLon + 180.0) / 30.0
        let r0 = min(5, max(0, Int(floor(rowPos))))
        let c0 = min(11, max(0, Int(floor(colPos))))
        let ty = rowPos - Double(r0)
        let tx = colPos - Double(c0)

        let top = egm96CoarseGrid[r0][c0] * (1.0 - tx) + egm96CoarseGrid[r0][c0 + 1] * tx
        let bot = egm96CoarseGrid[r0 + 1][c0] * (1.0 - tx) + egm96CoarseGrid[r0 + 1][c0 + 1] * tx
        return top * (1.0 - ty) + bot * ty
    }

    public static func formatCoordinate(_ value: Double, isLatitude: Bool) -> (String, String) {
        let limit = isLatitude ? 90.0 : 180.0
        let safe = value.isFinite ? min(limit, max(-limit, value)) : 0.0
        let units = Int((abs(safe) * 60.0 * 10000.0).rounded())
        let degrees = units / 600_000
        let minutes = Double(units % 600_000) / 10000.0
        let hemisphere = isLatitude ? (safe < 0 ? "S" : "N") : (safe < 0 ? "W" : "E")
        let formatted = isLatitude
            ? String(format: "%02d%07.4f", degrees, minutes)
            : String(format: "%03d%07.4f", degrees, minutes)
        return (formatted, hemisphere)
    }

    public static func sentence(body: String) -> String {
        var checksum: UInt8 = 0
        for byte in body.utf8 { checksum ^= byte }
        return String(format: "$%@*%02X\r\n", body, checksum)
    }

    /// Verifies NMEA-0183 framing (`$BODY*HH\r\n`), max length (`<= 82`), and XOR checksum.
    public static func verifySentenceChecksum(_ rawSentence: String) -> Bool {
        guard rawSentence.utf8.count <= 82,
              rawSentence.hasPrefix("$"),
              rawSentence.hasSuffix("\r\n"),
              let starIdx = rawSentence.lastIndex(of: "*") else {
            return false
        }
        let bodyStart = rawSentence.index(after: rawSentence.startIndex)
        guard bodyStart < starIdx else { return false }
        let body = rawSentence[bodyStart..<starIdx]
        let crcStart = rawSentence.index(after: starIdx)
        let crcEnd = rawSentence.index(rawSentence.endIndex, offsetBy: -2)
        guard crcStart < crcEnd else { return false }
        let hexStr = String(rawSentence[crcStart..<crcEnd])
        guard hexStr.count == 2, let expected = UInt8(hexStr, radix: 16) else { return false }
        var computed: UInt8 = 0
        for b in body.utf8 { computed ^= b }
        return computed == expected
    }

    /// Validates target coordinates, speed, course, freshness, and timestamp monotonicity before NMEA encoding.
    public static func validateTarget(
        _ target: R6X9AccessoryTarget,
        at date: Date,
        previousEpoch: TimeInterval? = nil,
        now: Date = Date(),
        maxStalenessSeconds: TimeInterval = 5.0
    ) -> Result<Void, R6X9NMEAValidationError> {
        guard target.latitude.isFinite && target.longitude.isFinite && target.altitude.isFinite else {
            return .failure(.nonFiniteCoordinate)
        }
        guard (-90.0...90.0).contains(target.latitude) else {
            return .failure(.latitudeOutOfRange(target.latitude))
        }
        guard (-180.0...180.0).contains(target.longitude) else {
            return .failure(.longitudeOutOfRange(target.longitude))
        }
        guard (-500.0...50_000.0).contains(target.altitude) else {
            return .failure(.altitudeOutOfRange(target.altitude))
        }
        guard target.speedKnots.isFinite && target.speedKnots >= 0.0 else {
            return .failure(.negativeSpeed(target.speedKnots))
        }
        guard target.courseDegrees.isFinite else {
            return .failure(.nonFiniteCourse)
        }
        let epoch = date.timeIntervalSince1970
        let age = abs(now.timeIntervalSince(date))
        if age > maxStalenessSeconds {
            return .failure(.staleTimestamp(ageSeconds: age))
        }
        if let prev = previousEpoch, epoch <= prev {
            return .failure(.nonMonotonicTimestamp)
        }
        return .success(())
    }

    private static func utcTimestampStrings(for date: Date) -> (clock: String, ddmmyy: String) {
        let interval = date.timeIntervalSince1970
        let wholeSeconds = floor(interval)
        var rawTime = time_t(wholeSeconds)
        var utcTime = tm()
        gmtime_r(&rawTime, &utcTime)
        let centis = min(99, max(0, Int(((interval - wholeSeconds) * 100.0).rounded(.down))))
        let clock = String(format: "%02d%02d%02d.%02d", utcTime.tm_hour, utcTime.tm_min, utcTime.tm_sec, centis)
        let ddmmyy = String(format: "%02d%02d%02d", utcTime.tm_mday, utcTime.tm_mon + 1, (Int(utcTime.tm_year) + 1900) % 100)
        return (clock, ddmmyy)
    }

    /// Generates high-quality NMEA-0183 sentences keyed by iAP2 sentence ID: 1 = GPGGA, 2 = GPRMC.
    /// Defaults: Fix Quality = 1 (GPS Fix), 12–16 satellites, HDOP 0.6–0.9, live advancing UTC time.
    public static func locationSentences(
        for location: R6X9AccessoryTarget,
        at date: Date = Date(),
        hdop: Double = 0.7,
        fixQuality: Int = 1,
        satellites: Int = 14,
        geoidSeparation: Double = 0.0
    ) -> [UInt16: String] {
        let (lat, north) = formatCoordinate(location.latitude, isLatitude: true)
        let (lon, east) = formatCoordinate(location.longitude, isLatitude: false)
        let (clock, ddmmyy) = utcTimestampStrings(for: date)

        let safeQuality = max(0, min(8, fixQuality))
        let satStr = String(format: "%02d", max(0, min(16, satellites)))
        let clampedHdop = hdop.isFinite ? min(0.9, max(0.6, hdop)) : 0.7
        let hdopStr = String(format: "%.1f", clampedHdop)
        let rawAlt = location.altitude.isFinite ? min(50_000.0, max(-500.0, location.altitude)) : 18.0
        let altStr = String(format: "%.1f", abs(rawAlt) < 0.05 ? 0.0 : rawAlt)
        let rawGeoid = geoidSeparation.isFinite ? min(150.0, max(-150.0, geoidSeparation)) : 0.0
        let geoidStr = String(format: "%.1f", abs(rawGeoid) < 0.05 ? 0.0 : rawGeoid)
        let speedStr = String(format: "%.1f", max(0.0, location.speedKnots.isFinite ? location.speedKnots : 0.0))
        var courseNorm = location.courseDegrees.isFinite
            ? ((location.courseDegrees.truncatingRemainder(dividingBy: 360.0)) + 360.0).truncatingRemainder(dividingBy: 360.0)
            : 0.0
        if courseNorm >= 359.95 { courseNorm = 0.0 }
        let courseStr = String(format: "%.1f", courseNorm)
        let rmcStatus = safeQuality == 0 ? "V" : "A"
        let rmcMode = safeQuality == 0 ? "N" : (safeQuality == 2 ? "D" : "A")

        let gga = sentence(
            body: "GPGGA,\(clock),\(lat),\(north),\(lon),\(east),\(safeQuality),\(satStr),\(hdopStr),\(altStr),M,\(geoidStr),M,,"
        )
        let rmc = sentence(
            body: "GPRMC,\(clock),\(rmcStatus),\(lat),\(north),\(lon),\(east),\(speedStr),\(courseStr),\(ddmmyy),,,\(rmcMode)"
        )
        return [1: gga, 2: rmc]
    }

    public static func voidLocationSentences(at date: Date = Date()) -> [UInt16: String] {
        let (clock, ddmmyy) = utcTimestampStrings(for: date)
        let gga = sentence(body: "GPGGA,\(clock),0000.0000,N,00000.0000,E,0,00,99.9,0.0,M,0.0,M,,")
        let rmc = sentence(body: "GPRMC,\(clock),V,,,,,0.0,0.0,\(ddmmyy),,,N")
        return [1: gga, 2: rmc]
    }

    public static func locationMessage(sentences: [String]) throws -> RLIAP2Message {
        var body = Data()
        for item in sentences {
            body.append(try RLIAP2Parameter.encodeText(0, string: item))
        }
        return RLIAP2Message(identifier: 0xFFFB, body: body)
    }

    public static func identificationMessage(
        name: String = "External GPS Receiver",
        model: String = "GNSS-Pro",
        manufacturer: String = "r6x9 Navigation",
        serialNumber: String = "R6X9-GPS-001",
        firmwareVersion: String = "1.2",
        hardwareVersion: String = "1"
    ) throws -> RLIAP2Message {
        var body = Data()
        let fields: [(UInt16, String)] = [
            (0, name), (1, model), (2, manufacturer),
            (3, serialNumber), (4, firmwareVersion), (5, hardwareVersion),
        ]
        for (id, value) in fields {
            body.append(try RLIAP2Parameter.encodeText(id, string: value))
        }

        // MessagesSentByAccessory: 0xFFFB (LocationInformation)
        body.append(RLIAP2Parameter.encode(6, data: Data([0xFF, 0xFB])))
        // MessagesReceivedFromDevice: 0xFFFA (StartLocation), 0xFFFC (StopLocation)
        body.append(RLIAP2Parameter.encode(7, data: Data([0xFF, 0xFA, 0xFF, 0xFC])))
        // PowerProvidingCapability = None (0) & MaxCurrent = 0 mA
        body.append(RLIAP2Parameter.encode(8, data: Data([0x00])))
        body.append(RLIAP2Parameter.encode(9, data: Data([0x00, 0x00])))
        body.append(try RLIAP2Parameter.encodeText(12, string: "en"))
        body.append(try RLIAP2Parameter.encodeText(13, string: "en"))

        // USBHostTransportComponent (param 16)
        var transport = Data()
        transport.append(RLIAP2Parameter.encode(0, data: Data([0x00, 0x00])))
        transport.append(try RLIAP2Parameter.encodeText(1, string: "Location Transport"))
        transport.append(RLIAP2Parameter.encode(2, data: Data()))
        body.append(RLIAP2Parameter.encode(16, data: transport))

        // LocationInformationComponent (param 22): ID 0, Name "GPS", GGA (17), RMC (18)
        var locComp = Data()
        locComp.append(RLIAP2Parameter.encode(0, data: Data([0x00, 0x00])))
        locComp.append(try RLIAP2Parameter.encodeText(1, string: "GPS"))
        locComp.append(RLIAP2Parameter.encode(17, data: Data()))
        locComp.append(RLIAP2Parameter.encode(18, data: Data()))
        body.append(RLIAP2Parameter.encode(22, data: locComp))

        return RLIAP2Message(identifier: 0x1D01, body: body)
    }

    public static func applyMicroJitter(to location: R6X9AccessoryTarget, radiusMeters: Double = 0.65) -> R6X9AccessoryTarget {
        guard radiusMeters > 0 else { return location }
        let angle = Double.random(in: 0..<(2.0 * .pi))
        let radius = Double.random(in: 0...radiusMeters)
        let dLat = (radius * cos(angle)) / 111_320.0
        let cosLat = max(0.01, cos(location.latitude * .pi / 180.0))
        let dLon = (radius * sin(angle)) / (111_320.0 * cosLat)
        let baseAlt = location.altitude.isFinite ? location.altitude : 18.0
        var copy = location
        copy.latitude = min(90.0, max(-90.0, location.latitude + dLat))
        copy.longitude = min(180.0, max(-180.0, location.longitude + dLon))
        copy.altitude = min(50_000.0, max(-500.0, baseAlt + Double.random(in: -0.05...0.05)))
        return copy
    }
}

/// Slowly varying realistic GPS satellite/HDOP/geoid synthesizer.
public struct R6X9NMEATelemetryProfile: Sendable {
    public struct Frame: Sendable {
        public var location: R6X9AccessoryTarget
        public let hdop: Double
        public let satellites: Int
        public let geoidSeparation: Double
    }

    private var satellites: Int = Int.random(in: 12...16)
    private var hdop: Double = 0.7
    private var geoidJitter: Double = 0.0
    private var trackedCourse: Double = Double.random(in: 1.0...359.0)
    private var ticksSat: Int = Int.random(in: 10...22)
    private var ticksHdop: Int = Int.random(in: 5...12)
    private var ticksGeoid: Int = Int.random(in: 12...26)

    public init() {}

    public mutating func synthesize(
        for raw: R6X9AccessoryTarget,
        confirmed: Bool,
        microJitterEnabled: Bool
    ) -> Frame {
        var loc = raw
        let baseGeoid = R6X9AccessoryNMEA.estimatedGeoidSeparation(latitude: loc.latitude, longitude: loc.longitude)
        if confirmed {
            ticksGeoid -= 1
            if ticksGeoid <= 0 {
                let next = min(0.1, max(-0.1, geoidJitter + (Bool.random() ? 0.1 : -0.1)))
                geoidJitter = (next * 10.0).rounded() / 10.0
                ticksGeoid = Int.random(in: 12...26)
            }
        }

        let effectiveSats: Int
        let effectiveHdop: Double
        if confirmed {
            ticksSat -= 1
            if ticksSat <= 0 {
                let delta = satellites <= 12 ? 1 : (satellites >= 16 ? -1 : (Bool.random() ? 1 : -1))
                satellites = min(16, max(12, satellites + delta))
                ticksSat = Int.random(in: 12...28)
            }
            ticksHdop -= 1
            if ticksHdop <= 0 {
                let delta = hdop <= 0.6 ? 0.1 : (hdop >= 0.9 ? -0.1 : (Bool.random() ? 0.1 : -0.1))
                hdop = ((min(0.9, max(0.6, hdop + delta))) * 10.0).rounded() / 10.0
                ticksHdop = Int.random(in: 6...14)
            }
            effectiveSats = satellites
            effectiveHdop = hdop
        } else {
            effectiveSats = min(16, max(12, satellites))
            effectiveHdop = 0.7
        }

        if loc.speedKnots > 0.01 {
            trackedCourse = ((loc.courseDegrees.truncatingRemainder(dividingBy: 360.0)) + 360.0).truncatingRemainder(dividingBy: 360.0)
        } else if confirmed && microJitterEnabled {
            let speedChoices: [Double] = [0.0, 0.1, 0.1, 0.2]
            let residual = speedChoices.randomElement() ?? 0.0
            if residual > 0 {
                trackedCourse = ((trackedCourse + Double.random(in: -3.5...3.5)).truncatingRemainder(dividingBy: 360.0) + 360.0).truncatingRemainder(dividingBy: 360.0)
            }
            loc.speedKnots = residual
            loc.courseDegrees = trackedCourse
        } else {
            loc.speedKnots = 0.0
            if loc.courseDegrees == 0.0 {
                loc.courseDegrees = trackedCourse
            }
        }

        return Frame(
            location: loc,
            hdop: effectiveHdop,
            satellites: effectiveSats,
            geoidSeparation: baseGeoid + (confirmed ? geoidJitter : 0.0)
        )
    }
}
