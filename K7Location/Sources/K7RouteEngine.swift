import Combine
import CoreLocation
import Foundation
import MapKit

/// Smooth route playback engine supporting Walking, Cycling, and Driving speeds,
/// waypoint interpolation, optional road snapping via MKDirections, and loop/ping-pong modes.
@MainActor
public final class K7RouteEngine: ObservableObject, K7CoordinateSource {
    @Published public var waypoints: [K7RouteWaypoint] = []
    @Published public var travelMode: K7TravelMode = .walking
    @Published public var speedMultiplier: Double = 1.0
    @Published public var loopEnabled: Bool = true
    @Published public var pingPongEnabled: Bool = false
    @Published public private(set) var isRunning: Bool = false
    @Published public private(set) var isPaused: Bool = false
    @Published public private(set) var progress: Double = 0.0
    @Published public private(set) var currentCoordinate: K7Coordinate?
    @Published public private(set) var currentHeading: Double = 0.0
    @Published public private(set) var totalDistanceMeters: Double = 0.0
    @Published public private(set) var isCalculatingRoadRoute: Bool = false

    public var onCoordinateUpdate: ((K7CoordinateUpdate) -> Void)?

    /// Flattened polyline path used during playback (either direct waypoint segments or MKDirections road points).
    @Published public private(set) var activePath: [K7Coordinate] = []

    private var timer: Timer?
    private var distanceCovered: Double = 0.0
    private var movingForward: Bool = true
    private var lastTickDate: Date = Date()
    private let tickInterval: TimeInterval = 0.25

    public init() {}

    public func addWaypoint(_ coordinate: K7Coordinate, name: String? = nil) {
        let label = name ?? "WP \(waypoints.count + 1)"
        waypoints.append(K7RouteWaypoint(name: label, coordinate: coordinate))
        rebuildLinearPath()
    }

    public func removeWaypoint(at offsets: IndexSet) {
        for index in offsets.sorted(by: >) where waypoints.indices.contains(index) {
            waypoints.remove(at: index)
        }
        rebuildLinearPath()
    }

    public func clearWaypoints() {
        stop()
        waypoints.removeAll()
        activePath.removeAll()
        totalDistanceMeters = 0.0
        progress = 0.0
        currentCoordinate = nil
    }

    /// Uses Apple MapKit Directions to snap consecutive waypoints onto realistic roads/walkways.
    public func snapToRoads() async {
        guard waypoints.count >= 2 else { return }
        isCalculatingRoadRoute = true
        defer { isCalculatingRoadRoute = false }

        var snapped: [K7Coordinate] = []
        for idx in 0..<(waypoints.count - 1) {
            let start = waypoints[idx].coordinate
            let end = waypoints[idx + 1].coordinate

            let request = MKDirections.Request()
            request.source = MKMapItem(placemark: MKPlacemark(coordinate: start.clCoordinate))
            request.destination = MKMapItem(placemark: MKPlacemark(coordinate: end.clCoordinate))
            request.transportType = travelMode == .walking ? .walking : .automobile

            do {
                let directions = MKDirections(request: request)
                let response = try await directions.calculate()
                if let route = response.routes.first {
                    let points = route.polyline.points()
                    let count = route.polyline.pointCount
                    for i in 0..<count {
                        let coord = points[i].coordinate
                        snapped.append(K7Coordinate(coord, altitude: start.altitude))
                    }
                } else {
                    snapped.append(start)
                    snapped.append(end)
                }
            } catch {
                snapped.append(start)
                snapped.append(end)
            }
        }

        if !snapped.isEmpty {
            activePath = snapped
            totalDistanceMeters = Self.computePathDistance(snapped)
        } else {
            rebuildLinearPath()
        }
    }

    public func start() {
        if activePath.count < 2 {
            rebuildLinearPath()
        }
        guard activePath.count >= 2 else { return }

        if !isRunning {
            distanceCovered = 0.0
            movingForward = true
            progress = 0.0
        }

        isRunning = true
        isPaused = false
        lastTickDate = Date()

        if let first = activePath.first {
            currentCoordinate = first
            let heading = activePath.count > 1 ? first.bearing(to: activePath[1]) : 0.0
            currentHeading = heading
            onCoordinateUpdate?(
                K7CoordinateUpdate(
                    coordinate: first,
                    speedMetersPerSecond: effectiveSpeed,
                    headingDegrees: heading,
                    triggerFastSwitch: true
                )
            )
        }

        scheduleTimer()
    }

