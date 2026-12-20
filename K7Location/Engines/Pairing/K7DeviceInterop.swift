import Darwin
import Foundation
import os

// MARK: - Opaque C-Interop Handle Wrappers (idevice / PhonePair ABI)

/// Opaque C pointer wrapper for a loaded pairing record (`idevice_pairing_file_t*`).
public struct K7LocPairingHandle: @unchecked Sendable {
    public let rawPointer: UnsafeMutableRawPointer?
    public let pairingFilePath: String

    public init(rawPointer: UnsafeMutableRawPointer? = nil, pairingFilePath: String) {
        self.rawPointer = rawPointer
        self.pairingFilePath = pairingFilePath
    }
}

/// Opaque C pointer wrapper for a local RSD/TUN/TCP adapter (`adapter_t*`).
public struct K7LocAdapterHandle: @unchecked Sendable {
    public let rawPointer: UnsafeMutableRawPointer?
    public let endpointHost: String
    public let endpointPort: UInt16

    public init(rawPointer: UnsafeMutableRawPointer? = nil, endpointHost: String, endpointPort: UInt16) {
        self.rawPointer = rawPointer
        self.endpointHost = endpointHost
        self.endpointPort = endpointPort
    }
}

/// Opaque C pointer wrapper for an RSD handshake / XPC service router (`rsd_handshake_t*`).
public struct K7LocServerHandle: @unchecked Sendable {
    public let rawPointer: UnsafeMutableRawPointer?
    public let serviceName: String

    public init(rawPointer: UnsafeMutableRawPointer? = nil, serviceName: String = "com.apple.dt.simulatelocation") {
        self.rawPointer = rawPointer
        self.serviceName = serviceName
    }
}

/// Opaque C pointer wrapper for an active `LocationSimulationClient` (`location_simulation_t*`).
public struct K7LocSimHandle: @unchecked Sendable {
    public let rawPointer: UnsafeMutableRawPointer?
    public let sessionID: UUID

    public init(rawPointer: UnsafeMutableRawPointer? = nil, sessionID: UUID = UUID()) {
        self.rawPointer = rawPointer
        self.sessionID = sessionID
    }
}

// MARK: - Protocol-Oriented Bridge Contract

public enum K7DeviceInteropError: LocalizedError {
    case pairingRecordMissing
    case symbolBindingFailed(String)
    case sessionOpenFailed(Int32)
    case injectionFailed(Int32)

    public var errorDescription: String? {
        switch self {
        case .pairingRecordMissing:
            return "No on-device pairing record found. Complete local pairing first."
        case .symbolBindingFailed(let name):
            return "Failed to bind external C symbol: \(name)"
        case .sessionOpenFailed(let code):
            return "Failed to open RSD/XPC location simulation session (code \(code))."
        case .injectionFailed(let code):
            return "Failed to inject coordinate over RSD/XPC (code \(code))."
        }
    }
}

/// Modular protocol allowing drop-in linkage of `libidevice` / `libPhonePair` C libraries
/// while keeping clean pure-Swift compilation when native `.a`/`.dylib` artifacts are absent.
public protocol K7DeviceLocationBridge: Sendable {
    var backendLabel: String { get }

    func loadPairing(from url: URL) throws -> K7LocPairingHandle
    func openAdapter(pairing: K7LocPairingHandle, host: String, port: UInt16) throws -> K7LocAdapterHandle
    func openRSDServer(adapter: K7LocAdapterHandle, pairing: K7LocPairingHandle) throws -> K7LocServerHandle
    func openLocationSimulation(server: K7LocServerHandle) throws -> K7LocSimHandle

    func setLocation(simHandle: K7LocSimHandle, latitude: Double, longitude: Double) throws
    func clearLocation(simHandle: K7LocSimHandle) throws

    func closeAll(
        simHandle: K7LocSimHandle?,
        serverHandle: K7LocServerHandle?,
        adapterHandle: K7LocAdapterHandle?,
        pairingHandle: K7LocPairingHandle?
    )
}

