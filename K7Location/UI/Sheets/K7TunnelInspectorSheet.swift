import SwiftUI

/// Live inspector & domain filter editor for Engine C: Anti-Snapback VPN (`K7Tunnel`).
public struct K7TunnelInspectorSheet: View {
    @EnvironmentObject private var appState: K7AppState
    @Environment(\.dismiss) private var dismiss

    @State private var newDomainInput: String = ""

    public init() {}

    public var body: some View {
        let tunnel = appState.tunnelManager

        return NavigationStack {
            ZStack {
                K7Theme.background.ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 16) {
                        // Status & Toggle Card
                        VStack(alignment: .leading, spacing: 12) {
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("K7Tunnel Anti-Snapback VPN")
                                        .font(.headline)
                                        .foregroundStyle(.white)
                                    Text("Virtual Interface \(K7Constants.tunnelLocalIP) / \(K7Constants.tunnelSubnetMask)")
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(.white.opacity(0.68))
                                }
                                Spacer()
                                Button {
                                    Task {
                                        await tunnel.toggleTunnel()
                                    }
                                } label: {
                                    Text(tunnel.isConnectedOrConnecting ? "Disconnect" : "Enable")
                                        .font(.caption.bold())
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 8)
                                        .background(
                                            tunnel.isConnectedOrConnecting ? K7Theme.statusDanger : K7Theme.accent,
                                            in: Capsule()
                                        )
                                }
                            }

                            if let err = tunnel.lastError {
                                Text(err)
                                    .font(.caption)
                                    .foregroundStyle(K7Theme.statusWarning)
                            }

                            // Counters Grid
                            HStack(spacing: 10) {
                                metricTile("DNS Blocked", "\(tunnel.stats.dnsBlockedCount)", K7Theme.accentBright)
                                metricTile("IP Blocked", "\(tunnel.stats.ipBlockedCount)", K7Theme.statusDanger)
                                metricTile("DNS Forwarded", "\(tunnel.stats.dnsForwardedCount)", K7Theme.statusActive)
                                metricTile("Cached IPs", "\(tunnel.stats.resolvedBlockedIPCount)", .cyan)
                            }
                        }
                        .padding(14)
                        .background(K7Theme.surface, in: RoundedRectangle(cornerRadius: 16))

                        // Blocked Domains Editor
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Text("Blocked Location Domains")
                                    .font(.headline)
                                    .foregroundStyle(.white)
                                Spacer()
                                Button("Reset Defaults") {
                                    tunnel.resetDefaultDomains()
                                }
                                .font(.caption.bold())
                                .foregroundStyle(K7Theme.accentBright)
                            }

                            HStack(spacing: 8) {
                                TextField("Add domain or wildcard (e.g. gsp*-ssl.ls.apple.com)", text: $newDomainInput)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                    .textFieldStyle(.roundedBorder)

                                Button("Add") {
                                    tunnel.addBlockedDomain(newDomainInput)
                                    newDomainInput = ""
                                }
                                .font(.caption.bold())
                                .foregroundStyle(.white)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(K7Theme.accent, in: RoundedRectangle(cornerRadius: 8))
                            }

                            ForEach(Array(tunnel.blockedDomains.enumerated()), id: \.offset) { idx, domain in
                                HStack {
                                    Image(systemName: "hand.raised.fill")
                                        .font(.caption2)
                                        .foregroundStyle(K7Theme.accentBright)
                                    Text(domain)
                                        .font(.system(.caption, design: .monospaced))
                                        .foregroundStyle(.white)
                                    Spacer()
                                    Button(role: .destructive) {
                                        tunnel.removeBlockedDomains(at: IndexSet(integer: idx))
                                    } label: {
                                        Image(systemName: "minus.circle.fill")
                                            .font(.caption)
                                    }
                                }
                                .padding(.vertical, 4)
                            }
                        }
                        .padding(14)
                        .background(K7Theme.surface, in: RoundedRectangle(cornerRadius: 16))

                        // Live Packet Filter Log
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text("Packet Filter Log")
                                    .font(.headline)
                                    .foregroundStyle(.white)
                                Spacer()
                                Button("Clear") {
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
                                            .foregroundStyle(entry.action.contains("BLOCKED") ? K7Theme.statusDanger : K7Theme.statusActive)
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
                        .background(K7Theme.surface, in: RoundedRectangle(cornerRadius: 16))
                    }
                    .padding(16)
                }
            }
            .navigationTitle("Anti-Snapback VPN")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .foregroundStyle(K7Theme.accentBright)
                }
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
        .background(K7Theme.surfaceElevated, in: RoundedRectangle(cornerRadius: 10))
    }
}
