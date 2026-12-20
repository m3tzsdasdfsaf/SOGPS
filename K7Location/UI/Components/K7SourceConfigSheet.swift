import SwiftUI

/// Configuration sheet for Smart Coordinate Sources:
/// Static Point, Route Playback (`K7RouteEngine` + `K7TravelMode`),
/// Random Jitter (`K7RandomMovement`), and Scheduled Location Switching (`K7ScheduleManager`).
public struct K7SourceConfigSheet: View {
    @EnvironmentObject private var appState: K7AppState
    @Environment(\.dismiss) private var dismiss

    @State private var newRuleLabel: String = ""
    @State private var newRuleTime: Date = Date()

    public init() {}

    public var body: some View {
        NavigationStack {
            ZStack {
                K7Theme.background.ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 16) {
                        Picker("Source Mode", selection: Binding(
                            get: { appState.selectedSourceMode },
                            set: { appState.switchSourceMode(to: $0) }
                        )) {
                            ForEach(K7SourceMode.allCases) { mode in
                                Text(mode.rawValue).tag(mode)
                            }
                        }
                        .pickerStyle(.segmented)

                        switch appState.selectedSourceMode {
                        case .staticPoint:
                            staticSection
                        case .routePlayback:
                            routeSection
                        case .randomJitter:
                            jitterSection
                        case .scheduled:
                            scheduleSection
                        }
                    }
                    .padding(16)
                }
            }
            .navigationTitle("Coordinate Sources")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .foregroundStyle(K7Theme.accentBright)
                }
            }
        }
    }

    // MARK: - Static Point

    private var staticSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionHeader("Static Target", icon: "mappin.and.ellipse")

            Text("Tap or long-press anywhere on the map to reposition the simulated pin. In Virtual Accessory mode, subtle GPS micro-jitter and barometric altitude drift remain active to preserve realistic telemetry.")
                .font(.caption)
                .foregroundStyle(.white.opacity(0.75))

            HStack {
                Text("Current Pin")
                    .foregroundStyle(.white.opacity(0.7))
                Spacer()
                Text(appState.targetCoordinate.formattedString)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.white)
            }

            HStack {
                Text("Altitude")
                    .foregroundStyle(.white.opacity(0.7))
                Slider(
                    value: Binding(
                        get: { appState.targetCoordinate.altitude },
                        set: { newAlt in
                            appState.targetCoordinate.altitude = newAlt
                            appState.activeCoordinate.altitude = newAlt
                        }
                    ),
                    in: -20...1500,
                    step: 1
                )
                .tint(K7Theme.accentBright)
                Text("\(Int(appState.targetCoordinate.altitude))m")
                    .font(.system(.caption, design: .monospaced))
                    .frame(width: 52, alignment: .trailing)
            }
        }
        .padding(14)
        .background(K7Theme.surface, in: RoundedRectangle(cornerRadius: 16))
    }

    // MARK: - Route Playback (K7RouteEngine)

    private var routeSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            sectionHeader("Route Playback (K7RouteEngine)", icon: "point.topleft.down.curvedto.point.bottomright.up")

            // Travel Mode selector
            HStack(spacing: 8) {
                ForEach(K7TravelMode.allCases) { mode in
                    let selected = appState.routeEngine.travelMode == mode
                    Button {
                        appState.routeEngine.travelMode = mode
                    } label: {
                        VStack(spacing: 4) {
                            Image(systemName: mode.systemImage)
                                .font(.system(size: 16, weight: .semibold))
                            Text(mode.rawValue)
                                .font(.system(size: 11, weight: .bold))
                            Text(String(format: "%.0f km/h", mode.speedKmh))
                                .font(.system(size: 9, design: .monospaced))
                                .opacity(0.75)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .foregroundStyle(selected ? .white : .white.opacity(0.7))
                        .background(
                            RoundedRectangle(cornerRadius: 12)
                                .fill(selected ? K7Theme.accent : K7Theme.surfaceElevated)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }

            // Speed multiplier & toggles
            VStack(spacing: 10) {
                HStack {
                    Text("Speed Multiplier")
                        .font(.caption)
                    Spacer()
                    Text(String(format: "%.1fx (%.1f km/h)", appState.routeEngine.speedMultiplier, appState.routeEngine.effectiveSpeed * 3.6))
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(K7Theme.accentBright)
                }
                Slider(
                    value: Binding(
                        get: { appState.routeEngine.speedMultiplier },
                        set: { appState.routeEngine.speedMultiplier = $0 }
                    ),
                    in: 0.5...3.0,
                    step: 0.1
                )
                    .tint(K7Theme.accentBright)

                Toggle("Loop Route", isOn: Binding(
                    get: { appState.routeEngine.loopEnabled },
                    set: { appState.routeEngine.loopEnabled = $0 }
                ))
                    .tint(K7Theme.accentBright)
                Toggle("Ping-Pong Reverse", isOn: Binding(
                    get: { appState.routeEngine.pingPongEnabled },
                    set: { appState.routeEngine.pingPongEnabled = $0 }
                ))
                    .tint(K7Theme.accentBright)
                Toggle("Tap Map to Drop Waypoints", isOn: $appState.isWaypointDropMode)
                    .tint(K7Theme.accentBright)
            }
            .font(.subheadline)

            // Route actions
            HStack(spacing: 10) {
                Button {
                    appState.routeEngine.addWaypoint(appState.targetCoordinate)
                } label: {
                    Label("Add Current Pin", systemImage: "plus.circle.fill")
                        .font(.caption.bold())
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(K7Theme.surfaceElevated, in: RoundedRectangle(cornerRadius: 10))
                }

                Button {
                    Task {
                        await appState.routeEngine.snapToRoads()
                    }
                } label: {
                    if appState.routeEngine.isCalculatingRoadRoute {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                    } else {
                        Label("Snap to Roads", systemImage: "road.lanes")
                            .font(.caption.bold())
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                            .background(K7Theme.accent, in: RoundedRectangle(cornerRadius: 10))
                    }
                }
                .disabled(appState.routeEngine.waypoints.count < 2)
            }
            .foregroundStyle(.white)

            // Waypoints list
            if !appState.routeEngine.waypoints.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Waypoints (\(appState.routeEngine.waypoints.count)) • \(Int(appState.routeEngine.totalDistanceMeters))m")
                            .font(.caption.bold())
                            .foregroundStyle(.white.opacity(0.75))
                        Spacer()
                        Button("Clear", role: .destructive) {
                            appState.routeEngine.clearWaypoints()
                        }
                        .font(.caption.bold())
                    }

                    ForEach(appState.routeEngine.waypoints) { wp in
                        HStack {
                            Text(wp.name)
                                .font(.caption.bold())
                            Spacer()
                            Text(wp.coordinate.formattedString)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.white.opacity(0.7))
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
        }
        .padding(14)
        .background(K7Theme.surface, in: RoundedRectangle(cornerRadius: 16))
    }

    // MARK: - Random Jitter / Movement (K7RandomMovement)

    private var jitterSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            sectionHeader("Random Jitter (K7RandomMovement)", icon: "waveform.path.ecg")

            Text("Generates continuous organic random movement bounded inside a configurable radius around your dropped pin.")
                .font(.caption)
                .foregroundStyle(.white.opacity(0.75))

            VStack(spacing: 8) {
                HStack {
                    Text("Drift Radius")
                    Spacer()
                    Text("\(Int(appState.randomMovement.radiusMeters)) m")
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(K7Theme.accentBright)
                }
                Slider(
                    value: Binding(
                        get: { appState.randomMovement.radiusMeters },
                        set: { appState.randomMovement.radiusMeters = $0 }
                    ),
                    in: 5...250,
                    step: 5
                )
                    .tint(K7Theme.accentBright)

                HStack {
                    Text("Drift Speed")
                    Spacer()
                    Text(String(format: "%.1f m/s", appState.randomMovement.driftSpeedMPS))
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(K7Theme.accentBright)
                }
                Slider(
                    value: Binding(
                        get: { appState.randomMovement.driftSpeedMPS },
                        set: { appState.randomMovement.driftSpeedMPS = $0 }
                    ),
                    in: 0.2...5.0,
                    step: 0.1
                )
                    .tint(K7Theme.accentBright)

                HStack {
                    Text("Update Cadence")
                    Spacer()
                    Text(String(format: "%.2f s", appState.randomMovement.updateInterval))
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(K7Theme.accentBright)
                }
                Slider(
                    value: Binding(
                        get: { appState.randomMovement.updateInterval },
                        set: { appState.randomMovement.updateInterval = $0 }
                    ),
                    in: 0.5...5.0,
                    step: 0.25
                )
                    .tint(K7Theme.accentBright)
            }
            .font(.subheadline)
        }
        .padding(14)
        .background(K7Theme.surface, in: RoundedRectangle(cornerRadius: 16))
    }

    // MARK: - Scheduled Switching (K7ScheduleManager)

    private var scheduleSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            sectionHeader("Scheduled Locations (K7ScheduleManager)", icon: "clock.arrow.2.circlepath")

            VStack(spacing: 10) {
                TextField("Label (e.g. Office, Home)", text: $newRuleLabel)
                    .textFieldStyle(.roundedBorder)

                DatePicker("Switch Time", selection: $newRuleTime, displayedComponents: .hourAndMinute)
                    .tint(K7Theme.accentBright)

                Button {
                    let comps = Calendar.current.dateComponents([.hour, .minute], from: newRuleTime)
                    let label = newRuleLabel.trimmingCharacters(in: .whitespacesAndNewlines)
                    appState.scheduleManager.addRule(
                        label: label.isEmpty ? "Location \(appState.scheduleManager.rules.count + 1)" : label,
                        coordinate: appState.targetCoordinate,
                        hour: comps.hour ?? 9,
                        minute: comps.minute ?? 0
                    )
                    newRuleLabel = ""
                } label: {
                    Label("Save Current Pin as Schedule Rule", systemImage: "calendar.badge.plus")
                        .font(.caption.bold())
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(K7Theme.accent, in: RoundedRectangle(cornerRadius: 10))
                }
            }

            if appState.scheduleManager.rules.isEmpty {
                Text("No scheduled switches configured yet. Drop a pin on the map and save it with a time above.")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.6))
            } else {
                ForEach(appState.scheduleManager.rules) { rule in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(rule.formattedTime)
                                    .font(.system(.subheadline, design: .monospaced).bold())
                                    .foregroundStyle(K7Theme.accentBright)
                                Text(rule.label)
                                    .font(.subheadline.bold())
                                if appState.scheduleManager.activeRuleID == rule.id {
                                    Text("ACTIVE")
                                        .font(.system(size: 9, weight: .bold))
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 2)
                                        .background(K7Theme.statusActive.opacity(0.2), in: Capsule())
                                        .foregroundStyle(K7Theme.statusActive)
                                }
                            }
                            Text(rule.coordinate.formattedString)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.white.opacity(0.65))
                        }

                        Spacer()

                        Button {
                            appState.scheduleManager.toggleRule(rule.id)
                        } label: {
                            Image(systemName: rule.isEnabled ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(rule.isEnabled ? K7Theme.statusActive : .gray)
                        }

                        Button(role: .destructive) {
                            if let idx = appState.scheduleManager.rules.firstIndex(where: { $0.id == rule.id }) {
                                appState.scheduleManager.removeRule(at: IndexSet(integer: idx))
                            }
                        } label: {
                            Image(systemName: "trash")
                                .font(.caption)
                        }
                    }
                    .padding(10)
                    .background(K7Theme.surfaceElevated, in: RoundedRectangle(cornerRadius: 12))
                }
            }
        }
        .padding(14)
        .background(K7Theme.surface, in: RoundedRectangle(cornerRadius: 16))
    }

    private func sectionHeader(_ title: String, icon: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .foregroundStyle(K7Theme.accentBright)
            Text(title)
                .font(.headline)
                .foregroundStyle(.white)
        }
    }
}
