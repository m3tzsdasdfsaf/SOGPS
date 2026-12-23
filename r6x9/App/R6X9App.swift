//
//  R6X9App.swift
//  r6x9
//

import SwiftUI

/// r6x9 entry point:
/// 1. First-launch language picker (Arabic RTL / English LTR)
/// 2. Server-verified Activation Code Gate (SSL-pinned + HMAC-SHA256)
/// 3. Main interactive Dark & Minimalist Map interface (Virtual MFi GPS)
@main
public struct R6X9App: App {
    @StateObject private var appState = R6X9AppState()
    @StateObject private var localization = R6X9Localization()
    @StateObject private var activation = R6X9ActivationManager()

    public init() {}

    public var body: some Scene {
        WindowGroup {
            Group {
                if !localization.hasSelectedLanguage {
                    R6X9LanguagePickerView(localization: localization)
                } else if !activation.isActivated {
                    R6X9ActivationView()
                } else {
                    MainMapView()
                }
            }
            .environmentObject(appState)
            .environmentObject(localization)
            .environmentObject(activation)
            .environment(\.layoutDirection, localization.layoutDirection)
            .preferredColorScheme(.dark)
            .tint(R6X9Theme.accentBright)
        }
    }
}
