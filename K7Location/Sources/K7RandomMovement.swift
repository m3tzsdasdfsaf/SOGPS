import Combine
import Foundation

/// Organic random walk & jitter generator around an anchor coordinate so stationary
/// or idling simulation never produces suspiciously identical static coordinates.
@MainActor
public final class K7RandomMovement: ObservableObject, K7CoordinateSource {
    @Published public var anchorCoordinate: K7Coordinate
    @Published public var radiusMeters: Double = 25.0
    @Published public var driftSpeedMPS: Double = 0.9
    @Published public var updateInterval: TimeInterval = 1.0
    @Published public private(set) var isRunning: Bool = false
    @Published public private(set) var currentCoordinate: K7Coordinate
    @Published public private(set) var currentHeading: Double = 0.0

    public var onCoordinateUpdate: ((K7CoordinateUpdate) -> Void)?

    private var timer: Timer?
    private var headingDegrees: Double = Double.random(in: 0..<360)

    public init(anchor: K7Coordinate) {
        self.anchorCoordinate = anchor
        self.currentCoordinate = anchor
    }

    public func updateAnchor(_ newAnchor: K7Coordinate) {
        anchorCoordinate = newAnchor
        currentCoordinate = newAnchor
    }

    public func start() {
        isRunning = true
        currentCoordinate = anchorCoordinate
        onCoordinateUpdate?(
            K7CoordinateUpdate(
                coordinate: currentCoordinate,
                speedMetersPerSecond: driftSpeedMPS,
                headingDegrees: headingDegrees,
                triggerFastSwitch: true
            )
        )
        scheduleTimer()
    }

    public func stop() {
        timer?.invalidate()
        timer = nil
        isRunning = false
    }

    private func scheduleTimer() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: max(0.25, updateInterval), repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.step()
            }
        }
        if let timer {
            RunLoop.main.add(timer, forMode: .common)
        }
    }

    private func step() {
        guard isRunning else { return }

        // Smooth heading wander
        let turn = Double.random(in: -42.0...42.0)
        headingDegrees = (headingDegrees + turn + 360.0).truncatingRemainder(dividingBy: 360.0)

        let stepDistance = driftSpeedMPS * updateInterval * Double.random(in: 0.55...1.25)
        var next = currentCoordinate.offset(distanceMeters: stepDistance, bearingDegrees: headingDegrees)

        // Gently pull back toward anchor if approaching boundary radius
        let distanceFromAnchor = anchorCoordinate.distance(to: next)
        if distanceFromAnchor > radiusMeters {
            let returnBearing = currentCoordinate.bearing(to: anchorCoordinate)
            headingDegrees = (returnBearing + Double.random(in: -20.0...20.0) + 360.0).truncatingRemainder(dividingBy: 360.0)
            next = currentCoordinate.offset(distanceMeters: min(stepDistance, radiusMeters * 0.35), bearingDegrees: headingDegrees)
        }

        currentCoordinate = next
        currentHeading = headingDegrees
        onCoordinateUpdate?(
            K7CoordinateUpdate(
                coordinate: next,
                speedMetersPerSecond: driftSpeedMPS,
                headingDegrees: headingDegrees,
                triggerFastSwitch: false
            )
        )
    }
}
