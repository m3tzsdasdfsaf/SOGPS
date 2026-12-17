import SwiftUI
import UIKit
import MapKit
import CoreLocation

// MARK: - Theme Palette

private extension Color {
    static let midnightBlue = Color(red: 9.0 / 255.0, green: 18.0 / 255.0, blue: 32.0 / 255.0)
    static let r6x9Purple = Color(red: 128.0 / 255.0, green: 0.0 / 255.0, blue: 128.0 / 255.0)
    static let r6x9PurpleAccent = Color.purple
}

// MARK: - Supporting Models

private enum MapStyleOption: Int, CaseIterable {
    case standard = 0
    case imagery = 1
    case hybrid = 2

    var title: String {
        switch self {
        case .standard: return "عادي"
        case .imagery: return "قمر"
        case .hybrid: return "هجين"
        }
    }

    var iconName: String {
        switch self {
        case .standard: return "map.fill"
        case .imagery: return "globe.europe.africa.fill"
        case .hybrid: return "square.3.layers.3d.top.filled"
        }
    }

    var style: MapStyle {
        switch self {
        case .standard: return .standard(elevation: .realistic)
        case .imagery: return .imagery(elevation: .realistic)
        case .hybrid: return .hybrid(elevation: .realistic)
        }
    }

    func next() -> MapStyleOption {
        let all = Self.allCases
        return all[(rawValue + 1) % all.count]
    }
}

private struct SearchResultItem: Identifiable {
    let id = UUID()
    let name: String
    let subtitle: String
    let coordinate: CLLocationCoordinate2D
}

private enum ActiveMapSheet: Identifiable {
    case savedLocations
    case accountInfo

    var id: Int {
        switch self {
        case .savedLocations: return 0
        case .accountInfo: return 1
        }
    }
}

// MARK: - Main ContentView

struct ContentView: View {
    @ObservedObject var licenseManager: LicenseManager
    @ObservedObject var manager: LocationBridgeManager

    @AppStorage("last_bridge_ip") private var lastBridgeIP: String = ""

