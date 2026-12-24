//
//  R6X9AccessoryNMEA.swift
//  r6x9
//

import CoreLocation
import Foundation
import os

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

public enum R6X9NMEASentenceChecksumError: LocalizedError, Equatable, Sendable {
    case emptySentence
    case missingLeadingDollar
    case missingTrailingCRLF
    case embeddedDelimiter(byteOffset: Int)
    case exceedsMaxLength(byteCount: Int)
    case missingAsterisk
    case multipleAsterisks(secondByteOffset: Int)
    case emptyBody
    case invalidChecksumHexLength(actualBytes: Int)
    case invalidChecksumHexCharacters
    case checksumMismatch(expected: UInt8, computed: UInt8)

    public var errorDescription: String? {
        switch self {
        case .emptySentence:
            return "Empty NMEA sentence (0 bytes)"
        case .missingLeadingDollar:
            return "Missing leading '$' (0x24) start delimiter"
        case .missingTrailingCRLF:
            return "Missing trailing '\\r\\n' (0x0D 0x0A) line terminator (truncated sentence)"
        case .embeddedDelimiter(let offset):
            return "Embedded CR, LF, or '$' delimiter at byte \(offset) (merged or unframed sentence)"
        case .exceedsMaxLength(let count):
            return "NMEA sentence exceeds 82-byte NMEA-0183 limit (\(count)B > 82B)"
        case .missingAsterisk:
            return "Missing '*' (0x2A) checksum delimiter"
        case .multipleAsterisks(let offset):
            return "Multiple '*' (0x2A) delimiters found at byte \(offset)"
        case .emptyBody:
            return "Empty NMEA payload between '$' and '*'"
        case .invalidChecksumHexLength(let actual):
            return "Invalid checksum hex length before '\\r\\n' (expected 2 bytes, got \(actual))"
        case .invalidChecksumHexCharacters:
            return "Invalid non-hexadecimal character in 2-byte checksum field"
        case .checksumMismatch(let expected, let computed):
            return String(format: "NMEA XOR checksum mismatch (expected=%02X, computed=%02X)", expected, computed)
        }
    }
}

public struct R6X9NMEASelfTestFailure: Equatable, Sendable {
    public let testName: String
    public let detail: String

    public init(testName: String, detail: String) {
        self.testName = testName
        self.detail = detail
    }
}

private final class R6X9NMEAChecksumDiagnosticThrottle: @unchecked Sendable {
    static let shared = R6X9NMEAChecksumDiagnosticThrottle()

    private let lock = NSLock()
    private var lastLoggedUptime: TimeInterval = 0
    private var lastLoggedKey: String = ""
    private var suppressedCount: UInt64 = 0

    func shouldEmit(key: String, minIntervalSeconds: TimeInterval = 2.0) -> (emit: Bool, suppressed: UInt64) {
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock()
        defer { lock.unlock() }
        if key != lastLoggedKey || lastLoggedUptime == 0 || (now - lastLoggedUptime) >= minIntervalSeconds {
            let skipped = suppressedCount
            lastLoggedKey = key
            lastLoggedUptime = now
            suppressedCount = 0
            return (true, skipped)
        }
        suppressedCount &+= 1
        return (false, 0)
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

    private static let checksumLogger = Logger(subsystem: "com.r6x9.app", category: "NMEAValidator")

    private static func decodeHexNibble(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 0x30...0x39: return byte - 0x30
        case 0x41...0x46: return byte - 0x41 + 10
        case 0x61...0x66: return byte - 0x61 + 10
        default: return nil
        }
    }

    private static func extractSafeSentenceTag(from bytes: [UInt8]) -> String {
        guard bytes.count > 1, bytes[0] == 0x24 else { return "UNKNOWN" }
        var tagBytes: [UInt8] = []
        tagBytes.reserveCapacity(8)
        let upper = min(bytes.count, 9)
        for idx in 1..<upper {
            let b = bytes[idx]
            if b == 0x2C || b == 0x2A || b == 0x0D || b == 0x0A { // ',', '*', '\r', '\n'
                break
            }
            if (0x20...0x7E).contains(b) {
                tagBytes.append(b)
            }
        }
        return tagBytes.isEmpty ? "UNKNOWN" : String(decoding: tagBytes, as: UTF8.self)
    }

