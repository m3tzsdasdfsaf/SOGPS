//
//  R6X9App.swift
//  r6x9
//

import SwiftUI

/// r6x9 entry point:
/// 1. First-launch language picker (Arabic / English)
/// 2. Server-verified Fail-Closed Activation Gate (SSL-pinned + AES-256-GCM + HMAC-SHA256 + Keychain)
/// 3. Main interactive Dark & Minimalist Map interface (Virtual MFi GPS)
///
/// Uses stable `.leftToRight` structural layout across both Arabic & English so floating HUD controls,
/// top status bar, map controls, joystick, and dock geometry never invert or distort on Arabic.
@main
public struct R6X9App: App {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var appState = R6X9AppState()
    @StateObject private var localization = R6X9Localization()
    @StateObject private var activation = R6X9ActivationManager()

    public init() {}

    public var body: some Scene {
        WindowGroup {
            Group {
                if !localization.hasSelectedLanguage {
                    R6X9LanguagePickerView(localization: localization)
                } else if activation.isCheckingLaunchLicense || activation.launchVerificationError != nil {
                    R6X9LaunchVerificationView()
                } else if activation.isAuthorizedForMap {
                    MainMapView()
                } else {
                    R6X9ActivationView()
                }
            }
            .environmentObject(appState)
            .environmentObject(localization)
            .environmentObject(activation)
            .environment(\.layoutDirection, .leftToRight)
            .preferredColorScheme(.dark)
            .tint(R6X9Theme.accentBright)
            .onChange(of: scenePhase) { _, phase in
                if phase == .active {
                    if !activation.enforceLiveSessionIntegrity() && appState.isSimulating {
                        Task { await appState.forceLockoutStop() }
                    }
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: R6X9SecurityVault.authorizationRevokedNotification)) { _ in
                _ = activation.enforceLiveSessionIntegrity()
                Task { await appState.forceLockoutStop() }
            }
            .onOpenURL { url in
                guard activation.isAuthorizedForMap else { return }
                Task { await appState.handleIncomingURL(url) }
            }
        }
    }
}

/// Fail-Closed launch verification screen shown while confirming Keychain token against the server.
/// Never allows bypassing into `MainMapView` if server verification fails or device is offline.
private struct R6X9LaunchVerificationView: View {
    @EnvironmentObject private var activation: R6X9ActivationManager
    @EnvironmentObject private var loc: R6X9Localization

    var body: some View {
        ZStack {
            R6X9Theme.background.ignoresSafeArea()

            RadialGradient(
                colors: [R6X9Theme.accent.opacity(0.28), Color.clear],
                center: .top,
                startRadius: 20,
                endRadius: 360
            )
            .ignoresSafeArea()

            VStack(spacing: 18) {
                if let img = R6X9LanguagePickerView.loadBundledLogo() {
                    Image(uiImage: img)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 84, height: 84)
                        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 20, style: .continuous)
                                .strokeBorder(R6X9Theme.accentBright.opacity(0.7), lineWidth: 1.5)
                        )
                        .shadow(color: R6X9Theme.accent.opacity(0.45), radius: 16)
                }

                if activation.isCheckingLaunchLicense {
                    ProgressView()
                        .tint(R6X9Theme.accentBright)
                        .scaleEffect(1.1)
                    Text(loc.t(.activationVerifying))
                        .font(.system(size: 14.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.88))
                } else {
                    Image(systemName: "wifi.exclamationmark")
                        .font(.system(size: 28, weight: .bold))
                        .foregroundStyle(R6X9Theme.statusWarning)

                    Text(loc.t(.activationNetworkError))
                        .font(.system(size: 13.5, weight: .medium, design: .rounded))
                        .foregroundStyle(.white.opacity(0.88))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 28)

                    VStack(spacing: 10) {
                        Button {
                            R6X9Theme.hapticMedium()
                            activation.retryLaunchVerification()
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "arrow.clockwise")
                                    .font(.system(size: 13.5, weight: .bold))
                                Text(loc.language == .ar ? "إعادة المحاولة" : "Retry Verification")
                                    .font(.system(size: 14, weight: .bold, design: .rounded))
                            }
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 13)
                            .background(R6X9Theme.primaryGradient, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }
                        .buttonStyle(.plain)

                        Button {
                            R6X9Theme.hapticLight()
                            activation.returnToActivationScreen()
                        } label: {
                            Text(loc.t(.activationTitle))
                                .font(.system(size: 13, weight: .semibold, design: .rounded))
                                .foregroundStyle(R6X9Theme.accentBright)
                                .padding(.vertical, 8)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 36)
                    .padding(.top, 6)
                }
            }
        }
        .environment(\.layoutDirection, .leftToRight)
    }
}