    @State private var cameraPosition: MapCameraPosition = .region(
        MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: 24.7136, longitude: 46.6753),
            span: MKCoordinateSpan(latitudeDelta: 0.04, longitudeDelta: 0.04)
        )
    )
    @State private var didCenterOnInitialRealLocation = false
    @State private var mapStyleOption: MapStyleOption = .standard

    @State private var searchText: String = ""
    @State private var searchResults: [SearchResultItem] = []
    @State private var showSearchResults: Bool = false
    @State private var isSearching: Bool = false
    @FocusState private var isSearchFocused: Bool

    @State private var activeSheet: ActiveMapSheet?
    @State private var joystickContainerOffset: CGSize = .zero
    @State private var joystickContainerDrag: CGSize = .zero

    var body: some View {
        ZStack {
            Color.midnightBlue.ignoresSafeArea()
            mapLayer
            controlsOverlayLayer
            toastLayer
            locationLockOverlayLayer
        }
        .animation(.easeInOut(duration: 0.22), value: manager.mode)
        .animation(.easeInOut(duration: 0.22), value: manager.showLockOverlay)
        .animation(.easeInOut(duration: 0.2), value: manager.statusToastMessage)
        .animation(.easeInOut(duration: 0.2), value: showSearchResults)
        .onAppear {
            manager.startAutoDiscoveryAndConnect()
        }
        .onChange(of: manager.connectedBridgeIP) { _, newIP in
            if !newIP.isEmpty {
                lastBridgeIP = newIP
            }
        }
        .onChange(of: manager.realCoordinate?.latitude) { _, _ in
            if !didCenterOnInitialRealLocation, let real = manager.realCoordinate {
                didCenterOnInitialRealLocation = true
                centerMap(on: real, spanDelta: 0.025)
            }
        }
        .sheet(item: $activeSheet) { sheet in
            switch sheet {
            case .savedLocations:
                SavedLocationsSheet(manager: manager) { location in
                    manager.selectTarget(location.coordinate, name: location.name)
                    centerMap(on: location.coordinate, spanDelta: 0.015)
                    activeSheet = nil
                }
                .environment(\.layoutDirection, .rightToLeft)
                .preferredColorScheme(.dark)

            case .accountInfo:
                AccountInfoSheet(
                    licenseManager: licenseManager,
                    lastBridgeIP: lastBridgeIP,
                    onRescan: {
                        manager.rescanWiFiBridge()
                        activeSheet = nil
                    }
                )
                .environment(\.layoutDirection, .rightToLeft)
                .preferredColorScheme(.dark)
            }
        }
    }

    // MARK: - Map Layer

    private var mapLayer: some View {
        MapReader { proxy in
            Map(position: $cameraPosition) {
                UserAnnotation()

                if manager.mode == .route, let routeStart = manager.routeStartCoordinate {
                    MapPolyline(coordinates: [routeStart, manager.targetCoordinate])
                        .stroke(
                            Color.r6x9PurpleAccent,
                            style: StrokeStyle(lineWidth: 4, lineCap: .round, dash: [8, 6])
                        )
                }

                Annotation("الهدف", coordinate: manager.targetCoordinate) {
                    TargetMapPin(isActive: manager.isSpoofing)
                }

                if manager.mode == .route, let spoofed = manager.spoofedCoordinate {
                    Annotation("الموقع الحالي", coordinate: spoofed) {
                        SpoofActiveDot()
                    }
                }
            }
            .mapStyle(mapStyleOption.style)
            .mapControls {
                MapCompass()
            }
            .onTapGesture(coordinateSpace: .local) { screenPoint in
                isSearchFocused = false
                showSearchResults = false
                if let coordinate = proxy.convert(screenPoint, from: .local) {
                    manager.selectTarget(coordinate)
                }
            }
        }
        .ignoresSafeArea()
    }

    // MARK: - Overlay Controls Layer

    private var controlsOverlayLayer: some View {
        VStack(spacing: 10) {
            topBarSection
            infoBarSection

            if showSearchResults && !searchResults.isEmpty {
                searchResultsDropdown
            }

            Spacer()

            HStack(alignment: .bottom) {
                if manager.mode == .joystick {
                    draggableJoystickContainer
                }
                Spacer()
                floatingSideButtons
            }
            .padding(.bottom, 6)

            bottomControlCard
        }
        .padding(.horizontal, 14)
        .padding(.top, 8)
        .padding(.bottom, 10)
    }

    @ViewBuilder
    private var toastLayer: some View {
        if let toast = manager.statusToastMessage {
            VStack {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundColor(.green)
                    Text(toast)
                        .font(.caption.weight(.bold))
                        .foregroundColor(.white)
                        .lineLimit(2)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(Color.black.opacity(0.92))
                .overlay(
                    Capsule()
                        .stroke(Color.r6x9PurpleAccent.opacity(0.75), lineWidth: 1.2)
                )
                .clipShape(Capsule())
                .shadow(color: .black.opacity(0.6), radius: 10, y: 4)
                .padding(.top, 10)
                .padding(.horizontal, 16)

                Spacer()
            }
            .transition(.move(edge: .top).combined(with: .opacity))
            .zIndex(80)
        }
    }

    @ViewBuilder
    private var locationLockOverlayLayer: some View {
        if manager.showLockOverlay {
            LocationLockOverlayCard(
                step: manager.lockStep,
                countdownSeconds: manager.lockCountdownSeconds,
                onOpenSettings: {
                    openLocationSettings()
                },
                onManualTurnedOff: {
                    manager.confirmLocationServicesTurnedOffManually()
                },
                onManualTurnedOn: {
                    manager.confirmLocationServicesTurnedOnManually()
                },
                onDismiss: {
                    manager.cancelLocationLockFlow()
                }
            )
            .transition(.opacity.combined(with: .scale(scale: 0.94)))
            .zIndex(120)
        }
    }

    private var draggableJoystickContainer: some View {
        JoystickView(
            vector: $manager.joystickVector,
            isSpoofing: manager.isSpoofing
        )
        .offset(
            x: joystickContainerOffset.width + joystickContainerDrag.width,
            y: joystickContainerOffset.height + joystickContainerDrag.height
        )
        .simultaneousGesture(
            DragGesture()
                .onChanged { value in
                    if value.startLocation.y < 24 {
                        joystickContainerDrag = value.translation
                    }
                }
                .onEnded { value in
                    if value.startLocation.y < 24 {
                        joystickContainerOffset.width += value.translation.width
                        joystickContainerOffset.height += value.translation.height
                    }
                    joystickContainerDrag = .zero
                }
        )
        .transition(.scale.combined(with: .opacity))
    }

    // MARK: - Top Bar

    private var topBarSection: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                // Minimal Automatic Wi-Fi Connection Status Pill (Zero Manual IP)
                Button {
                    manager.rescanWiFiBridge()
                } label: {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(manager.isConnected ? Color.green : Color.orange)
                            .frame(width: 8, height: 8)
                            .shadow(color: (manager.isConnected ? Color.green : Color.orange).opacity(0.8), radius: 4)

                        Text(manager.connectionStatusText)
                            .font(.caption.weight(.bold))
                            .foregroundColor(.white)
                            .lineLimit(1)

                        if manager.isScanningSubnet && !manager.isConnected {
                            ProgressView()
                                .tint(.r6x9PurpleAccent)
                                .scaleEffect(0.65)
                        } else {
                            Image(systemName: "wifi")
                                .font(.caption2.weight(.bold))
                                .foregroundColor(manager.isConnected ? .green : .r6x9PurpleAccent)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Color.black.opacity(0.86))
                    .overlay(
                        Capsule()
                            .stroke(manager.isConnected ? Color.green.opacity(0.6) : Color.r6x9Purple.opacity(0.5), lineWidth: 1)
                    )
                    .clipShape(Capsule())
                    .shadow(color: .black.opacity(0.45), radius: 6, y: 3)
                }

                Spacer()

                // Minimal R6X9 Brand Badge (Long-press opens account/subscription sheet)
                Text("R6X9")
                    .font(.caption.weight(.black))
                    .tracking(1.6)
                    .foregroundColor(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color.black.opacity(0.9))
                    .overlay(
                        Capsule()
                            .stroke(Color.r6x9Purple.opacity(0.85), lineWidth: 1.2)
                    )
                    .clipShape(Capsule())
                    .onLongPressGesture(minimumDuration: 1.0) {
                        activeSheet = .accountInfo
                    }

                // Favorites & Recents Sheet Button
                Button {
                    isSearchFocused = false
                    showSearchResults = false
                    activeSheet = .savedLocations
                } label: {
                    Image(systemName: "star.circle.fill")
                        .font(.title3)
                        .foregroundColor(.r6x9PurpleAccent)
                        .frame(width: 38, height: 38)
                        .background(Color.black.opacity(0.88))
                        .overlay(
                            Circle()
                                .stroke(Color.white.opacity(0.12), lineWidth: 1)
                        )
                        .clipShape(Circle())
                        .shadow(color: .black.opacity(0.45), radius: 5, y: 3)
                }
                .accessibilityLabel("المفضلة وسجل البحث")
            }

            // Minimal Search Bar (Place names via MKLocalSearch & pasted lat, lon)
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundColor(.r6x9PurpleAccent)
                    .font(.subheadline.weight(.semibold))

                TextField("ابحث عن مكان أو الصق الإحداثيات", text: $searchText)
                    .font(.subheadline)
                    .foregroundColor(.white)
                    .tint(.r6x9PurpleAccent)
                    .focused($isSearchFocused)
                    .submitLabel(.search)
                    .onSubmit {
                        performSearch()
                    }

                if isSearching {
                    ProgressView()
                        .tint(.r6x9PurpleAccent)
                        .scaleEffect(0.8)
                } else if !searchText.isEmpty {
                    Button {
                        searchText = ""
                        searchResults = []
                        showSearchResults = false
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundColor(.gray)
                    }
                }

                Button {
                    performSearch()
                } label: {
                    Text("بحث")
                        .font(.caption.weight(.bold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Color.r6x9Purple)
                        .clipShape(Capsule())
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(Color.midnightBlue.opacity(0.94))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(Color.black, lineWidth: 1.5)
            )
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .shadow(color: .black.opacity(0.5), radius: 8, y: 4)
        }
    }

    // MARK: - Search Results Dropdown

    private var searchResultsDropdown: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(searchResults) { item in
                    Button {
                        manager.selectTarget(item.coordinate, name: item.name)
                        manager.addRecentSearch(
                            name: item.name,
                            subtitle: item.subtitle,
                            coordinate: item.coordinate
                        )
                        centerMap(on: item.coordinate, spanDelta: 0.015)
                        searchText = item.name
                        showSearchResults = false
                        isSearchFocused = false
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "mappin.circle.fill")
                                .foregroundColor(.r6x9PurpleAccent)
                                .font(.title3)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.name)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundColor(.white)
                                    .lineLimit(1)

                                if !item.subtitle.isEmpty {
                                    Text(item.subtitle)
                                        .font(.caption2)
                                        .foregroundColor(.gray)
                                        .lineLimit(1)
                                }
                            }

                            Spacer()

                            Image(systemName: "arrow.up.left")
                                .font(.caption)
                                .foregroundColor(.gray)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                    }

                    Divider()
                        .background(Color.black.opacity(0.7))
                }
            }
        }
        .frame(maxHeight: 200)
        .background(Color.midnightBlue.opacity(0.97))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color.r6x9Purple.opacity(0.6), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .shadow(color: .black.opacity(0.6), radius: 10, y: 5)
    }

    // MARK: - Live Info Bar

    private var infoBarSection: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Image(systemName: manager.isSpoofing ? "location.fill" : "scope")
                        .font(.caption)
                        .foregroundColor(manager.isSpoofing ? .r6x9PurpleAccent : .gray)

                    Text(manager.formattedCoordinates)
                        .font(.system(.caption, design: .monospaced).weight(.semibold))
                        .foregroundColor(.white)
                        .environment(\.layoutDirection, .leftToRight)
                        .lineLimit(1)
                }

                HStack(spacing: 8) {
                    Label("\(manager.formattedDistanceKm) كم", systemImage: "ruler")
                        .font(.caption2.weight(.medium))
                        .foregroundColor(.gray)

                    if manager.mode == .route && manager.isSpoofing {
                        Text(manager.routeCompleted ? "• وصلت" : "• \(Int(manager.routeProgress * 100))%")
                            .font(.caption2.weight(.bold))
                            .foregroundColor(.r6x9PurpleAccent)
                    }
                }
            }

            Spacer()

            Button {
                manager.toggleFavoriteForCurrentTarget()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: manager.isCurrentTargetFavorite ? "bookmark.fill" : "bookmark")
                        .font(.subheadline.weight(.bold))
                        .foregroundColor(manager.isCurrentTargetFavorite ? .r6x9PurpleAccent : .white)

                    Text(manager.isCurrentTargetFavorite ? "محفوظ" : "حفظ")
                        .font(.caption2.weight(.bold))
                        .foregroundColor(.white)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(manager.isCurrentTargetFavorite ? Color.r6x9Purple.opacity(0.45) : Color.black.opacity(0.75))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(Color.r6x9PurpleAccent.opacity(0.5), lineWidth: 1)
                )
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .accessibilityLabel("حفظ في المفضلة")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.midnightBlue.opacity(0.92))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color.black, lineWidth: 1.5)
        )
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .shadow(color: .black.opacity(0.45), radius: 6, y: 3)
    }

    // MARK: - Floating Side Buttons

    private var floatingSideButtons: some View {
        VStack(spacing: 10) {
            Button {
                mapStyleOption = mapStyleOption.next()
            } label: {
                VStack(spacing: 3) {
                    Image(systemName: mapStyleOption.iconName)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(.r6x9PurpleAccent)
                    Text(mapStyleOption.title)
                        .font(.system(size: 9, weight: .bold))
                        .foregroundColor(.white)
                }
                .frame(width: 46, height: 46)
                .background(Color.black.opacity(0.88))
                .overlay(
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .stroke(Color.white.opacity(0.1), lineWidth: 1)
                )
                .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                .shadow(color: .black.opacity(0.55), radius: 6, y: 3)
            }
            .accessibilityLabel("تبديل نمط الخريطة")

            Button {
                if let real = manager.realCoordinate {
                    centerMap(on: real, spanDelta: 0.015)
                }
            } label: {
                Image(systemName: "location.fill")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundColor(manager.realCoordinate != nil ? .white : .gray)
                    .frame(width: 46, height: 46)
                    .background(Color.black.opacity(0.88))
                    .overlay(
                        RoundedRectangle(cornerRadius: 13, style: .continuous)
                            .stroke(Color.white.opacity(0.1), lineWidth: 1)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                    .shadow(color: .black.opacity(0.55), radius: 6, y: 3)
            }
            .accessibilityLabel("العودة للموقع الحقيقي")
        }
    }

    // MARK: - Minimalist Bottom Control Card (Clean Two-Button Action Bar)

    private var bottomControlCard: some View {
        VStack(spacing: 10) {
            modePickerRow

            if manager.mode != .pin {
                speedSliderRow
            }

            twoButtonActionBar

            if manager.isSpoofing {
                stopSpoofingButton
            }

            creditFooterRow
        }
        .padding(14)
        .background(Color.midnightBlue.opacity(0.96))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(Color.black, lineWidth: 2)
        )
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .shadow(color: .black.opacity(0.65), radius: 14, y: 6)
    }

    private var modePickerRow: some View {
        HStack(spacing: 6) {
            ForEach(SpoofMode.allCases) { modeOption in
                let isSelected = manager.mode == modeOption
                Button {
                    manager.handleModeChange(to: modeOption)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: modeOption.iconName)
                            .font(.caption.weight(.bold))
                        Text(modeOption.rawValue)
                            .font(.caption.weight(.bold))
                    }
                    .foregroundColor(isSelected ? .white : .gray)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background(isSelected ? Color.r6x9Purple : Color.black.opacity(0.65))
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            }
        }
        .padding(4)
        .background(Color.black.opacity(0.75))
        .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
    }

    private var speedSliderRow: some View {
        VStack(spacing: 2) {
            HStack {
                Label("السرعة", systemImage: "speedometer")
                    .font(.caption2.weight(.semibold))
                    .foregroundColor(.gray)

                Spacer()

                Text("\(Int(manager.speedKmh)) كم/س")
                    .font(.caption2.weight(.bold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(Color.black.opacity(0.7))
                    .clipShape(Capsule())
            }

            Slider(value: $manager.speedKmh, in: 5...120, step: 1)
                .tint(.r6x9PurpleAccent)
        }
    }

    private var twoButtonActionBar: some View {
        HStack(spacing: 10) {
            // Button 1: Change Location via Auto-Connected Wi-Fi Bridge
            Button {
                isSearchFocused = false
                showSearchResults = false
                manager.applyLocationViaWiFi()
            } label: {
                VStack(spacing: 4) {
                    Image(systemName: "wifi")
                        .font(.subheadline.weight(.bold))
                    Text("تغيير الموقع (Wi-Fi)")
                        .font(.caption.weight(.black))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
                .foregroundColor(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 13)
                .background(
                    LinearGradient(
                        colors: [Color.r6x9Purple, Color.r6x9PurpleAccent],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
                .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                .shadow(color: Color.r6x9PurpleAccent.opacity(0.38), radius: 8, y: 3)
            }

            // Button 2: Lock Location (Guided Turn Off & On 10s Flow)
            Button {
                isSearchFocused = false
                showSearchResults = false
                manager.beginLocationLockFlow()
            } label: {
                VStack(spacing: 4) {
                    Image(systemName: "lock.fill")
                        .font(.subheadline.weight(.bold))
                        .foregroundColor(.r6x9PurpleAccent)
                    Text("تثبيت الموقع (إطفاء وتشغيل)")
                        .font(.caption.weight(.black))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                .foregroundColor(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 13)
                .background(Color.black.opacity(0.85))
                .overlay(
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .stroke(Color.r6x9PurpleAccent.opacity(0.8), lineWidth: 1.4)
                )
                .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
            }
        }
    }

    private var stopSpoofingButton: some View {
        Button {
            manager.stopSpoofing()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "stop.circle.fill")
                    .font(.subheadline.weight(.bold))
                Text("إيقاف تزييف الموقع")
                    .font(.caption.weight(.bold))
            }
            .foregroundColor(.white)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .background(Color(red: 0.7, green: 0.08, blue: 0.14))
            .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        }
    }

    private var creditFooterRow: some View {
        HStack {
            Text("R6X9")
                .font(.system(size: 10, weight: .black, design: .monospaced))
                .tracking(1.5)
                .foregroundColor(.r6x9PurpleAccent.opacity(0.85))

            if !licenseManager.remainingDisplay.isEmpty {
                Text("•")
                    .font(.system(size: 10))
                    .foregroundColor(.gray.opacity(0.5))
                Text("المتبقي: \(licenseManager.remainingDisplay)")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundColor(.white.opacity(0.45))
                    .lineLimit(1)
            }
        }
        .padding(.top, 2)
    }

    // MARK: - Helpers

    private func openLocationSettings() {
        let urls = [
            "App-Prefs:Privacy&path=LOCATION",
            UIApplication.openSettingsURLString
        ]
        openFirstValidURL(urls, index: 0)
    }

    private func openFirstValidURL(_ list: [String], index: Int) {
        guard index < list.count, let url = URL(string: list[index]) else { return }
        UIApplication.shared.open(url, options: [:]) { success in
            if !success {
                openFirstValidURL(list, index: index + 1)
            }
        }
    }

    private func centerMap(on coordinate: CLLocationCoordinate2D, spanDelta: Double) {
        withAnimation(.easeInOut(duration: 0.35)) {
            cameraPosition = .region(
                MKCoordinateRegion(
                    center: coordinate,
                    span: MKCoordinateSpan(latitudeDelta: spanDelta, longitudeDelta: spanDelta)
                )
            )
        }
    }

    private func performSearch() {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            searchResults = []
            showSearchResults = false
            return
        }

        if let directCoord = LocationBridgeManager.parseCoordinates(from: query) {
            let formatted = String(
                format: "%.5f, %.5f",
                locale: Locale(identifier: "en_US_POSIX"),
                directCoord.latitude,
                directCoord.longitude
            )
            manager.selectTarget(directCoord, name: formatted)
            manager.addRecentSearch(
                name: formatted,
                subtitle: "إحداثيات مباشرة",
                coordinate: directCoord
            )
            centerMap(on: directCoord, spanDelta: 0.015)
            searchResults = []
            showSearchResults = false
            isSearchFocused = false
            return
        }

        isSearching = true
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = query
        request.region = MKCoordinateRegion(
            center: manager.activeDisplayCoordinate,
            span: MKCoordinateSpan(latitudeDelta: 2.0, longitudeDelta: 2.0)
        )

        let search = MKLocalSearch(request: request)
        search.start { response, _ in
            DispatchQueue.main.async {
                self.isSearching = false
                guard let items = response?.mapItems, !items.isEmpty else {
                    self.searchResults = []
                    self.showSearchResults = false
                    return
                }
                self.searchResults = items.prefix(8).map { mapItem in
                    SearchResultItem(
                        name: mapItem.name ?? query,
                        subtitle: mapItem.placemark.title ?? "",
                        coordinate: mapItem.placemark.coordinate
                    )
                }
                self.showSearchResults = true
            }
        }
    }
}

// MARK: - Floating Mini Overlay Card for Guided 10s Location Lock (Button 2)

private struct LocationLockOverlayCard: View {
    let step: LocationLockStep
    let countdownSeconds: Int
    let onOpenSettings: () -> Void
    let onManualTurnedOff: () -> Void
    let onManualTurnedOn: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        ZStack {
            Color.black.opacity(0.62)
                .ignoresSafeArea()

            VStack(spacing: 16) {
                HStack {
                    HStack(spacing: 6) {
                        Image(systemName: "lock.shield.fill")
                            .foregroundColor(step == .completed ? .green : .r6x9PurpleAccent)
                        Text("تثبيت الموقع")
                            .font(.subheadline.weight(.black))
                            .foregroundColor(.white)
                    }

                    Spacer()

                    if step != .completed {
                        Button(action: onDismiss) {
                            Image(systemName: "xmark.circle.fill")
                                .font(.title3)
                                .foregroundColor(.gray)
                        }
                    }
                }

                stepBody
            }
            .padding(20)
            .background(Color.midnightBlue)
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .stroke(
                        step == .completed ? Color.green.opacity(0.85) : Color.r6x9PurpleAccent.opacity(0.75),
                        lineWidth: 1.5
                    )
            )
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .shadow(color: .black.opacity(0.8), radius: 20, y: 8)
            .padding(.horizontal, 26)
        }
    }

    @ViewBuilder
    private var stepBody: some View {
        switch step {
        case .awaitingTurnOff:
            VStack(spacing: 14) {
                Image(systemName: "location.slash.fill")
                    .font(.system(size: 34))
                    .foregroundColor(.orange)

                Text("أطفئ خدمات الموقع الآن")
                    .font(.headline.weight(.black))
                    .foregroundColor(.white)
                    .multilineTextAlignment(.center)

                Button(action: onOpenSettings) {
                    Label("فتح إعدادات الموقع", systemImage: "gearshape.fill")
                        .font(.subheadline.weight(.bold))
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(
                            LinearGradient(
                                colors: [Color.r6x9Purple, Color.r6x9PurpleAccent],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }

                Button(action: onManualTurnedOff) {
                    Text("أطفأتها")
                        .font(.caption.weight(.bold))
                        .foregroundColor(.r6x9PurpleAccent)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(Color.black.opacity(0.75))
                        .overlay(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .stroke(Color.r6x9PurpleAccent.opacity(0.55), lineWidth: 1)
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                }
            }

        case .countingDown(let remaining):
            VStack(spacing: 14) {
                ZStack {
                    Circle()
                        .stroke(Color.black, lineWidth: 8)
                        .frame(width: 88, height: 88)

                    Circle()
                        .trim(from: 0, to: CGFloat(max(0, min(10, remaining))) / 10.0)
                        .stroke(
                            LinearGradient(
                                colors: [Color.r6x9Purple, Color.r6x9PurpleAccent],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            style: StrokeStyle(lineWidth: 8, lineCap: .round)
                        )
                        .rotationEffect(.degrees(-90))
                        .frame(width: 88, height: 88)
                        .animation(.linear(duration: 0.9), value: remaining)

                    Text("\(remaining)")
                        .font(.system(size: 32, weight: .black, design: .rounded))
                        .foregroundColor(.white)
                }

                Text("انتظر 10 ثوانٍ...")
                    .font(.headline.weight(.black))
                    .foregroundColor(.white)

                ProgressView(value: Double(10 - max(0, min(10, remaining))), total: 10.0)
                    .tint(.r6x9PurpleAccent)
            }

        case .awaitingTurnOn:
            VStack(spacing: 14) {
                Image(systemName: "location.fill")
                    .font(.system(size: 34))
                    .foregroundColor(.r6x9PurpleAccent)

                Text("الآن أعد تشغيل خدمات الموقع")
                    .font(.headline.weight(.black))
                    .foregroundColor(.white)
                    .multilineTextAlignment(.center)

                Button(action: onOpenSettings) {
                    Label("فتح إعدادات الموقع", systemImage: "gearshape.fill")
                        .font(.subheadline.weight(.bold))
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(
                            LinearGradient(
                                colors: [Color.r6x9Purple, Color.r6x9PurpleAccent],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }

                Button(action: onManualTurnedOn) {
                    Text("أعدت تشغيلها")
                        .font(.caption.weight(.bold))
                        .foregroundColor(.green)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(Color.black.opacity(0.75))
                        .overlay(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .stroke(Color.green.opacity(0.55), lineWidth: 1)
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                }
            }

        case .completed:
            VStack(spacing: 12) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 46))
                    .foregroundColor(.green)

                Text("تم تثبيت الموقع بنجاح!")
                    .font(.headline.weight(.black))
                    .foregroundColor(.green)
                    .multilineTextAlignment(.center)
            }
            .padding(.vertical, 8)
        }
    }
}

// MARK: - Map Annotations

private struct TargetMapPin: View {
    let isActive: Bool

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Circle()
                    .fill(isActive ? Color.r6x9PurpleAccent.opacity(0.3) : Color.r6x9Purple.opacity(0.25))
                    .frame(width: 40, height: 40)

                Circle()
                    .fill(
                        LinearGradient(
                            colors: [Color.r6x9Purple, Color.r6x9PurpleAccent],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 24, height: 24)
                    .overlay(
                        Circle()
                            .stroke(Color.white, lineWidth: 2)
                    )

                Image(systemName: "mappin")
                    .font(.system(size: 11, weight: .black))
                    .foregroundColor(.white)
            }

            TrianglePointer()
                .fill(Color.r6x9Purple)
                .frame(width: 10, height: 7)
                .offset(y: -2)
        }
        .shadow(color: .black.opacity(0.55), radius: 5, y: 3)
    }
}

private struct TrianglePointer: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.midX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.closeSubpath()
        return path
    }
}

