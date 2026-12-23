//
//  R6X9TopStatusBar.swift
//  r6x9
//

import SwiftUI
import UIKit

/// Ultra-clean Dark & Minimalist top bar:
/// Brand logo + live MFi GPS lock indicator on the leading edge,
/// language switch + Settings gear on the trailing edge (no VPN or engine clutter).
public struct R6X9TopStatusBar: View {
    @EnvironmentObject private var appState: R6X9AppState
    @EnvironmentObject private var loc: R6X9Localization
    @Binding public var showSettingsSheet: Bool

    public init(showSettingsSheet: Binding<Bool>) {
        self._showSettingsSheet = showSettingsSheet
    }

    private var statusColor: Color {
        if appState.isSimulating {
            if appState.accessoryManager.stepTransitionProgress != nil {
                return R6X9Theme.statusInfo
            }
            return appState.accessoryManager.isAdoptedByLocationd ? R6X9Theme.statusActive : R6X9Theme.statusInfo
        }
        return appState.accessoryManager.isMFiReady ? R6X9Theme.statusActive : R6X9Theme.statusWarning
    }

    private var statusLabel: String {
        if appState.isSimulating {
            if let step = appState.accessoryManager.stepTransitionProgress, step.isActive {
                return "\(loc.t(.steppingStatusBadge)) \(step.currentStep)/\(step.totalSteps)"
            }
            return appState.accessoryManager.isAdoptedByLocationd
                ? loc.t(.accessoryLockedBadge)
                : loc.t(.accessoryPendingBadge)
        }
        return appState.accessoryManager.isMFiReady ? loc.t(.mfiBadgeReady) : loc.t(.mfiBadgeMissing)
    }

    public var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 9) {
                brandBadge

                VStack(alignment: .leading, spacing: 1.5) {
                    Text("r6x9")
                        .font(.system(size: 15.5, weight: .heavy, design: .rounded))
                        .foregroundStyle(.white)

                    HStack(spacing: 4) {
                        R6X9PulsingDot(
                            color: statusColor,
                            isPulsing: appState.isSimulating,
                            size: 5.5
                        )
                        Text(statusLabel)
                            .font(.system(size: 10.5, weight: .bold, design: .rounded))
                            .foregroundStyle(statusColor)
                            .lineLimit(1)
                    }
                }
            }

            Spacer(minLength: 4)

            Button {
                R6X9Theme.hapticLight()
                loc.toggleLanguage()
            } label: {
                Text(loc.t(.languageToggle))
                    .font(.system(size: 11, weight: .bold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.92))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6.5)
                    .background(R6X9Theme.surfaceElevated.opacity(0.9), in: Capsule())
                    .overlay(Capsule().strokeBorder(R6X9Theme.border, lineWidth: 0.75))
            }
            .buttonStyle(.plain)

            Button {
                R6X9Theme.hapticLight()
                showSettingsSheet = true
            } label: {
                Image(systemName: "gearshape.fill")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.92))
                    .frame(width: 33, height: 33)
                    .background(R6X9Theme.surfaceElevated.opacity(0.9), in: Circle())
                    .overlay(Circle().strokeBorder(R6X9Theme.border, lineWidth: 0.75))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(loc.t(.settingsTitle))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8.5)
        .r6x9GlassCard(cornerRadius: 20, highlightAccent: appState.isSimulating)
        .environment(\.layoutDirection, .leftToRight)
        .contentShape(Rectangle())
        .onTapGesture {}
    }

    @ViewBuilder
    private var brandBadge: some View {
        if let img = R6X9LanguagePickerView.loadBundledLogo() {
            Image(uiImage: img)
                .resizable()
                .scaledToFill()
                .frame(width: 33, height: 33)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(
                            appState.isSimulating ? R6X9Theme.statusActive : R6X9Theme.accentBright.opacity(0.6),
                            lineWidth: 1.15
                        )
                )
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(R6X9Theme.primaryGradient)
                    .frame(width: 33, height: 33)
                Image(systemName: "location.north.fill")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.white)
            }
        }
    }
}
