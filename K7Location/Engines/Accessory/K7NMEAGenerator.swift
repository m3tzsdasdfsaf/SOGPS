import Foundation

/// Formats synthesized GPS telemetry into standards-compliant NMEA-0183 sentences
/// (`$GPGGA`, `$GPRMC`, `$GPGSV`) with exact XOR checksums and CRLF framing.
public enum K7NMEAGenerator {

    /// Generates a complete NMEA-0183 burst (`$GPGGA`, `$GPRMC`, and multi-part `$GPGSV`).
    public static func generateSentenceBlock(from sample: K7TelemetrySample) -> [String] {
        var sentences: [String] = []
        sentences.append(makeGPGGA(from: sample))
        sentences.append(makeGPRMC(from: sample))
        sentences.append(contentsOf: makeGPGSV(from: sample))
        return sentences
    }

    /// Generates a UTF-8 CRLF-delimited NMEA payload ready for iAP2 transport framing.
    public static func generatePayload(from sample: K7TelemetrySample) -> Data {
        let joined = generateSentenceBlock(from: sample).joined(separator: "\r\n") + "\r\n"
        return Data(joined.utf8)
    }

    /// `$GPGGA` — Global Positioning System Fix Data.
    public static func makeGPGGA(from sample: K7TelemetrySample) -> String {
        let timeStr = utcTimeString(from: sample.timestamp)
        let (latStr, latHem) = formatLatitude(sample.coordinate.latitude)
        let (lonStr, lonHem) = formatLongitude(sample.coordinate.longitude)
        let fixQuality = "1" // GPS fix (SPS)
        let numSats = String(format: "%02d", min(12, sample.satelliteCount))
        let hdopStr = String(format: "%.2f", sample.hdop)
        let altStr = String(format: "%.1f", sample.coordinate.altitude)
        let geoidStr = String(format: "%.1f", sample.geoidSeparation)

        let body = "GPGGA,\(timeStr),\(latStr),\(latHem),\(lonStr),\(lonHem),\(fixQuality),\(numSats),\(hdopStr),\(altStr),M,\(geoidStr),M,,"
        return wrapWithChecksum(body)
    }

    /// `$GPRMC` — Recommended Minimum Specific GPS/Transit Data.
    public static func makeGPRMC(from sample: K7TelemetrySample) -> String {
        let timeStr = utcTimeString(from: sample.timestamp)
        let dateStr = utcDateString(from: sample.timestamp)
        let (latStr, latHem) = formatLatitude(sample.coordinate.latitude)
        let (lonStr, lonHem) = formatLongitude(sample.coordinate.longitude)
        let speedStr = String(format: "%.2f", max(0.0, sample.speedKnots))
        let courseStr = String(format: "%.1f", (sample.headingDegrees + 360.0).truncatingRemainder(dividingBy: 360.0))

        let body = "GPRMC,\(timeStr),A,\(latStr),\(latHem),\(lonStr),\(lonHem),\(speedStr),\(courseStr),\(dateStr),0.0,E,A"
        return wrapWithChecksum(body)
    }

    /// `$GPGSV` — GPS Satellites in View (up to 4 satellites per sentence).
    public static func makeGPGSV(from sample: K7TelemetrySample) -> [String] {
        let sats = sample.satellites
        guard !sats.isEmpty else { return [] }

        let perSentence = 4
        let totalMessages = Int(ceil(Double(sats.count) / Double(perSentence)))
        let totalSatsStr = String(format: "%02d", sats.count)

        var result: [String] = []
        result.reserveCapacity(totalMessages)

        for msgIdx in 0..<totalMessages {
            let start = msgIdx * perSentence
            let end = min(start + perSentence, sats.count)
            let chunk = sats[start..<end]

            var fields: [String] = [
                "GPGSV",
                "\(totalMessages)",
                "\(msgIdx + 1)",
                totalSatsStr
            ]

            for sat in chunk {
                fields.append(String(format: "%02d", sat.prn))
                fields.append(String(format: "%02d", sat.elevation))
                fields.append(String(format: "%03d", sat.azimuth))
                fields.append(String(format: "%02d", sat.snr))
            }

            result.append(wrapWithChecksum(fields.joined(separator: ",")))
        }

        return result
    }

    /// Computes standard NMEA-0183 bitwise XOR checksum across all ASCII bytes between `$` and `*`.
    public static func checksum(for body: String) -> UInt8 {
        var crc: UInt8 = 0
        for byte in body.utf8 {
            crc ^= byte
        }
        return crc
    }

    public static func wrapWithChecksum(_ body: String) -> String {
        let crc = checksum(for: body)
        return String(format: "$%@*%02X", body, crc)
    }

    // MARK: - Formatting Helpers

    private static func utcTimeString(from date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        let comps = calendar.dateComponents([.hour, .minute, .second, .nanosecond], from: date)
        let hh = comps.hour ?? 0
        let mm = comps.minute ?? 0
        let ss = comps.second ?? 0
        let centis = (comps.nanosecond ?? 0) / 10_000_000
        return String(format: "%02d%02d%02d.%02d", hh, mm, ss, centis)
    }

    private static func utcDateString(from date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        let comps = calendar.dateComponents([.day, .month, .year], from: date)
        let dd = comps.day ?? 1
        let mm = comps.month ?? 1
        let yy = (comps.year ?? 2026) % 100
        return String(format: "%02d%02d%02d", dd, mm, yy)
    }

    /// Converts decimal latitude to NMEA `ddmm.mmmm` and hemisphere `N`/`S`.
    private static func formatLatitude(_ latitude: Double) -> (String, String) {
        let hemisphere = latitude >= 0 ? "N" : "S"
        let absLat = abs(latitude)
        let degrees = Int(absLat)
        let minutes = (absLat - Double(degrees)) * 60.0
        return (String(format: "%02d%07.4f", degrees, minutes), hemisphere)
    }

    /// Converts decimal longitude to NMEA `dddmm.mmmm` and hemisphere `E`/`W`.
    private static func formatLongitude(_ longitude: Double) -> (String, String) {
        let hemisphere = longitude >= 0 ? "E" : "W"
        let absLon = abs(longitude)
        let degrees = Int(absLon)
        let minutes = (absLon - Double(degrees)) * 60.0
        return (String(format: "%03d%07.4f", degrees, minutes), hemisphere)
    }
}
