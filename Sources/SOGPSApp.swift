import SwiftUI

@main
struct SOGPSApp: App {
    @StateObject private var manager = LocationBridgeManager()

    var body: some Scene {
        WindowGroup {
            Group {
                if manager.isLicenseAuthenticated {
                    ContentView(manager: manager)
                } else {
                    LicenseLoginView(manager: manager)
                }
            }
            .environment(\.layoutDirection, .rightToLeft)
            .preferredColorScheme(.dark)
            .animation(.easeInOut(duration: 0.25), value: manager.isLicenseAuthenticated)
        }
    }
}
