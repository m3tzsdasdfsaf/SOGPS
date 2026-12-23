//
//  R6X9TopStatusBar.swift
//  r6x9
//

import SwiftUI
import UIKit

/// Dark & Minimalist top bar: r6x9 logo + live engine badge (MFi GPS or Pairing),
/// one-tap VPN Anti-Snapback shield pill, quick language toggle, and Settings trigger.
public struct R6X9TopStatusBar: View {
    @EnvironmentObject private var appState: R6X9AppState
    @EnvironmentObject private var loc: R6X9Localization
    @Binding public var showSettingsSheet: Bool
    @Binding public var showPairingSetupSheet: Bool

    public init(
        showSettingsSheet: Binding<Bool>,
        showPairingSetupSheet: Binding<Bool> = .constant(false)
    ) {
        self._showSettingsSheet = showSettingsSheet
        self._showPairingSetupSheet = showPairingSetupSheet
    }

    private var statusColor: Color {
        if appState.isUsingAccessoryEngine {
            if appState.isSimulating && appState.accessoryManager.isAdoptedByLocationd {
                return R6X9Theme.statusActive
            }
            return appState.accessoryManager.isMFiReady ? R6X9Theme.statusActive : R6X9Theme.statusWarning
        } else {
            return appState.deviceEngine.pairing.isPaired ? R6X9Theme.statusActive : R6X9Theme.statusWarning
        }
    }

    private var statusLabel: String {
        if appState.isUsingAccessoryEngine {
            if appState.isSimulating {
                return appState.accessoryManager.isAdoptedByLocationd
                    ? loc.t(.accessoryLockedBadge)
                    : loc.t(.accessoryPendingBadge)
            }
            return appState.accessoryManager.isMFiReady ? loc.t(.mfiBadgeReady) : loc.t(.mfiBadgeMissing)
        } else {
            return appState.deviceEngine.pairing.isPaired ? loc.t(.paired) : loc.t(.unpaired)
        }
    }

    public var body: some View {
        HStack(spacing: 8) {
            // Brand Logo + Engine/MFi Status
            Button {
                R6X9Theme.hapticLight()
                if appState.isUsingAccessoryEngine {
                    showSettingsSheet = true
                } else {
                    showPairingSetupSheet = true
                }
            } label: {
                HStack(spacing: 8) {
                    brandBadge

                    VStack(alignment: .leading, spacing: 1.5) {
                        Text("r6x9")
                            .font(.system(size: 15, weight: .heavy, design: .rounded))
                            .foregroundStyle(.white)

                        HStack(spacing: 4) {
                            R6X9PulsingDot(
                                color: statusColor,
                                isPulsing: appState.isSimulating,
                                size: 5.5
                            )
                            Text(statusLabel)
                                .font(.system(size: 10, weight: .bold, design: .rounded))
                                .foregroundStyle(statusColor)
                                .lineLimit(1)
                        }
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Spacer(minLength: 4)

            // One-tap VPN / Anti-Snapback Shield Pill
            Button {
                R6X9Theme.hapticLight()
                Task { await appState.tunnelManager.toggleTunnel() }
            } label: {
                HStack(spacing: 4.5) {
                    Image(systemName: vpnIcon)
                        .font(.system(size: 10.5, weight: .bold))
                    Text(vpnStatusText)
                        .font(.system(size: 10.5, weight: .bold, design: .rounded))
                        .lineLimit(1)
                }
                .foregroundStyle(vpnTextColor)
                .padding(.horizontal, 10)
                .padding(.vertical, 6.5)
                .background(vpnBackgroundColor, in: Capsule())
                .overlay(Capsule().strokeBorder(vpnBorderColor, lineWidth: 0.9))
            }
            .buttonStyle(.plain)

            // Language Switcher
            Button {
                R6X9Theme.hapticLight()
                loc.toggleLanguage()
            } label: {
                Text(loc.t(.languageToggle))
                    .font(.system(size: 10.5, weight: .bold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.9))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6.5)
                    .background(R6X9Theme.surfaceElevated.opacity(0.9), in: Capsule())
                    .overlay(Capsule().strokeBorder(R6X9Theme.border, lineWidth: 0.85))
            }
            .buttonStyle(.plain)

            // Settings Button
            Button {
                R6X9Theme.hapticLight()
                showSettingsSheet = true
            } label: {
                Image(systemName: "gearshape.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.92))
                    .frame(width: 32, height: 32)
                    .background(R6X9Theme.surfaceElevated.opacity(0.9), in: Circle())
                    .overlay(Circle().strokeBorder(R6X9Theme.border, lineWidth: 0.85))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(loc.t(.settingsTitle))
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
        .r6x9GlassCard(cornerRadius: 20, highlightAccent: appState.isSimulating)
        .contentShape(Rectangle())
        .onTapGesture {}
    }

    @ViewBuilder
    private var brandBadge: some View {
        if let img = R6X9LanguagePickerView.loadBundledLogo() {
            Image(uiImage: img)
                .resizable()
                .scaledToFill()
                .frame(width: 32, height: 32)
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(
                            appState.isSimulating ? R6X9Theme.statusActive : R6X9Theme.accentBright.opacity(0.65),
                            lineWidth: 1.2
                        )
                )
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(R6X9Theme.primaryGradient)
                    .frame(width: 32, height: 32)
                Image(systemName: "location.north.fill")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.white)
            }
        }
    }

    private var vpnIcon: String {
        switch appState.tunnelManager.connectionState {
        case .connected: return "checkmark.shield.fill"
        case .connecting, .disconnecting: return "hourglass"
        case .disconnected, .invalid: return "shield"
        }
    }

    private var vpnStatusText: String {
        switch appState.tunnelManager.connectionState {
        case .connected: return loc.t(.vpnOn)
        case .connecting, .disconnecting: return loc.t(.vpnStarting)
        case .disconnected, .invalid: return loc.t(.vpnOff)
        }
    }

    private var vpnTextColor: Color {
        switch appState.tunnelManager.connectionState {
        case .connected: return R6X9Theme.statusActive
        case .connecting, .disconnecting: return R6X9Theme.statusWarning
        case .disconnected, .invalid: return .white.opacity(0.82)
        }
    }

    private var vpnBackgroundColor: Color {
        switch appState.tunnelManager.connectionState {
        case .connected: return R6X9Theme.statusActive.opacity(0.16)
        case .connecting, .disconnecting: return R6X9Theme.statusWarning.opacity(0.16)
        case .disconnected, .invalid: return R6X9Theme.surfaceElevated.opacity(0.9)
        }
    }

    private var vpnBorderColor: Color {
        switch appState.tunnelManager.connectionState {
        case .connected: return R6X9Theme.statusActive.opacity(0.5)
        case .connecting, .disconnecting: return R6X9Theme.statusWarning.opacity(0.45)
        case .disconnected, .invalid: return R6X9Theme.border
        }
    }
}
