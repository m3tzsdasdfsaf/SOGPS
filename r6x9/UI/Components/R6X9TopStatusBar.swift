//
//  R6X9TopStatusBar.swift
//  r6x9
//

import SwiftUI
import UIKit

/// Dark Purple Glass top status bar with strict 3-state lock colors:
/// - Green ("خارجي مثبت GPS"): ONLY when `isProducedByAccessory && Δ < 100m`
/// - Purple/Yellow ("جاري الانتقال..."): during 7-step transition
/// - Orange/Red ("بانتظار تثبيت النظام"): otherwise while active
/// Includes one-tap Reset, Zen Mode toggle, language switch, and Settings.
public struct R6X9TopStatusBar: View {
    @EnvironmentObject private var appState: R6X9AppState
    @EnvironmentObject private var loc: R6X9Localization
    @Binding public var showSettingsSheet: Bool
    @Binding public var isZenMode: Bool
    public let onResetToReal: () -> Void

    public init(
        showSettingsSheet: Binding<Bool>,
        isZenMode: Binding<Bool>,
        onResetToReal: @escaping () -> Void
    ) {
        self._showSettingsSheet = showSettingsSheet
        self._isZenMode = isZenMode
        self.onResetToReal = onResetToReal
    }

    private var statusColor: Color {
        if appState.isSimulating {
            if appState.accessoryManager.isVerifiedLocked {
                return R6X9Theme.statusActive // Green ONLY when isProducedByAccessory && Δ < 100m
            }
            if appState.accessoryManager.isTransitioning {
                return R6X9Theme.statusTransitionYellow // Purple/Yellow during 7-step transition
            }
            return R6X9Theme.statusWarning // Orange/Red while waiting for system lock
        }
        return appState.accessoryManager.isMFiReady ? R6X9Theme.accentBright : R6X9Theme.statusDanger
    }

    private var statusLabel: String {
        if appState.isSimulating {
            if appState.accessoryManager.isVerifiedLocked {
                return loc.t(.statusVerifiedLocked)
            }
            if appState.accessoryManager.isTransitioning {
                return loc.t(.statusTransitioning)
            }
            return loc.t(.statusWaitingSystemLock)
        }
        return appState.accessoryManager.isMFiReady ? loc.t(.mfiBadgeReady) : loc.t(.mfiBadgeMissing)
    }

    public var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 8.5) {
                brandBadge

                VStack(alignment: .leading, spacing: 1.5) {
                    Text("r6x9")
                        .font(.system(size: 14.5, weight: .heavy, design: .rounded))
                        .foregroundStyle(R6X9Theme.textPrimary)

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
                            .minimumScaleFactor(0.8)
                    }
                }
            }

            Spacer(minLength: 4)

            if appState.isSimulating || appState.tunnelManager.connectionState == .connected {
                Button {
                    R6X9Theme.hapticMedium()
                    onResetToReal()
                } label: {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.system(size: 12.5, weight: .bold))
                        .foregroundStyle(R6X9Theme.statusDanger)
                        .frame(width: 31, height: 31)
                        .background(R6X9Theme.statusDanger.opacity(0.14), in: Circle())
                        .overlay(
                            Circle().strokeBorder(R6X9Theme.statusDanger.opacity(0.45), lineWidth: 0.5)
                        )
                }
                .buttonStyle(.plain)
                .accessibilityLabel(loc.t(.resetToRealButton))
            }

            Button {
                R6X9Theme.hapticSoft()
                withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                    isZenMode.toggle()
                }
            } label: {
                Image(systemName: isZenMode ? "eye.slash.fill" : "eye.fill")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(R6X9Theme.textSecondary)
                    .frame(width: 31, height: 31)
                    .background(R6X9Theme.surfaceElevated.opacity(0.85), in: Circle())
                    .overlay(Circle().strokeBorder(R6X9Theme.glassBorderGradient, lineWidth: 0.5))
            }
            .buttonStyle(.plain)

            Button {
                R6X9Theme.hapticSoft()
                loc.toggleLanguage()
            } label: {
                Text(loc.t(.languageToggle))
                    .font(.system(size: 10.5, weight: .bold, design: .rounded))
                    .foregroundStyle(R6X9Theme.textPrimary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background(R6X9Theme.surfaceElevated.opacity(0.85), in: Capsule())
                    .overlay(Capsule().strokeBorder(R6X9Theme.glassBorderGradient, lineWidth: 0.5))
            }
            .buttonStyle(.plain)

            Button {
                R6X9Theme.hapticLight()
                showSettingsSheet = true
            } label: {
                Image(systemName: "gearshape.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(R6X9Theme.textPrimary)
                    .frame(width: 31, height: 31)
                    .background(R6X9Theme.surfaceElevated.opacity(0.85), in: Circle())
                    .overlay(Circle().strokeBorder(R6X9Theme.glassBorderGradient, lineWidth: 0.5))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(loc.t(.settingsTitle))
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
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
                .frame(width: 32, height: 32)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(
                            appState.accessoryManager.isVerifiedLocked ? R6X9Theme.statusActive : R6X9Theme.accentBright.opacity(0.7),
                            lineWidth: 1.0
                        )
                )
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(R6X9Theme.primaryGradient)
                    .frame(width: 32, height: 32)
                Image(systemName: "location.north.fill")
                    .font(.system(size: 13.5, weight: .bold))
                    .foregroundStyle(R6X9Theme.textPrimary)
            }
        }
    }
}
