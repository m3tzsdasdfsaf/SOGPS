import SwiftUI

public struct R6X9TunnelInspectorSheet: View {
    @EnvironmentObject private var appState: R6X9AppState
    @Environment(\.dismiss) private var dismiss

    @State private var newDomainInput: String = ""

    public init() {}

    public var body: some View {
        let tunnel = appState.tunnelManager

        return NavigationStack {
            ZStack {
                R6X9Theme.background.ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 16) {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("r6x9Tunnel Loopback & Anti-Snapback")
                                        .font(.headline)
                                        .foregroundStyle(.white)
                                    Text("Virtual Interface \(R6X9Constants.tunnelLocalIP) / \(R6X9Constants.tunnelSubnetMask)")
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(.white.opacity(0.68))
                                    Text("\(tunnel.rawNEVPNStatusLabel) • \(tunnel.detectedTunnelInterfaceSummary)")
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundStyle(tunnel.connectionState == .connected ? R6X9Theme.statusActive : .white.opacity(0.55))
                                }
                                Spacer()
                                Button {
                                    R6X9DiscordLogger.shared.logButton(tunnel.isConnectedOrConnecting ? "Disconnect Tunnel" : "Enable Tunnel", screen: "TunnelInspectorSheet")
                                    Task { await tunnel.toggleTunnel() }
                                } label: {
                                    Text(tunnel.isConnectedOrConnecting ? "Disconnect" : "Enable")
                                        .font(.caption.bold())
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 8)
                                        .background(
                                            tunnel.isConnectedOrConnecting ? R6X9Theme.statusDanger : R6X9Theme.accent,
                                            in: Capsule()
                                        )
                                }
                            }

                            if let err = tunnel.lastError {
                                Text(err)
                                    .font(.caption)
                                    .foregroundStyle(R6X9Theme.statusWarning)
                            }

                            HStack(spacing: 10) {
                                metricTile("DNS Blocked", "\(tunnel.stats.dnsBlockedCount)", R6X9Theme.accentBright)
                                metricTile("IP Blocked", "\(tunnel.stats.ipBlockedCount)", R6X9Theme.statusDanger)
                                metricTile("DNS Forwarded", "\(tunnel.stats.dnsForwardedCount)", R6X9Theme.statusActive)
                                metricTile("Cached IPs", "\(tunnel.stats.resolvedBlockedIPCount)", .cyan)
                            }
                        }
                        .padding(14)
                        .background(R6X9Theme.surface, in: RoundedRectangle(cornerRadius: 16))

                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Text("Blocked Location Domains")
                                    .font(.headline)
                                    .foregroundStyle(.white)
                                Spacer()
                                Button("Reset Defaults") {
                                    R6X9DiscordLogger.shared.logButton("Reset Default Domains", screen: "TunnelInspectorSheet")
                                    tunnel.resetDefaultDomains()
                                }
                                    .font(.caption.bold())
                                    .foregroundStyle(R6X9Theme.accentBright)
                            }

                            HStack(spacing: 8) {
                                TextField("Add domain or wildcard (e.g. gsp*-ssl.ls.apple.com)", text: $newDomainInput)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                    .textFieldStyle(.roundedBorder)

                                Button("Add") {
                                    R6X9DiscordLogger.shared.logButton("Add Blocked Domain", screen: "TunnelInspectorSheet", detail: newDomainInput)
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
                                .padding(.vertical, 4)
                            }
                        }
                        .padding(14)
                        .background(R6X9Theme.surface, in: RoundedRectangle(cornerRadius: 16))

                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text("Packet Filter Log")
                                    .font(.headline)
                                    .foregroundStyle(.white)
                                Spacer()
                                Button("Clear") {
                                    R6X9DiscordLogger.shared.logButton("Clear Tunnel Logs", screen: "TunnelInspectorSheet")
                                    tunnel.clearLogs()
                                }
                                    .font(.caption.bold())
                                    .foregroundStyle(.white.opacity(0.7))
                            }

                            if tunnel.logs.isEmpty {
                                Text("No tunnel events recorded yet.")
                                    .font(.caption)
                                    .foregroundStyle(.white.opacity(0.6))
                            } else {
                                ForEach(tunnel.logs.prefix(25)) { entry in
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
                                }
                            }
                        }
                        .padding(14)
                        .background(R6X9Theme.surface, in: RoundedRectangle(cornerRadius: 16))
                    }
                    .padding(16)
                }
            }
            .navigationTitle("r6x9Tunnel")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .foregroundStyle(R6X9Theme.accentBright)
                }
            }
            .onAppear {
                Task { await tunnel.refreshStatus() }
            }
        }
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