    /// Validates NMEA-0183 framing (`$BODY*HH\r\n`), max length (`<= 82` UTF-8 bytes),
    /// delimiter integrity, and XOR checksum strictly on UTF-8 bytes (never `Character` indexing,
    /// because Swift treats `\r\n` as one extended grapheme cluster).
    public static func validateSentenceChecksum(_ rawSentence: String) -> Result<UInt8, R6X9NMEASentenceChecksumError> {
        let bytes = Array(rawSentence.utf8)
        guard !bytes.isEmpty else {
            return .failure(.emptySentence)
        }
        guard bytes[0] == 0x24 else { // '$'
            return .failure(.missingLeadingDollar)
        }
        guard bytes.count >= 2,
              bytes[bytes.count - 2] == 0x0D, // '\r'
              bytes[bytes.count - 1] == 0x0A else { // '\n'
            return .failure(.missingTrailingCRLF)
        }

        let payloadEnd = bytes.count - 2
        var starIdx: Int?
        for idx in 1..<payloadEnd {
            let b = bytes[idx]
            if b == 0x0D || b == 0x0A || b == 0x24 { // embedded '\r', '\n', or '$'
                return .failure(.embeddedDelimiter(byteOffset: idx))
            }
            if b == 0x2A { // '*'
                if starIdx != nil {
                    return .failure(.multipleAsterisks(secondByteOffset: idx))
                }
                starIdx = idx
            }
        }

        guard bytes.count <= 82 else {
            return .failure(.exceedsMaxLength(byteCount: bytes.count))
        }
        guard let asteriskIndex = starIdx else {
            return .failure(.missingAsterisk)
        }
        guard asteriskIndex > 1 else {
            return .failure(.emptyBody)
        }

        let hexStart = asteriskIndex + 1
        let hexByteCount = payloadEnd - hexStart
        guard hexByteCount == 2 else {
            return .failure(.invalidChecksumHexLength(actualBytes: hexByteCount))
        }
        guard let hi = decodeHexNibble(bytes[hexStart]),
              let lo = decodeHexNibble(bytes[hexStart + 1]) else {
            return .failure(.invalidChecksumHexCharacters)
        }
        let expectedChecksum = (hi << 4) | lo

        var computedChecksum: UInt8 = 0
        for idx in 1..<asteriskIndex {
            computedChecksum ^= bytes[idx]
        }
        guard computedChecksum == expectedChecksum else {
            return .failure(.checksumMismatch(expected: expectedChecksum, computed: computedChecksum))
        }
        return .success(computedChecksum)
    }

    /// Returns a human-readable rejection reason when `rawSentence` fails NMEA-0183 validation, or `nil` when valid.
    public static func sentenceRejectionReason(_ rawSentence: String) -> String? {
        if case .failure(let err) = validateSentenceChecksum(rawSentence) {
            return err.errorDescription ?? String(describing: err)
        }
        return nil
    }

    /// Verifies NMEA-0183 framing (`$BODY*HH\r\n`), max length (`<= 82`), and XOR checksum on UTF-8 bytes.
    public static func verifySentenceChecksum(_ rawSentence: String) -> Bool {
        verifySentenceChecksum(rawSentence, logFailureReason: true)
    }

    /// Internal/testable checksum verifier allowing silent checks during unit/self tests.
    public static func verifySentenceChecksum(_ rawSentence: String, logFailureReason: Bool) -> Bool {
        switch validateSentenceChecksum(rawSentence) {
        case .success:
            return true
        case .failure(let err):
            if logFailureReason {
                let bytes = Array(rawSentence.utf8)
                let tag = extractSafeSentenceTag(from: bytes)
                let reason = err.errorDescription ?? String(describing: err)
                let throttleKey = "\(tag)|\(reason)"
                let decision = R6X9NMEAChecksumDiagnosticThrottle.shared.shouldEmit(key: throttleKey)
                if decision.emit {
                    let suppressedSuffix = decision.suppressed > 0 ? " (suppressed=\(decision.suppressed))" : ""
                    let msg = "Rejected NMEA sentence [\(tag), \(bytes.count)B]: \(reason)\(suppressedSuffix)"
                    checksumLogger.error("\(msg, privacy: .public)")
                    R6X9DiscordLogger.shared.logWarning("NMEA Checksum", msg, category: .iap2)
                }
            }
            return false
        }
    }

    /// Runs built-in self-tests covering valid, wrong, incomplete, merged, and truncated NMEA-0183 sentences.
    public static func runChecksumSelfTests() -> [R6X9NMEASelfTestFailure] {
        var failures: [R6X9NMEASelfTestFailure] = []

        func expectValid(_ name: String, _ raw: String) {
            switch validateSentenceChecksum(raw) {
            case .success:
                if !verifySentenceChecksum(raw, logFailureReason: false) {
                    failures.append(R6X9NMEASelfTestFailure(testName: name, detail: "verifySentenceChecksum returned false"))
                }
            case .failure(let err):
                failures.append(R6X9NMEASelfTestFailure(testName: name, detail: "Expected valid, got \(err)"))
            }
        }

        func expectInvalid(_ name: String, _ raw: String, _ expectedError: R6X9NMEASentenceChecksumError) {
            switch validateSentenceChecksum(raw) {
            case .success(let sum):
                failures.append(R6X9NMEASelfTestFailure(testName: name, detail: String(format: "Expected %@, got valid (%02X)", String(describing: expectedError), sum)))
            case .failure(let err):
                if err != expectedError {
                    failures.append(R6X9NMEASelfTestFailure(testName: name, detail: "Expected \(expectedError), got \(err)"))
                }
                if verifySentenceChecksum(raw, logFailureReason: false) {
                    failures.append(R6X9NMEASelfTestFailure(testName: name, detail: "verifySentenceChecksum returned true on invalid input"))
                }
            }
        }

        let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)
        let samples = locationSentences(
            for: R6X9AccessoryTarget(latitude: 24.713552, longitude: 46.675296, altitude: 612.0, speedKnots: 12.5, courseDegrees: 145.2),
            at: fixedDate
        )
        if let gga = samples[1] { expectValid("generated_gpgga_pos", gga) }
        if let rmc = samples[2] { expectValid("generated_gprmc_pos", rmc) }

