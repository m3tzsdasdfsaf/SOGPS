//
//  R6X9ControlDock.swift
//  r6x9
//

import SwiftUI
import UIKit

/// Slimmer Dark Purple Glass control dock with:
/// - Live 7-step progress bar (`خطوة X/7 — Y%`)
/// - Pending pin tooltip (distance + ETA `~X ثوانٍ`)
/// - Tap coordinates to copy `lat, lon` + Dynamic Island Toast
/// - Full-Capsule start/stop CTA with subtle purple glow when active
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
        appState.isConnectingOrPreparing
    }

    private var displayCoordinate: R6X9Coordinate {
        appState.pendingCoordinate ?? appState.activeCoordinate
    }

    private var statusAccentColor: Color {
        if appState.pendingCoordinate != nil { return R6X9Theme.statusTransitionYellow }
        if appState.isSimulating {
            if appState.accessoryManager.isVerifiedLocked { return R6X9Theme.statusActive }
            if appState.accessoryManager.isTransitioning { return R6X9Theme.accentBright }
            return R6X9Theme.statusWarning
        }
        return R6X9Theme.accentBright
    }

    public var body: some View {
        VStack(spacing: 8.5) {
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
                        .font(.system(size: 13.5))
                        .foregroundStyle(R6X9Theme.accentBright)
                    Text(loc.t(.pickDestinationHint))
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .foregroundStyle(R6X9Theme.textPrimary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    Spacer(minLength: 4)
                    Button { appState.cancelPickingDestination() } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 13.5))
                            .foregroundStyle(R6X9Theme.textMuted)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(R6X9Theme.accent.opacity(0.24), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(R6X9Theme.glassBorderGradient, lineWidth: 0.5))
            }

            // Inline Mode Panel (Joystick or Two-Point Trip)
            if appState.selectedSourceMode == .joystick {
                joystickControlBar
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            } else if appState.destinationCoordinate != nil {
                twoPointTripPanel
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }

            // Compact Coordinate Readout (Tap to copy) + Distance + Center Pin
            HStack(spacing: 9) {
                Button {
                    UIPasteboard.general.string = displayCoordinate.formattedString
                    R6X9Theme.hapticLight()
                    onCopyCoordinate?()
                } label: {
                    HStack(spacing: 9) {
                        ZStack {
                            Circle()
                                .fill(statusAccentColor.opacity(0.16))
                                .frame(width: 30, height: 30)
                            Image(systemName: appState.isSimulating ? "dot.radiowaves.left.and.right" : "mappin.circle.fill")
                                .font(.system(size: 13.5, weight: .bold))
                                .foregroundStyle(statusAccentColor)
                        }

                        VStack(alignment: .leading, spacing: 1.5) {
                            HStack(spacing: 5) {
                                Text(appState.pendingCoordinate != nil ? loc.t(.pendingPinHint) : (appState.isSimulating ? loc.t(.activeLocation) : loc.t(.targetPin)))
                                    .font(.system(size: 9.5, weight: .bold, design: .rounded))
                                    .foregroundStyle(statusAccentColor)
                                    .lineLimit(1)
                                if let dist = appState.distanceFromRealLocationMeters, dist >= 50 {
                                    Text("• \(formattedDistance(dist))")
                                        .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                                        .foregroundStyle(R6X9Theme.textMuted)
                                }
                            }
                            HStack(spacing: 5) {
                                Text(displayCoordinate.formattedString)
                                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(R6X9Theme.textPrimary)
                                    .environment(\.layoutDirection, .leftToRight)
                                Image(systemName: "doc.on.doc")
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundStyle(R6X9Theme.textMuted)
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
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(R6X9Theme.textPrimary)
                        .frame(width: 32, height: 32)
                        .background(R6X9Theme.surfaceElevated.opacity(0.8), in: Circle())
                        .overlay(Circle().strokeBorder(R6X9Theme.glassBorderGradient, lineWidth: 0.5))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(loc.t(.centerOnPin))
            }

            // Slim Action Row: Save | Saved | 2nd Point
            HStack(spacing: 6) {
                dockPillButton(
                    icon: "bookmark.fill",
                    iconColor: R6X9Theme.textSecondary,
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
                    iconColor: (appState.destinationCoordinate != nil || appState.isPickingDestination) ? R6X9Theme.textPrimary : R6X9Theme.accentBright,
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

            // Full-Capsule Primary Start / Move / Stop CTA with subtle purple glow when active
            HStack(spacing: 8) {
                let isMovingPending = appState.isSimulating && appState.pendingCoordinate != nil
                let isStopAction = appState.isSimulating && !isMovingPending

                Button {
                    guard !isConnecting else { return }
                    R6X9Theme.hapticMedium()
                    Task { await appState.toggleSimulation() }
                } label: {
                    HStack(spacing: 7) {
                        if isConnecting {
                            ProgressView()
                                .tint(R6X9Theme.textPrimary)
                                .scaleEffect(0.82)
                            Text(loc.t(.connectingLabel))
                                .font(.system(size: 14, weight: .bold, design: .rounded))
                        } else if isMovingPending {
                            Image(systemName: "location.north.circle.fill")
                                .font(.system(size: 13.5, weight: .bold))
                            Text(loc.t(.startSimulation))
                                .font(.system(size: 14, weight: .bold, design: .rounded))
                        } else {
                            Image(systemName: isStopAction ? "stop.fill" : "location.north.circle.fill")
                                .font(.system(size: 13.5, weight: .bold))
                            Text(isStopAction ? loc.t(.stopSimulation) : loc.t(.startSimulation))
                                .font(.system(size: 14, weight: .bold, design: .rounded))
                        }
                    }
                    .foregroundStyle(R6X9Theme.textPrimary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12.5)
                    .background(
                        Capsule()
                            .fill(isStopAction ? R6X9Theme.dangerGradient : R6X9Theme.primaryGradient)
                    )
                    .overlay(
                        Capsule()
                            .strokeBorder(
                                LinearGradient(
                                    colors: [R6X9Theme.accentBright.opacity(0.9), Color.clear],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                ),
                                lineWidth: 0.5
                            )
                    )
                    .shadow(
                        color: (appState.isSimulating ? R6X9Theme.accentBright : R6X9Theme.accent).opacity(appState.isSimulating ? 0.48 : 0.30),
                        radius: appState.isSimulating ? 14 : 9,
                        y: 3
                    )
                }
                .buttonStyle(.plain)
                .disabled(isConnecting)

                if isMovingPending {
                    Button {
                        guard !isConnecting else { return }
                        R6X9Theme.hapticMedium()
                        Task { await appState.stopSimulation() }
                    } label: {
                        Image(systemName: "stop.fill")
                            .font(.system(size: 13.5, weight: .bold))
                            .foregroundStyle(R6X9Theme.textPrimary)
                            .frame(width: 44, height: 44)
                            .background(Circle().fill(R6X9Theme.dangerGradient))
                            .overlay(Circle().strokeBorder(Color.white.opacity(0.2), lineWidth: 0.5))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(loc.t(.stopSimulation))
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10.5)
        .r6x9GlassCard(cornerRadius: 22, highlightAccent: appState.isSimulating || appState.isPickingDestination)
        .environment(\.layoutDirection, .leftToRight)
        .contentShape(Rectangle())
        .onTapGesture {}
    }

    // MARK: - Sub-Panels

    private func statusBanner(icon: String, color: Color, text: String, onDismiss: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 12))
                .foregroundStyle(color)
            Text(text)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(R6X9Theme.textPrimary)
                .lineLimit(2)
            Spacer(minLength: 4)
            Button(action: onDismiss) {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 13.5))
                    .foregroundStyle(R6X9Theme.textMuted)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(R6X9Theme.surfaceElevated.opacity(0.9), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(color.opacity(0.45), lineWidth: 0.5))
    }

    /// Pending Pin Tooltip with distance + ETA (`~X ثوانٍ`)
    private func pendingPinBar(_ pending: R6X9Coordinate) -> some View {
        let distText = appState.pendingJumpDistanceMeters.map { formattedDistance($0) } ?? ""
        let etaSec = appState.pendingEstimatedSeconds
        let etaText = "~\(etaSec) \(loc.t(.etaSecondsUnit))"

        return HStack(spacing: 7) {
            Image(systemName: "mappin.and.ellipse")
                .font(.system(size: 12.5, weight: .bold))
                .foregroundStyle(R6X9Theme.statusTransitionYellow)

            VStack(alignment: .leading, spacing: 1) {
                Text(pending.formattedString)
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(R6X9Theme.textPrimary)
                    .lineLimit(1)
                    .environment(\.layoutDirection, .leftToRight)
                if !distText.isEmpty {
                    Text("\(distText) • \(etaText)")
                        .font(.system(size: 9.5, weight: .bold, design: .rounded))
                        .foregroundStyle(R6X9Theme.textSecondary)
                }
            }

            Spacer(minLength: 4)

            Button {
                R6X9Theme.hapticLight()
                appState.cancelPendingCoordinate()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(R6X9Theme.textSecondary)
                    .frame(width: 24, height: 24)
                    .background(R6X9Theme.surface, in: Circle())
            }
            .buttonStyle(.plain)

            Button {
                R6X9Theme.hapticMedium()
                appState.confirmPendingCoordinate()
            } label: {
                Text(loc.t(.updateLocationHere))
                    .font(.system(size: 10.5, weight: .bold, design: .rounded))
                    .foregroundStyle(R6X9Theme.textPrimary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5.5)
                    .background(R6X9Theme.primaryGradient, in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6.5)
        .background(R6X9Theme.accent.opacity(0.18), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(R6X9Theme.glassBorderGradient, lineWidth: 0.5))
    }

    /// Live 7-step progress bar (`خطوة X/7 — Y%`)
    private func stepTransitionBar(_ step: R6X9StepTransitionProgress) -> some View {
        VStack(spacing: 4.5) {
            HStack {
                HStack(spacing: 5) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(R6X9Theme.accentBright)
                    Text("\(loc.t(.stepProgressPrefix)) \(step.currentStep)/\(step.totalSteps) — \(step.percentage)%")
                        .font(.system(size: 11, weight: .bold, design: .rounded))
                        .foregroundStyle(R6X9Theme.textPrimary)
                }
                Spacer()
                Text(formattedDistance(step.remainingDistanceMeters))
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(R6X9Theme.textSecondary)
            }
            ProgressView(value: step.fractionCompleted)
                .tint(R6X9Theme.accentBright)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(R6X9Theme.surfaceElevated.opacity(0.82), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(R6X9Theme.glassBorderGradient, lineWidth: 0.5))
    }

    private var joystickControlBar: some View {
        let joy = appState.joystickDriver
        let speedBinding = Binding<Double>(
            get: { joy.targetSpeedKmh },
            set: { joy.targetSpeedKmh = $0 }
        )

        return VStack(spacing: 7) {
            HStack(spacing: 8) {
                Text(loc.t(.joystickSpeedLabel))
                    .font(.system(size: 10.5, weight: .bold, design: .rounded))
                    .foregroundStyle(R6X9Theme.textSecondary)
                Text("\(Int(joy.targetSpeedKmh.rounded())) \(loc.t(.speedUnitKmh))")
                    .font(.system(size: 11, weight: .heavy, design: .monospaced))
                    .foregroundStyle(R6X9Theme.accentBright)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(R6X9Theme.accent.opacity(0.22), in: Capsule())

                Spacer()

                Button {
                    R6X9Theme.hapticMedium()
                    joy.toggleCruiseLock()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: joy.isCruiseLocked ? "lock.fill" : "lock.open")
                            .font(.system(size: 9.5, weight: .bold))
                        Text(joy.isCruiseLocked ? loc.t(.joystickCruiseActive) : loc.t(.joystickCruiseLock))
                            .font(.system(size: 10, weight: .bold, design: .rounded))
                    }
                    .foregroundStyle(joy.isCruiseLocked ? .black : R6X9Theme.textPrimary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4.5)
                    .background(joy.isCruiseLocked ? R6X9Theme.statusActive : R6X9Theme.surface, in: Capsule())
                    .overlay(Capsule().strokeBorder(R6X9Theme.glassBorderGradient, lineWidth: 0.5))
                }
                .buttonStyle(.plain)
            }

            HStack(spacing: 6) {
                Slider(value: speedBinding, in: R6X9JoystickDriver.minSpeedKmh...R6X9JoystickDriver.maxSpeedKmh, step: 1)
                    .tint(R6X9Theme.accentBright)
            }
            .environment(\.layoutDirection, .leftToRight)
        }
        .padding(9)
        .background(R6X9Theme.surfaceElevated.opacity(0.75), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(R6X9Theme.glassBorderGradient, lineWidth: 0.5))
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
            HStack(spacing: 4.5) {
                Image(systemName: icon)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(iconColor)
                Text(title)
                    .font(.system(size: 11, weight: .bold, design: .rounded))
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)
                if let badge {
                    Text(badge)
                        .font(.system(size: 8.5, weight: .heavy, design: .monospaced))
                        .padding(.horizontal, 4.5)
                        .padding(.vertical, 1)
                        .background(R6X9Theme.primaryGradient, in: Capsule())
                }
            }
            .foregroundStyle(R6X9Theme.textPrimary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(highlighted ? AnyShapeStyle(R6X9Theme.primaryGradient) : AnyShapeStyle(R6X9Theme.surfaceElevated.opacity(0.75)))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(R6X9Theme.glassBorderGradient, lineWidth: 0.5)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var twoPointTripPanel: some View {
        let route = appState.routeEngine
        let speedBinding = Binding<Double>(
            get: { route.targetSpeedKmh },
            set: { appState.updateSpeedKmh($0) }
        )

        return VStack(spacing: 7.5) {
            HStack(spacing: 8) {
                if route.isCalculatingRoadRoute {
                    ProgressView().tint(R6X9Theme.accentBright).scaleEffect(0.75)
                    Text(loc.t(.calculatingRoute))
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(R6X9Theme.textSecondary)
                } else if route.hasArrived {
                    Image(systemName: "checkmark.seal.fill").foregroundStyle(R6X9Theme.statusActive)
                    Text(loc.t(.arrivedLabel))
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(R6X9Theme.statusActive)
                } else {
                    HStack(spacing: 8) {
                        Label(formattedDistance(route.remainingDistanceMeters), systemImage: "arrow.triangle.swap")
                        if route.etaSeconds > 0 {
                            Label(formattedETA(route.etaSeconds), systemImage: "clock")
                        }
                        if route.isRunning {
                            Label("\(Int(route.liveSpeedKmh.rounded())) \(loc.t(.speedUnitKmh))", systemImage: "speedometer")
                                .foregroundStyle(R6X9Theme.statusActive)
                        }
                    }
                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(R6X9Theme.textPrimary)
                }

                Spacer()

                Button {
                    R6X9Theme.hapticLight()
                    appState.clearDestination()
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "xmark").font(.system(size: 8.5, weight: .bold))
                        Text(loc.t(.clearTrip)).font(.system(size: 9.5, weight: .bold))
                    }
                    .foregroundStyle(R6X9Theme.statusDanger)
                    .padding(.horizontal, 7.5)
                    .padding(.vertical, 3.5)
                    .background(R6X9Theme.statusDanger.opacity(0.15), in: Capsule())
                }
                .buttonStyle(.plain)
            }

            HStack(spacing: 5) {
                ForEach(R6X9VehicleType.allCases) { vehicle in
                    let selected = route.vehicleType == vehicle
                    Button {
                        R6X9Theme.hapticSoft()
                        appState.selectVehicle(vehicle)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: vehicle.systemImage).font(.system(size: 11, weight: .semibold))
                            Text(vehicleTitle(vehicle)).font(.system(size: 10.5, weight: .bold, design: .rounded)).lineLimit(1).minimumScaleFactor(0.82)
                        }
                        .foregroundStyle(R6X9Theme.textPrimary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6.5)
                        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(selected ? AnyShapeStyle(R6X9Theme.primaryGradient) : AnyShapeStyle(R6X9Theme.surface)))
                        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(R6X9Theme.glassBorderGradient, lineWidth: 0.5))
                    }
                    .buttonStyle(.plain)
                }
            }

            HStack(spacing: 5) {
                ForEach(R6X9RoutePathMode.allCases) { mode in
                    let selected = route.pathMode == mode
                    Button {
                        R6X9Theme.hapticSoft()
                        appState.selectPathMode(mode)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: mode.systemImage).font(.system(size: 10, weight: .semibold))
                            Text(mode == .roads ? loc.t(.pathModeRoads) : loc.t(.pathModeDirect))
                                .font(.system(size: 10.5, weight: .bold, design: .rounded))
                                .lineLimit(1)
                                .minimumScaleFactor(0.82)
                        }
                        .foregroundStyle(R6X9Theme.textPrimary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(selected ? AnyShapeStyle(R6X9Theme.primaryGradient) : AnyShapeStyle(R6X9Theme.surface)))
                        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(R6X9Theme.glassBorderGradient, lineWidth: 0.5))
                    }
                    .buttonStyle(.plain)
                }
            }

            VStack(spacing: 2) {
                HStack {
                    Text(loc.t(.speedLabel))
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(R6X9Theme.textMuted)
                    Spacer()
                    Text("\(Int(route.targetSpeedKmh.rounded())) \(loc.t(.speedUnitKmh))")
                        .font(.system(size: 11, weight: .heavy, design: .monospaced))
                        .foregroundStyle(R6X9Theme.accentBright)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 1.5)
                        .background(R6X9Theme.accent.opacity(0.2), in: Capsule())
                }

                HStack(spacing: 6) {
                    Text("10").font(.system(size: 8.5, weight: .semibold, design: .monospaced)).foregroundStyle(R6X9Theme.textMuted)
                    Slider(value: speedBinding, in: R6X9RouteEngine.minSpeedKmh...R6X9RouteEngine.maxSpeedKmh, step: 1)
                        .tint(R6X9Theme.accentBright)
                    Text("220").font(.system(size: 8.5, weight: .semibold, design: .monospaced)).foregroundStyle(R6X9Theme.textMuted)
                }
                .environment(\.layoutDirection, .leftToRight)
            }
        }
        .padding(9.5)
        .background(R6X9Theme.surfaceElevated.opacity(0.75), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(R6X9Theme.glassBorderGradient, lineWidth: 0.5))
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
