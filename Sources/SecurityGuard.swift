import Foundation
import Darwin
import MachO
import CryptoKit
import Security

/// Maximum iOS runtime hardening, anti-tamper watchdog, Keychain storage,
/// and HMAC-SHA256 payload signing for R6X9.
final class SecurityGuard {
    static let shared = SecurityGuard()

    private let expectedBundleIdentifier = "com.r6x9.gps"
    private let ptDenyAttach: CInt = 31
    private let replayWindowSeconds: TimeInterval = 300.0

    // XOR-obfuscated shared HMAC secret (mask 0x5A) matching license_server/server.py
    private let xorMask: UInt8 = 0x5A
    private let obfuscatedSecret: [UInt8] = [
        0x08, 0x6C, 0x02, 0x63, 0x05, 0x09, 0x69, 0x39,
        0x2F, 0x28, 0x69, 0x05, 0x12, 0x37, 0x3B, 0x39,
        0x05, 0x11, 0x69, 0x23, 0x05, 0x68, 0x6A, 0x68,
        0x6C, 0x05, 0x7B, 0x63, 0x22, 0x79, 0x6D, 0x2A,
        0x0B, 0x68, 0x37, 0x0C, 0x62, 0x20, 0x16, 0x6E,
        0x2D, 0x11
    ]

    private let watchdogQueue = DispatchQueue(label: "com.r6x9.gps.security.watchdog", qos: .utility)
    private var watchdogTimer: DispatchSourceTimer?
    private var isStarted = false

    private lazy var hmacKey: SymmetricKey = {
        let raw = obfuscatedSecret.map { $0 ^ xorMask }
        return SymmetricKey(data: Data(raw))
    }()

    private init() {}

    // MARK: - Startup & Periodic Watchdog

    func startProtection() {
        enforceIntegrity()

        guard !isStarted else { return }
        isStarted = true

        let timer = DispatchSource.makeTimerSource(queue: watchdogQueue)
        timer.schedule(deadline: .now() + 10.0, repeating: 10.0)
        timer.setEventHandler { [weak self] in
            self?.enforceIntegrity()
        }
        watchdogTimer = timer
        timer.resume()
    }

    func enforceIntegrity() {
        denyDebuggerAttach()

        #if !DEBUG
        if isDebuggerAttached()
            || hasSuspiciousInjectedDylibs()
            || hasReverseEngineeringArtifacts()
            || !isBundleIdentifierValid() {
            terminateCompromisedProcess()
        }
        #else
        if !isBundleIdentifierValid() {
            terminateCompromisedProcess()
        }
        #endif
    }

    // MARK: - 1. Anti-Debugging (ptrace + sysctl P_TRACED)

    private func denyDebuggerAttach() {
        #if !DEBUG
        typealias PtraceFunction = @convention(c) (CInt, pid_t, CInt, CInt) -> CInt
        let rtldDefault = UnsafeMutableRawPointer(bitPattern: -2)
        guard let symbol = dlsym(rtldDefault, "ptrace") else { return }
        let ptraceFn = unsafeBitCast(symbol, to: PtraceFunction.self)
        _ = ptraceFn(ptDenyAttach, 0, 0, 0)
        #endif
    }

    func isDebuggerAttached() -> Bool {
        var info = kinfo_proc()
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        var size = MemoryLayout<kinfo_proc>.stride
        let result = sysctl(&mib, UInt32(mib.count), &info, &size, nil, 0)
        guard result == 0 else { return false }
        return (info.kp_proc.p_flag & P_TRACED) != 0
    }

    // MARK: - 2. Anti-Hook & Dylib Injection Detection

    func hasSuspiciousInjectedDylibs() -> Bool {
        let suspiciousSubstrings = [
            "substrate",
            "substitute",
            "ellekit",
            "frida",
            "cycript",
            "sslkillswitch",
            "cynject",
            "libhooker",
            "tweakinject"
        ]

        let imageCount = _dyld_image_count()
        for index in 0..<imageCount {
            guard let cName = _dyld_get_image_name(index) else { continue }
            let fullPath = String(cString: cName).lowercased()
            let fileName = (fullPath as NSString).lastPathComponent

            for marker in suspiciousSubstrings {
                if fullPath.contains(marker) {
                    return true
                }
            }

            // Targeted FLEX check without false-matching Apple system paths
            if fileName == "flex"
                || fileName.hasPrefix("flex.")
                || fileName.hasPrefix("libflex")
                || fullPath.contains("flex.framework") {
                return true
            }
        }
        return false
    }

