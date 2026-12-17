import Foundation
import CoreLocation

/// Optional on-device CoreLocation simulation helper.
/// Activates only when `CLSimulationManager` is available and permitted by system entitlements.
final class OnDeviceLocationEngine {
    private var simManager: NSObject?

    var isDirectSimulationAvailable: Bool {
        simManager != nil
    }

    init() {
        simManager = resolveSimulationManagerIfPermitted()
    }

    private func resolveSimulationManagerIfPermitted() -> NSObject? {
        guard let simClass = NSClassFromString("CLSimulationManager") as? NSObject.Type else {
            return nil
        }

        let instance = simClass.init()
        let requiredSelectors = [
            NSSelectorFromString("stopLocationSimulation"),
            NSSelectorFromString("clearSimulatedLocations"),
            NSSelectorFromString("appendSimulatedLocation:"),
            NSSelectorFromString("startLocationSimulation"),
            NSSelectorFromString("flush")
        ]

        guard requiredSelectors.allSatisfy({ instance.responds(to: $0) }) else {
            return nil
        }

        let hasDirectAccess = FileManager.default.isReadableFile(atPath: "/var/mobile/Library/Preferences")
        return hasDirectAccess ? instance : nil
    }

    @discardableResult
    func applySimulatedLocation(_ coordinate: CLLocationCoordinate2D) -> Bool {
        guard let sim = simManager else { return false }

        let simulated = CLLocation(
            coordinate: coordinate,
            altitude: 15.0,
            horizontalAccuracy: 5.0,
            verticalAccuracy: 5.0,
            timestamp: Date()
        )
        sim.perform(NSSelectorFromString("stopLocationSimulation"))
        sim.perform(NSSelectorFromString("clearSimulatedLocations"))
        sim.perform(NSSelectorFromString("appendSimulatedLocation:"), with: simulated)
        sim.perform(NSSelectorFromString("startLocationSimulation"))
        sim.perform(NSSelectorFromString("flush"))
        return true
    }

    func clearSimulatedLocation() {
        guard let sim = simManager else { return }
        sim.perform(NSSelectorFromString("stopLocationSimulation"))
        sim.perform(NSSelectorFromString("clearSimulatedLocations"))
        sim.perform(NSSelectorFromString("flush"))
    }
}
