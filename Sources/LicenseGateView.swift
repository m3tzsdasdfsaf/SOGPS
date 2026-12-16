import SwiftUI
import UIKit
import Combine
import Foundation

// MARK: - License API Models

private struct LicenseRequestBody: Encodable {
    let key: String
    let device_id: String
}

private struct LicenseResponseBody: Decodable {
    let valid: Bool
    let status: String
    let key: String?
    let device_id: String?
    let duration_days: Int?
    let expires_at: String?
    let expires_at_ts: Int?
    let remaining_seconds: Int?
    let message: String?
}

// MARK: - License Manager

final class LicenseManager: ObservableObject {
    private let keychainLicenseKey = "r6x9_license_key"
    private let keychainExpiryKey = "r6x9_license_expiry"
    private let keychainDeviceIDKey = "r6x9_device_id"
    private let serverURLDefaultsKey = "r6x9_license_server_url"
    private let manualBridgeIPDefaultsKey = "r6x9_manual_bridge_ip"

    @Published var isActivated: Bool = false
    @Published var isCheckingOnLaunch: Bool = true
    @Published var isSubmitting: Bool = false
    @Published var errorMessage: String?
    @Published var licenseKeyInput: String = ""
    @Published var serverURL: String = ""
    @Published var activeLicenseKey: String?
    @Published var remainingDisplay: String = ""
    @Published var expiresAtDisplay: String = ""

    let deviceID: String
    private var heartbeatTimer: Timer?

    init() {
        if let vendorID = UIDevice.current.identifierForVendor?.uuidString, !vendorID.isEmpty {
            self.deviceID = vendorID
            R6X9Keychain.save(key: keychainDeviceIDKey, value: vendorID)
        } else if let storedID = R6X9Keychain.load(key: keychainDeviceIDKey), !storedID.isEmpty {
            self.deviceID = storedID
        } else {
            let generated = UUID().uuidString
            self.deviceID = generated
            R6X9Keychain.save(key: keychainDeviceIDKey, value: generated)
        }

        let savedServer = UserDefaults.standard.string(forKey: serverURLDefaultsKey) ?? ""
        if !savedServer.isEmpty {
            self.serverURL = savedServer
        } else if let bridgeIP = UserDefaults.standard.string(forKey: manualBridgeIPDefaultsKey), !bridgeIP.isEmpty {
            self.serverURL = "http://\(bridgeIP):5050"
        } else {
            self.serverURL = "http://r6x9.local:5050"
        }

        if let savedKey = R6X9Keychain.load(key: keychainLicenseKey) {
            self.licenseKeyInput = savedKey
            self.activeLicenseKey = savedKey
        }

        verifyStoredLicenseOnLaunch()
    }

    deinit {
        heartbeatTimer?.invalidate()
    }

    // MARK: - Public Controls

    func pasteFromClipboard() {
        if let text = UIPasteboard.general.string {
            licenseKeyInput = text
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .uppercased()
        }
    }

    func copyDeviceID() {
        UIPasteboard.general.string = deviceID
    }

    func saveServerURL(_ rawURL: String) {
        let normalized = normalizeBaseURL(rawURL)
        serverURL = normalized
        UserDefaults.standard.set(normalized, forKey: serverURLDefaultsKey)
    }

    func verifyStoredLicenseOnLaunch() {
        SecurityGuard.shared.enforceIntegrity()

        guard let storedKey = R6X9Keychain.load(key: keychainLicenseKey), !storedKey.isEmpty else {
            DispatchQueue.main.async {
                self.isCheckingOnLaunch = false
                self.isActivated = false
            }
            return
        }

        DispatchQueue.main.async {
            self.isCheckingOnLaunch = true
            self.errorMessage = nil
        }

        sendSignedLicenseRequest(endpoint: "/api/verify", key: storedKey) { [weak self] result in
            guard let self = self else { return }
            DispatchQueue.main.async {
                self.isCheckingOnLaunch = false
                switch result {
                case .success(let response):
                    if response.valid {
                        self.applyValidatedSession(key: storedKey, response: response)
                    } else {
                        self.lockSession(
                            clearKeychain: true,
                            reason: response.message ?? "انتهت صلاحية التفعيل أو تم إلغاؤه."
                        )
                    }
                case .failure(let err):
                    self.lockSession(
                        clearKeychain: false,
                        reason: err.localizedDescription
                    )
                }
            }
        }
    }

