import Foundation

public struct R6X9CoordinateUpdate: Sendable {
    public let coordinate: R6X9Coordinate
    public let speedMetersPerSecond: Double
    public let headingDegrees: Double
    public let triggerFastSwitch: Bool

    public init(
        coordinate: R6X9Coordinate,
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
public protocol R6X9CoordinateSource: AnyObject {
    var isRunning: Bool { get }
    var onCoordinateUpdate: ((R6X9CoordinateUpdate) -> Void)? { get set }
    func start()
    func stop()
}
