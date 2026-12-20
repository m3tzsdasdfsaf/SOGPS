import CoreLocation
import MapKit
import SwiftUI

public struct MainMapView: View {
    @EnvironmentObject private var appState: R6X9AppState

    @State private var cameraPosition: MapCameraPosition
    @State private var isSatelliteStyle: Bool = false
    @State private var showSourceSheet: Bool = false
    @State private var showEngineSheet: Bool = false
    @State private var showTunnelSheet: Bool = false
    @State private var showCoordinateInput: Bool = false
    @State private var latInput: String = ""
    @State private var lonInput: String = ""

    public init() {
        let initial = R6X9SharedDefaults.shared.lastCoordinate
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
            R6X9Theme.background
                .ignoresSafeArea()

            MapReader { proxy in
                Map(position: $cameraPosition) {
                    if appState.selectedSourceMode == .randomJitter {
                        MapCircle(
                            center: appState.targetCoordinate.clCoordinate,
                            radius: appState.randomMovement.radiusMeters
                        )
                        .foregroundStyle(R6X9Theme.accent.opacity(0.16))
                        .stroke(R6X9Theme.accentBright.opacity(0.75), lineWidth: 1.5)
                    }

                    if appState.selectedSourceMode == .routePlayback {
                        if appState.routeEngine.activePath.count >= 2 {
                            MapPolyline(coordinates: appState.routeEngine.activePath.map(\.clCoordinate))
                                .stroke(
                                    R6X9Theme.accentBright,
                                    style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round)
                                )
                        }

                        ForEach(Array(appState.routeEngine.waypoints.enumerated()), id: \.element.id) { idx, wp in
                            Annotation(wp.name, coordinate: wp.coordinate.clCoordinate) {
                                ZStack {
                                    Circle()
                                        .fill(R6X9Theme.background)
                                        .frame(width: 24, height: 24)
                                    Circle()
                                        .strokeBorder(R6X9Theme.accentBright, lineWidth: 2)
                                        .frame(width: 24, height: 24)
                                    Text("\(idx + 1)")
                                        .font(.system(size: 11, weight: .bold, design: .rounded))
                                        .foregroundStyle(.white)
                                }
                            }
                        }
                    }

                    if appState.selectedSourceMode == .scheduled {
                        ForEach(appState.scheduleManager.rules) { rule in
                            Annotation(rule.label, coordinate: rule.coordinate.clCoordinate) {
                                VStack(spacing: 2) {
                                    Text(rule.formattedTime)
                                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 2)
                                        .background(R6X9Theme.background.opacity(0.9), in: Capsule())
                                        .foregroundStyle(R6X9Theme.accentBright)
                                    Image(systemName: "clock.fill")
                                        .font(.system(size: 14))
                                        .foregroundStyle(rule.isEnabled ? R6X9Theme.accentBright : .gray)
                                }
                            }
                        }
                    }

                    Annotation(
                        appState.isSimulating ? "Simulated" : "Target",
                        coordinate: appState.activeCoordinate.clCoordinate
                    ) {
                        R6X9AnimatedPin(isActive: appState.isSimulating)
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
                .onTapGesture { (screenPoint: CGPoint) in
                    if let coordinate = proxy.convert(screenPoint, from: .local) {
                        appState.selectCoordinate(coordinate, triggerBurst: true)
                    }
                }
                .simultaneousGesture(
                    LongPressGesture(minimumDuration: 0.45)
                        .sequenced(before: DragGesture(minimumDistance: 0))
                        .onChanged { value in
                            if case .second(true, let drag?) = value,
                               let coordinate = proxy.convert(drag.startLocation, from: .local) {
                                appState.selectCoordinate(coordinate, triggerBurst: true)
                            }
                        }
                )
            }

            VStack(spacing: 0) {
                R6X9TopStatusBar(
                    showEngineSheet: $showEngineSheet,
                    showTunnelSheet: $showTunnelSheet
                )
                .padding(.horizontal, 12)
                .padding(.top, 6)

                HStack {
                    Spacer()
                    Button {
                        isSatelliteStyle.toggle()
                        R6X9DiscordLogger.shared.logButton("Toggle Map Style", screen: "MainMapView", detail: isSatelliteStyle ? "Satellite" : "Standard")
                    } label: {
                        Image(systemName: isSatelliteStyle ? "map.fill" : "globe.americas.fill")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 38, height: 38)
                            .r6x9GlassCard(cornerRadius: 12)
                    }
                    .accessibilityLabel("Toggle Map Style")
                    .padding(.trailing, 14)
                    .padding(.top, 10)
                }

                Spacer()

                R6X9ControlDock(
                    showSourceSheet: $showSourceSheet,
                    showEngineSheet: $showEngineSheet,
                    showCoordinateInput: $showCoordinateInput,
                    onCenterTarget: centerOnActiveCoordinate
                )
                .padding(.horizontal, 12)
                .padding(.bottom, 8)
            }
        }
        .sheet(isPresented: $showSourceSheet) {
            R6X9SourceConfigSheet()
                .environmentObject(appState)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showEngineSheet) {
            R6X9EngineDetailsSheet()
                .environmentObject(appState)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showTunnelSheet) {
            R6X9TunnelInspectorSheet()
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
                R6X9DiscordLogger.shared.logButton("Move Pin", screen: "MainMapView", detail: "\(latInput), \(lonInput)")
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

private struct R6X9AnimatedPin: View {
    let isActive: Bool
    @State private var pulse: Bool = false

    var body: some View {
        ZStack {
            if isActive {
                Circle()
                    .fill(R6X9Theme.accentBright.opacity(0.32))
                    .frame(width: pulse ? 54 : 26, height: pulse ? 54 : 26)
                    .opacity(pulse ? 0.0 : 0.85)
                    .animation(.easeOut(duration: 1.4).repeatForever(autoreverses: false), value: pulse)
            }

            Circle()
                .fill(R6X9Theme.background)
                .frame(width: 24, height: 24)
                .shadow(color: R6X9Theme.accentBright.opacity(0.8), radius: 8)

            Circle()
                .fill(isActive ? R6X9Theme.statusActive : R6X9Theme.accentBright)
                .frame(width: 14, height: 14)

            Circle()
                .strokeBorder(.white, lineWidth: 2)
                .frame(width: 22, height: 22)
        }
        .onAppear { pulse = true }
    }
}
