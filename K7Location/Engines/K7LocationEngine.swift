import Combine
import Foundation

public enum K7EngineStatus: String, Sendable {
    case idle = "Idle"
    case connecting = "Connecting"
    case active = "Simulating"
    case error = "Error"
}

/// Protocol-oriented simulation engine contract shared by Virtual Accessory (Engine A)
/// and On-Device Pairing (Engine B).
@MainActor
public protocol K7LocationEngineProtocol: AnyObject {
    var engineType: K7EngineType { get }
    var status: K7EngineStatus { get }
    var statusDetail: String { get }
    var isSimulating: Bool { get }

    func startSimulation(at coordinate: K7Coordinate) async throws
    func updateTarget(
        _ coordinate: K7Coordinate,
        speedMetersPerSecond: Double,
        headingDegrees: Double,
        fastSwitch: Bool
    )
    func stopSimulation() async
}
