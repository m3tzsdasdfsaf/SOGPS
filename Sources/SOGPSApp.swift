import SwiftUI

@main
struct SOGPSApp: App {
    @StateObject private var manager = LocationBridgeManager()

    var body: some Scene {
        WindowGroup {
            Group {
                if manager.hasEnteredMap {
                    ContentView(manager: manager)
                } else {
                    ServerSetupView(manager: manager)
                }
            }
            .environment(\.layoutDirection, .rightToLeft)
            .preferredColorScheme(.dark)
            .animation(.easeInOut(duration: 0.25), value: manager.hasEnteredMap)
        }
    }
}