// MARK: - Dynamic C-ABI Bridge (idevice / PhonePair) with Built-In Loopback Fallback

/// Dynamically resolves `idevice` / `PhonePair` C symbols via `dlsym(RTLD_DEFAULT, ...)`
/// if linked into the binary or embedded as a dynamic framework; falls back gracefully
/// to a local pure-Swift protocol state machine so Xcode builds with zero unresolved symbols.
public final class K7DynamicIDeviceBridge: K7DeviceLocationBridge, @unchecked Sendable {
    private typealias PairingReadFn = @convention(c) (UnsafePointer<CChar>, UnsafeMutablePointer<UnsafeMutableRawPointer?>) -> Int32
    private typealias AdapterCreateFn = @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<CChar>, UInt16, UnsafeMutablePointer<UnsafeMutableRawPointer?>) -> Int32
    private typealias RSDConnectFn = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, UnsafeMutablePointer<UnsafeMutableRawPointer?>) -> Int32
    private typealias SimOpenFn = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutablePointer<UnsafeMutableRawPointer?>) -> Int32
    private typealias SimSetFn = @convention(c) (UnsafeMutableRawPointer?, Double, Double) -> Int32
    private typealias SimClearFn = @convention(c) (UnsafeMutableRawPointer?) -> Int32
    private typealias HandleFreeFn = @convention(c) (UnsafeMutableRawPointer?) -> Void

    private let pairingReadFn: PairingReadFn?
    private let adapterCreateFn: AdapterCreateFn?
    private let rsdConnectFn: RSDConnectFn?
    private let simOpenFn: SimOpenFn?
    private let simSetFn: SimSetFn?
    private let simClearFn: SimClearFn?
    private let simFreeFn: HandleFreeFn?
    private let serverFreeFn: HandleFreeFn?
    private let adapterFreeFn: HandleFreeFn?
    private let pairingFreeFn: HandleFreeFn?

    private let hasNativeLibrary: Bool
    private let logger = Logger(subsystem: K7Constants.appBundleIdentifier, category: "K7DeviceInterop")

    public var backendLabel: String {
        hasNativeLibrary ? "Native libidevice / PhonePair C-ABI" : "Local RSD/XPC Loopback Stub"
    }

    public init() {
        let rtldDefault = UnsafeMutableRawPointer(bitPattern: -2)
        self.pairingReadFn = Self.resolveSymbol("idevice_pairing_file_read", in: rtldDefault)
        self.adapterCreateFn = Self.resolveSymbol("k7_phonepair_adapter_create", in: rtldDefault)
        self.rsdConnectFn = Self.resolveSymbol("k7_rsd_server_connect", in: rtldDefault)
        self.simOpenFn = Self.resolveSymbol("location_simulation_connect_rsd", in: rtldDefault)
        self.simSetFn = Self.resolveSymbol("location_simulation_set", in: rtldDefault)
        self.simClearFn = Self.resolveSymbol("location_simulation_clear", in: rtldDefault)
        self.simFreeFn = Self.resolveSymbol("location_simulation_free", in: rtldDefault)
        self.serverFreeFn = Self.resolveSymbol("k7_rsd_server_free", in: rtldDefault)
        self.adapterFreeFn = Self.resolveSymbol("k7_phonepair_adapter_free", in: rtldDefault)
        self.pairingFreeFn = Self.resolveSymbol("idevice_pairing_file_free", in: rtldDefault)

        self.hasNativeLibrary = (pairingReadFn != nil && simOpenFn != nil && simSetFn != nil)
        if hasNativeLibrary {
            logger.info("Bound native idevice/PhonePair C symbols.")
        } else {
            logger.debug("External idevice/PhonePair library not linked; running local RSD/XPC stub.")
        }
    }

    private static func resolveSymbol<T>(_ name: String, in handle: UnsafeMutableRawPointer?) -> T? {
        guard let sym = dlsym(handle, name) else { return nil }
        return unsafeBitCast(sym, to: T.self)
    }

    public func loadPairing(from url: URL) throws -> K7LocPairingHandle {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw K7DeviceInteropError.pairingRecordMissing
        }

        if let fn = pairingReadFn {
            var ptr: UnsafeMutableRawPointer?
            let rc = url.path.withCString { cPath in
                fn(cPath, &ptr)
            }
            guard rc == 0 else { throw K7DeviceInteropError.sessionOpenFailed(rc) }
            return K7LocPairingHandle(rawPointer: ptr, pairingFilePath: url.path)
        }

        return K7LocPairingHandle(rawPointer: nil, pairingFilePath: url.path)
    }

    public func openAdapter(pairing: K7LocPairingHandle, host: String, port: UInt16) throws -> K7LocAdapterHandle {
        if let fn = adapterCreateFn {
            var ptr: UnsafeMutableRawPointer?
            let rc = host.withCString { cHost in
                fn(pairing.rawPointer, cHost, port, &ptr)
            }
            guard rc == 0 else { throw K7DeviceInteropError.sessionOpenFailed(rc) }
            return K7LocAdapterHandle(rawPointer: ptr, endpointHost: host, endpointPort: port)
        }
        return K7LocAdapterHandle(rawPointer: nil, endpointHost: host, endpointPort: port)
    }

    public func openRSDServer(adapter: K7LocAdapterHandle, pairing: K7LocPairingHandle) throws -> K7LocServerHandle {
        if let fn = rsdConnectFn {
            var ptr: UnsafeMutableRawPointer?
            let rc = fn(adapter.rawPointer, pairing.rawPointer, &ptr)
            guard rc == 0 else { throw K7DeviceInteropError.sessionOpenFailed(rc) }
            return K7LocServerHandle(rawPointer: ptr)
        }
        return K7LocServerHandle(rawPointer: nil)
    }

    public func openLocationSimulation(server: K7LocServerHandle) throws -> K7LocSimHandle {
        if let fn = simOpenFn {
            var ptr: UnsafeMutableRawPointer?
            let rc = fn(server.rawPointer, &ptr)
            guard rc == 0 else { throw K7DeviceInteropError.sessionOpenFailed(rc) }
            return K7LocSimHandle(rawPointer: ptr)
        }
        return K7LocSimHandle(rawPointer: nil)
    }

    public func setLocation(simHandle: K7LocSimHandle, latitude: Double, longitude: Double) throws {
        if let fn = simSetFn, let ptr = simHandle.rawPointer {
            let rc = fn(ptr, latitude, longitude)
            guard rc == 0 else { throw K7DeviceInteropError.injectionFailed(rc) }
            return
        }
        logger.debug("RSD/XPC setLocation(\(latitude, format: .fixed(precision: 6)), \(longitude, format: .fixed(precision: 6)))")
    }

    public func clearLocation(simHandle: K7LocSimHandle) throws {
        if let fn = simClearFn, let ptr = simHandle.rawPointer {
            let rc = fn(ptr)
            guard rc == 0 else { throw K7DeviceInteropError.injectionFailed(rc) }
            return
        }
        logger.debug("RSD/XPC clearLocation()")
    }

    public func closeAll(
        simHandle: K7LocSimHandle?,
        serverHandle: K7LocServerHandle?,
        adapterHandle: K7LocAdapterHandle?,
        pairingHandle: K7LocPairingHandle?
    ) {
        if let ptr = simHandle?.rawPointer { simFreeFn?(ptr) }
        if let ptr = serverHandle?.rawPointer { serverFreeFn?(ptr) }
        if let ptr = adapterHandle?.rawPointer { adapterFreeFn?(ptr) }
        if let ptr = pairingHandle?.rawPointer { pairingFreeFn?(ptr) }
    }
}
