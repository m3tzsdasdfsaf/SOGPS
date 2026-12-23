//
//  MainMapView.swift
//  r6x9
//

import CoreLocation
import MapKit
import SwiftUI
import UniformTypeIdentifiers

private enum R6X9MapStyleMode: Int, CaseIterable {
    case standard = 0
    case satellite = 1
    case hybrid = 2

    func next() -> R6X9MapStyleMode {
        let all = Self.allCases
        return all[(rawValue + 1) % all.count]
    }

    var iconName: String {
        switch self {
        case .standard: return "map.fill"
        case .satellite: return "globe.americas.fill"
        case .hybrid: return "square.3.layers.3d.top.filled"
        }
    }

    var labelKey: R6X9TextKey {
        switch self {
        case .standard: return .mapStyleStandard
        case .satellite: return .mapStyleSatellite
        case .hybrid: return .mapStyleHybrid
        }
    }

    /// Uses fast `.flat` elevation across all modes so Apple MapKit tiles load rapidly and reliably.
    var mapStyle: MapStyle {
        switch self {
        case .standard:
            return .standard(elevation: .flat, emphasis: .automatic, pointsOfInterest: .all, showsTraffic: false)
        case .satellite:
            return .imagery(elevation: .flat)
        case .hybrid:
            return .hybrid(elevation: .flat)
        }
    }
}

public struct MainMapView: View {
    @EnvironmentObject private var appState: R6X9AppState
    @EnvironmentObject private var loc: R6X9Localization

    @StateObject private var smartSearch = R6X9SmartPlaceSearch()
    @FocusState private var isSearchFocused: Bool

    @State private var cameraPosition: MapCameraPosition
    @State private var mapStyleMode: R6X9MapStyleMode = .standard
    @State private var hasAutoCenteredRealLocation: Bool = false
    @State private var showSettingsSheet: Bool = false
    @State private var showSavedSheet: Bool = false
    @State private var showManualCoordSheet: Bool = false
    @State private var showGPXImporter: Bool = false
    @State private var showSaveAlert: Bool = false
    @State private var saveNameInput: String = ""
    @State private var toastMessage: String?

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

    private var hasActiveSearchOverlay: Bool {
        isSearchFocused || !smartSearch.results.isEmpty || smartSearch.errorMessage != nil || smartSearch.noResultsFound
    }

