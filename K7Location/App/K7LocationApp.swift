import SwiftUI

/// K7Location entry point.
/// Launches directly into the interactive MapKit interface with zero login,
/// authentication, or license key gates.
@main
public struct K7LocationApp: App {
    @StateObject private var appState = K7AppState()

    public init() {}

    public var body: some Scene {
        WindowGroup {
            MainMapView()
                .environmentObject(appState)
                .preferredColorScheme(.dark)
                .tint(K7Theme.accentBright)
        }
    }
}
