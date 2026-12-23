//
//  MainMapView.swift
//  r6x9
//

import CoreLocation
import MapKit
import SwiftUI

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
    @Namespace private var modePillNS

    @State private var cameraPosition: MapCameraPosition
    @State private var mapStyleMode: R6X9MapStyleMode = .standard
    @State private var hasAutoCenteredRealLocation: Bool = false
    @State private var isZenMode: Bool = false
    @State private var showSettingsSheet: Bool = false
    @State private var showSavedSheet: Bool = false
    @State private var showManualCoordSheet: Bool = false
    @State private var showSaveSheet: Bool = false
    @State private var saveNameInput: String = ""
    @State private var saveCategorySelection: R6X9FavoriteCategory = .favorites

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

    private var displayedPinCoordinate: R6X9Coordinate {
        appState.accessoryManager.stepTransitionProgress?.currentCoordinate ?? appState.activeCoordinate
    }

    public var body: some View {
        ZStack {
            R6X9Theme.backgroundPure.ignoresSafeArea()

            MapReader { proxy in
                Map(position: $cameraPosition) {
                    if !appState.isSimulating && !appState.isConnectingOrPreparing {
                        UserAnnotation()
                    }

                    if appState.destinationCoordinate != nil, appState.routeEngine.activePath.count >= 2 {
                        MapPolyline(coordinates: appState.routeEngine.activePath.map(\.clCoordinate))
                            .stroke(
                                R6X9Theme.accentBright,
                                style: StrokeStyle(
                                    lineWidth: 4.0,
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
                        coordinate: displayedPinCoordinate.clCoordinate
                    ) {
                        R6X9AnimatedPin(
                            isSimulating: appState.isSimulating,
                            isVerifiedLocked: appState.accessoryManager.isVerifiedLocked,
                            headingDegrees: appState.liveHeadingDegrees,
                            showDirectionArrow: appState.accessoryManager.isTransitioning || (appState.selectedSourceMode == .joystick && appState.joystickDriver.isMoving),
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

            // Floating Dark Purple Glass HUD (hidden cleanly in Zen Mode)
            VStack(spacing: 7) {
                // Dynamic Island Style Top Toast
                if let toast = appState.toastEvent {
                    dynamicIslandToast(toast)
                        .padding(.top, 4)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }

                if !isZenMode {
                    R6X9TopStatusBar(
                        showSettingsSheet: $showSettingsSheet,
                        isZenMode: $isZenMode,
                        onResetToReal: handleResetToRealLocation
                    )
                    .padding(.horizontal, 12)
                    .padding(.top, appState.toastEvent == nil ? 6 : 0)

                    smartSearchBar
                        .padding(.horizontal, 12)

                    // Recent Locations quick chips (last 5)
                    if !appState.savedLocations.recentItems.isEmpty && !hasActiveSearchOverlay {
                        recentLocationChips
                    }

                    // Mode Switcher Pill (matchedGeometryEffect) + Slimmer Vertical Glass Pill
                    HStack(alignment: .top, spacing: 8) {
                        modeSwitcherPill

                        Spacer()

                        verticalGlassToolPill
                    }
                    .padding(.horizontal, 12)
                }

                Spacer()

                if !isZenMode {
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
                            saveCategorySelection = .favorites
                            showSaveSheet = true
                        },
                        onTapSaved: {
                            showSavedSheet = true
                        },
                        onCenterTarget: centerOnActiveCoordinate,
                        onCopyCoordinate: {
                            appState.showToast(icon: "doc.on.doc.fill", message: loc.t(.coordinatesCopiedToast))
                        }
                    )
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8)
                } else {
                    // Zen Mode restore pill anchored neatly at bottom-right corner
                    HStack {
                        Spacer()
                        Button {
                            R6X9Theme.hapticSoft()
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                                isZenMode = false
                            }
                            appState.showToast(icon: "eye.fill", message: loc.t(.zenModeOffToast))
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "eye.fill")
                                    .font(.system(size: 13, weight: .bold))
                                    .foregroundStyle(R6X9Theme.accentBright)
                                Text("r6x9")
                                    .font(.system(size: 12, weight: .heavy, design: .rounded))
                                    .foregroundStyle(R6X9Theme.textPrimary)
                            }
                            .padding(.horizontal, 13)
                            .padding(.vertical, 9)
                            .r6x9GlassCard(cornerRadius: 18, highlightAccent: true)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 14)
                    .padding(.bottom, 12)
                }
            }
            .environment(\.layoutDirection, .leftToRight)
        }
        .environment(\.layoutDirection, .leftToRight)
        .onAppear {
            if !appState.isSimulating && !appState.isConnectingOrPreparing {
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
            guard let newReal, !appState.isSimulating, !appState.isConnectingOrPreparing, !hasAutoCenteredRealLocation else { return }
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
        .onChange(of: appState.deepLinkJumpCoordinate) { _, newCoord in
            guard let newCoord else { return }
            frameCamera(to: newCoord.clCoordinate, spanDelta: 0.015)
        }
        .sheet(isPresented: $showSavedSheet) {
            R6X9SavedLocationsSheet { saved in
                jumpTo(saved.coordinate, recentLabel: saved.name)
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
        .sheet(isPresented: $showSaveSheet) {
            saveFavoriteSheet
                .presentationDetents([.height(290)])
                .presentationDragIndicator(.visible)
        }
    }

    // MARK: - Dynamic Island Style Top Toast

    private func dynamicIslandToast(_ toast: R6X9ToastEvent) -> some View {
        HStack(spacing: 7) {
            Image(systemName: toast.icon)
                .font(.system(size: 12.5, weight: .bold))
                .foregroundStyle(toast.isPositive ? R6X9Theme.statusActive : R6X9Theme.statusWarning)
            Text(toast.message)
                .font(.system(size: 12, weight: .bold, design: .rounded))
                .foregroundStyle(R6X9Theme.textPrimary)
                .lineLimit(1)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .background(
            Capsule()
                .fill(Color.black.opacity(0.92))
                .overlay(Capsule().fill(R6X9Theme.surface.opacity(0.55)))
        )
        .overlay(
            Capsule()
                .strokeBorder(R6X9Theme.glassBorderGradient, lineWidth: 0.6)
        )
        .shadow(color: R6X9Theme.accentBright.opacity(0.28), radius: 12, y: 4)
    }

    // MARK: - Slimmer Vertical Glass Tool Pill

    private var verticalGlassToolPill: some View {
        VStack(spacing: 0) {
            verticalToolIcon(
                systemName: mapStyleMode.iconName,
                tint: mapStyleMode != .standard ? R6X9Theme.accentBright : R6X9Theme.textPrimary
            ) {
                mapStyleMode = mapStyleMode.next()
                appState.showToast(
                    icon: mapStyleMode.iconName,
                    message: "\(loc.t(.mapStyle)): \(loc.t(mapStyleMode.labelKey))"
                )
            }

            if !appState.isSimulating {
                Divider().background(R6X9Theme.accentBright.opacity(0.18)).frame(width: 22)
                verticalToolIcon(
                    systemName: "location.fill",
                    tint: appState.accessoryManager.lastKnownRealLocation != nil ? R6X9Theme.accentBright : R6X9Theme.textSecondary
                ) {
                    centerOnRealLocation()
                }
            }

            Divider().background(R6X9Theme.accentBright.opacity(0.18)).frame(width: 22)

            verticalToolIcon(
                systemName: "number.square.fill",
                tint: R6X9Theme.accentBright
            ) {
                showManualCoordSheet = true
            }
        }
        .padding(.vertical, 4)
        .frame(width: 38)
        .background(
            Capsule()
                .fill(.ultraThinMaterial)
                .overlay(Capsule().fill(R6X9Theme.surface.opacity(0.75)))
        )
        .overlay(
            Capsule()
                .strokeBorder(R6X9Theme.glassBorderGradient, lineWidth: 0.5)
        )
        .shadow(color: Color.black.opacity(0.5), radius: 10, y: 4)
    }

    private func verticalToolIcon(systemName: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button {
            R6X9Theme.hapticLight()
            action()
        } label: {
            Image(systemName: systemName)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 36, height: 34)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Recent Locations Quick Chips (Last 5)

    private var recentLocationChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(appState.savedLocations.recentItems) { item in
                    Button {
                        R6X9Theme.hapticSoft()
                        jumpTo(item.coordinate, recentLabel: item.label)
                    } label: {
                        HStack(spacing: 4.5) {
                            Image(systemName: "clock.arrow.circlepath")
                                .font(.system(size: 9.5, weight: .bold))
                                .foregroundStyle(R6X9Theme.accentBright)
                            Text(item.label)
                                .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                                .foregroundStyle(R6X9Theme.textPrimary)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 9.5)
                        .padding(.vertical, 5.5)
                        .background(
                            Capsule()
                                .fill(.ultraThinMaterial)
                                .overlay(Capsule().fill(R6X9Theme.surface.opacity(0.75)))
                        )
                        .overlay(Capsule().strokeBorder(R6X9Theme.glassBorderGradient, lineWidth: 0.5))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
        }
    }

    // MARK: - Mode Switcher Pill (matchedGeometryEffect + .soft haptic)

    private var modeSwitcherPill: some View {
        HStack(spacing: 2) {
            modeChip(mode: .staticPoint, icon: "mappin", title: loc.t(.modePin))
            modeChip(mode: .routePlayback, icon: "point.topleft.down.curvedto.point.bottomright.up", title: loc.t(.modeRoute))
            modeChip(mode: .joystick, icon: "gamecontroller.fill", title: loc.t(.modeJoystick))
        }
        .padding(3.5)
        .background(
            Capsule()
                .fill(.ultraThinMaterial)
                .overlay(Capsule().fill(R6X9Theme.surface.opacity(0.75)))
        )
        .overlay(Capsule().strokeBorder(R6X9Theme.glassBorderGradient, lineWidth: 0.5))
        .shadow(color: Color.black.opacity(0.45), radius: 8, y: 4)
        .contentShape(Rectangle())
        .onTapGesture {}
    }

    private func modeChip(mode: R6X9SourceMode, icon: String, title: String) -> some View {
        let selected = appState.selectedSourceMode == mode
        return Button {
            R6X9Theme.hapticSoft()
            withAnimation(.spring(response: 0.28, dampingFraction: 0.80)) {
                appState.switchSourceMode(to: mode)
                if mode == .routePlayback && appState.destinationCoordinate == nil {
                    appState.beginPickingDestination()
                } else {
                    appState.cancelPickingDestination()
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 10, weight: .bold))
                Text(title)
                    .font(.system(size: 10.5, weight: .bold, design: .rounded))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .foregroundStyle(selected ? R6X9Theme.textPrimary : R6X9Theme.textMuted)
            .padding(.horizontal, 10)
            .padding(.vertical, 6.5)
            .background {
                if selected {
                    Capsule()
                        .fill(R6X9Theme.primaryGradient)
                        .matchedGeometryEffect(id: "activeModePill", in: modePillNS)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Categorized Save Favorite Sheet

    private var saveFavoriteSheet: some View {
        NavigationStack {
            ZStack {
                R6X9Theme.background.ignoresSafeArea()

                VStack(spacing: 14) {
                    TextField(loc.t(.saveNamePlaceholder), text: $saveNameInput)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(R6X9Theme.textPrimary)
                        .multilineTextAlignment(loc.language == .ar ? .trailing : .leading)
                        .environment(\.layoutDirection, loc.layoutDirection)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 11)
                        .r6x9GlassCard(cornerRadius: 13)

                    VStack(alignment: .leading, spacing: 7) {
                        Text(loc.t(.categoryLabel))
                            .font(.system(size: 11, weight: .bold, design: .rounded))
                            .foregroundStyle(R6X9Theme.textSecondary)

                        HStack(spacing: 7) {
                            ForEach(R6X9FavoriteCategory.assignableCases) { cat in
                                let selected = saveCategorySelection == cat
                                Button {
                                    R6X9Theme.hapticSoft()
                                    saveCategorySelection = cat
                                } label: {
                                    HStack(spacing: 5) {
                                        Image(systemName: cat.systemImage)
                                            .font(.system(size: 11, weight: .bold))
                                        Text(categoryTitle(cat))
                                            .font(.system(size: 11.5, weight: .bold, design: .rounded))
                                    }
                                    .foregroundStyle(selected ? R6X9Theme.textPrimary : R6X9Theme.textMuted)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 9)
                                    .background(
                                        Capsule()
                                            .fill(selected ? AnyShapeStyle(R6X9Theme.primaryGradient) : AnyShapeStyle(R6X9Theme.surfaceElevated.opacity(0.75)))
                                    )
                                    .overlay(Capsule().strokeBorder(R6X9Theme.glassBorderGradient, lineWidth: 0.5))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    Button {
                        let coord = appState.pendingCoordinate ?? appState.activeCoordinate
                        appState.savedLocations.save(name: saveNameInput, coordinate: coord, category: saveCategorySelection)
                        saveNameInput = ""
                        showSaveSheet = false
                        R6X9Theme.hapticSuccess()
                        appState.showToast(icon: "bookmark.fill", message: loc.t(.locationSavedBanner))
                    } label: {
                        Text(loc.t(.saveAction))
                            .font(.system(size: 14, weight: .bold, design: .rounded))
                            .foregroundStyle(R6X9Theme.textPrimary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12.5)
                            .background(R6X9Theme.primaryGradient, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
                .padding(16)
            }
            .navigationTitle(loc.t(.saveDialogTitle))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(loc.t(.cancelAction)) { showSaveSheet = false }
                        .foregroundStyle(R6X9Theme.accentBright)
                }
            }
        }
        .environment(\.layoutDirection, .leftToRight)
    }

    private func categoryTitle(_ cat: R6X9FavoriteCategory) -> String {
        switch cat {
        case .all: return loc.t(.categoryAll)
        case .work: return loc.t(.categoryWork)
        case .travel: return loc.t(.categoryTravel)
        case .favorites: return loc.t(.categoryFavorites)
        }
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
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(R6X9Theme.accentBright)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(loc.t(.searchButtonLabel))

                TextField(
                    appState.isPickingDestination ? loc.t(.pickDestinationHint) : loc.t(.searchPlaceholder),
                    text: $smartSearch.query
                )
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(R6X9Theme.textPrimary)
                .multilineTextAlignment(loc.language == .ar ? .trailing : .leading)
                .environment(\.layoutDirection, loc.layoutDirection)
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
                    ProgressView().tint(R6X9Theme.accentBright).scaleEffect(0.75).padding(.horizontal, 4)
                } else if !smartSearch.query.isEmpty {
                    Button {
                        smartSearch.clear()
                        isSearchFocused = false
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 14.5))
                            .foregroundStyle(R6X9Theme.textMuted)
                            .frame(width: 22, height: 22)
                    }
                    .buttonStyle(.plain)

                    Button {
                        submitSmartSearch()
                    } label: {
                        Text(loc.t(.searchButtonLabel))
                            .font(.system(size: 10.5, weight: .bold, design: .rounded))
                            .foregroundStyle(R6X9Theme.textPrimary)
                            .padding(.horizontal, 9.5)
                            .padding(.vertical, 5)
                            .background(R6X9Theme.primaryGradient, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .r6x9GlassCard(cornerRadius: 15, highlightAccent: isSearchFocused)
            .contentShape(Rectangle())
            .onTapGesture { isSearchFocused = true }

            if smartSearch.errorMessage != nil {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.circle.fill").foregroundStyle(R6X9Theme.statusWarning)
                    Text(loc.t(.googleLinkError)).font(.system(size: 11, weight: .medium)).foregroundStyle(R6X9Theme.textPrimary)
                    Spacer()
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                .r6x9GlassCard(cornerRadius: 13)
                .onTapGesture {}
            } else if smartSearch.noResultsFound && !smartSearch.isSearching {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(R6X9Theme.textMuted)
                    Text(loc.t(.noSearchResults)).font(.system(size: 11, weight: .medium)).foregroundStyle(R6X9Theme.textSecondary)
                    Spacer()
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                .r6x9GlassCard(cornerRadius: 13)
                .onTapGesture {}
            } else if !smartSearch.results.isEmpty {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(smartSearch.results) { result in
                            Button {
                                jumpTo(result.coordinate, recentLabel: result.isDirectCoordinate ? nil : result.title)
                                smartSearch.clear()
                                isSearchFocused = false
                            } label: {
                                HStack(spacing: 10) {
                                    ZStack {
                                        Circle().fill(R6X9Theme.accent.opacity(0.24)).frame(width: 28, height: 28)
                                        Image(systemName: result.isDirectCoordinate ? "location.north.circle.fill" : "mappin.and.ellipse")
                                            .font(.system(size: 13, weight: .semibold))
                                            .foregroundStyle(R6X9Theme.accentBright)
                                    }

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(result.isDirectCoordinate ? loc.t(.coordinatesDetected) : result.title)
                                            .font(.system(size: 12.5, weight: .bold, design: .rounded))
                                            .foregroundStyle(R6X9Theme.textPrimary)
                                            .lineLimit(1)
                                        Text(result.isDirectCoordinate ? result.title : result.subtitle)
                                            .font(.system(size: 10.5, design: result.isDirectCoordinate ? .monospaced : .default))
                                            .foregroundStyle(R6X9Theme.textMuted)
                                            .lineLimit(1)
                                    }

                                    Spacer()

                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 11, weight: .bold))
                                        .foregroundStyle(R6X9Theme.textMuted)
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 9)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            if result.id != smartSearch.results.last?.id {
                                Divider().background(R6X9Theme.accentBright.opacity(0.14)).padding(.horizontal, 12)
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

    private func handleResetToRealLocation() {
        Task {
            await appState.resetToRealLocation()
            if let real = appState.accessoryManager.lastKnownRealLocation {
                frameCamera(to: real.clCoordinate, spanDelta: 0.015)
            }
            appState.showToast(icon: "location.fill", message: loc.t(.resetDoneToast))
        }
    }

    private func submitSmartSearch() {
        isSearchFocused = false
        let querySnapshot = smartSearch.query
        Task {
            if let coordinate = await smartSearch.submitSearch() {
                jumpTo(coordinate, recentLabel: querySnapshot.contains("http") ? nil : querySnapshot)
                smartSearch.clear()
            }
        }
    }

    private func jumpTo(_ coordinate: R6X9Coordinate, recentLabel: String? = nil) {
        let wasPickingDest = appState.isPickingDestination
        appState.selectCoordinate(coordinate.clCoordinate, triggerBurst: true, deferIfSimulating: false, recentLabel: recentLabel)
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

    private func centerOnRealLocation() {
        appState.accessoryManager.startRealLocationPreview()
        if let real = appState.accessoryManager.lastKnownRealLocation {
            frameCamera(to: real.clCoordinate, spanDelta: 0.012)
            appState.showToast(icon: "location.fill", message: loc.t(.realLocationLabel))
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
        let target = appState.pendingCoordinate ?? displayedPinCoordinate
        frameCamera(to: target.clCoordinate, spanDelta: 0.01)
    }
}

private struct R6X9EndpointBadge: View {
    let letter: String
    let color: Color

    var body: some View {
        ZStack {
            Circle().fill(color).frame(width: 26, height: 26).shadow(color: color.opacity(0.6), radius: 6)
            Circle().strokeBorder(R6X9Theme.textPrimary, lineWidth: 1.5).frame(width: 26, height: 26)
            Text(letter).font(.system(size: 11, weight: .heavy, design: .rounded)).foregroundStyle(R6X9Theme.textPrimary)
        }
    }
}

private struct R6X9PendingPin: View {
    var body: some View {
        ZStack {
            Circle().fill(R6X9Theme.background).frame(width: 24, height: 24)
            Circle().fill(R6X9Theme.statusTransitionYellow).frame(width: 13, height: 13)
            Circle().strokeBorder(R6X9Theme.textPrimary, lineWidth: 1.6).frame(width: 22, height: 22)
        }
        .shadow(color: R6X9Theme.statusTransitionYellow.opacity(0.65), radius: 7)
    }
}

/// Pulsing map pin:
/// - Ring is GREEN ONLY when `isVerifiedLocked` (`isProducedByAccessory && Δ < 100m`).
/// - Ring is PURPLE when transitioning or waiting for system lock.
/// - Smoothly rotates directional indicator to match live geodesic step / joystick heading.
private struct R6X9AnimatedPin: View {
    let isSimulating: Bool
    let isVerifiedLocked: Bool
    let headingDegrees: Double
    let showDirectionArrow: Bool
    let vehicleIcon: String?
    @State private var pulse: Bool = false

    private var ringColor: Color {
        if isVerifiedLocked {
            return R6X9Theme.statusActive // Green ONLY when verified locked
        }
        return R6X9Theme.accentBright // Purple when transitioning/waiting/idle
    }

    var body: some View {
        ZStack {
            if isSimulating {
                Circle()
                    .fill(ringColor.opacity(0.32))
                    .frame(width: pulse ? 54 : 24, height: pulse ? 54 : 24)
                    .opacity(pulse ? 0.0 : 0.88)
                    .animation(.easeOut(duration: 1.4).repeatForever(autoreverses: false), value: pulse)
            }

            if let vehicleIcon {
                ZStack {
                    Circle().fill(R6X9Theme.background).frame(width: 34, height: 34)
                        .shadow(color: ringColor.opacity(0.75), radius: 8)
                    Circle().strokeBorder(ringColor, lineWidth: 2).frame(width: 34, height: 34)
                    Image(systemName: vehicleIcon).font(.system(size: 14, weight: .bold)).foregroundStyle(R6X9Theme.textPrimary)
                }
            } else if showDirectionArrow {
                ZStack {
                    Circle().fill(R6X9Theme.background).frame(width: 30, height: 30)
                        .shadow(color: ringColor.opacity(0.75), radius: 8)
                    Circle().strokeBorder(ringColor, lineWidth: 1.8).frame(width: 30, height: 30)
                    Image(systemName: "location.north.fill")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(ringColor)
                        .rotationEffect(.degrees(headingDegrees))
                }
            } else {
                Circle().fill(R6X9Theme.background).frame(width: 26, height: 26)
                    .shadow(color: ringColor.opacity(0.75), radius: 8)
                Circle().fill(ringColor).frame(width: 14, height: 14)
                Circle().strokeBorder(R6X9Theme.textPrimary, lineWidth: 1.8).frame(width: 24, height: 24)
            }
        }
        .onAppear { pulse = true }
    }
}
