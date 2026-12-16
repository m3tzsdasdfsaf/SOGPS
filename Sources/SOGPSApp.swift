import SwiftUI

@main
struct R6X9App: App {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var licenseManager = LicenseManager()
    @StateObject private var locationManager = LocationBridgeManager()
    @State private var incomingFileBanner: String?

    init() {
        SecurityGuard.shared.startProtection()
    }

    var body: some Scene {
        WindowGroup {
            ZStack(alignment: .top) {
                if licenseManager.isActivated {
                    ContentView(
                        licenseManager: licenseManager,
                        manager: locationManager
                    )
                } else {
                    LicenseGateView(licenseManager: licenseManager)
                }

                if let banner = incomingFileBanner {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.seal.fill")
                            .foregroundColor(.green)
                        Text(banner)
                            .font(.caption.weight(.bold))
                            .foregroundColor(.white)
                            .multilineTextAlignment(.leading)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(Color.black.opacity(0.92))
                    .overlay(
                        Capsule()
                            .stroke(Color.purple.opacity(0.8), lineWidth: 1.2)
                    )
                    .clipShape(Capsule())
                    .shadow(color: .black.opacity(0.6), radius: 10, y: 4)
                    .padding(.top, 56)
                    .padding(.horizontal, 16)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .zIndex(999)
                }
            }
            .environment(\.layoutDirection, .rightToLeft)
            .preferredColorScheme(.dark)
            .animation(.easeInOut(duration: 0.25), value: licenseManager.isActivated)
            .animation(.easeInOut(duration: 0.25), value: incomingFileBanner)
            .onAppear {
                scanDocumentsFolder()
            }
            .onChange(of: scenePhase) { _, newPhase in
                if newPhase == .active {
                    scanDocumentsFolder()
                }
            }
            .onOpenURL { url in
                handleIncomingPairingURL(url)
            }
        }
    }

    private func scanDocumentsFolder() {
        locationManager.autoScanDocumentsPairing { record in
            showTemporaryBanner("تم اكتشاف وحفظ pairing.plist تلقائياً (\(record.shortUDID))")
        }
    }

    private func handleIncomingPairingURL(_ url: URL) {
        guard url.isFileURL else { return }
        locationManager.importPairingFileAsync(from: url) { result in
            switch result {
            case .success(let record):
                showTemporaryBanner("تم استيراد ملف الاقتران تلقائياً (\(record.shortUDID))")
            case .failure(let error):
                showTemporaryBanner("فشل استيراد الملف: \(error.localizedDescription)")
            }
        }
    }

    private func showTemporaryBanner(_ message: String) {
        incomingFileBanner = message
        DispatchQueue.main.asyncAfter(deadline: .now() + 4.0) {
            if incomingFileBanner == message {
                incomingFileBanner = nil
            }
        }
    }
}
