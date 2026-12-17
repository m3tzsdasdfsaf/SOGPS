import SwiftUI

@main
struct R6X9App: App {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var licenseManager = LicenseManager()
    @StateObject private var locationManager = LocationBridgeManager()

    init() {
        SecurityGuard.shared.startProtection()
    }

    var body: some Scene {
        WindowGroup {
            Group {
                if licenseManager.isActivated {
                    ContentView(
                        licenseManager: licenseManager,
                        manager: locationManager
                    )
                } else {
                    LicenseGateView(licenseManager: licenseManager)
                }
            }
            .environment(\.layoutDirection, .rightToLeft)
            .preferredColorScheme(.dark)
            .animation(.easeInOut(duration: 0.25), value: licenseManager.isActivated)
            .onChange(of: scenePhase) { _, newPhase in
                if newPhase == .active {
                    locationManager.handleAppBecameActive()
                }
            }
        }
    }
}