    public var body: some View {
        ZStack {
            R6X9Theme.background.ignoresSafeArea()

            MapReader { proxy in
                Map(position: $cameraPosition) {
                    // Show user's real GPS location while simulation is idle
                    if !appState.isSimulating {
                        UserAnnotation()
                    }

                    if appState.destinationCoordinate != nil, appState.routeEngine.activePath.count >= 2 {
                        MapPolyline(coordinates: appState.routeEngine.activePath.map(\.clCoordinate))
                            .stroke(
                                R6X9Theme.accentBright,
                                style: StrokeStyle(
                                    lineWidth: 4.5,
                                    lineCap: .round,
                                    lineJoin: .round,
                                    dash: appState.routeEngine.pathMode == .direct ? [8, 6] : []
                                )
                            )
                    }

                    if appState.destinationCoordinate != nil {
                        Annotation(loc.t(.pinStartLabel), coordinate: appState.targetCoordinate.clCoordinate) {
                            R6X9EndpointBadge(letter: "A", color: R6X9Theme.accent)
                        }
                    }

                    if let dest = appState.destinationCoordinate {
                        Annotation(loc.t(.pinEndLabel), coordinate: dest.clCoordinate) {
                            R6X9EndpointBadge(letter: "B", color: R6X9Theme.statusDanger)
                        }
                    }

                    if let pending = appState.pendingCoordinate {
                        Annotation(loc.t(.targetPinLabel), coordinate: pending.clCoordinate) {
                            R6X9PendingPin()
                        }
                    }

                    Annotation(
                        appState.isSimulating ? loc.t(.simulatedPinLabel) : loc.t(.targetPinLabel),
                        coordinate: appState.activeCoordinate.clCoordinate
                    ) {
                        R6X9AnimatedPin(
                            isActive: appState.isSimulating,
                            vehicleIcon: appState.destinationCoordinate != nil ? appState.routeEngine.vehicleType.systemImage : nil
                        )
                    }
                }
                .mapStyle(mapStyleMode.mapStyle)
                .mapControls {
                    MapCompass()
                    MapScaleView()
                }
                .ignoresSafeArea()
                .onTapGesture { (screenPoint: CGPoint) in
                    if hasActiveSearchOverlay {
                        dismissSearchOverlay()
                        return
                    }
                    if let coordinate = proxy.convert(screenPoint, from: .local) {
                        R6X9Theme.hapticLight()
                        appState.selectCoordinate(coordinate, triggerBurst: true, deferIfSimulating: true)
                    }
                }
                .simultaneousGesture(
                    LongPressGesture(minimumDuration: 0.45)
                        .sequenced(before: DragGesture(minimumDistance: 0))
                        .onChanged { value in
                            guard !hasActiveSearchOverlay else { return }
                            if case .second(true, let drag?) = value,
                               let coordinate = proxy.convert(drag.startLocation, from: .local) {
                                R6X9Theme.hapticMedium()
                                appState.selectCoordinate(coordinate, triggerBurst: true, deferIfSimulating: false)
                            }
                        }
                )
            }

            // Minimalist Floating HUD
            VStack(spacing: 8) {
                R6X9TopStatusBar(showSettingsSheet: $showSettingsSheet)
                    .padding(.horizontal, 12)
                    .padding(.top, 6)

                smartSearchBar
                    .padding(.horizontal, 12)

                // Sleek Mode Pill + Clean Right-Side Tool Rail (No Bluetooth, No VPN button)
                HStack(alignment: .top, spacing: 8) {
                    modeSwitcherPill

                    Spacer()

                    VStack(spacing: 8) {
                        R6X9HUDIconButton(
                            systemName: mapStyleMode.iconName,
                            tint: R6X9Theme.accentBright,
                            isHighlighted: mapStyleMode != .standard
                        ) {
                            mapStyleMode = mapStyleMode.next()
                            showToast("\(loc.t(.mapStyle)): \(loc.t(mapStyleMode.labelKey))")
                        }

                        if !appState.isSimulating {
                            R6X9HUDIconButton(
                                systemName: "location.fill",
                                tint: R6X9Theme.statusInfo,
                                isHighlighted: appState.accessoryManager.lastKnownRealLocation != nil
                            ) {
                                centerOnRealLocation()
                            }
                        }

                        R6X9HUDIconButton(
                            systemName: "number.square.fill",
                            tint: R6X9Theme.accentBright
                        ) {
                            showManualCoordSheet = true
                        }

                        R6X9HUDIconButton(
                            systemName: "doc.badge.arrow.up",
                            tint: R6X9Theme.statusInfo
                        ) {
                            showGPXImporter = true
                        }
                    }
                }
                .padding(.horizontal, 12)

                if let toast = toastMessage {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(R6X9Theme.statusActive)
                        Text(toast)
                            .font(.system(size: 12, weight: .bold, design: .rounded))
                            .foregroundStyle(.white)
                    }
                    .padding(.horizontal, 13)
                    .padding(.vertical, 7.5)
                    .r6x9GlassCard(cornerRadius: 16, highlightAccent: true)
                    .transition(.opacity.combined(with: .scale))
                }

                Spacer()

                // Floating 360° Virtual Joystick when Joystick mode is active
                if appState.selectedSourceMode == .joystick {
                    HStack {
                        Spacer()
                        R6X9JoystickPadView(
                            headingDegrees: appState.joystickDriver.headingDegrees,
                            isMoving: appState.joystickDriver.isMoving,
                            isCruiseLocked: appState.joystickDriver.isCruiseLocked
                        ) { magnitude, heading in
                            appState.joystickDriver.setInput(magnitude: magnitude, headingDegrees: heading)
                        }
                        Spacer()
                    }
                    .padding(.bottom, 4)
                    .transition(.scale.combined(with: .opacity))
                }

                R6X9ControlDock(
                    onTapSave: {
                        saveNameInput = ""
                        showSaveAlert = true
                    },
                    onTapSaved: {
                        showSavedSheet = true
                    },
                    onCenterTarget: centerOnActiveCoordinate,
                    onCopyCoordinate: {
                        showToast(loc.t(.coordinatesCopiedToast))
                    }
                )
                .padding(.horizontal, 12)
                .padding(.bottom, 8)
            }
        }
        .onAppear {
            if !appState.isSimulating {
                appState.accessoryManager.startRealLocationPreview()
                if let real = appState.accessoryManager.lastKnownRealLocation, !hasAutoCenteredRealLocation {
                    hasAutoCenteredRealLocation = true
                    frameCamera(to: real.clCoordinate, spanDelta: 0.015)
                }
            }
        }
        .onDisappear {
            appState.accessoryManager.stopRealLocationPreview()
        }
        .onChange(of: appState.accessoryManager.lastKnownRealLocation) { _, newReal in
            guard let newReal, !appState.isSimulating, !hasAutoCenteredRealLocation else { return }
            hasAutoCenteredRealLocation = true
            frameCamera(to: newReal.clCoordinate, spanDelta: 0.015)
        }
        .onChange(of: appState.isSimulating) { _, simulating in
            if simulating {
                centerOnActiveCoordinate()
            } else {
                appState.accessoryManager.startRealLocationPreview()
            }
        }
        .sheet(isPresented: $showSavedSheet) {
            R6X9SavedLocationsSheet { saved in
                jumpTo(saved.coordinate)
            }
            .environmentObject(appState)
            .environmentObject(loc)
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showSettingsSheet) {
            R6X9TunnelInspectorSheet()
                .environmentObject(appState)
                .environmentObject(loc)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showManualCoordSheet) {
            R6X9ManualCoordinateSheet { coord in
                frameCamera(to: coord.clCoordinate)
            }
            .environmentObject(appState)
            .environmentObject(loc)
            .presentationDetents([.medium])
            .presentationDragIndicator(.visible)
        }
        .fileImporter(
            isPresented: $showGPXImporter,
            allowedContentTypes: [.xml, .data, .item],
            allowsMultipleSelection: false
        ) { result in
            if case .success(let urls) = result, let url = urls.first {
                if appState.importGPX(from: url) {
                    frameCamera(to: appState.activeCoordinate.clCoordinate)
                    showToast(loc.t(.gpxImportedToast))
                } else {
                    showToast(loc.t(.gpxImportFailedToast))
                }
            }
        }
        .alert(loc.t(.saveDialogTitle), isPresented: $showSaveAlert) {
            TextField(loc.t(.saveNamePlaceholder), text: $saveNameInput)
            Button(loc.t(.saveAction)) {
                appState.savedLocations.save(name: saveNameInput, coordinate: appState.pendingCoordinate ?? appState.activeCoordinate)
                saveNameInput = ""
                showToast(loc.t(.locationSavedBanner))
            }
            Button(loc.t(.cancelAction), role: .cancel) {
                saveNameInput = ""
            }
        } message: {
            Text(loc.t(.saveDialogMessage))
        }
    }

    // MARK: - Mode Switcher Pill (Pin | Route | Joystick)

    private var modeSwitcherPill: some View {
        HStack(spacing: 3) {
            modeChip(mode: .staticPoint, icon: "mappin", title: loc.t(.modePin))
            modeChip(mode: .routePlayback, icon: "point.topleft.down.curvedto.point.bottomright.up", title: loc.t(.modeRoute))
            modeChip(mode: .joystick, icon: "gamecontroller.fill", title: loc.t(.modeJoystick))
        }
        .padding(4)
        .r6x9GlassCard(cornerRadius: 15)
        .contentShape(Rectangle())
        .onTapGesture {}
    }

    private func modeChip(mode: R6X9SourceMode, icon: String, title: String) -> some View {
        let selected = appState.selectedSourceMode == mode
        return Button {
            R6X9Theme.hapticLight()
            withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                appState.switchSourceMode(to: mode)
                if mode == .routePlayback && appState.destinationCoordinate == nil {
                    appState.beginPickingDestination()
                } else {
                    appState.cancelPickingDestination()
                }
            }
        } label: {
            HStack(spacing: 4.5) {
                Image(systemName: icon)
                    .font(.system(size: 10.5, weight: .bold))
                Text(title)
                    .font(.system(size: 11, weight: .bold, design: .rounded))
                    .lineLimit(1)
            }
            .foregroundStyle(selected ? .white : .white.opacity(0.68))
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(selected ? R6X9Theme.accent : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Smart Search Bar & Dropdown

    private var smartSearchBar: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                Button {
                    if smartSearch.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        isSearchFocused = true
                    } else {
                        submitSmartSearch()
                    }
                } label: {
                    Image(systemName: appState.isPickingDestination ? "flag.checkered" : "magnifyingglass")
                        .font(.system(size: 13.5, weight: .bold))
                        .foregroundStyle(R6X9Theme.accentBright)
                        .frame(width: 26, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(loc.t(.searchButtonLabel))

                TextField(
                    appState.isPickingDestination ? loc.t(.pickDestinationHint) : loc.t(.searchPlaceholder),
                    text: $smartSearch.query
                )
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.white)
                .focused($isSearchFocused)
                .submitLabel(.search)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .onChange(of: smartSearch.query) { _, newValue in
                    smartSearch.onQueryChanged(newValue)
                }
                .onSubmit {
                    submitSmartSearch()
                }

                if smartSearch.isSearching {
                    ProgressView().tint(R6X9Theme.accentBright).scaleEffect(0.78).padding(.horizontal, 4)
                } else if !smartSearch.query.isEmpty {
                    Button {
                        smartSearch.clear()
                        isSearchFocused = false
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 15))
                            .foregroundStyle(.white.opacity(0.5))
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(.plain)

                    Button {
                        submitSmartSearch()
                    } label: {
                        Text(loc.t(.searchButtonLabel))
                            .font(.system(size: 11, weight: .bold, design: .rounded))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5.5)
                            .background(R6X9Theme.primaryGradient, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7.5)
            .r6x9GlassCard(cornerRadius: 15, highlightAccent: isSearchFocused)
            .contentShape(Rectangle())
            .onTapGesture { isSearchFocused = true }

            if smartSearch.errorMessage != nil {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.circle.fill").foregroundStyle(R6X9Theme.statusWarning)
                    Text(loc.t(.googleLinkError)).font(.system(size: 11, weight: .medium)).foregroundStyle(.white.opacity(0.9))
                    Spacer()
                }
                .padding(.horizontal, 12).padding(.vertical, 8.5)
                .r6x9GlassCard(cornerRadius: 13)
                .onTapGesture {}
            } else if smartSearch.noResultsFound && !smartSearch.isSearching {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.white.opacity(0.55))
                    Text(loc.t(.noSearchResults)).font(.system(size: 11, weight: .medium)).foregroundStyle(.white.opacity(0.78))
                    Spacer()
                }
                .padding(.horizontal, 12).padding(.vertical, 8.5)
                .r6x9GlassCard(cornerRadius: 13)
                .onTapGesture {}
            } else if !smartSearch.results.isEmpty {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(smartSearch.results) { result in
                            Button {
                                jumpTo(result.coordinate)
                                smartSearch.clear()
                                isSearchFocused = false
                            } label: {
                                HStack(spacing: 10) {
                                    ZStack {
                                        Circle().fill(R6X9Theme.accent.opacity(0.22)).frame(width: 28, height: 28)
                                        Image(systemName: result.isDirectCoordinate ? "location.north.circle.fill" : "mappin.and.ellipse")
                                            .font(.system(size: 13, weight: .semibold))
                                            .foregroundStyle(R6X9Theme.accentBright)
                                    }

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(result.isDirectCoordinate ? loc.t(.coordinatesDetected) : result.title)
                                            .font(.system(size: 13, weight: .bold, design: .rounded))
                                            .foregroundStyle(.white)
                                            .lineLimit(1)
                                        Text(result.isDirectCoordinate ? result.title : result.subtitle)
                                            .font(.system(size: 11, design: result.isDirectCoordinate ? .monospaced : .default))
                                            .foregroundStyle(.white.opacity(0.6))
                                            .lineLimit(1)
                                    }

                                    Spacer()

                                    Image(systemName: loc.language == .ar ? "chevron.left" : "chevron.right")
                                        .font(.system(size: 11, weight: .bold))
                                        .foregroundStyle(.white.opacity(0.4))
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 9.5)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            if result.id != smartSearch.results.last?.id {
                                Divider().background(Color.white.opacity(0.08)).padding(.horizontal, 12)
                            }
                        }
                    }
                }
                .frame(maxHeight: 220)
                .r6x9GlassCard(cornerRadius: 15)
                .onTapGesture {}
            }
        }
    }

    // MARK: - Actions

    private func submitSmartSearch() {
        isSearchFocused = false
        Task {
            if let coordinate = await smartSearch.submitSearch() {
                jumpTo(coordinate)
                smartSearch.clear()
            }
        }
    }

    private func jumpTo(_ coordinate: R6X9Coordinate) {
        let wasPickingDest = appState.isPickingDestination
        appState.selectCoordinate(coordinate.clCoordinate, triggerBurst: true, deferIfSimulating: false)
        if wasPickingDest {
            frameCamera(to: coordinate.clCoordinate)
        } else {
            centerOnActiveCoordinate()
        }
    }

    private func dismissSearchOverlay() {
        isSearchFocused = false
        if !smartSearch.results.isEmpty || smartSearch.errorMessage != nil || smartSearch.noResultsFound {
            smartSearch.clear()
        }
    }

    private func showToast(_ text: String) {
        withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
            toastMessage = text
        }
        Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            withAnimation(.easeInOut(duration: 0.25)) {
                if toastMessage == text {
                    toastMessage = nil
                }
            }
        }
    }

    private func centerOnRealLocation() {
        appState.accessoryManager.startRealLocationPreview()
        if let real = appState.accessoryManager.lastKnownRealLocation {
            frameCamera(to: real.clCoordinate, spanDelta: 0.012)
            showToast(loc.t(.realLocationLabel))
        } else {
            appState.accessoryManager.requestOneShotRealLocation()
        }
    }

    private func frameCamera(to coordinate: CLLocationCoordinate2D, spanDelta: CLLocationDegrees = 0.02) {
        withAnimation(.easeInOut(duration: 0.35)) {
            cameraPosition = .region(
                MKCoordinateRegion(
                    center: coordinate,
                    span: MKCoordinateSpan(latitudeDelta: spanDelta, longitudeDelta: spanDelta)
                )
            )
        }
    }

    private func centerOnActiveCoordinate() {
        let target = appState.pendingCoordinate ?? appState.activeCoordinate
        frameCamera(to: target.clCoordinate, spanDelta: 0.01)
    }
}

