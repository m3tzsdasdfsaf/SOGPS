import SwiftUI

@main
struct R6X9App: App {
    @StateObject private var licenseManager = LicenseManager()

    init() {
        SecurityGuard.shared.startProtection()
    }

    var body: some Scene {
        WindowGroup {
            Group {
                if licenseManager.isActivated {
                    ContentView(licenseManager: licenseManager)
                } else {
                    LicenseGateView(licenseManager: licenseManager)
                }
            }
            .environment(\.layoutDirection, .rightToLeft)
            .preferredColorScheme(.dark)
            .animation(.easeInOut(duration: 0.25), value: licenseManager.isActivated)
        }
    }
}
