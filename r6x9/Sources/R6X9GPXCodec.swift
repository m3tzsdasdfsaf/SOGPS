//
//  R6X9GPXCodec.swift
//  r6x9
//

import Foundation

public struct R6X9GPXRouteData: Sendable {
    public let name: String?
    public let points: [R6X9Coordinate]
}

/// Lightweight GPX 1.0/1.1 importer & exporter backed by Foundation `XMLParser`.
public enum R6X9GPXCodec {
    public static func parse(data: Data) -> R6X9GPXRouteData? {
        let delegate = GPXParserDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        guard parser.parse() else { return nil }

        let chosen = !delegate.trackPoints.isEmpty
            ? delegate.trackPoints
            : (!delegate.routePoints.isEmpty ? delegate.routePoints : delegate.waypoints)
        guard chosen.count >= 2 else { return nil }
        return R6X9GPXRouteData(name: delegate.routeName, points: chosen)
    }

    public static func exportGPX(name: String, points: [R6X9Coordinate]) -> Data {
        let safeName = name
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
        var lines: [String] = [
            "<?xml version=\"1.0\" encoding=\"UTF-8\"?>",
            "<gpx version=\"1.1\" creator=\"r6x9\" xmlns=\"http://www.topografix.com/GPX/1/1\">",
            "  <trk>",
            "    <name>\(safeName)</name>",
            "    <trkseg>",
        ]
        for pt in points {
            lines.append(String(format: "      <trkpt lat=\"%.6f\" lon=\"%.6f\"><ele>%.1f</ele></trkpt>", pt.latitude, pt.longitude, pt.altitude))
        }
        lines.append("    </trkseg>")
        lines.append("  </trk>")
        lines.append("</gpx>")
        return Data(lines.joined(separator: "\n").utf8)
    }

    private final class GPXParserDelegate: NSObject, XMLParserDelegate {
        var routeName: String?
        var trackPoints: [R6X9Coordinate] = []
        var routePoints: [R6X9Coordinate] = []
        var waypoints: [R6X9Coordinate] = []

        private var currentElement: String = ""
        private var activePointType: String?
        private var pendingLat: Double?
        private var pendingLon: Double?
        private var pendingAlt: Double = 18.0
        private var textBuffer: String = ""

        func parser(
            _ parser: XMLParser,
            didStartElement elementName: String,
            namespaceURI: String?,
            qualifiedName qName: String?,
            attributes attributeDict: [String: String] = [:]
        ) {
            currentElement = elementName.lowercased()
            textBuffer = ""
            if currentElement == "trkpt" || currentElement == "rtept" || currentElement == "wpt" {
                if let latStr = attributeDict["lat"], let lonStr = attributeDict["lon"],
                   let lat = Double(latStr), let lon = Double(lonStr),
                   lat.isFinite, lon.isFinite, (-90.0...90.0).contains(lat), (-180.0...180.0).contains(lon) {
                    activePointType = currentElement
                    pendingLat = lat
                    pendingLon = lon
                    pendingAlt = 18.0
                }
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            textBuffer += string
        }

        func parser(
            _ parser: XMLParser,
            didEndElement elementName: String,
            namespaceURI: String?,
            qualifiedName qName: String?
        ) {
            let tag = elementName.lowercased()
            let trimmed = textBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
            if tag == "ele", let ele = Double(trimmed), ele.isFinite {
                pendingAlt = min(50_000.0, max(-500.0, ele))
            } else if tag == "name", routeName == nil, !trimmed.isEmpty, activePointType == nil {
                routeName = trimmed
            } else if tag == activePointType, let lat = pendingLat, let lon = pendingLon {
                let coord = R6X9Coordinate(latitude: lat, longitude: lon, altitude: pendingAlt)
                switch tag {
                case "trkpt": trackPoints.append(coord)
                case "rtept": routePoints.append(coord)
                case "wpt": waypoints.append(coord)
                default: break
                }
                activePointType = nil
                pendingLat = nil
                pendingLon = nil
            }
            textBuffer = ""
        }
    }
}
