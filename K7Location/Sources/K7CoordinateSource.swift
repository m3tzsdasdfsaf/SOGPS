import Foundation

/// Common coordinate output produced by smart coordinate sources.
public struct K7CoordinateUpdate: Sendable {
    public let coordinate: K7Coordinate
    public let speedMetersPerSecond: Double
    public let headingDegrees: Double
    public let triggerFastSwitch: Bool

    public init(
        coordinate: K7Coordinate,
        speedMetersPerSecond: Double = 0.0,
        headingDegrees: Double = 0.0,
        triggerFastSwitch: Bool = false
    ) {
        self.coordinate = coordinate
        self.speedMetersPerSecond = speedMetersPerSecond
        self.headingDegrees = headingDegrees
        self.triggerFastSwitch = triggerFastSwitch
    }
}

@MainActor
public protocol K7CoordinateSource: AnyObject {
    var isRunning: Bool { get }
    var onCoordinateUpdate: ((K7CoordinateUpdate) -> Void)? { get set }
    func start()
    func stop()
}
