import SwiftUI

/// Simplified, uncluttered dark-mode control dock:
/// Active/selected coordinate display, Save & Saved buttons, Center button,
/// and the primary Start / Stop Location CTA.
public struct R6X9ControlDock: View {
    @EnvironmentObject private var appState: R6X9AppState
    @EnvironmentObject private var loc: R6X9Localization

    public let onTapSave: () -> Void
    public let onTapSaved: () -> Void
    public let onCenterTarget: () -> Void

    public init(
        onTapSave: @escaping () -> Void,
        onTapSaved: @escaping () -> Void,
        onCenterTarget: @escaping () -> Void
    ) {
        self.onTapSave = onTapSave
        self.onTapSaved = onTapSaved
        self.onCenterTarget = onCenterTarget
    }

    public var body: some View {
        VStack(spacing: 10) {
            if let message = appState.statusBannerMessage {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(R6X9Theme.statusWarning)
                    Text(message)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.92))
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
                .background(R6X9Theme.surfaceElevated.opacity(0.92), in: RoundedRectangle(cornerRadius: 10))
            } else if !appState.isSimulating && appState.tunnelManager.connectionState != .connected {
                HStack(spacing: 6) {
                    Image(systemName: "shield.lefthalf.filled")
                        .font(.system(size: 11))
                        .foregroundStyle(R6X9Theme.accentBright)
                    Text(loc.t(.vpnRequiredHint))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.78))
                    Spacer()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(R6X9Theme.surface.opacity(0.75), in: RoundedRectangle(cornerRadius: 10))
            }

            // Coordinate readout + Center pin button
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(appState.isSimulating ? loc.t(.activeLocation) : loc.t(.targetPin))
                        .font(.system(size: 10, weight: .bold, design: .rounded))
                        .foregroundStyle(appState.isSimulating ? R6X9Theme.statusActive : R6X9Theme.accentBright)
                    Text(appState.activeCoordinate.formattedString)
                        .font(.system(size: 13, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.white)
                        .environment(\.layoutDirection, .leftToRight)
                }

                Spacer()

                Button {
                    R6X9DiscordLogger.shared.logButton("Center on Pin", screen: "ControlDock")
                    onCenterTarget()
                } label: {
                    Image(systemName: "location.viewfinder")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .background(R6X9Theme.surfaceElevated, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(loc.t(.centerOnPin))
            }

            // Save & Saved Locations buttons
            HStack(spacing: 8) {
                Button {
                    R6X9DiscordLogger.shared.logButton("Save Location", screen: "ControlDock")
                    onTapSave()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "bookmark.fill")
                            .font(.system(size: 12, weight: .semibold))
                        Text(loc.t(.saveLocation))
                            .font(.system(size: 13, weight: .semibold, design: .rounded))
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(R6X9Theme.surfaceElevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(R6X9Theme.border, lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)

                Button {
                    R6X9DiscordLogger.shared.logButton("Saved Locations", screen: "ControlDock")
                    onTapSaved()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "star.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(R6X9Theme.accentBright)
                        Text(loc.t(.savedLocations))
                            .font(.system(size: 13, weight: .semibold, design: .rounded))
                        if !appState.savedLocations.items.isEmpty {
                            Text("\(appState.savedLocations.items.count)")
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(R6X9Theme.accent.opacity(0.65), in: Capsule())
                        }
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(R6X9Theme.surfaceElevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(R6X9Theme.border, lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
            }

            // Primary Start / Stop Location CTA
            Button {
                R6X9DiscordLogger.shared.logButton(
                    appState.isSimulating ? "Stop Simulation" : "Start Simulation",
                    screen: "ControlDock",
                    detail: appState.selectedEngine.rawValue
                )
                Task { await appState.toggleSimulation() }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: appState.isSimulating ? "stop.fill" : "play.fill")
                        .font(.system(size: 14, weight: .bold))
                    Text(appState.isSimulating ? loc.t(.stopSimulation) : loc.t(.startSimulation))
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
                                    colors: [R6X9Theme.statusDanger, R6X9Theme.statusDanger.opacity(0.82)],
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