        let negSamples = locationSentences(
            for: R6X9AccessoryTarget(latitude: -33.86882, longitude: -151.209295, altitude: 18.0, speedKnots: 0.0, courseDegrees: 0.0),
            at: fixedDate
        )
        if let gga = negSamples[1] { expectValid("generated_gpgga_neg", gga) }
        if let rmc = negSamples[2] { expectValid("generated_gprmc_neg", rmc) }

        let zeroSamples = locationSentences(
            for: R6X9AccessoryTarget(latitude: 0.0, longitude: 0.0, altitude: 18.0, speedKnots: 0.0, courseDegrees: 0.0),
            at: fixedDate
        )
        if let gga = zeroSamples[1] { expectValid("generated_gpgga_zero", gga) }
        if let rmc = zeroSamples[2] { expectValid("generated_gprmc_zero", rmc) }

        let voidSamples = voidLocationSentences(at: fixedDate)
        if let gga = voidSamples[1] { expectValid("void_gpgga", gga) }
        if let rmc = voidSamples[2] { expectValid("void_gprmc", rmc) }

        // Valid hex checksum (0x64)
        expectValid("valid_hex_64", "$GPGGA,120000.00,0000.0000,N,00000.0000,E,1,14,0.7,18.0,M,0.0,M,,*64\r\n")
        // Lowercase alpha hex digit (0x2A -> "2a")
        let alphaBody = "GPGGA,120000.00,0000.0000,N,00000.0000,E,1,14,0.7,18.0,M,0.0,M,b"
        let alphaSum = alphaBody.utf8.reduce(UInt8(0), ^)
        expectValid("lowercase_alpha_hex", String(format: "$%@*%02x\r\n", alphaBody, alphaSum))
        // Exact 82-byte sentence (1 '$' + 76 body + 1 '*' + 2 hex + 2 CRLF = 82)
        let exact82Body = "GPGGA," + String(repeating: "0", count: 70)
        expectValid("exact_82_bytes", sentence(body: exact82Body))

        // Wrong checksum & payload corruption
        expectInvalid("wrong_checksum", "$GPGGA,120000.00,0000.0000,N,00000.0000,E,1,14,0.7,18.0,M,0.0,M,,*65\r\n", .checksumMismatch(expected: 0x65, computed: 0x64))
        expectInvalid("corrupted_payload", "$GPGGA,120000.00,0000.0001,N,00000.0000,E,1,14,0.7,18.0,M,0.0,M,,*64\r\n", .checksumMismatch(expected: 0x64, computed: 0x65))
        expectInvalid("non_hex_checksum_6G", "$GPGGA,120000.00,0000.0000,N,00000.0000,E,1,14,0.7,18.0,M,0.0,M,,*6G\r\n", .invalidChecksumHexCharacters)
        expectInvalid("non_hex_checksum_ZZ", "$GPGGA,0*ZZ\r\n", .invalidChecksumHexCharacters)

        // Over-length (83 bytes) & merged sentences & multiple '*'
        let over83Body = "GPGGA," + String(repeating: "0", count: 71)
        expectInvalid("over_82_bytes", sentence(body: over83Body), .exceedsMaxLength(byteCount: 83))
        if let gga = zeroSamples[1], let rmc = zeroSamples[2] {
            expectInvalid("merged_two_sentences", gga + rmc, .embeddedDelimiter(byteOffset: gga.utf8.count - 2))
        }
        expectInvalid("multiple_asterisks", "$GPGGA,0*57*57\r\n", .multipleAsterisks(secondByteOffset: 11))

        // Incomplete sentences
        expectInvalid("missing_leading_dollar", "GPGGA,0*57\r\n", .missingLeadingDollar)
        expectInvalid("missing_asterisk", "$GPGGA,0\r\n", .missingAsterisk)
        expectInvalid("empty_body", "$*00\r\n", .emptyBody)
        expectInvalid("zero_hex_digits", "$GPGGA,0*\r\n", .invalidChecksumHexLength(actualBytes: 0))
        expectInvalid("one_hex_digit", "$GPGGA,0*5\r\n", .invalidChecksumHexLength(actualBytes: 1))
        expectInvalid("three_hex_digits", "$GPGGA,0*057\r\n", .invalidChecksumHexLength(actualBytes: 3))

        // Truncated sentences
        expectInvalid("empty_string", "", .emptySentence)
        expectInvalid("truncated_mid_body", "$GPGGA,120000.00,2442", .missingTrailingCRLF)
        expectInvalid("truncated_after_first_hex", "$GPGGA,120000.00*6", .missingTrailingCRLF)
        expectInvalid("cr_only_terminator", "$GPGGA,0*57\r", .missingTrailingCRLF)
        expectInvalid("lf_only_terminator", "$GPGGA,0*57\n", .missingTrailingCRLF)

        return failures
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