    func activateCurrentKey() {
        SecurityGuard.shared.enforceIntegrity()

        let cleanedKey = licenseKeyInput
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .uppercased()

        guard !cleanedKey.isEmpty else {
            errorMessage = "يرجى إدخال مفتاح التفعيل أولاً."
            return
        }

        saveServerURL(serverURL)
        isSubmitting = true
        errorMessage = nil

        sendSignedLicenseRequest(endpoint: "/api/activate", key: cleanedKey) { [weak self] result in
            guard let self = self else { return }
            DispatchQueue.main.async {
                self.isSubmitting = false
                switch result {
                case .success(let response):
                    if response.valid {
                        R6X9Keychain.save(key: self.keychainLicenseKey, value: cleanedKey)
                        if let expTs = response.expires_at_ts {
                            R6X9Keychain.save(key: self.keychainExpiryKey, value: String(expTs))
                        }
                        self.applyValidatedSession(key: cleanedKey, response: response)
                    } else {
                        self.errorMessage = response.message ?? "فشل تفعيل المفتاح."
                        self.isActivated = false
                    }
                case .failure(let err):
                    self.errorMessage = err.localizedDescription
                    self.isActivated = false
                }
            }
        }
    }

    func logoutAndLock() {
        lockSession(clearKeychain: true, reason: nil)
    }

    // MARK: - Heartbeat & Session Helpers

    private func applyValidatedSession(key: String, response: LicenseResponseBody) {
        activeLicenseKey = key
        licenseKeyInput = key
        errorMessage = nil
        expiresAtDisplay = response.expires_at ?? ""
        remainingDisplay = formatRemaining(seconds: response.remaining_seconds ?? 0)
        isActivated = true
        startHeartbeatTimer()
    }

    private func lockSession(clearKeychain: Bool, reason: String?) {
        heartbeatTimer?.invalidate()
        heartbeatTimer = nil
        isActivated = false
        if clearKeychain {
            R6X9Keychain.delete(key: keychainLicenseKey)
            R6X9Keychain.delete(key: keychainExpiryKey)
            activeLicenseKey = nil
        }
        errorMessage = reason
    }

    private func startHeartbeatTimer() {
        heartbeatTimer?.invalidate()
        heartbeatTimer = Timer.scheduledTimer(withTimeInterval: 300.0, repeats: true) { [weak self] _ in
            self?.performHeartbeatVerify()
        }
    }

    private func performHeartbeatVerify() {
        SecurityGuard.shared.enforceIntegrity()
        guard let storedKey = R6X9Keychain.load(key: keychainLicenseKey), !storedKey.isEmpty else {
            DispatchQueue.main.async {
                self.lockSession(clearKeychain: true, reason: "مفتاح التفعيل مفقود.")
            }
            return
        }

        sendSignedLicenseRequest(endpoint: "/api/verify", key: storedKey) { [weak self] result in
            guard let self = self else { return }
            DispatchQueue.main.async {
                switch result {
                case .success(let response):
                    if response.valid {
                        self.remainingDisplay = self.formatRemaining(seconds: response.remaining_seconds ?? 0)
                        self.expiresAtDisplay = response.expires_at ?? self.expiresAtDisplay
                    } else {
                        self.lockSession(
                            clearKeychain: true,
                            reason: response.message ?? "تم إيقاف الاشتراك أو انتهت صلاحيته."
                        )
                    }
                case .failure:
                    // Check local expiry timestamp if transiently offline
                    if let expStr = R6X9Keychain.load(key: self.keychainExpiryKey),
                       let expTs = TimeInterval(expStr),
                       Date().timeIntervalSince1970 >= expTs {
                        self.lockSession(clearKeychain: true, reason: "انتهت مدة اشتراكك.")
                    }
                }
            }
        }
    }

    // MARK: - Signed Networking

    private func normalizeBaseURL(_ raw: String) -> String {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        if trimmed.isEmpty {
            return "http://r6x9.local:5050"
        }
        if !trimmed.lowercased().hasPrefix("http://") && !trimmed.lowercased().hasPrefix("https://") {
            trimmed = "http://\(trimmed)"
        }
        return trimmed
    }

