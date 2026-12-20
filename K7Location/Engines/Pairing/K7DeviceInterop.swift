import Darwin
import Foundation
import os

#if K7_HAS_RUST_CORE
@_silgen_name("k7_idevice_validate_pairing")
private func k7_idevice_validate_pairing(_ pairingPath: UnsafePointer<CChar>) -> Int32

@_silgen_name("k7_idevice_session_open")
private func k7_idevice_session_open(
    _ pairingPath: UnsafePointer<CChar>,
    _ hostIP: UnsafePointer<CChar>,
    _ outHandle: UnsafeMutablePointer<UnsafeMutableRawPointer?>
) -> Int32

@_silgen_name("k7_idevice_set_location")
private func k7_idevice_set_location(
    _ handle: UnsafeMutableRawPointer?,
    _ latitude: Double,
    _ longitude: Double
) -> Int32

@_silgen_name("k7_idevice_clear_location")
private func k7_idevice_clear_location(_ handle: UnsafeMutableRawPointer?) -> Int32

@_silgen_name("k7_idevice_session_close")
private func k7_idevice_session_close(_ handle: UnsafeMutableRawPointer?)

@_silgen_name("k7_idevice_copy_last_error")
private func k7_idevice_copy_last_error(
    _ buffer: UnsafeMutablePointer<CChar>,
    _ bufferLen: UInt
) -> UInt
#endif

// MARK: - Opaque C-Interop Handle Wrappers (idevice / PhonePair ABI)

/// Opaque handle wrapper for a loaded pairing record (`idevice_pairing_file_t*`).
public struct K7LocPairingHandle: @unchecked Sendable {
    public let rawPointer: UnsafeMutableRawPointer?
    public let pairingFilePath: String

    public init(rawPointer: UnsafeMutableRawPointer? = nil, pairingFilePath: String) {
        self.rawPointer = rawPointer
        self.pairingFilePath = pairingFilePath
    }
}

/// Opaque handle wrapper for a local RSD/TUN/TCP adapter (`adapter_t*`).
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

/// Opaque handle wrapper for an RSD handshake / XPC service router (`rsd_handshake_t*`).
public struct K7LocServerHandle: @unchecked Sendable {
    public let rawPointer: UnsafeMutableRawPointer?
    public let pairingFilePath: String
    public let endpointHost: String
    public let serviceName: String

    public init(
        rawPointer: UnsafeMutableRawPointer? = nil,
        pairingFilePath: String,
        endpointHost: String,
        serviceName: String = "com.apple.instruments.dtservicehub"
    ) {
        self.rawPointer = rawPointer
        self.pairingFilePath = pairingFilePath
        self.endpointHost = endpointHost
        self.serviceName = serviceName
    }
}

/// Opaque handle wrapper for an active `LocationSimulationClient` (`K7SessionHandle*`).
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
    case invalidPairingFile(String)
    case nativeBridgeError(String)
    case sessionOpenFailed(Int32, String)
    case injectionFailed(Int32, String)

    public var errorDescription: String? {
        switch self {
        case .pairingRecordMissing:
            return "No real iOS pairing file found. Tap 🔍 (Engine Diagnostics) and import your .mobiledevicepairing / .plist file."
        case .invalidPairingFile(let detail):
            return detail
        case .nativeBridgeError(let detail):
            return detail
        case .sessionOpenFailed(let code, let detail):
            return detail.isEmpty ? "Failed to open RSD/XPC location simulation session (code \(code))." : detail
        case .injectionFailed(let code, let detail):
            return detail.isEmpty ? "Failed to inject coordinate over RSD/XPC (code \(code))." : detail
        }
    }
}

/// Modular protocol backed by `K7RustCore` (`idevice = 0.1.68` CoreDeviceProxy + RSD + DVT LocationSimulation)
/// with clean fallback support when compiled without the Rust static library.
public protocol K7DeviceLocationBridge: Sendable {
    var backendLabel: String { get }
    var isNativeCoreLinked: Bool { get }

    func validatePairingFile(at url: URL) throws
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

// MARK: - Native Rust `idevice` Bridge (iOS 17 – iOS 26+)

public final class K7DynamicIDeviceBridge: K7DeviceLocationBridge, @unchecked Sendable {
    private let logger = Logger(subsystem: K7Constants.appBundleIdentifier, category: "K7DeviceInterop")

    public var isNativeCoreLinked: Bool {
        #if K7_HAS_RUST_CORE
        return true
        #else
        return false
        #endif
    }

    public var backendLabel: String {
        #if K7_HAS_RUST_CORE
        return "Native idevice 0.1.68 (iOS 17–26 RSD/DVT)"
        #else
        return "Local RSD/XPC Fallback Stub"
        #endif
    }

    public init() {}

