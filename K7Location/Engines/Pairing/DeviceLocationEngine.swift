import Combine
import Foundation
import os

/// Engine B coordinator: opens a real CoreDeviceProxy -> Software Tunnel -> RSD -> DVT
/// `LocationSimulationClient` session over K7Tunnel loopback (`10.7.0.3:62078`) using
/// `K7RustCore` (`idevice 0.1.68`) for iOS 17 through the latest iOS release, and maintains
/// a `refreshTimer` so iOS never drops the active simulated coordinate.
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
    private var isPushingCoordinate: Bool = false
    private let logger = Logger(subsystem: K7Constants.appBundleIdentifier, category: "DeviceLocationEngine")

    public var isSimulating: Bool {
        status == .active
    }

    public var backendLabel: String {
        bridge.backendLabel
    }

    public var isNativeCoreLinked: Bool {
        bridge.isNativeCoreLinked
    }

    public init(
        pairing: OnDevicePairing? = nil,
        bridge: K7DeviceLocationBridge = K7DynamicIDeviceBridge()
    ) {
        self.bridge = bridge
        self.pairing = pairing ?? OnDevicePairing(bridge: bridge)
    }

    public func startSimulation(at coordinate: K7Coordinate) async throws {
        status = .connecting
        statusDetail = "Connecting to CoreDeviceProxy / RSD (10.7.0.3:62078)..."
        activeCoordinate = coordinate

        guard pairing.isPaired else {
            status = .error
            statusDetail = K7DeviceInteropError.pairingRecordMissing.localizedDescription
            throw K7DeviceInteropError.pairingRecordMissing
        }

        let pairingURL = pairing.pairingURL
        let loopbackHost = K7Constants.tunnelLoopbackPeerIP
        let loopbackPort = K7Constants.lockdowndPort
        let bridgeRef = self.bridge

        do {
            // Run blocking TLS/CoreDeviceProxy/RSD/DVT handshake on a detached background task
            let opened = try await Task.detached(priority: .userInitiated) {
                let pHandle = try bridgeRef.loadPairing(from: pairingURL)
                let aHandle = try bridgeRef.openAdapter(pairing: pHandle, host: loopbackHost, port: loopbackPort)
                let sHandle = try bridgeRef.openRSDServer(adapter: aHandle, pairing: pHandle)
                let simHandle = try bridgeRef.openLocationSimulation(server: sHandle)
                try bridgeRef.setLocation(
                    simHandle: simHandle,
                    latitude: coordinate.latitude,
                    longitude: coordinate.longitude
                )
                return (pHandle, aHandle, sHandle, simHandle)
            }.value

            self.locPairingHandle = opened.0
            self.locAdapterHandle = opened.1
            self.locServerHandle = opened.2
            self.locSimHandle = opened.3

            self.pushCount &+= 1
            self.lastPushDate = Date()
            startRefreshTimer()

            status = .active
            statusDetail = "RSD/DVT Active (\(bridge.backendLabel))"
            logger.info("DeviceLocationEngine connected and injected initial coordinate.")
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

        pushCoordinateAsync(coordinate)
        if fastSwitch {
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 180_000_000)
                guard let self, self.isSimulating, let latest = self.activeCoordinate else { return }
                self.pushCoordinateAsync(latest)
            }
        }
    }

    public func stopSimulation() async {
        refreshTimer?.invalidate()
        refreshTimer = nil

        let sim = locSimHandle
        let server = locServerHandle
        let adapter = locAdapterHandle
        let pairingH = locPairingHandle
        let bridgeRef = self.bridge

        locSimHandle = nil
        locServerHandle = nil
        locAdapterHandle = nil
        locPairingHandle = nil
        activeCoordinate = nil

        await Task.detached(priority: .userInitiated) {
            if let sim {
                try? bridgeRef.clearLocation(simHandle: sim)
            }
            bridgeRef.closeAll(
                simHandle: sim,
                serverHandle: server,
                adapterHandle: adapter,
                pairingHandle: pairingH
            )
        }.value

        status = .idle
        statusDetail = "RSD/XPC Engine Standby"
        logger.info("DeviceLocationEngine stopped simulation and cleared GPS override.")
    }

    // MARK: - Refresh Timer & Non-Blocking Injection

    private func startRefreshTimer() {
        refreshTimer?.invalidate()
        refreshTimer = Timer.scheduledTimer(
            withTimeInterval: max(1.0, refreshIntervalSeconds),
            repeats: true
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isSimulating, let coord = self.activeCoordinate else { return }
                self.pushCoordinateAsync(coord)
            }
        }
        if let refreshTimer {
            RunLoop.main.add(refreshTimer, forMode: .common)
        }
    }

    private func pushCoordinateAsync(_ coordinate: K7Coordinate) {
        guard !isPushingCoordinate, let simHandle = locSimHandle else { return }
        isPushingCoordinate = true
        let bridgeRef = self.bridge

        Task { @MainActor [weak self] in
            defer { self?.isPushingCoordinate = false }
            do {
                try await Task.detached(priority: .userInitiated) {
                    try bridgeRef.setLocation(
                        simHandle: simHandle,
                        latitude: coordinate.latitude,
                        longitude: coordinate.longitude
                    )
                }.value
                self?.pushCount &+= 1
                self?.lastPushDate = Date()
            } catch {
                self?.logger.error("RSD push error: \(error.localizedDescription)")
                self?.statusDetail = "RSD warning: \(error.localizedDescription)"
            }
        }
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