    private func sendSignedLicenseRequest(
        endpoint: String,
        key: String,
        completion: @escaping (Result<LicenseResponseBody, Error>) -> Void
    ) {
        let base = normalizeBaseURL(serverURL)
        guard let url = URL(string: "\(base)\(endpoint)") else {
            completion(.failure(LicenseError.message("رابط خادم التفعيل غير صحيح.")))
            return
        }

        let payload = LicenseRequestBody(key: key, device_id: deviceID)
        guard let bodyData = try? JSONEncoder().encode(payload) else {
            completion(.failure(LicenseError.message("تعذر تجهيز بيانات الطلب.")))
            return
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = bodyData
        request.timeoutInterval = 12.0
        SecurityGuard.shared.signRequest(&request, body: bodyData)

        URLSession.shared.dataTask(with: request) { data, response, error in
            if let error = error {
                completion(.failure(LicenseError.message("تعذر الاتصال بخادم R6X9: \(error.localizedDescription)")))
                return
            }

            guard let httpResp = response as? HTTPURLResponse, let data = data else {
                completion(.failure(LicenseError.message("استجابة غير صالحة من الخادم.")))
                return
            }

            guard SecurityGuard.shared.verifyResponse(data: data, response: httpResp) else {
                completion(.failure(LicenseError.message("فشل التحقق من توقيع الخادم (خادم غير موثوق).")))
                return
            }

            do {
                let decoded = try JSONDecoder().decode(LicenseResponseBody.self, from: data)
                completion(.success(decoded))
            } catch {
                completion(.failure(LicenseError.message("تعذر قراءة رد خادم التفعيل.")))
            }
        }.resume()
    }

    private func formatRemaining(seconds: Int) -> String {
        guard seconds > 0 else { return "منتهي" }
        let days = seconds / 86400
        let hours = (seconds % 86400) / 3600
        if days > 0 {
            return "\(days) يوم و \(hours) ساعة"
        }
        let minutes = (seconds % 3600) / 60
        return "\(hours) ساعة و \(minutes) دقيقة"
    }
}

private enum LicenseError: LocalizedError {
    case message(String)

    var errorDescription: String? {
        switch self {
        case .message(let text):
            return text
        }
    }
}

// MARK: - Activation Gate UI

struct LicenseGateView: View {
    @ObservedObject var licenseManager: LicenseManager
    @State private var showServerConfig: Bool = false
    @State private var copiedDeviceFeedback: Bool = false

    private let midnightBlue = Color(red: 9.0 / 255.0, green: 18.0 / 255.0, blue: 32.0 / 255.0)
    private let r6x9Purple = Color(red: 128.0 / 255.0, green: 0.0 / 255.0, blue: 128.0 / 255.0)

    var body: some View {
        ZStack {
            midnightBlue.ignoresSafeArea()

            // Ambient purple glow
            RadialGradient(
                colors: [Color.purple.opacity(0.24), Color.clear],
                center: .top,
                startRadius: 20,
                endRadius: 360
            )
            .ignoresSafeArea()

            if licenseManager.isCheckingOnLaunch {
                VStack(spacing: 16) {
                    brandEmblem
                    ProgressView()
                        .tint(.purple)
                        .scaleEffect(1.2)
                    Text("جاري التحقق من الاشتراك وحماية التطبيق...")
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.white.opacity(0.85))
                }
            } else {
                ScrollView {
                    VStack(spacing: 22) {
                        Spacer(minLength: 28)

                        brandEmblem

                        VStack(spacing: 6) {
                            Text("تفعيل اشتراك R6X9")
                                .font(.title2.weight(.black))
                                .foregroundColor(.white)

                            Text("أدخل مفتاح التفعيل المرتبط بجهازك للمتابعة")
                                .font(.footnote)
                                .foregroundColor(.gray)
                                .multilineTextAlignment(.center)
                        }

                        // Activation Card
                        VStack(spacing: 14) {
                            // License Key Input + Quick Paste Button
                            VStack(alignment: .leading, spacing: 8) {
                                Text("مفتاح التفعيل (License Key)")
                                    .font(.caption.weight(.bold))
                                    .foregroundColor(.gray)

                                HStack(spacing: 8) {
                                    TextField("R6X9-XXXX-XXXX-XXXX", text: $licenseManager.licenseKeyInput)
                                        .font(.system(.subheadline, design: .monospaced).weight(.semibold))
                                        .foregroundColor(.white)
                                        .autocorrectionDisabled()
                                        .textInputAutocapitalization(.characters)
                                        .environment(\.layoutDirection, .leftToRight)
                                        .tint(.purple)

                                    Button {
                                        licenseManager.pasteFromClipboard()
                                    } label: {
                                        HStack(spacing: 4) {
                                            Image(systemName: "doc.on.clipboard.fill")
                                                .font(.caption)
                                            Text("لصق")
                                                .font(.caption.weight(.bold))
                                        }
                                        .foregroundColor(.white)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 7)
                                        .background(Color.purple.opacity(0.35))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                                .stroke(Color.purple.opacity(0.7), lineWidth: 1)
                                        )
                                        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                                    }
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 11)
                                .background(Color.black.opacity(0.78))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                                        .stroke(Color.purple.opacity(0.55), lineWidth: 1.2)
                                )
                                .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                            }

                            // Server URL Toggle & Config
                            DisclosureGroup(
                                isExpanded: $showServerConfig,
                                content: {
                                    VStack(alignment: .leading, spacing: 6) {
                                        TextField("http://192.168.1.100:5050", text: $licenseManager.serverURL)
                                            .font(.system(.caption, design: .monospaced))
                                            .foregroundColor(.white)
                                            .keyboardType(.URL)
                                            .autocorrectionDisabled()
                                            .textInputAutocapitalization(.never)
                                            .environment(\.layoutDirection, .leftToRight)
                                            .padding(10)
                                            .background(Color.black.opacity(0.75))
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                    .stroke(Color.white.opacity(0.15), lineWidth: 1)
                                            )
                                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                                        Text("عنوان خادم التفعيل (الافتراضي المنفذ 5050)")
                                            .font(.caption2)
                                            .foregroundColor(.gray)
                                    }
                                    .padding(.top, 6)
                                },
                                label: {
                                    HStack(spacing: 6) {
                                        Image(systemName: "server.rack")
                                            .foregroundColor(.purple)
                                        Text("إعدادات خادم التفعيل")
                                            .font(.caption.weight(.semibold))
                                            .foregroundColor(.white.opacity(0.85))
                                    }
                                }
                            )
                            .tint(.purple)

                            // Error Banner
                            if let error = licenseManager.errorMessage, !error.isEmpty {
                                HStack(spacing: 8) {
                                    Image(systemName: "exclamationmark.shield.fill")
                                        .foregroundColor(.orange)
                                    Text(error)
                                        .font(.caption.weight(.semibold))
                                        .foregroundColor(.orange)
                                        .multilineTextAlignment(.leading)
                                    Spacer()
                                }
                                .padding(10)
                                .background(Color.orange.opacity(0.12))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .stroke(Color.orange.opacity(0.45), lineWidth: 1)
                                )
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            }

