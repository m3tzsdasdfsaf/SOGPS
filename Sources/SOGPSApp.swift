import SwiftUI

@main
struct SOGPSApp: App {
    @StateObject private var manager = LocationBridgeManager()

    var body: some Scene {
        WindowGroup {
            Group {
                if !manager.isLicenseAuthenticated {
                    LicenseLoginView(manager: manager)
                } else if !manager.hasCompletedServerSetup {
                    ServerSetupView(manager: manager)
                } else {
                    ContentView(manager: manager)
                }
            }
            .environment(\.layoutDirection, .rightToLeft)
            .preferredColorScheme(.dark)
            .animation(.easeInOut(duration: 0.25), value: manager.isLicenseAuthenticated)
            .animation(.easeInOut(duration: 0.25), value: manager.hasCompletedServerSetup)
        }
    }
}
