import SwiftUI

public struct R6X9ControlDock: View {
    @EnvironmentObject private var appState: R6X9AppState
    @Binding public var showSourceSheet: Bool
    @Binding public var showEngineSheet: Bool
    @Binding public var showCoordinateInput: Bool
    public let onCenterTarget: () -> Void

    public init(
        showSourceSheet: Binding<Bool>,
        showEngineSheet: Binding<Bool>,
        showCoordinateInput: Binding<Bool>,
        onCenterTarget: @escaping () -> Void
    ) {
        self._showSourceSheet = showSourceSheet
        self._showEngineSheet = showEngineSheet
        self._showCoordinateInput = showCoordinateInput
        self.onCenterTarget = onCenterTarget
    }

    public var body: some View {
        VStack(spacing: 12) {
            // Quick pairing prompt if On-Device Pairing engine is selected and not yet verified
            if appState.selectedEngine == .onDevicePairing && !appState.deviceEngine.pairing.isPaired {
                Button {
                    R6X9DiscordLogger.shared.logButton("Pair This iPhone Banner", screen: "ControlDock")
                    showEngineSheet = true
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "iphone.radiowaves.left.and.right")
                            .foregroundStyle(R6X9Theme.accentBright)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Pair This iPhone (On-Device)")
                                .font(.system(size: 12, weight: .bold, design: .rounded))
                                .foregroundStyle(.white)
                            Text(appState.deviceEngine.pairing.stage.rawValue)
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(.white.opacity(0.72))
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(R6X9Theme.accentBright)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(R6X9Theme.accent.opacity(0.28), in: RoundedRectangle(cornerRadius: 12))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12)
                            .strokeBorder(R6X9Theme.accentBright.opacity(0.55), lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
            }

            if let message = appState.statusBannerMessage {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(R6X9Theme.statusWarning)
                    Text(message)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.9))
                        .lineLimit(3)
                    Spacer()
                    Button {
                        appState.statusBannerMessage = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.white.opacity(0.7))
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(R6X9Theme.surfaceElevated.opacity(0.9), in: RoundedRectangle(cornerRadius: 10))
            }

            HStack(spacing: 10) {
                Button {
                    R6X9DiscordLogger.shared.logButton("Coordinate Input", screen: "ControlDock", detail: appState.activeCoordinate.formattedString)
                    showCoordinateInput = true
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(appState.isSimulating ? "ACTIVE COORDINATE" : "TARGET PIN")
                            .font(.system(size: 9, weight: .bold, design: .rounded))
                            .foregroundStyle(R6X9Theme.accentBright)
                            .tracking(0.8)
                        Text(appState.activeCoordinate.formattedString)
                            .font(.system(size: 13, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.white)
                    }
                }
                .buttonStyle(.plain)

                Spacer()

                if appState.selectedEngine == .virtualAccessory && appState.isSimulating {
                    Button {
                        R6X9DiscordLogger.shared.logButton("Trigger Kalman Fast Burst", screen: "ControlDock")
                        appState.accessoryManager.triggerFastBurst()
                    } label: {
                        Image(systemName: "bolt.circle.fill")
                            .font(.system(size: 20))
                            .foregroundStyle(R6X9Theme.statusWarning)
                    }
                    .accessibilityLabel("Trigger Kalman Fast Burst")
                }

                Button {
                    R6X9DiscordLogger.shared.logButton("Center on Pin", screen: "ControlDock")
                    onCenterTarget()
                } label: {
                    Image(systemName: "location.viewfinder")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 34, height: 34)
                        .background(R6X9Theme.surfaceElevated, in: Circle())
                }
                .accessibilityLabel("Center on Pin")

                Button {
                    R6X9DiscordLogger.shared.logButton("Configure Coordinate Source", screen: "ControlDock")
                    showSourceSheet = true
                } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 34, height: 34)
                        .background(R6X9Theme.surfaceElevated, in: Circle())
                }
                .accessibilityLabel("Configure Coordinate Source")
            }

            HStack(spacing: 6) {
                ForEach(R6X9SourceMode.allCases) { mode in
                    let isSelected = appState.selectedSourceMode == mode
                    Button {
                        R6X9DiscordLogger.shared.logButton("Switch Source Mode", screen: "ControlDock", detail: mode.rawValue)
                        appState.switchSourceMode(to: mode)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: mode.systemImage)
                                .font(.system(size: 11, weight: .semibold))
                            Text(mode.rawValue)
                                .font(.system(size: 11, weight: .semibold, design: .rounded))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .foregroundStyle(isSelected ? .white : .white.opacity(0.68))
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(isSelected ? R6X9Theme.accent.opacity(0.92) : R6X9Theme.surface.opacity(0.85))
                        )
                    }
                    .buttonStyle(.plain)
                }
            }

            if appState.selectedSourceMode == .routePlayback {
                HStack(spacing: 8) {
                    Toggle(isOn: $appState.isWaypointDropMode) {
                        Text("Tap Map to Add Waypoints (\(appState.routeEngine.waypoints.count))")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.88))
                    }
                    .toggleStyle(SwitchToggleStyle(tint: R6X9Theme.accentBright))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(R6X9Theme.surface.opacity(0.85), in: RoundedRectangle(cornerRadius: 10))
            }

            Button {
                R6X9DiscordLogger.shared.logButton(appState.isSimulating ? "Stop Simulation" : "Start Simulation", screen: "ControlDock", detail: appState.selectedEngine.rawValue)
                Task { await appState.toggleSimulation() }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: appState.isSimulating ? "stop.fill" : "play.fill")
                        .font(.system(size: 14, weight: .bold))
                    Text(appState.isSimulating ? "Stop Simulation" : "Start Simulation")
                        .font(.system(size: 15, weight: .bold, design: .rounded))
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 13)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(
                            appState.isSimulating
                                ? LinearGradient(
                                    colors: [R6X9Theme.statusDanger, R6X9Theme.statusDanger.opacity(0.8)],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                                : LinearGradient(
                                    colors: [R6X9Theme.accent, R6X9Theme.accentBright],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                        )
                )
            }
            .buttonStyle(.plain)
        }
        .padding(14)
        .r6x9GlassCard(cornerRadius: 22)
    }
}
