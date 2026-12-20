import SwiftUI

/// r6x9 entry point.
/// On first launch, shows a clean Arabic / English language chooser, then opens
/// directly into the simplified interactive MapKit interface with zero login,
/// authentication, or license key gates.
@main
public struct R6X9App: App {
    @StateObject private var appState = R6X9AppState()
    @StateObject private var localization = R6X9Localization()

    public init() {}

    public var body: some Scene {
        WindowGroup {
            Group {
                if localization.hasSelectedLanguage {
                    MainMapView()
                } else {
                    R6X9LanguagePickerView(localization: localization)
                }
            }
            .environmentObject(appState)
            .environmentObject(localization)
            .environment(\.layoutDirection, localization.layoutDirection)
            .preferredColorScheme(.dark)
            .tint(R6X9Theme.accentBright)
        }
    }
}
