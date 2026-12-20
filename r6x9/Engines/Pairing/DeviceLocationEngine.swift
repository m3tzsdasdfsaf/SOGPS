import Combine
import Foundation
import os

/// Engine B coordinator: opens a live iOS 17–26 RSD/DVT LocationSimulation session
/// via `r6x9RustCore` (supporting both RemotePairing TLS-PSK CDTunnel and CoreDeviceProxy
/// over `r6x9Tunnel` loopback) and maintains a `refreshTimer` so iOS never times out the coordinate.
@MainActor
public final class DeviceLocationEngine: ObservableObject, R6X9LocationEngineProtocol {
    public let engineType: R6X9EngineType = .onDevicePairing

    @Published public private(set) var status: R6X9EngineStatus = .idle
    @Published public private(set) var statusDetail: String = "RSD/XPC Engine Standby"
    @Published public private(set) var pushCount: UInt64 = 0
    @Published public private(set) var lastPushDate: Date?
    @Published public var refreshIntervalSeconds: TimeInterval = 4.0

    public let pairing: OnDevicePairing

    private var locPairingHandle: R6X9LocPairingHandle?
    private var locAdapterHandle: R6X9LocAdapterHandle?
    private var locServerHandle: R6X9LocServerHandle?
    private var locSimHandle: R6X9LocSimHandle?

    private let bridge: R6X9DeviceLocationBridge
    private var refreshTimer: Timer?
    private var activeCoordinate: R6X9Coordinate?
    private var isPushingCoordinate: Bool = false
    private let logger = Logger(subsystem: R6X9Constants.appBundleIdentifier, category: "DeviceLocationEngine")

    public var isSimulating: Bool { status == .active }
    public var backendLabel: String { bridge.backendLabel }
    public var isNativeCoreLinked: Bool { bridge.isNativeCoreLinked }

    public init(
        pairing: OnDevicePairing? = nil,
        bridge: R6X9DeviceLocationBridge = R6X9NativeIDeviceBridge()
    ) {
        self.bridge = bridge
        self.pairing = pairing ?? OnDevicePairing(bridge: bridge)
    }

    public func startSimulation(at coordinate: R6X9Coordinate) async throws {
        status = .connecting
        statusDetail = "Opening RSD/DVT LocationSimulation tunnel..."
        activeCoordinate = coordinate

        guard pairing.isPaired else {
            status = .error
            statusDetail = R6X9DeviceInteropError.pairingRecordMissing.localizedDescription
            throw R6X9DeviceInteropError.pairingRecordMissing
        }

        // Refresh `_remotepairing._tcp` discovery briefly if not yet cached
        if pairing.discoveredRemotePairing == nil {
            pairing.startBrowsingRemotePairingServices()
            try? await Task.sleep(nanoseconds: 800_000_000)
        }

        let pairingURL = pairing.pairingURL
        let isLockdownRecord = pairing.pairingRecordKind.localizedCaseInsensitiveContains("Lockdown")
        let remotePort: UInt16 = isLockdownRecord ? 0 : (pairing.discoveredRemotePairing?.port ?? 0)
        // Match K7Location / LocalDevVPN / StosVPN: connect directly to the local utun IP (10.7.0.1:62078)
        // for Lockdown .mobiledevicepairing records. r6x9RustCore also automatically probes fallbacks
        // (10.7.0.3 loopback peer & Wi-Fi en0 IP) and reports exact errno on failure.
        let targetHost = (!isLockdownRecord && remotePort > 0)
            ? (pairing.discoveredRemotePairing?.hostIP ?? R6X9Constants.tunnelLocalIP)
            : R6X9Constants.tunnelLocalIP
        let targetPort = (!isLockdownRecord && remotePort > 0) ? remotePort : R6X9Constants.lockdowndPort
        let bridgeRef = self.bridge

        R6X9DiscordLogger.shared.log(
            .bonjour,
            "Opening RSD/DVT session | record=\(pairing.pairingRecordKind) | target=\(targetHost):\(targetPort) | remotePort=\(remotePort)"
        )

        do {
            let opened = try await Task.detached(priority: .userInitiated) {
                let pHandle = try bridgeRef.loadPairing(from: pairingURL)
                let aHandle = try bridgeRef.openAdapter(pairing: pHandle, host: targetHost, port: targetPort)
                let sHandle = try bridgeRef.openRSDServer(
                    adapter: aHandle,
                    pairing: pHandle,
                    remotePairingPort: remotePort
                )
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
            logger.info("DeviceLocationEngine connected and injected coordinate.")
            R6X9DiscordLogger.shared.log(.bonjour, "RSD/DVT session connected (\(targetHost):\(targetPort)) & injected coordinate")
        } catch {
            teardownHandles()
            status = .error
            statusDetail = error.localizedDescription
            R6X9DiscordLogger.shared.logError("DeviceLocationEngine.startSimulation", error.localizedDescription)
            throw error
        }
    }

    public func updateTarget(
        _ coordinate: R6X9Coordinate,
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
    }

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

    private func pushCoordinateAsync(_ coordinate: R6X9Coordinate) {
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
                R6X9DiscordLogger.shared.logError("DeviceLocationEngine.pushCoordinate", error.localizedDescription)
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