    public func pause() {
        guard isRunning else { return }
        isPaused = true
        timer?.invalidate()
        timer = nil
    }

    public func resume() {
        guard isRunning, isPaused else { return }
        isPaused = false
        lastTickDate = Date()
        scheduleTimer()
    }

    public func stop() {
        timer?.invalidate()
        timer = nil
        isRunning = false
        isPaused = false
        distanceCovered = 0.0
        progress = 0.0
    }

    public var effectiveSpeed: Double {
        max(0.3, travelMode.speedMetersPerSecond * speedMultiplier)
    }

    private func rebuildLinearPath() {
        activePath = waypoints.map(\.coordinate)
        totalDistanceMeters = Self.computePathDistance(activePath)
    }

    private func scheduleTimer() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: tickInterval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.step()
            }
        }
        if let timer {
            RunLoop.main.add(timer, forMode: .common)
        }
    }

    private func step() {
        guard isRunning, !isPaused, activePath.count >= 2, totalDistanceMeters > 0 else { return }

        let now = Date()
        let dt = min(2.0, max(0.05, now.timeIntervalSince(lastTickDate)))
        lastTickDate = now

        // Subtle natural pace cadence variation (±6%)
        let cadenceVariance = 1.0 + sin(now.timeIntervalSinceReferenceDate * 0.7) * 0.06
        let stepMeters = effectiveSpeed * cadenceVariance * dt

        if movingForward {
            distanceCovered += stepMeters
            if distanceCovered >= totalDistanceMeters {
                if pingPongEnabled {
                    distanceCovered = totalDistanceMeters
                    movingForward = false
                } else if loopEnabled {
                    distanceCovered = distanceCovered.truncatingRemainder(dividingBy: totalDistanceMeters)
                } else {
                    distanceCovered = totalDistanceMeters
                    emitSample(at: distanceCovered)
                    stop()
                    return
                }
            }
        } else {
            distanceCovered -= stepMeters
            if distanceCovered <= 0.0 {
                if loopEnabled {
                    distanceCovered = 0.0
                    movingForward = true
                } else {
                    distanceCovered = 0.0
                    emitSample(at: 0.0)
                    stop()
                    return
                }
            }
        }

        emitSample(at: distanceCovered)
    }

    private func emitSample(at distance: Double) {
        let clamped = max(0.0, min(totalDistanceMeters, distance))
        progress = totalDistanceMeters > 0 ? clamped / totalDistanceMeters : 0.0

        var accumulated = 0.0
        for i in 0..<(activePath.count - 1) {
            let a = activePath[i]
            let b = activePath[i + 1]
            let segment = a.distance(to: b)
            guard segment > 0 else { continue }

            if accumulated + segment >= clamped || i == activePath.count - 2 {
                let fraction = max(0.0, min(1.0, (clamped - accumulated) / segment))
                let lat = a.latitude + (b.latitude - a.latitude) * fraction
                let lon = a.longitude + (b.longitude - a.longitude) * fraction
                let alt = a.altitude + (b.altitude - a.altitude) * fraction
                let coord = K7Coordinate(latitude: lat, longitude: lon, altitude: alt)
                let baseHeading = a.bearing(to: b)
                let heading = movingForward ? baseHeading : (baseHeading + 180.0).truncatingRemainder(dividingBy: 360.0)

                currentCoordinate = coord
                currentHeading = heading
                onCoordinateUpdate?(
                    K7CoordinateUpdate(
                        coordinate: coord,
                        speedMetersPerSecond: effectiveSpeed,
                        headingDegrees: heading,
                        triggerFastSwitch: false
                    )
                )
                return
            }
            accumulated += segment
        }
    }

    private static func computePathDistance(_ points: [K7Coordinate]) -> Double {
        guard points.count >= 2 else { return 0.0 }
        var total = 0.0
        for i in 0..<(points.count - 1) {
            total += points[i].distance(to: points[i + 1])
        }
        return total
    }
}
