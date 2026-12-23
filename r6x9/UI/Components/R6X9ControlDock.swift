//
//  R6X9ControlDock.swift
//  r6x9
//

import SwiftUI
import UIKit

/// Dark & Minimalist control dock with live telemetry, pending-pin confirm flow,
/// stepped-transition progress, Joystick speed/cruise controls, and A->B travel panel.
public struct R6X9ControlDock: View {
    @EnvironmentObject private var appState: R6X9AppState
    @EnvironmentObject private var loc: R6X9Localization

    public let onTapSave: () -> Void
    public let onTapSaved: () -> Void
    public let onCenterTarget: () -> Void
    public let onCopyCoordinate: (() -> Void)?

    public init(
        onTapSave: @escaping () -> Void,
        onTapSaved: @escaping () -> Void,
        onCenterTarget: @escaping () -> Void,
        onCopyCoordinate: (() -> Void)? = nil
    ) {
        self.onTapSave = onTapSave
        self.onTapSaved = onTapSaved
        self.onCenterTarget = onCenterTarget
        self.onCopyCoordinate = onCopyCoordinate
    }

    private var isConnecting: Bool {
        appState.deviceEngine.status == .connecting || appState.accessoryManager.status == .connecting
    }

    private var displayCoordinate: R6X9Coordinate {
        appState.pendingCoordinate ?? appState.activeCoordinate
    }