private struct SpoofActiveDot: View {
    var body: some View {
        ZStack {
            Circle()
                .fill(Color.r6x9PurpleAccent.opacity(0.35))
                .frame(width: 28, height: 28)
            Circle()
                .fill(Color.white)
                .frame(width: 14, height: 14)
            Circle()
                .fill(Color.r6x9Purple)
                .frame(width: 9, height: 9)
        }
        .shadow(color: .r6x9PurpleAccent.opacity(0.7), radius: 5)
    }
}

// MARK: - Floating Draggable JoystickView

struct JoystickView: View {
    @Binding var vector: CGVector
    let isSpoofing: Bool

    @State private var knobOffset: CGSize = .zero

    private let outerRadius: CGFloat = 54
    private let knobRadius: CGFloat = 22

    var body: some View {
        VStack(spacing: 6) {
            Capsule()
                .fill(Color.white.opacity(0.35))
                .frame(width: 34, height: 4)
                .padding(.top, 6)

            ZStack {
                Circle()
                    .fill(Color.black.opacity(0.75))
                    .frame(width: outerRadius * 2, height: outerRadius * 2)
                    .overlay(
                        Circle()
                            .stroke(
                                isSpoofing ? Color.r6x9PurpleAccent : Color.r6x9Purple.opacity(0.5),
                                lineWidth: 2
                            )
                    )

                Image(systemName: "chevron.up")
                    .font(.caption2.weight(.bold))
                    .foregroundColor(.white.opacity(0.45))
                    .offset(y: -(outerRadius - 12))

                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.bold))
                    .foregroundColor(.white.opacity(0.45))
                    .offset(y: outerRadius - 12)

                Image(systemName: "chevron.left")
                    .font(.caption2.weight(.bold))
                    .foregroundColor(.white.opacity(0.45))
                    .offset(x: -(outerRadius - 12))

                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.bold))
                    .foregroundColor(.white.opacity(0.45))
                    .offset(x: outerRadius - 12)

                Circle()
                    .fill(
                        LinearGradient(
                            colors: [Color.r6x9Purple, Color.r6x9PurpleAccent],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: knobRadius * 2, height: knobRadius * 2)
                    .overlay(
                        Circle()
                            .stroke(Color.white.opacity(0.7), lineWidth: 1.5)
                    )
                    .shadow(color: Color.r6x9PurpleAccent.opacity(0.65), radius: 6)
                    .offset(knobOffset)
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                let maxTravel = outerRadius - knobRadius
                                let dx = value.translation.width
                                let dy = value.translation.height
                                let distance = hypot(dx, dy)

                                if distance <= maxTravel {
                                    knobOffset = CGSize(width: dx, height: dy)
                                } else {
                                    let scale = maxTravel / distance
                                    knobOffset = CGSize(width: dx * scale, height: dy * scale)
                                }

                                let normX = maxTravel > 0 ? knobOffset.width / maxTravel : 0
                                let normY = maxTravel > 0 ? -knobOffset.height / maxTravel : 0
                                vector = CGVector(dx: normX, dy: normY)
                            }
                            .onEnded { _ in
                                withAnimation(.spring(response: 0.25, dampingFraction: 0.65)) {
                                    knobOffset = .zero
                                }
                                vector = .zero
                            }
                    )
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 10)
        }
        .background(Color.midnightBlue.opacity(0.92))
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .stroke(Color.black, lineWidth: 1.5)
        )
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .shadow(color: .black.opacity(0.6), radius: 10, y: 5)
        .environment(\.layoutDirection, .leftToRight)
    }
}