    public func validatePairingFile(at url: URL) throws {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw K7DeviceInteropError.pairingRecordMissing
        }

        // First verify the plist contains genuine Apple lockdown pairing keys
        let data = try Data(contentsOf: url)
        guard let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              plist["DeviceCertificate"] != nil,
              plist["HostCertificate"] != nil,
              plist["HostPrivateKey"] != nil,
              plist["RootCertificate"] != nil else {
            throw K7DeviceInteropError.invalidPairingFile(
                "This file is not a valid iOS pairing record. Export a real .mobiledevicepairing / .plist file (e.g. from idevice_pair, SideStore, or StikDebug)."
            )
        }

        #if K7_HAS_RUST_CORE
        let rc = url.path.withCString { cPath in
            k7_idevice_validate_pairing(cPath)
        }
        guard rc == 0 else {
            throw K7DeviceInteropError.invalidPairingFile(Self.fetchRustError())
        }
        #endif
    }

    public func loadPairing(from url: URL) throws -> K7LocPairingHandle {
        try validatePairingFile(at: url)
        return K7LocPairingHandle(rawPointer: nil, pairingFilePath: url.path)
    }

    public func openAdapter(pairing: K7LocPairingHandle, host: String, port: UInt16) throws -> K7LocAdapterHandle {
        return K7LocAdapterHandle(rawPointer: nil, endpointHost: host, endpointPort: port)
    }

    public func openRSDServer(adapter: K7LocAdapterHandle, pairing: K7LocPairingHandle) throws -> K7LocServerHandle {
        return K7LocServerHandle(
            rawPointer: nil,
            pairingFilePath: pairing.pairingFilePath,
            endpointHost: adapter.endpointHost
        )
    }

    public func openLocationSimulation(server: K7LocServerHandle) throws -> K7LocSimHandle {
        #if K7_HAS_RUST_CORE
        var rawPtr: UnsafeMutableRawPointer?
        let rc = server.pairingFilePath.withCString { cPath in
            server.endpointHost.withCString { cHost in
                k7_idevice_session_open(cPath, cHost, &rawPtr)
            }
        }
        guard rc == 0, let rawPtr else {
            let err = Self.fetchRustError()
            logger.error("k7_idevice_session_open failed (\(rc)): \(err, privacy: .public)")
            throw K7DeviceInteropError.sessionOpenFailed(rc, err)
        }
        logger.info("Native idevice CoreDeviceProxy + RSD + LocationSimulation session established.")
        return K7LocSimHandle(rawPointer: rawPtr)
        #else
        logger.debug("Running fallback RSD/XPC stub (K7_HAS_RUST_CORE not enabled).")
        return K7LocSimHandle(rawPointer: nil)
        #endif
    }

    public func setLocation(simHandle: K7LocSimHandle, latitude: Double, longitude: Double) throws {
        #if K7_HAS_RUST_CORE
        guard let ptr = simHandle.rawPointer else {
            throw K7DeviceInteropError.injectionFailed(-1, "Location simulation session is not connected.")
        }
        let rc = k7_idevice_set_location(ptr, latitude, longitude)
        guard rc == 0 else {
            let err = Self.fetchRustError()
            logger.error("k7_idevice_set_location failed (\(rc)): \(err, privacy: .public)")
            throw K7DeviceInteropError.injectionFailed(rc, err)
        }
        #else
        logger.debug("Fallback RSD setLocation(\(latitude, format: .fixed(precision: 6)), \(longitude, format: .fixed(precision: 6)))")
        #endif
    }

    public func clearLocation(simHandle: K7LocSimHandle) throws {
        #if K7_HAS_RUST_CORE
        guard let ptr = simHandle.rawPointer else { return }
        let rc = k7_idevice_clear_location(ptr)
        guard rc == 0 else {
            throw K7DeviceInteropError.injectionFailed(rc, Self.fetchRustError())
        }
        #else
        logger.debug("Fallback RSD clearLocation()")
        #endif
    }

    public func closeAll(
        simHandle: K7LocSimHandle?,
        serverHandle: K7LocServerHandle?,
        adapterHandle: K7LocAdapterHandle?,
        pairingHandle: K7LocPairingHandle?
    ) {
        #if K7_HAS_RUST_CORE
        if let ptr = simHandle?.rawPointer {
            k7_idevice_session_close(ptr)
        }
        #endif
    }

    #if K7_HAS_RUST_CORE
    private static func fetchRustError() -> String {
        var buffer = [CChar](repeating: 0, count: 1024)
        let copied = buffer.withUnsafeMutableBufferPointer { ptr -> UInt in
            guard let base = ptr.baseAddress else { return 0 }
            return k7_idevice_copy_last_error(base, UInt(ptr.count))
        }
        if copied == 0 {
            return ""
        }
        return String(cString: buffer)
    }
    #endif
}
