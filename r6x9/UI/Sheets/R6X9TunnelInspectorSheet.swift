import SwiftUI
import UniformTypeIdentifiers

/// Unified, clean dark-mode Settings & VPN sheet:
/// 1. Bundled Pairing File status (+ optional manual fallback import)
/// 2. r6x9Tunnel VPN toggle, live NEVPNStatus & anti-snapback counters
/// 3. Language selector (العربية / English)
/// 4. Blocked domains & live filter log
public struct R6X9TunnelInspectorSheet: View {
    @EnvironmentObject private var appState: R6X9AppState
    @EnvironmentObject private var loc: R6X9Localization
    @Environment(\.dismiss) private var dismiss

    @State private var newDomainInput: String = ""
    @State private var showManualImporter: Bool = false
    @State private var importFeedback: String?

    public init() {}

    public var body: some View {
        let tunnel = appState.tunnelManager
        let pairing = appState.deviceEngine.pairing

        return NavigationStack {
            ZStack {
                R6X9Theme.background.ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 14) {
                        // 1. Language Switcher Card
                        VStack(alignment: .leading, spacing: 10) {
                            Text(loc.t(.languageSectionTitle))
                                .font(.headline)
                                .foregroundStyle(.white)

                            HStack(spacing: 8) {
                                ForEach(R6X9Language.allCases) { lang in
                                    let selected = loc.language == lang
                                    Button {
                                        loc.select(lang)
                                    } label: {
                                        Text(lang.displayName)
                                            .font(.system(size: 14, weight: .bold, design: .rounded))
                                            .foregroundStyle(.white)
                                            .frame(maxWidth: .infinity)
                                            .padding(.vertical, 10)
                                            .background(
                                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                                    .fill(selected ? R6X9Theme.accent : R6X9Theme.surfaceElevated)
                                            )
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                                    .strokeBorder(
                                                        selected ? R6X9Theme.accentBright : R6X9Theme.border,
                                                        lineWidth: 1
                                                    )
                                            )
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                        .padding(14)
                        .background(R6X9Theme.surface, in: RoundedRectangle(cornerRadius: 16))

                        // 2. Bundled Pairing File Status Card
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Label(loc.t(.pairingStatusLabel), systemImage: "key.fill")
                                    .font(.headline)
                                    .foregroundStyle(.white)
                                Spacer()
                                Text(pairing.isPaired ? loc.t(.paired) : loc.t(.unpaired))
                                    .font(.system(size: 12, weight: .bold, design: .rounded))
                                    .foregroundStyle(pairing.isPaired ? R6X9Theme.statusActive : R6X9Theme.statusWarning)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 4)
                                    .background(
                                        (pairing.isPaired ? R6X9Theme.statusActive : R6X9Theme.statusWarning).opacity(0.16),
                                        in: Capsule()
                                    )
                            }

                            Text(pairing.isPaired ? loc.t(.pairingBundledReady) : loc.t(.pairingMissingHint))
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.75))

                            if pairing.isPaired {
                                HStack {
                                    Text(loc.t(.pairingRecordLabel))
                                        .font(.caption)
                                        .foregroundStyle(.white.opacity(0.6))
                                    Spacer()
                                    Text(pairing.pairingRecordKind)
                                        .font(.system(.caption2, design: .monospaced))
                                        .foregroundStyle(.white.opacity(0.9))
                                        .lineLimit(1)
                                }
                            }

                            if let importFeedback {
                                Text(importFeedback)
                                    .font(.caption2)
                                    .foregroundStyle(R6X9Theme.accentBright)
                            }

                            Button {
                                R6X9DiscordLogger.shared.logButton("Import Pairing Manually", screen: "SettingsSheet")
                                showManualImporter = true
                            } label: {
                                Label(loc.t(.importPairingButton), systemImage: "doc.badge.plus")
                                    .font(.caption.bold())
                                    .foregroundStyle(.white.opacity(0.85))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 9)
                                    .background(R6X9Theme.surfaceElevated, in: RoundedRectangle(cornerRadius: 10))
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(14)
                        .background(R6X9Theme.surface, in: RoundedRectangle(cornerRadius: 16))

                        // 3. r6x9Tunnel VPN Card
                        VStack(alignment: .leading, spacing: 12) {
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(loc.t(.tunnelSectionTitle))
                                        .font(.headline)
                                        .foregroundStyle(.white)
                                    Text("\(loc.t(.tunnelInterfaceLabel)): \(R6X9Constants.tunnelLocalIP)")
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(.white.opacity(0.68))
                                    Text("\(tunnel.rawNEVPNStatusLabel) • \(tunnel.detectedTunnelInterfaceSummary)")
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundStyle(tunnel.connectionState == .connected ? R6X9Theme.statusActive : .white.opacity(0.55))
                                }
                                Spacer()
                                Button {
                                    R6X9DiscordLogger.shared.logButton(
                                        tunnel.isConnectedOrConnecting ? "Disconnect Tunnel" : "Enable Tunnel",
                                        screen: "SettingsSheet"
                                    )
                                    Task { await tunnel.toggleTunnel() }
                                } label: {
                                    Text(tunnel.isConnectedOrConnecting ? loc.t(.tunnelDisconnect) : loc.t(.tunnelEnable))
                                        .font(.caption.bold())
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 8)
                                        .background(
                                            tunnel.isConnectedOrConnecting ? R6X9Theme.statusDanger : R6X9Theme.accent,
                                            in: Capsule()
                                        )
                                }
                                .buttonStyle(.plain)
                            }

