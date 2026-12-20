import SwiftUI

public struct K7TopStatusBar: View {
    @EnvironmentObject private var appState: K7AppState
    @Binding public var showEngineSheet: Bool
    @Binding public var showTunnelSheet: Bool

    public init(showEngineSheet: Binding<Bool>, showTunnelSheet: Binding<Bool>) {
        self._showEngineSheet = showEngineSheet
        self._showTunnelSheet = showTunnelSheet
    }

    public var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                // Brand & live engine indicator
                HStack(spacing: 8) {
                    Circle()
                        .fill(appState.isSimulating ? K7Theme.statusActive : K7Theme.accentBright)
                        .frame(width: 9, height: 9)
                        .shadow(color: (appState.isSimulating ? K7Theme.statusActive : K7Theme.accentBright).opacity(0.8), radius: 5)

                    Text("K7Location")
                        .font(.system(size: 16, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                }

                Spacer()

                // Anti-Snapback VPN (K7Tunnel) quick toggle + live status pill
                HStack(spacing: 6) {
                    Button {
                        showTunnelSheet = true
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: tunnelIcon)
                                .font(.system(size: 11, weight: .semibold))
                            Text(appState.tunnelManager.connectionState.rawValue)
                                .font(.system(size: 11, weight: .semibold, design: .rounded))
                        }
                        .foregroundStyle(tunnelStatusColor)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .background(tunnelStatusColor.opacity(0.16), in: Capsule())
                    }

                    Button {
                        Task {
                            await appState.tunnelManager.toggleTunnel()
                        }
                    } label: {
                        Image(systemName: appState.tunnelManager.isConnectedOrConnecting ? "shield.fill" : "shield.slash")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 30, height: 30)
                            .background(
                                appState.tunnelManager.isConnectedOrConnecting
                                    ? K7Theme.accent
                                    : K7Theme.surfaceElevated,
                                in: Circle()
                            )
                    }
                    .accessibilityLabel("Toggle Anti-Snapback Tunnel")
                }

                // Engine Diagnostics button
                Button {
                    showEngineSheet = true
                } label: {
                    Image(systemName: "waveform.and.magnifyingglass")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 30, height: 30)
                        .background(K7Theme.surfaceElevated, in: Circle())
                }
                .accessibilityLabel("Engine Diagnostics")
            }

            // Dual Engine Selector (Virtual Accessory vs On-Device Pairing)
            HStack(spacing: 6) {
                ForEach(K7EngineType.allCases) { engine in
                    let selected = appState.selectedEngine == engine
                    Button {
                        Task {
                            await appState.switchEngine(to: engine)
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: engine.systemImage)
                                .font(.system(size: 12, weight: .semibold))
                            VStack(alignment: .leading, spacing: 1) {
                                Text(engine.rawValue)
                                    .font(.system(size: 11, weight: .bold, design: .rounded))
                                    .lineLimit(1)
                                Text(engine.shortTitle)
                                    .font(.system(size: 9, weight: .medium, design: .monospaced))
                                    .opacity(0.78)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .frame(maxWidth: .infinity)
                        .foregroundStyle(selected ? .white : .white.opacity(0.68))
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(selected ? K7Theme.accent : K7Theme.surface.opacity(0.85))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(
                                    selected ? K7Theme.accentBright.opacity(0.8) : K7Theme.border,
                                    lineWidth: 1
                                )
                        )
                    }
                    .buttonStyle(.plain)
                }
            }

            // Compact live telemetry strip when active
            if appState.isSimulating {
                HStack(spacing: 12) {
                    if appState.selectedEngine == .virtualAccessory {
                        let sats = appState.accessoryManager.latestTelemetry?.satelliteCount ?? 0
                        let hdop = appState.accessoryManager.latestTelemetry?.hdop ?? 0.9
                        Label("\(sats) Sats", systemImage: "antenna.radiowaves.left.and.right")
                        Label(String(format: "HDOP %.1f", hdop), systemImage: "scope")
                        if appState.accessoryManager.isFastBursting {
                            Label("Kalman Burst", systemImage: "bolt.fill")
                                .foregroundStyle(K7Theme.statusWarning)
                        } else if appState.accessoryManager.isAdoptedByLocationd {
                            Label("Adopted", systemImage: "checkmark.seal.fill")
                                .foregroundStyle(K7Theme.statusActive)
                        }
                    } else {
                        Label("RSD Pushes: \(appState.deviceEngine.pushCount)", systemImage: "arrow.triangle.2.circlepath")
                        Label(appState.deviceEngine.pairing.state.rawValue, systemImage: "key.fill")
                            .foregroundStyle(K7Theme.statusActive)
                    }

                    Spacer()

                    if appState.tunnelManager.connectionState == .connected {
                        let blocked = appState.tunnelManager.stats.dnsBlockedCount + appState.tunnelManager.stats.ipBlockedCount
                        Text("\(blocked) blk")
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundStyle(K7Theme.accentBright)
                    }
                }
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundStyle(.white.opacity(0.82))
                .padding(.top, 2)
            }
        }
        .padding(12)
        .k7GlassCard(cornerRadius: 20)
    }

    private var tunnelIcon: String {
        switch appState.tunnelManager.connectionState {
        case .connected: return "checkmark.shield.fill"
        case .connecting, .disconnecting: return "hourglass"
        case .disconnected, .invalid: return "shield"
        }
    }

    private var tunnelStatusColor: Color {
        switch appState.tunnelManager.connectionState {
        case .connected: return K7Theme.statusActive
        case .connecting, .disconnecting: return K7Theme.statusWarning
        case .disconnected, .invalid: return .white.opacity(0.65)
        }
    }
}