private struct R6X9EndpointBadge: View {
    let letter: String
    let color: Color

    var body: some View {
        ZStack {
            Circle().fill(color).frame(width: 26, height: 26).shadow(color: color.opacity(0.6), radius: 6)
            Circle().strokeBorder(.white, lineWidth: 1.8).frame(width: 26, height: 26)
            Text(letter).font(.system(size: 11.5, weight: .heavy, design: .rounded)).foregroundStyle(.white)
        }
    }
}

private struct R6X9PendingPin: View {
    var body: some View {
        ZStack {
            Circle().fill(R6X9Theme.background).frame(width: 24, height: 24)
            Circle().fill(R6X9Theme.statusWarning).frame(width: 13, height: 13)
            Circle().strokeBorder(.white, lineWidth: 1.8).frame(width: 22, height: 22)
        }
        .shadow(color: R6X9Theme.statusWarning.opacity(0.65), radius: 7)
    }
}

private struct R6X9AnimatedPin: View {
    let isActive: Bool
    let vehicleIcon: String?
    @State private var pulse: Bool = false

    var body: some View {
        ZStack {
            if isActive {
                Circle()
                    .fill((isActive ? R6X9Theme.statusActive : R6X9Theme.accentBright).opacity(0.3))
                    .frame(width: pulse ? 54 : 24, height: pulse ? 54 : 24)
                    .opacity(pulse ? 0.0 : 0.85)
                    .animation(.easeOut(duration: 1.4).repeatForever(autoreverses: false), value: pulse)
            }

            if let vehicleIcon {
                ZStack {
                    Circle().fill(R6X9Theme.background).frame(width: 34, height: 34)
                        .shadow(color: (isActive ? R6X9Theme.statusActive : R6X9Theme.accentBright).opacity(0.75), radius: 8)
                    Circle().strokeBorder(isActive ? R6X9Theme.statusActive : R6X9Theme.accentBright, lineWidth: 2)
                        .frame(width: 34, height: 34)
                    Image(systemName: vehicleIcon).font(.system(size: 14, weight: .bold)).foregroundStyle(.white)
                }
            } else {
                Circle().fill(R6X9Theme.background).frame(width: 26, height: 26)
                    .shadow(color: (isActive ? R6X9Theme.statusActive : R6X9Theme.accentBright).opacity(0.75), radius: 8)
                Circle().fill(isActive ? R6X9Theme.statusActive : R6X9Theme.accentBright).frame(width: 14, height: 14)
                Circle().strokeBorder(.white, lineWidth: 2).frame(width: 24, height: 24)
            }
        }
        .onAppear { pulse = true }
    }
}
