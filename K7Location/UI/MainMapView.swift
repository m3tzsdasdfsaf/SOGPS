import CoreLocation
import MapKit
import SwiftUI

/// Full-screen interactive MapKit (`_MapKit_SwiftUI`) interface.
/// Launches immediately on app startup with tap & long-press pin placement,
/// route overlays, dual engine toggles, Anti-Snapback VPN controls, and source sheets.
public struct MainMapView: View {
    @EnvironmentObject private var appState: K7AppState

    @State private var cameraPosition: MapCameraPosition
    @State private var isSatelliteStyle: Bool = false
    @State private var showSourceSheet: Bool = false
    @State private var showEngineSheet: Bool = false
    @State private var showTunnelSheet: Bool = false
    @State private var showCoordinateInput: Bool = false
    @State private var latInput: String = ""
    @State private var lonInput: String = ""

    public init() {
        let initial = K7SharedDefaults.shared.lastCoordinate
        _cameraPosition = State(
            initialValue: .region(
                MKCoordinateRegion(
                    center: initial.clCoordinate,
                    span: MKCoordinateSpan(latitudeDelta: 0.015, longitudeDelta: 0.015)
                )
            )
        )
    }

    public var body: some View {
        ZStack {
            K7Theme.background
                .ignoresSafeArea()

            // Full-Screen Interactive MapKit View
            MapReader { proxy in
                Map(position: $cameraPosition) {
                    // Random Jitter boundary visualization
                    if appState.selectedSourceMode == .randomJitter {
                        MapCircle(
                            center: appState.targetCoordinate.clCoordinate,
                            radius: appState.randomMovement.radiusMeters
                        )
                        .foregroundStyle(K7Theme.accent.opacity(0.16))
                        .stroke(K7Theme.accentBright.opacity(0.75), lineWidth: 1.5)
                    }

                    // Route polyline & numbered waypoints
                    if appState.selectedSourceMode == .routePlayback {
                        if appState.routeEngine.activePath.count >= 2 {
                            MapPolyline(coordinates: appState.routeEngine.activePath.map(\.clCoordinate))
                                .stroke(
                                    K7Theme.accentBright,
                                    style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round)
                                )
                        }

                        ForEach(Array(appState.routeEngine.waypoints.enumerated()), id: \.element.id) { idx, wp in
                            Annotation(wp.name, coordinate: wp.coordinate.clCoordinate) {
                                ZStack {
                                    Circle()
                                        .fill(K7Theme.background)
                                        .frame(width: 24, height: 24)
                                    Circle()
                                        .strokeBorder(K7Theme.accentBright, lineWidth: 2)
                                        .frame(width: 24, height: 24)
                                    Text("\(idx + 1)")
                                        .font(.system(size: 11, weight: .bold, design: .rounded))
                                        .foregroundStyle(.white)
                                }
                            }
                        }
                    }

                    // Scheduled locations preview pins
                    if appState.selectedSourceMode == .scheduled {
                        ForEach(appState.scheduleManager.rules) { rule in
                            Annotation(rule.label, coordinate: rule.coordinate.clCoordinate) {
                                VStack(spacing: 2) {
                                    Text(rule.formattedTime)
                                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 2)
                                        .background(K7Theme.background.opacity(0.9), in: Capsule())
                                        .foregroundStyle(K7Theme.accentBright)
                                    Image(systemName: "clock.fill")
                                        .font(.system(size: 14))
                                        .foregroundStyle(rule.isEnabled ? K7Theme.accentBright : .gray)
                                }
                            }
                        }
                    }

                    // Primary Target / Simulated Position Pin
                    Annotation(
                        appState.isSimulating ? "Simulated" : "Target",
                        coordinate: appState.activeCoordinate.clCoordinate
                    ) {
                        K7AnimatedPin(isActive: appState.isSimulating)
                    }
                }
                .mapStyle(
                    isSatelliteStyle
                        ? .hybrid(elevation: .realistic)
                        : .standard(elevation: .flat, emphasis: .muted, pointsOfInterest: .all, showsTraffic: false)
                )
                .mapControls {
                    MapCompass()
                    MapScaleView()
                }
                .ignoresSafeArea()
                .onTapGesture(coordinateSpace: .local) { screenPoint in
                    if let coordinate = proxy.convert(screenPoint, from: .local) {
                        appState.selectCoordinate(coordinate, triggerBurst: true)
                    }
                }
                .simultaneousGesture(
                    LongPressGesture(minimumDuration: 0.45)
                        .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .local))
                        .onChanged { value in
                            if case .second(true, let drag?) = value,
                               let coordinate = proxy.convert(drag.startLocation, from: .local) {
                                appState.selectCoordinate(coordinate, triggerBurst: true)
                            }
                        }
                )
            }

            // Floating HUD Overlay
            VStack(spacing: 0) {
                K7TopStatusBar(
                    showEngineSheet: $showEngineSheet,
                    showTunnelSheet: $showTunnelSheet
                )
                .padding(.horizontal, 12)
                .padding(.top, 6)

                HStack {
                    Spacer()
                    Button {
                        isSatelliteStyle.toggle()
                    } label: {
                        Image(systemName: isSatelliteStyle ? "map.fill" : "globe.americas.fill")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 38, height: 38)
                            .k7GlassCard(cornerRadius: 12)
                    }
                    .accessibilityLabel("Toggle Map Style")
                    .padding(.trailing, 14)
                    .padding(.top, 10)
                }

                Spacer()

                K7ControlDock(
                    showSourceSheet: $showSourceSheet,
                    showCoordinateInput: $showCoordinateInput,
                    onCenterTarget: centerOnActiveCoordinate
                )
                .padding(.horizontal, 12)
                .padding(.bottom, 8)
            }
        }
        .sheet(isPresented: $showSourceSheet) {
            K7SourceConfigSheet()
                .environmentObject(appState)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showEngineSheet) {
            K7EngineDetailsSheet()
                .environmentObject(appState)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showTunnelSheet) {
            K7TunnelInspectorSheet()
                .environmentObject(appState)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .alert("Jump to Coordinate", isPresented: $showCoordinateInput) {
            TextField("Latitude (e.g. 35.681236)", text: $latInput)
                .keyboardType(.numbersAndPunctuation)
            TextField("Longitude (e.g. 139.767125)", text: $lonInput)
                .keyboardType(.numbersAndPunctuation)
            Button("Move Pin") {
                if let lat = Double(latInput.trimmingCharacters(in: .whitespaces)),
                   let lon = Double(lonInput.trimmingCharacters(in: .whitespaces)),
                   (-90.0...90.0).contains(lat),
                   (-180.0...180.0).contains(lon) {
                    let coord = CLLocationCoordinate2D(latitude: lat, longitude: lon)
                    appState.selectCoordinate(coord, triggerBurst: true)
                    centerOnActiveCoordinate()
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Enter decimal latitude and longitude.")
        }
        .onChange(of: showCoordinateInput) { _, isPresented in
            if isPresented {
                latInput = String(format: "%.6f", appState.activeCoordinate.latitude)
                lonInput = String(format: "%.6f", appState.activeCoordinate.longitude)
            }
        }
    }

    private func centerOnActiveCoordinate() {
        withAnimation(.easeInOut(duration: 0.35)) {
            cameraPosition = .region(
                MKCoordinateRegion(
                    center: appState.activeCoordinate.clCoordinate,
                    span: MKCoordinateSpan(latitudeDelta: 0.01, longitudeDelta: 0.01)
                )
            )
        }
    }
}

private struct K7AnimatedPin: View {
    let isActive: Bool
    @State private var pulse: Bool = false

    var body: some View {
        ZStack {
            if isActive {
                Circle()
                    .fill(K7Theme.accentBright.opacity(0.32))
                    .frame(width: pulse ? 54 : 26, height: pulse ? 54 : 26)
                    .opacity(pulse ? 0.0 : 0.85)
                    .animation(.easeOut(duration: 1.4).repeatForever(autoreverses: false), value: pulse)
            }

            Circle()
                .fill(K7Theme.background)
                .frame(width: 24, height: 24)
                .shadow(color: K7Theme.accentBright.opacity(0.8), radius: 8)

            Circle()
                .fill(isActive ? K7Theme.statusActive : K7Theme.accentBright)
                .frame(width: 14, height: 14)

            Circle()
                .strokeBorder(.white, lineWidth: 2)
                .frame(width: 22, height: 22)
        }
        .onAppear {
            pulse = true
        }
    }
}
