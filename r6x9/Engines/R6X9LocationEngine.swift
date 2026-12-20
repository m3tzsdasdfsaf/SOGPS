import Combine
import Foundation

public enum R6X9EngineStatus: String, Sendable {
    case idle = "Idle"
    case connecting = "Connecting"
    case active = "Simulating"
    case error = "Error"
}

@MainActor
public protocol R6X9LocationEngineProtocol: AnyObject {
    var engineType: R6X9EngineType { get }
    var status: R6X9EngineStatus { get }
    var statusDetail: String { get }
    var isSimulating: Bool { get }

    func startSimulation(at coordinate: R6X9Coordinate) async throws
    func updateTarget(
        _ coordinate: R6X9Coordinate,
        speedMetersPerSecond: Double,
        headingDegrees: Double,
        fastSwitch: Bool
    )
    func stopSimulation() async
}
