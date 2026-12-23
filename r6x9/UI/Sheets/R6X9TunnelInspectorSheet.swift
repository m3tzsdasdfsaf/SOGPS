//
//  R6X9TunnelInspectorSheet.swift
//  r6x9
//

import SwiftUI
import UIKit

/// Dark & Minimalist Settings sheet:
/// 1. GPS Injection Engine Switcher (Virtual MFi Accessory iAP2 vs On-Device Pairing RSD/DVT)
/// 2. Stability & Anti-Snapback (Stepped Long-Distance Transition, Micro-Jitter, Location Services)
/// 3. Embedded Bluetooth & iBeacon Controls
/// 4. Language Switcher (العربية / English)
/// 5. Developer / Support
public struct R6X9TunnelInspectorSheet: View {
    @EnvironmentObject private var appState: R6X9AppState
    @EnvironmentObject private var loc: R6X9Localization
    @Environment(\.dismiss) private var dismiss

    public var onOpenPairingSetup: (() -> Void)?

    @State private var showSupportDialog: Bool = false
    @State private var showBluetoothSheet: Bool = false

    public init(onOpenPairingSetup: (() -> Void)? = nil) {
        self.onOpenPairingSetup = onOpenPairingSetup
    }

    public var body: some View {
        NavigationStack {
            ZStack {
                R6X9Theme.background.ignoresSafeArea()

                ScrollView(showsIndicators: false) {
                    VStack(spacing: 14) {
                        // 1. GPS Injection Engine Card
                        engineSelectorCard

                        // 2. Stability & Anti-Snapback Card
                        stabilityCard

                        // 3. Bluetooth & iBeacon Row
                        bluetoothRowCard

                        // 4. Language Card
                        languageCard

                        // 5. Developer / Support Row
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
            .sheet(isPresented: $showBluetoothSheet) {
                R6X9BluetoothSheet()
                    .environmentObject(appState)
                    .environmentObject(loc)
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            }
        }
        .environment(\.layoutDirection, loc.layoutDirection)
    }

    // MARK: - 1. Engine Selector Card

    private var engineSelectorCard: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 9) {
                R6X9SettingsIconBadge(systemName: "antenna.radiowaves.left.and.right", color: R6X9Theme.statusActive)
                Text(loc.t(.engineSectionTitle))
                    .font(.system(size: 15, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                Spacer()
                Text(appState.accessoryManager.isMFiReady ? loc.t(.mfiBadgeReady) : loc.t(.mfiBadgeMissing))
                    .font(.system(size: 10, weight: .bold, design: .rounded))
                    .foregroundStyle(appState.accessoryManager.isMFiReady ? R6X9Theme.statusActive : R6X9Theme.statusWarning)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3.5)
                    .background(
                        (appState.accessoryManager.isMFiReady ? R6X9Theme.statusActive : R6X9Theme.statusWarning).opacity(0.15),
                        in: Capsule()
                    )
            }

            engineOptionRow(
                engine: .virtualAccessory,
                title: loc.t(.engineAccessoryTitle),
                subtitle: loc.t(.engineAccessorySubtitle),
                accent: R6X9Theme.statusActive
            )

            engineOptionRow(
                engine: .onDevicePairing,
                title: loc.t(.enginePairingTitle),
                subtitle: loc.t(.enginePairingSubtitle),
                accent: R6X9Theme.accentBright
            )

            if let onOpenPairingSetup {
                Button {
                    R6X9Theme.hapticLight()
                    onOpenPairingSetup()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "key.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(R6X9Theme.accentBright)
                        Text(loc.t(.openPairingSetup))
                            .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                            .foregroundStyle(.white.opacity(0.88))
                        Spacer()
                        Text(appState.deviceEngine.pairing.isPaired ? loc.t(.paired) : loc.t(.unpaired))
                            .font(.system(size: 10.5, weight: .bold))
                            .foregroundStyle(appState.deviceEngine.pairing.isPaired ? R6X9Theme.statusActive : R6X9Theme.statusWarning)
                        Image(systemName: loc.language == .ar ? "chevron.left" : "chevron.right")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.white.opacity(0.45))
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 9)
                    .background(R6X9Theme.surfaceElevated.opacity(0.7), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .background(R6X9Theme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(R6X9Theme.border, lineWidth: 0.9))
    }

    private func engineOptionRow(engine: R6X9EngineType, title: String, subtitle: String, accent: Color) -> some View {
        let selected = appState.selectedEngine == engine
        return Button {
            R6X9Theme.hapticLight()
            Task { await appState.switchEngine(to: engine) }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(selected ? accent : .white.opacity(0.35))

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 13.5, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.6))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
            }
            .padding(11)
            .background(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(selected ? accent.opacity(0.12) : R6X9Theme.surfaceElevated.opacity(0.65))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .strokeBorder(selected ? accent.opacity(0.6) : R6X9Theme.borderSubtle, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - 2. Stability & Anti-Snapback Card

    private var stabilityCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 9) {
                R6X9SettingsIconBadge(systemName: "shield.checkered", color: R6X9Theme.statusInfo)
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

            Button {
                R6X9Theme.hapticLight()
                appState.openLocationServicesSettings()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.clockwise.circle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(R6X9Theme.statusWarning)
                    Text(loc.t(.refreshLocationButton))
                        .font(.system(size: 12.5, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                    Spacer()
                    Image(systemName: "arrow.up.forward.app")
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.45))
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 9.5)
                .background(R6X9Theme.surfaceElevated.opacity(0.75), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            }
            .buttonStyle(.plain)
        }
        .padding(14)
        .background(R6X9Theme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(R6X9Theme.border, lineWidth: 0.9))
    }

    // MARK: - 3. Bluetooth Row

    private var bluetoothRowCard: some View {
        Button {
            R6X9Theme.hapticLight()
            showBluetoothSheet = true
        } label: {
            HStack(spacing: 11) {
                R6X9SettingsIconBadge(
                    systemName: "wave.3.right",
                    color: appState.bluetoothManager.isSpoofEnabled ? R6X9Theme.statusActive : R6X9Theme.accentBright
                )
                VStack(alignment: .leading, spacing: 2) {
                    Text(loc.t(.bluetoothTitle))
                        .font(.system(size: 14.5, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                    Text(loc.t(.bluetoothSettingsRowSubtitle))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.white.opacity(0.58))
                        .lineLimit(2)
                }
                Spacer()
                Text(appState.bluetoothManager.isSpoofEnabled ? loc.t(.bluetoothActiveBadge) : loc.t(.vpnOff))
                    .font(.system(size: 10, weight: .bold, design: .rounded))
                    .foregroundStyle(appState.bluetoothManager.isSpoofEnabled ? R6X9Theme.statusActive : .white.opacity(0.65))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(
                        appState.bluetoothManager.isSpoofEnabled ? R6X9Theme.statusActive.opacity(0.16) : R6X9Theme.surfaceElevated,
                        in: Capsule()
                    )
                Image(systemName: loc.language == .ar ? "chevron.left" : "chevron.right")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.white.opacity(0.45))
            }
            .padding(14)
            .background(R6X9Theme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(R6X9Theme.border, lineWidth: 0.9))
        }
        .buttonStyle(.plain)
    }

    // MARK: - 4. Language Card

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
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(R6X9Theme.border, lineWidth: 0.9))
    }

    // MARK: - 5. Developer / Support Row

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
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(R6X9Theme.border, lineWidth: 0.9))
        }
        .buttonStyle(.plain)
    }

    private func openWhatsAppSupport() {
        if let url = URL(string: R6X9SecurityVault.whatsappSupportURL) {
            UIApplication.shared.open(url)
        }
    }
}