    public var body: some View {
        VStack(spacing: 10) {
            // Contextual banners
            if let message = appState.statusBannerMessage {
                statusBanner(icon: "exclamationmark.triangle.fill", color: R6X9Theme.statusWarning, text: message) {
                    appState.statusBannerMessage = nil
                }
            } else if let pending = appState.pendingCoordinate {
                pendingPinBar(pending)
            } else if let step = appState.accessoryManager.stepTransitionProgress, step.isActive {
                stepTransitionBar(step)
            } else if appState.isPickingDestination {
                HStack(spacing: 8) {
                    Image(systemName: "flag.checkered.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(R6X9Theme.accentBright)
                    Text(loc.t(.pickDestinationHint))
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white)
                    Spacer(minLength: 4)
                    Button { appState.cancelPickingDestination() } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 14))
                            .foregroundStyle(.white.opacity(0.65))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 8)
                .background(R6X9Theme.accent.opacity(0.24), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(R6X9Theme.accentBright.opacity(0.6), lineWidth: 0.9))
            } else if appState.isUsingAccessoryEngine && appState.isSimulating && appState.accessoryManager.needsLocationRefreshHint {
                locationRefreshBar
            } else if !appState.isUsingAccessoryEngine && !appState.isSimulating && appState.tunnelManager.connectionState != .connected {
                HStack(spacing: 7) {
                    Image(systemName: "shield.lefthalf.filled")
                        .font(.system(size: 11.5))
                        .foregroundStyle(R6X9Theme.accentBright)
                    Text(loc.t(.vpnRequiredHint))
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                        .foregroundStyle(.white.opacity(0.75))
                    Spacer()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6.5)
                .background(R6X9Theme.surfaceElevated.opacity(0.65), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            // Mode-specific inline panel (Two-Point Trip OR Joystick Controls)
            if appState.selectedSourceMode == .joystick {
                joystickControlBar
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            } else if appState.destinationCoordinate != nil {
                twoPointTripPanel
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }

            // Coordinate readout + Distance + Center Pin
            HStack(spacing: 10) {
                Button {
                    UIPasteboard.general.string = displayCoordinate.formattedString
                    R6X9Theme.hapticLight()
                    onCopyCoordinate?()
                } label: {
                    HStack(spacing: 9) {
                        ZStack {
                            Circle()
                                .fill((appState.pendingCoordinate != nil ? R6X9Theme.statusWarning : (appState.isSimulating ? R6X9Theme.statusActive : R6X9Theme.accentBright)).opacity(0.16))
                                .frame(width: 32, height: 32)
                            Image(systemName: appState.isSimulating ? "dot.radiowaves.left.and.right" : "mappin.circle.fill")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundStyle(appState.pendingCoordinate != nil ? R6X9Theme.statusWarning : (appState.isSimulating ? R6X9Theme.statusActive : R6X9Theme.accentBright))
                        }

                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(appState.pendingCoordinate != nil ? loc.t(.pendingPinHint) : (appState.isSimulating ? loc.t(.activeLocation) : loc.t(.targetPin)))
                                    .font(.system(size: 10, weight: .bold, design: .rounded))
                                    .foregroundStyle(appState.pendingCoordinate != nil ? R6X9Theme.statusWarning : (appState.isSimulating ? R6X9Theme.statusActive : R6X9Theme.accentBright))
                                if let dist = appState.distanceFromRealLocationMeters, dist >= 50 {
                                    Text("• \(formattedDistance(dist))")
                                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                        .foregroundStyle(.white.opacity(0.55))
                                }
                            }
                            HStack(spacing: 5) {
                                Text(displayCoordinate.formattedString)
                                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(.white)
                                    .environment(\.layoutDirection, .leftToRight)
                                Image(systemName: "doc.on.doc")
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .foregroundStyle(.white.opacity(0.4))
                            }
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Spacer()

                Button {
                    R6X9Theme.hapticLight()
                    onCenterTarget()
                } label: {
                    Image(systemName: "location.viewfinder")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.92))
                        .frame(width: 34, height: 34)
                        .background(R6X9Theme.surfaceElevated, in: Circle())
                        .overlay(Circle().strokeBorder(R6X9Theme.border, lineWidth: 0.9))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(loc.t(.centerOnPin))
            }

            // Compact Action Row: Save | Saved | 2nd Point
            HStack(spacing: 7) {
                dockPillButton(
                    icon: "bookmark.fill",
                    iconColor: .white.opacity(0.85),
                    title: loc.t(.saveLocation),
                    badge: nil,
                    highlighted: false
                ) {
                    R6X9Theme.hapticLight()
                    onTapSave()
                }

                dockPillButton(
                    icon: "star.fill",
                    iconColor: R6X9Theme.accentBright,
                    title: loc.t(.savedLocations),
                    badge: appState.savedLocations.items.isEmpty ? nil : "\(appState.savedLocations.items.count)",
                    highlighted: false
                ) {
                    R6X9Theme.hapticLight()
                    onTapSaved()
                }

                dockPillButton(
                    icon: "point.topleft.down.curvedto.point.bottomright.up",
                    iconColor: (appState.destinationCoordinate != nil || appState.isPickingDestination) ? .white : R6X9Theme.accentBright,
                    title: loc.t(.setSecondPoint),
                    badge: nil,
                    highlighted: appState.destinationCoordinate != nil || appState.isPickingDestination
                ) {
                    R6X9Theme.hapticLight()
                    if appState.isPickingDestination {
                        appState.cancelPickingDestination()
                    } else {
                        appState.beginPickingDestination()
                    }
                }
            }

            // Primary Start / Stop CTA
            Button {
                guard !isConnecting else { return }
                R6X9Theme.hapticMedium()
                Task { await appState.toggleSimulation() }
            } label: {
                HStack(spacing: 8) {
                    if isConnecting {
                        ProgressView()
                            .tint(.white)
                            .scaleEffect(0.85)
                        Text(loc.t(.connectingLabel))
                            .font(.system(size: 14.5, weight: .bold, design: .rounded))
                    } else {
                        Image(systemName: appState.isSimulating ? "stop.fill" : "play.fill")
                            .font(.system(size: 13.5, weight: .bold))
                        Text(appState.isSimulating ? loc.t(.stopSimulation) : loc.t(.startSimulation))
                            .font(.system(size: 14.5, weight: .bold, design: .rounded))
                    }
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 13.5)
                .background(
                    RoundedRectangle(cornerRadius: 15, style: .continuous)
                        .fill(appState.isSimulating ? R6X9Theme.dangerGradient : R6X9Theme.primaryGradient)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 15, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.9)
                )
                .shadow(
                    color: (appState.isSimulating ? R6X9Theme.statusDanger : R6X9Theme.accent).opacity(0.38),
                    radius: 12,
                    y: 4
                )
            }
            .buttonStyle(.plain)
            .disabled(isConnecting)
        }
        .padding(13)
        .r6x9GlassCard(cornerRadius: 24, highlightAccent: appState.isSimulating || appState.isPickingDestination)
        .contentShape(Rectangle())
        .onTapGesture {}
    }

    // MARK: - Sub-Panels

    private func statusBanner(icon: String, color: Color, text: String, onDismiss: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 12.5))
                .foregroundStyle(color)
            Text(text)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white.opacity(0.92))
                .lineLimit(3)
            Spacer(minLength: 4)
            Button(action: onDismiss) {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 14))
                    .foregroundStyle(.white.opacity(0.5))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
        .background(R6X9Theme.surfaceElevated.opacity(0.95), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(color.opacity(0.4), lineWidth: 0.9))
    }

    private func pendingPinBar(_ pending: R6X9Coordinate) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "mappin.and.ellipse")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(R6X9Theme.statusWarning)
            Text(pending.formattedString)
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundStyle(.white)
                .lineLimit(1)
                .environment(\.layoutDirection, .leftToRight)
            Spacer()
            Button {
                appState.cancelPendingCoordinate()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.white.opacity(0.75))
                    .frame(width: 26, height: 26)
                    .background(R6X9Theme.surface, in: Circle())
            }
            .buttonStyle(.plain)

            Button {
                R6X9Theme.hapticMedium()
                appState.confirmPendingCoordinate()
            } label: {
                Text(loc.t(.updateLocationHere))
                    .font(.system(size: 11, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(R6X9Theme.primaryGradient, in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7.5)
        .background(R6X9Theme.statusWarning.opacity(0.14), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(R6X9Theme.statusWarning.opacity(0.45), lineWidth: 0.9))
    }

    private func stepTransitionBar(_ step: R6X9StepTransitionProgress) -> some View {
        VStack(spacing: 5) {
            HStack {
                Label("\(step.currentStep)/\(step.totalSteps)", systemImage: "figure.walk.motion")
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundStyle(R6X9Theme.statusInfo)
                Spacer()
                Text(formattedDistance(step.remainingDistanceMeters))
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.8))
            }
            ProgressView(value: step.fractionCompleted)
                .tint(R6X9Theme.statusInfo)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
        .background(R6X9Theme.surfaceElevated.opacity(0.9), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(R6X9Theme.statusInfo.opacity(0.35), lineWidth: 0.9))
    }

    private var locationRefreshBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "arrow.clockwise.circle.fill")
                .font(.system(size: 14))
                .foregroundStyle(R6X9Theme.statusWarning)
            Text(loc.t(.refreshLocationHint))
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.86))
                .lineLimit(2)
            Spacer(minLength: 4)
            Button {
                R6X9Theme.hapticLight()
                appState.accessoryManager.triggerLocationNudge()
                appState.openLocationServicesSettings()
            } label: {
                Text(loc.t(.refreshLocationButton))
                    .font(.system(size: 10.5, weight: .bold, design: .rounded))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5.5)
                    .background(R6X9Theme.statusWarning, in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(R6X9Theme.statusWarning.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(R6X9Theme.statusWarning.opacity(0.4), lineWidth: 0.9))
    }

    private var joystickControlBar: some View {
        let joy = appState.joystickDriver
        let speedBinding = Binding<Double>(
            get: { joy.targetSpeedKmh },
            set: { joy.targetSpeedKmh = $0 }
        )

        return VStack(spacing: 8) {
            HStack(spacing: 8) {
                Text(loc.t(.joystickSpeedLabel))
                    .font(.system(size: 11, weight: .bold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.75))
                Text("\(Int(joy.targetSpeedKmh.rounded())) \(loc.t(.speedUnitKmh))")
                    .font(.system(size: 11.5, weight: .heavy, design: .monospaced))
                    .foregroundStyle(R6X9Theme.accentBright)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(R6X9Theme.accent.opacity(0.2), in: Capsule())

                Spacer()

                Button {
                    R6X9Theme.hapticMedium()
                    joy.toggleCruiseLock()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: joy.isCruiseLocked ? "lock.fill" : "lock.open")
                            .font(.system(size: 10, weight: .bold))
                        Text(joy.isCruiseLocked ? loc.t(.joystickCruiseActive) : loc.t(.joystickCruiseLock))
                            .font(.system(size: 10.5, weight: .bold, design: .rounded))
                    }
                    .foregroundStyle(joy.isCruiseLocked ? .black : .white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        joy.isCruiseLocked ? R6X9Theme.statusActive : R6X9Theme.surface,
                        in: Capsule()
                    )
                    .overlay(Capsule().strokeBorder(joy.isCruiseLocked ? R6X9Theme.statusActive : R6X9Theme.border, lineWidth: 0.9))
                }
                .buttonStyle(.plain)
            }

            HStack(spacing: 6) {
                Slider(value: speedBinding, in: R6X9JoystickDriver.minSpeedKmh...R6X9JoystickDriver.maxSpeedKmh, step: 1)
                    .tint(R6X9Theme.accentBright)
            }
            .environment(\.layoutDirection, .leftToRight)
        }
        .padding(10)
        .background(R6X9Theme.surfaceElevated.opacity(0.85), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(R6X9Theme.border, lineWidth: 0.9))
    }

    private func dockPillButton(
        icon: String,
        iconColor: Color,
        title: String,
        badge: String?,
        highlighted: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(iconColor)
                Text(title)
                    .font(.system(size: 11.5, weight: .bold, design: .rounded))
                    .lineLimit(1)
                if let badge {
                    Text(badge)
                        .font(.system(size: 9, weight: .heavy, design: .monospaced))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(R6X9Theme.accent.opacity(0.75), in: Capsule())
                }
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 9.5)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(highlighted ? R6X9Theme.accent : R6X9Theme.surfaceElevated.opacity(0.9))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(highlighted ? R6X9Theme.accentBright : R6X9Theme.border, lineWidth: 0.9)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Two-Point Realistic Travel Panel

    private var twoPointTripPanel: some View {
        let route = appState.routeEngine
        let speedBinding = Binding<Double>(
            get: { route.targetSpeedKmh },
            set: { appState.updateSpeedKmh($0) }
        )

        return VStack(spacing: 8.5) {
            HStack(spacing: 8) {
                if route.isCalculatingRoadRoute {
                    ProgressView().tint(R6X9Theme.accentBright).scaleEffect(0.75)
                    Text(loc.t(.calculatingRoute))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.85))
                } else if route.hasArrived {
                    Image(systemName: "checkmark.seal.fill").foregroundStyle(R6X9Theme.statusActive)
                    Text(loc.t(.arrivedLabel))
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(R6X9Theme.statusActive)
                } else {
                    HStack(spacing: 9) {
                        Label(formattedDistance(route.remainingDistanceMeters), systemImage: "arrow.triangle.swap")
                        if route.etaSeconds > 0 {
                            Label(formattedETA(route.etaSeconds), systemImage: "clock")
                        }
                        if route.isRunning {
                            Label("\(Int(route.liveSpeedKmh.rounded())) \(loc.t(.speedUnitKmh))", systemImage: "speedometer")
                                .foregroundStyle(R6X9Theme.statusActive)
                        }
                    }
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.88))
                }

                Spacer()

                Button {
                    appState.clearDestination()
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
                        Text(loc.t(.clearTrip)).font(.system(size: 10, weight: .bold))
                    }
                    .foregroundStyle(R6X9Theme.statusDanger)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(R6X9Theme.statusDanger.opacity(0.15), in: Capsule())
                }
                .buttonStyle(.plain)
            }

            HStack(spacing: 6) {
                ForEach(R6X9VehicleType.allCases) { vehicle in
                    let selected = route.vehicleType == vehicle
                    Button {
                        R6X9Theme.hapticLight()
                        appState.selectVehicle(vehicle)
                    } label: {
                        HStack(spacing: 4.5) {
                            Image(systemName: vehicle.systemImage).font(.system(size: 11.5, weight: .semibold))
                            Text(vehicleTitle(vehicle)).font(.system(size: 11, weight: .bold, design: .rounded))
                        }
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7.5)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(selected ? R6X9Theme.accent : R6X9Theme.surface))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(selected ? R6X9Theme.accentBright : R6X9Theme.border, lineWidth: 0.9))
                    }
                    .buttonStyle(.plain)
                }
            }

            HStack(spacing: 6) {
                ForEach(R6X9RoutePathMode.allCases) { mode in
                    let selected = route.pathMode == mode
                    Button {
                        R6X9Theme.hapticLight()
                        appState.selectPathMode(mode)
                    } label: {
                        HStack(spacing: 4.5) {
                            Image(systemName: mode.systemImage).font(.system(size: 10.5, weight: .semibold))
                            Text(mode == .roads ? loc.t(.pathModeRoads) : loc.t(.pathModeDirect))
                                .font(.system(size: 11, weight: .bold, design: .rounded))
                        }
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6.5)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(selected ? R6X9Theme.accent.opacity(0.85) : R6X9Theme.surface))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(selected ? R6X9Theme.accentBright : R6X9Theme.border, lineWidth: 0.9))
                    }
                    .buttonStyle(.plain)
                }
            }

            VStack(spacing: 2) {
                HStack {
                    Text(loc.t(.speedLabel))
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.white.opacity(0.72))
                    Spacer()
                    Text("\(Int(route.targetSpeedKmh.rounded())) \(loc.t(.speedUnitKmh))")
                        .font(.system(size: 11.5, weight: .heavy, design: .monospaced))
                        .foregroundStyle(R6X9Theme.accentBright)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 1.5)
                        .background(R6X9Theme.accent.opacity(0.2), in: Capsule())
                }

                HStack(spacing: 6) {
                    Text("10").font(.system(size: 9, weight: .semibold, design: .monospaced)).foregroundStyle(.white.opacity(0.5))
                    Slider(value: speedBinding, in: R6X9RouteEngine.minSpeedKmh...R6X9RouteEngine.maxSpeedKmh, step: 1)
                        .tint(R6X9Theme.accentBright)
                    Text("220").font(.system(size: 9, weight: .semibold, design: .monospaced)).foregroundStyle(.white.opacity(0.5))
                }
                .environment(\.layoutDirection, .leftToRight)
            }
        }
        .padding(10.5)
        .background(R6X9Theme.surfaceElevated.opacity(0.86), in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous).strokeBorder(R6X9Theme.accentBright.opacity(0.38), lineWidth: 0.9))
    }

    private func vehicleTitle(_ v: R6X9VehicleType) -> String {
        switch v {
        case .bicycle: return loc.t(.vehicleBicycle)
        case .motorcycle: return loc.t(.vehicleMotorcycle)
        case .car: return loc.t(.vehicleCar)
        }
    }

    private func formattedDistance(_ meters: Double) -> String {
        meters >= 1000 ? String(format: "%.1f km", meters / 1000.0) : "\(Int(meters.rounded())) m"
    }

    private func formattedETA(_ seconds: TimeInterval) -> String {
        let totalSec = Int(seconds.rounded())
        if totalSec < 60 { return "\(totalSec)s" }
        let mins = totalSec / 60
        let hrs = mins / 60
        return hrs > 0 ? "\(hrs)h \(mins % 60)m" : "\(mins)m"
    }
}