                            // Primary Activate Button
                            Button {
                                licenseManager.activateCurrentKey()
                            } label: {
                                HStack(spacing: 8) {
                                    if licenseManager.isSubmitting {
                                        ProgressView()
                                            .tint(.white)
                                    } else {
                                        Image(systemName: "checkmark.shield.fill")
                                            .font(.headline)
                                    }
                                    Text(licenseManager.isSubmitting ? "جاري التفعيل..." : "تفعيل الدخول")
                                        .font(.headline.weight(.bold))
                                }
                                .foregroundColor(.white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 14)
                                .background(
                                    LinearGradient(
                                        colors: [r6x9Purple, Color.purple],
                                        startPoint: .leading,
                                        endPoint: .trailing
                                    )
                                )
                                .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                                .shadow(color: Color.purple.opacity(0.45), radius: 10, y: 4)
                            }
                            .disabled(licenseManager.isSubmitting)

                            // Device HWID Strip
                            Button {
                                licenseManager.copyDeviceID()
                                copiedDeviceFeedback = true
                                DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
                                    copiedDeviceFeedback = false
                                }
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: copiedDeviceFeedback ? "checkmark.circle.fill" : "iphone.gen3")
                                        .font(.caption)
                                        .foregroundColor(copiedDeviceFeedback ? .green : .gray)
                                    Text(copiedDeviceFeedback ? "تم نسخ معرّف الجهاز" : "HWID: \(licenseManager.deviceID)")
                                        .font(.system(.caption2, design: .monospaced))
                                        .foregroundColor(.gray)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                        .environment(\.layoutDirection, .leftToRight)
                                }
                                .padding(.top, 4)
                            }
                        }
                        .padding(18)
                        .background(Color.black.opacity(0.55))
                        .overlay(
                            RoundedRectangle(cornerRadius: 20, style: .continuous)
                                .stroke(Color.purple.opacity(0.45), lineWidth: 1.5)
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                        .shadow(color: .black.opacity(0.6), radius: 14, y: 6)

                        Spacer(minLength: 20)

                        // Minimal Dark-Mode R6X9 Credit Footer
                        Text("R6X9 • Protected Security Engine")
                            .font(.system(.caption2, design: .monospaced).weight(.semibold))
                            .foregroundColor(.white.opacity(0.4))
                            .padding(.bottom, 12)
                    }
                    .padding(.horizontal, 20)
                }
            }
        }
    }

    private var brandEmblem: some View {
        ZStack {
            Circle()
                .fill(Color.purple.opacity(0.18))
                .frame(width: 96, height: 96)

            Circle()
                .fill(Color.black)
                .frame(width: 78, height: 78)
                .overlay(
                    Circle()
                        .stroke(
                            LinearGradient(
                                colors: [r6x9Purple, Color.purple],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 2.5
                        )
                )

            VStack(spacing: 2) {
                Image(systemName: "lock.shield.fill")
                    .font(.title3)
                    .foregroundColor(.purple)
                Text("R6X9")
                    .font(.system(size: 16, weight: .black, design: .rounded))
                    .tracking(1.5)
                    .foregroundColor(.white)
            }
        }
        .shadow(color: Color.purple.opacity(0.4), radius: 12)
    }
}