// MARK: - Minimal Account & Diagnostics Sheet (Long-Press R6X9 Logo)

private struct AccountInfoSheet: View {
    @ObservedObject var licenseManager: LicenseManager
    let lastBridgeIP: String
    let onRescan: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ZStack {
                Color.midnightBlue.ignoresSafeArea()

                VStack(spacing: 14) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("الاشتراك والاتصال")
                            .font(.caption.weight(.bold))
                            .foregroundColor(.r6x9PurpleAccent)

                        Text("HWID: \(licenseManager.deviceID)")
                            .font(.system(.caption2, design: .monospaced))
                            .foregroundColor(.gray)
                            .environment(\.layoutDirection, .leftToRight)

                        if !licenseManager.remainingDisplay.isEmpty {
                            Text("المتبقي: \(licenseManager.remainingDisplay)")
                                .font(.caption.weight(.semibold))
                                .foregroundColor(.green)
                        }

                        if !lastBridgeIP.isEmpty {
                            Text("آخر جسر Wi-Fi مكتشف: \(lastBridgeIP)")
                                .font(.system(.caption2, design: .monospaced))
                                .foregroundColor(.white.opacity(0.8))
                                .environment(\.layoutDirection, .leftToRight)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                    .background(Color.black.opacity(0.75))
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

                    Button(action: onRescan) {
                        Label("إعادة البحث التلقائي عن الجسر", systemImage: "arrow.clockwise")
                            .font(.subheadline.weight(.bold))
                            .foregroundColor(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(Color.r6x9Purple)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }

                    Button {
                        dismiss()
                        licenseManager.logoutAndLock()
                    } label: {
                        Label("تسجيل الخروج", systemImage: "lock.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.red)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(Color.black.opacity(0.75))
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }

                    Spacer()
                }
                .padding(18)
            }
            .navigationTitle("R6X9")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("إغلاق") {
                        dismiss()
                    }
                    .foregroundColor(.r6x9PurpleAccent)
                }
            }
        }
        .presentationDetents([.medium])
    }
}

