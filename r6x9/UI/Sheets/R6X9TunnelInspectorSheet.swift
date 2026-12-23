//
//  R6X9TunnelInspectorSheet.swift
//  r6x9
//

import SwiftUI
import UIKit

/// Ultra-clean Dark & Minimalist Settings sheet:
/// 1. Stability & Anti-Snapback (Stepped Long-Distance Transition + Micro-Jitter)
/// 2. Language Switcher (العربية / English)
/// 3. Developer / Support
///
/// No engine switcher, no manual VPN toggle, no manual Location Services prompt, and no Bluetooth UI.
public struct R6X9TunnelInspectorSheet: View {
    @EnvironmentObject private var appState: R6X9AppState
    @EnvironmentObject private var loc: R6X9Localization
    @Environment(\.dismiss) private var dismiss

    @State private var showSupportDialog: Bool = false

    public init() {}

    public var body: some View {
        NavigationStack {
            ZStack {
                R6X9Theme.background.ignoresSafeArea()

                ScrollView(showsIndicators: false) {
                    VStack(spacing: 14) {
                        stabilityCard
                        languageCard
                        supportRowCard
                    }
                    .padding(16)
                }
            }
            .navigationTitle(loc.t(.settingsTitle))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(loc.t(.doneAction)) { dismiss() }
                        .foregroundStyle(R6X9Theme.accentBright)
                }
            }
            .alert(loc.t(.developerSupportTitle), isPresented: $showSupportDialog) {
                Button(loc.t(.goToSupportButton)) { openWhatsAppSupport() }
                Button(loc.t(.cancelAction), role: .cancel) {}
            } message: {
                Text("\(loc.t(.developerCreditLine))\n\(loc.t(.developerPhoneLabel)): 0581680248")
            }
        }
        .environment(\.layoutDirection, loc.layoutDirection)
    }

    private var stabilityCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 9) {
                R6X9SettingsIconBadge(systemName: "shield.checkered", color: R6X9Theme.statusActive)
                Text(loc.t(.stabilitySectionTitle))
                    .font(.system(size: 15, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
            }

            Toggle(isOn: $appState.steppedTransitionEnabled) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(loc.t(.steppedTransitionTitle))
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white)
                    Text(loc.t(.steppedTransitionSubtitle))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.white.opacity(0.58))
                }
            }
            .tint(R6X9Theme.accentBright)

            if appState.steppedTransitionEnabled {
                HStack(spacing: 8) {
                    Text(loc.t(.stepDistanceLabel))
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.7))
                    Spacer()
                    ForEach([5.0, 10.0, 15.0], id: \.self) { km in
                        let selected = Int(appState.stepDistanceKm.rounded()) == Int(km)
                        Button {
                            R6X9Theme.hapticLight()
                            appState.stepDistanceKm = km
                        } label: {
                            Text("\(Int(km)) km")
                                .font(.system(size: 11, weight: .bold, design: .monospaced))
                                .foregroundStyle(selected ? .white : .white.opacity(0.65))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(selected ? R6X9Theme.accent : R6X9Theme.surfaceElevated, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Divider().background(Color.white.opacity(0.08))

            Toggle(isOn: $appState.microJitterEnabled) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(loc.t(.microJitterTitle))
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white)
                    Text(loc.t(.microJitterSubtitle))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.white.opacity(0.58))
                }
            }
            .tint(R6X9Theme.accentBright)
        }
        .padding(14)
        .background(R6X9Theme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(R6X9Theme.border, lineWidth: 0.85))
    }

    private var languageCard: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 9) {
                R6X9SettingsIconBadge(systemName: "globe", color: R6X9Theme.accentBright)
                Text(loc.t(.languageSectionTitle))
                    .font(.system(size: 15, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
            }

            HStack(spacing: 8) {
                ForEach(R6X9Language.allCases) { lang in
                    let selected = loc.language == lang
                    Button {
                        R6X9Theme.hapticLight()
                        loc.select(lang)
                    } label: {
                        Text(lang.displayName)
                            .font(.system(size: 14, weight: .bold, design: .rounded))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10.5)
                            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(selected ? R6X9Theme.accent : R6X9Theme.surfaceElevated))
                            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(selected ? R6X9Theme.accentBright : R6X9Theme.borderSubtle, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(14)
        .background(R6X9Theme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(R6X9Theme.border, lineWidth: 0.85))
    }

    private var supportRowCard: some View {
        Button {
            R6X9Theme.hapticLight()
            showSupportDialog = true
        } label: {
            HStack(spacing: 11) {
                R6X9SettingsIconBadge(systemName: "person.badge.shield.checkmark.fill", color: R6X9Theme.accentBright)
                Text(loc.t(.developerSupportButton))
                    .font(.system(size: 14.5, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                Spacer()
                Image(systemName: loc.language == .ar ? "chevron.left" : "chevron.right")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.white.opacity(0.45))
            }
            .padding(14)
            .background(R6X9Theme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(R6X9Theme.border, lineWidth: 0.85))
        }
        .buttonStyle(.plain)
    }

    private func openWhatsAppSupport() {
        if let url = URL(string: R6X9SecurityVault.whatsappSupportURL) {
            UIApplication.shared.open(url)
        }
    }
}