                            if let err = tunnel.lastError {
                                Text(err)
                                    .font(.caption)
                                    .foregroundStyle(R6X9Theme.statusWarning)
                            }

                            HStack(spacing: 8) {
                                metricTile(loc.t(.dnsBlocked), "\(tunnel.stats.dnsBlockedCount)", R6X9Theme.accentBright)
                                metricTile(loc.t(.ipBlocked), "\(tunnel.stats.ipBlockedCount)", R6X9Theme.statusDanger)
                                metricTile(loc.t(.dnsForwarded), "\(tunnel.stats.dnsForwardedCount)", R6X9Theme.statusActive)
                                metricTile(loc.t(.cachedIPs), "\(tunnel.stats.resolvedBlockedIPCount)", .cyan)
                            }
                        }
                        .padding(14)
                        .background(R6X9Theme.surface, in: RoundedRectangle(cornerRadius: 16))

                        // 4. Blocked Domains Card
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Text(loc.t(.blockedDomainsTitle))
                                    .font(.headline)
                                    .foregroundStyle(.white)
                                Spacer()
                                Button(loc.t(.resetDefaults)) {
                                    R6X9DiscordLogger.shared.logButton("Reset Default Domains", screen: "SettingsSheet")
                                    tunnel.resetDefaultDomains()
                                }
                                .font(.caption.bold())
                                .foregroundStyle(R6X9Theme.accentBright)
                            }

                            HStack(spacing: 8) {
                                TextField(loc.t(.addDomainPlaceholder), text: $newDomainInput)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                    .textFieldStyle(.roundedBorder)

                                Button(loc.t(.addAction)) {
                                    R6X9DiscordLogger.shared.logButton("Add Blocked Domain", screen: "SettingsSheet", detail: newDomainInput)
                                    tunnel.addBlockedDomain(newDomainInput)
                                    newDomainInput = ""
                                }
                                .font(.caption.bold())
                                .foregroundStyle(.white)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(R6X9Theme.accent, in: RoundedRectangle(cornerRadius: 8))
                            }

                            ForEach(Array(tunnel.blockedDomains.enumerated()), id: \.offset) { idx, domain in
                                HStack {
                                    Image(systemName: "hand.raised.fill")
                                        .font(.caption2)
                                        .foregroundStyle(R6X9Theme.accentBright)
                                    Text(domain)
                                        .font(.system(.caption, design: .monospaced))
                                        .foregroundStyle(.white)
                                    Spacer()
                                    Button(role: .destructive) {
                                        tunnel.removeBlockedDomains(at: IndexSet(integer: idx))
                                    } label: {
                                        Image(systemName: "minus.circle.fill").font(.caption)
                                    }
                                }
                                .padding(.vertical, 3)
                            }
                        }
                        .padding(14)
                        .background(R6X9Theme.surface, in: RoundedRectangle(cornerRadius: 16))

                        // 5. Filter Log Card
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text(loc.t(.filterLogTitle))
                                    .font(.headline)
                                    .foregroundStyle(.white)
                                Spacer()
                                Button(loc.t(.clearLogs)) {
                                    R6X9DiscordLogger.shared.logButton("Clear Tunnel Logs", screen: "SettingsSheet")
                                    tunnel.clearLogs()
                                }
                                .font(.caption.bold())
                                .foregroundStyle(.white.opacity(0.7))
                            }

                            if tunnel.logs.isEmpty {
                                Text(loc.t(.noTunnelLogs))
                                    .font(.caption)
                                    .foregroundStyle(.white.opacity(0.6))
                            } else {
                                ForEach(tunnel.logs.prefix(20)) { entry in
                                    HStack(spacing: 8) {
                                        Text(entry.action)
                                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                                            .foregroundStyle(entry.action.contains("BLOCKED") ? R6X9Theme.statusDanger : R6X9Theme.statusActive)
                                            .frame(width: 82, alignment: .leading)
                                        Text(entry.target)
                                            .font(.system(size: 10, design: .monospaced))
                                            .foregroundStyle(.white.opacity(0.85))
                                            .lineLimit(1)
                                        Spacer()
                                    }
                                    .environment(\.layoutDirection, .leftToRight)
                                }
                            }
                        }
                        .padding(14)
                        .background(R6X9Theme.surface, in: RoundedRectangle(cornerRadius: 16))
                    }
                    .padding(16)
                }
            }
            .navigationTitle(loc.t(.settingsTitle))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(loc.t(.doneAction)) {
                        R6X9DiscordLogger.shared.logButton("Done", screen: "SettingsSheet")
                        dismiss()
                    }
                    .foregroundStyle(R6X9Theme.accentBright)
                }
            }
            .onAppear {
                Task { await tunnel.refreshStatus() }
            }
            .fileImporter(
                isPresented: $showManualImporter,
                allowedContentTypes: [.data, .propertyList, .xml, .item],
                allowsMultipleSelection: false
            ) { result in
                if case .success(let urls) = result, let url = urls.first {
                    do {
                        try pairing.importVerifiedPairingFallback(from: url)
                        importFeedback = loc.t(.pairingBundledReady)
                    } catch {
                        importFeedback = error.localizedDescription
                    }
                }
            }
        }
        .environment(\.layoutDirection, loc.layoutDirection)
    }

    private func metricTile(_ title: String, _ value: String, _ color: Color) -> some View {
        VStack(spacing: 4) {
            Text(value)
                .font(.system(size: 16, weight: .bold, design: .monospaced))
                .foregroundStyle(color)
            Text(title)
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.white.opacity(0.7))
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .background(R6X9Theme.surfaceElevated, in: RoundedRectangle(cornerRadius: 10))
    }
}