// MARK: - Favorites & Recent Searches Sheet

private struct SavedLocationsSheet: View {
    @ObservedObject var manager: LocationBridgeManager
    let onSelect: (SavedLocation) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var selectedTab: Int = 0

    var body: some View {
        NavigationStack {
            ZStack {
                Color.midnightBlue.ignoresSafeArea()

                VStack(spacing: 12) {
                    Picker("القسم", selection: $selectedTab) {
                        Text("المفضلة (\(manager.favorites.count))").tag(0)
                        Text("الأخيرة (\(manager.recentSearches.count))").tag(1)
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal, 16)
                    .padding(.top, 8)

                    if selectedTab == 0 {
                        locationsList(
                            items: manager.favorites,
                            emptyIcon: "bookmark.slash",
                            emptyMessage: "لا توجد مواقع محفوظة في المفضلة بعد.",
                            onDelete: { manager.removeFavorite($0) }
                        )
                    } else {
                        locationsList(
                            items: manager.recentSearches,
                            emptyIcon: "clock.arrow.circlepath",
                            emptyMessage: "سجل البحث فارغ حالياً.",
                            onDelete: { manager.removeRecentSearch($0) }
                        )
                    }
                }
            }
            .navigationTitle("المواقع المحفوظة")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("إغلاق") {
                        dismiss()
                    }
                    .foregroundColor(.r6x9PurpleAccent)
                }

                if selectedTab == 1 && !manager.recentSearches.isEmpty {
                    ToolbarItem(placement: .primaryAction) {
                        Button("مسح السجل") {
                            manager.clearRecentSearches()
                        }
                        .foregroundColor(.red)
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    @ViewBuilder
    private func locationsList(
        items: [SavedLocation],
        emptyIcon: String,
        emptyMessage: String,
        onDelete: @escaping (SavedLocation) -> Void
    ) -> some View {
        if items.isEmpty {
            VStack(spacing: 12) {
                Spacer()
                Image(systemName: emptyIcon)
                    .font(.system(size: 38))
                    .foregroundColor(.r6x9PurpleAccent.opacity(0.6))
                Text(emptyMessage)
                    .font(.subheadline)
                    .foregroundColor(.gray)
                Spacer()
            }
            .frame(maxWidth: .infinity)
        } else {
            ScrollView {
                LazyVStack(spacing: 10) {
                    ForEach(items) { item in
                        HStack(spacing: 12) {
                            Button {
                                onSelect(item)
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: selectedTab == 0 ? "bookmark.fill" : "clock.fill")
                                        .foregroundColor(.r6x9PurpleAccent)
                                        .font(.title3)

                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(item.name)
                                            .font(.subheadline.weight(.bold))
                                            .foregroundColor(.white)
                                            .lineLimit(1)

                                        Text(
                                            String(
                                                format: "%.5f, %.5f",
                                                locale: Locale(identifier: "en_US_POSIX"),
                                                item.latitude,
                                                item.longitude
                                            )
                                        )
                                        .font(.system(.caption2, design: .monospaced))
                                        .foregroundColor(.gray)
                                        .environment(\.layoutDirection, .leftToRight)
                                    }

                                    Spacer()
                                }
                            }

                            Button {
                                onDelete(item)
                            } label: {
                                Image(systemName: "trash")
                                    .font(.subheadline)
                                    .foregroundColor(.red.opacity(0.85))
                                    .padding(8)
                            }
                        }
                        .padding(12)
                        .background(Color.black.opacity(0.65))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .stroke(Color.r6x9Purple.opacity(0.45), lineWidth: 1)
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 16)
            }
        }
    }
}
