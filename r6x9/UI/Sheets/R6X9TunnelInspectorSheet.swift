//
//  R6X9TunnelInspectorSheet.swift
//  r6x9
//

import SwiftUI
import UIKit

/// Dark Purple Glass Settings sheet:
/// 1. Stability (Micro-Jitter)
/// 2. Language Switcher (العربية / English)
/// 3. Developer / Support + Copy/Share Last 100 Log Lines
public struct R6X9TunnelInspectorSheet: View {
    @EnvironmentObject private var appState: R6X9AppState
    @EnvironmentObject private var loc: R6X9Localization
    @Environment(\.dismiss) private var dismiss

    @State private var showSupportDialog: Bool = false
    @State private var copiedLogsFeedback: Bool = false

    public init() {}

    public var body: some View {
        NavigationStack {
            ZStack {
                R6X9Theme.background.ignoresSafeArea()

                ScrollView(showsIndicators: false) {
                    VStack(spacing: 14) {
                        stabilityCard
                        languageCard
                        supportCard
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
        .environment(\.layoutDirection, .leftToRight)
    }

    private var stabilityCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 9) {
                R6X9SettingsIconBadge(systemName: "shield.checkered", color: R6X9Theme.statusActive)
                Text(loc.t(.stabilitySectionTitle))
                    .font(.system(size: 14.5, weight: .bold, design: .rounded))
                    .foregroundStyle(R6X9Theme.textPrimary)
            }

            Toggle(isOn: $appState.microJitterEnabled) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(loc.t(.microJitterTitle))
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .foregroundStyle(R6X9Theme.textPrimary)
                    Text(loc.t(.microJitterSubtitle))
                        .font(.system(size: 10.5))
                        .foregroundStyle(R6X9Theme.textMuted)
                }
            }
            .tint(R6X9Theme.accentBright)
        }
        .padding(14)
        .r6x9GlassCard(cornerRadius: 18)
    }

    private var languageCard: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 9) {
                R6X9SettingsIconBadge(systemName: "globe", color: R6X9Theme.accentBright)
                Text(loc.t(.languageSectionTitle))
                    .font(.system(size: 14.5, weight: .bold, design: .rounded))
                    .foregroundStyle(R6X9Theme.textPrimary)
            }

            HStack(spacing: 8) {
                ForEach(R6X9Language.allCases) { lang in
                    let selected = loc.language == lang
                    Button {
                        R6X9Theme.hapticSoft()
                        loc.select(lang)
                    } label: {
                        Text(lang.displayName)
                            .font(.system(size: 13.5, weight: .bold, design: .rounded))
                            .foregroundStyle(selected ? R6X9Theme.textPrimary : R6X9Theme.textSecondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(selected ? AnyShapeStyle(R6X9Theme.primaryGradient) : AnyShapeStyle(R6X9Theme.surfaceElevated.opacity(0.75)))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .strokeBorder(R6X9Theme.glassBorderGradient, lineWidth: 0.5)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(14)
        .r6x9GlassCard(cornerRadius: 18)
    }

    private var supportCard: some View {
        VStack(spacing: 11) {
            Button {
                R6X9Theme.hapticLight()
                showSupportDialog = true
            } label: {
                HStack(spacing: 11) {
                    R6X9SettingsIconBadge(systemName: "person.badge.shield.checkmark.fill", color: R6X9Theme.accentBright)
                    Text(loc.t(.developerSupportButton))
                        .font(.system(size: 14, weight: .bold, design: .rounded))
                        .foregroundStyle(R6X9Theme.textPrimary)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(R6X9Theme.textMuted)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Divider().background(R6X9Theme.accentBright.opacity(0.18))

            // Copy / Share last 100 log lines
            HStack(spacing: 8) {
                Button {
                    UIPasteboard.general.string = R6X9DiscordLogger.shared.lastLogLines(limit: 100)
                    R6X9Theme.hapticSuccess()
                    appState.showToast(icon: "doc.on.doc.fill", message: loc.t(.logsCopiedToast))
                    withAnimation(.easeInOut(duration: 0.2)) {
                        copiedLogsFeedback = true
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                        withAnimation { copiedLogsFeedback = false }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: copiedLogsFeedback ? "checkmark.circle.fill" : "doc.on.clipboard.fill")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(copiedLogsFeedback ? R6X9Theme.statusActive : R6X9Theme.accentBright)
                        Text(copiedLogsFeedback ? loc.t(.copiedBadge) : loc.t(.copyLogsButton))
                            .font(.system(size: 11.5, weight: .bold, design: .rounded))
                            .foregroundStyle(R6X9Theme.textPrimary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.82)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .padding(.horizontal, 10)
                    .background(R6X9Theme.surfaceElevated.opacity(0.8), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(R6X9Theme.glassBorderGradient, lineWidth: 0.5))
                }
                .buttonStyle(.plain)

                ShareLink(item: R6X9DiscordLogger.shared.lastLogLines(limit: 100)) {
                    HStack(spacing: 5) {
                        Image(systemName: "square.and.arrow.up")
                            .font(.system(size: 12, weight: .bold))
                        Text(loc.t(.shareLogsButton))
                            .font(.system(size: 11.5, weight: .bold, design: .rounded))
                            .lineLimit(1)
                    }
                    .foregroundStyle(R6X9Theme.textPrimary)
                    .padding(.vertical, 10)
                    .padding(.horizontal, 12)
                    .background(R6X9Theme.primaryGradient, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
            }
        }
        .padding(14)
        .r6x9GlassCard(cornerRadius: 18)
    }

    private func openWhatsAppSupport() {
        if let url = URL(string: R6X9SecurityVault.whatsappSupportURL) {
            UIApplication.shared.open(url)
        }
    }
}