    // MARK: - 3. Environment & Bundle Tamper Integrity

    func hasReverseEngineeringArtifacts() -> Bool {
        if let injected = getenv("DYLD_INSERT_LIBRARIES") {
            let value = String(cString: injected).trimmingCharacters(in: .whitespacesAndNewlines)
            if !value.isEmpty {
                return true
            }
        }

        let suspiciousPaths = [
            "/usr/sbin/frida-server",
            "/usr/local/bin/frida-server",
            "/usr/bin/cycript",
            "/usr/bin/debugserver",
            "/Library/Frameworks/CydiaSubstrate.framework",
            "/Library/MobileSubstrate/DynamicLibraries/SSLKillSwitch2.dylib",
            "/Library/MobileSubstrate/DynamicLibraries/FLEX.dylib"
        ]

        let fm = FileManager.default
        for path in suspiciousPaths {
            if fm.fileExists(atPath: path) {
                return true
            }
        }
        return false
    }

    func isBundleIdentifierValid() -> Bool {
        Bundle.main.bundleIdentifier == expectedBundleIdentifier
    }

    private func terminateCompromisedProcess() -> Never {
        exit(EXIT_FAILURE)
    }

    // MARK: - 4. HMAC-SHA256 API Signing & Verification

    func signRequest(_ request: inout URLRequest, body: Data) {
        let timestamp = String(Int(Date().timeIntervalSince1970))
        let nonce = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let signature = computeHMAC(timestamp: timestamp, nonce: nonce, body: body)

        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(timestamp, forHTTPHeaderField: "X-R6X9-Timestamp")
        request.setValue(nonce, forHTTPHeaderField: "X-R6X9-Nonce")
        request.setValue(signature, forHTTPHeaderField: "X-R6X9-Signature")
        request.setValue(Bundle.main.bundleIdentifier ?? "", forHTTPHeaderField: "X-R6X9-Bundle")
    }

    func verifyResponse(data: Data, response: HTTPURLResponse) -> Bool {
        guard let timestamp = response.value(forHTTPHeaderField: "X-R6X9-Timestamp"),
              let nonce = response.value(forHTTPHeaderField: "X-R6X9-Nonce"),
              let providedSig = response.value(forHTTPHeaderField: "X-R6X9-Signature")?.lowercased(),
              let tsValue = TimeInterval(timestamp) else {
            return false
        }

        let now = Date().timeIntervalSince1970
        guard abs(now - tsValue) <= replayWindowSeconds else {
            return false
        }

        let expectedSig = computeHMAC(timestamp: timestamp, nonce: nonce, body: data)
        return constantTimeEquals(expectedSig, providedSig)
    }

    private func computeHMAC(timestamp: String, nonce: String, body: Data) -> String {
        var canonical = Data("\(timestamp).\(nonce).".utf8)
        canonical.append(body)
        let mac = HMAC<SHA256>.authenticationCode(for: canonical, using: hmacKey)
        return mac.map { String(format: "%02x", $0) }.joined()
    }

    private func constantTimeEquals(_ lhs: String, _ rhs: String) -> Bool {
        let lhsBytes = Array(lhs.utf8)
        let rhsBytes = Array(rhs.utf8)
        guard lhsBytes.count == rhsBytes.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<lhsBytes.count {
            diff |= lhsBytes[i] ^ rhsBytes[i]
        }
        return diff == 0
    }
}

// MARK: - iOS Keychain Secure Storage

enum R6X9Keychain {
    private static let service = "com.r6x9.gps.keychain"

    @discardableResult
    static func save(key: String, value: String) -> Bool {
        guard let data = value.data(using: .utf8) else { return false }

        let baseQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key
        ]

        SecItemDelete(baseQuery as CFDictionary)

        var addQuery = baseQuery
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly

        let status = SecItemAdd(addQuery as CFDictionary, nil)
        return status == errSecSuccess
    }

    static func load(key: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess,
              let data = item as? Data,
              let string = String(data: data, encoding: .utf8) else {
            return nil
        }
        return string
    }

    @discardableResult
    static func delete(key: String) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key
        ]
        let status = SecItemDelete(query as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }
}
