import Combine
import Foundation
import os

/// Engine B coordinator: opens an RSD/XPC developer location simulation session using
/// opaque C-interop handles (`locPairingHandle`, `locAdapterHandle`, `locServerHandle`,
/// `locSimHandle`) and maintains a `refreshTimer` so iOS never times out the active coordinate.
@MainActor
public final class DeviceLocationEngine: ObservableObject, K7LocationEngineProtocol {
    public let engineType: K7EngineType = .onDevicePairing

    @Published public private(set) var status: K7EngineStatus = .idle
    @Published public private(set) var statusDetail: String = "RSD/XPC Engine Standby"
    @Published public private(set) var pushCount: UInt64 = 0
    @Published public private(set) var lastPushDate: Date?
    @Published public var refreshIntervalSeconds: TimeInterval = 4.0

    public let pairing: OnDevicePairing

    // Opaque C-interop session handles
    private var locPairingHandle: K7LocPairingHandle?
    private var locAdapterHandle: K7LocAdapterHandle?
    private var locServerHandle: K7LocServerHandle?
    private var locSimHandle: K7LocSimHandle?

    private let bridge: K7DeviceLocationBridge
    private var refreshTimer: Timer?
    private var activeCoordinate: K7Coordinate?
    private let logger = Logger(subsystem: K7Constants.appBundleIdentifier, category: "DeviceLocationEngine")

    public var isSimulating: Bool {
        status == .active
    }

    public var backendLabel: String {
        bridge.backendLabel
    }

    public init(
        pairing: OnDevicePairing? = nil,
        bridge: K7DeviceLocationBridge = K7DynamicIDeviceBridge()
    ) {
        self.pairing = pairing ?? OnDevicePairing()
        self.bridge = bridge
    }

    public func startSimulation(at coordinate: K7Coordinate) async throws {
        status = .connecting
        statusDetail = "Opening RSD/XPC Location Simulation session..."
        activeCoordinate = coordinate

        // If no pairing record exists yet, initialize an on-device loopback pairing record automatically
        // or use the user-generated pairing file at `pairing.pairingURL`.
        if !pairing.isPaired {
            try pairing.completePairing(withCode: "000000")
        }

        do {
            let pairingHandle = try bridge.loadPairing(from: pairing.pairingURL)
            let host = pairing.pairingRecord?.rsdEndpointHost ?? "127.0.0.1"
            let port = pairing.pairingRecord?.rsdEndpointPort ?? 49152
            let adapterHandle = try bridge.openAdapter(pairing: pairingHandle, host: host, port: port)
            let serverHandle = try bridge.openRSDServer(adapter: adapterHandle, pairing: pairingHandle)
            let simHandle = try bridge.openLocationSimulation(server: serverHandle)

            self.locPairingHandle = pairingHandle
            self.locAdapterHandle = adapterHandle
            self.locServerHandle = serverHandle
            self.locSimHandle = simHandle

            try pushCoordinateNow(coordinate)
            startRefreshTimer()

            status = .active
            statusDetail = "RSD/XPC Active (\(bridge.backendLabel))"
            logger.info("DeviceLocationEngine started RSD/XPC simulation.")
        } catch {
            teardownHandles()
            status = .error
            statusDetail = error.localizedDescription
            throw error
        }
    }

    public func updateTarget(
        _ coordinate: K7Coordinate,
        speedMetersPerSecond: Double,
        headingDegrees: Double,
        fastSwitch: Bool
    ) {
        activeCoordinate = coordinate
        guard isSimulating else { return }

        do {
            try pushCoordinateNow(coordinate)
            if fastSwitch {
                // Re-send once shortly after pin change to reinforce RSD/XPC handoff
                Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 150_000_000)
                    guard let self, self.isSimulating, let latest = self.activeCoordinate else { return }
                    try? self.pushCoordinateNow(latest)
                }
            }
        } catch {
            status = .error
            statusDetail = "RSD push failed: \(error.localizedDescription)"
        }
    }

    public func stopSimulation() async {
        refreshTimer?.invalidate()
        refreshTimer = nil

        if let sim = locSimHandle {
            try? bridge.clearLocation(simHandle: sim)
        }
        teardownHandles()
        activeCoordinate = nil
        status = .idle
        statusDetail = "RSD/XPC Engine Standby"
        logger.info("DeviceLocationEngine stopped simulation.")
    }

    // MARK: - Refresh Timer & Injection

    private func startRefreshTimer() {
        refreshTimer?.invalidate()
        refreshTimer = Timer.scheduledTimer(
            withTimeInterval: max(1.0, refreshIntervalSeconds),
            repeats: true
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isSimulating, let coord = self.activeCoordinate else { return }
                do {
                    try self.pushCoordinateNow(coord)
                } catch {
                    self.logger.error("RSD refreshTimer push error: \(error.localizedDescription)")
                }
            }
        }
        if let refreshTimer {
            RunLoop.main.add(refreshTimer, forMode: .common)
        }
    }

    private func pushCoordinateNow(_ coordinate: K7Coordinate) throws {
        guard let simHandle = locSimHandle else {
            throw K7DeviceInteropError.sessionOpenFailed(-1)
        }
        try bridge.setLocation(
            simHandle: simHandle,
            latitude: coordinate.latitude,
            longitude: coordinate.longitude
        )
        pushCount &+= 1
        lastPushDate = Date()
    }

    private func teardownHandles() {
        bridge.closeAll(
            simHandle: locSimHandle,
            serverHandle: locServerHandle,
            adapterHandle: locAdapterHandle,
            pairingHandle: locPairingHandle
        )
        locSimHandle = nil
        locServerHandle = nil
        locAdapterHandle = nil
        locPairingHandle = nil
    }
}
