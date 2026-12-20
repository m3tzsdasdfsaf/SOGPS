import SwiftUI

/// r6x9 entry point.
/// Launches directly into the interactive MapKit interface with zero login,
/// authentication, or license key gates.
@main
public struct R6X9App: App {
    @StateObject private var appState = R6X9AppState()

    public init() {}

    public var body: some Scene {
        WindowGroup {
            MainMapView()
                .environmentObject(appState)
                .preferredColorScheme(.dark)
                .tint(R6X9Theme.accentBright)
        }
    }
}
