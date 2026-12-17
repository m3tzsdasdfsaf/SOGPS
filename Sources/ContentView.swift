import SwiftUI
import MapKit
import CoreLocation

// MARK: - Theme Palette

private extension Color {
    static let midnightBlue = Color(red: 9.0 / 255.0, green: 18.0 / 255.0, blue: 32.0 / 255.0)
    static let brandPurple = Color(red: 128.0 / 255.0, green: 0.0 / 255.0, blue: 128.0 / 255.0)
    static let brandPurpleAccent = Color.purple
}

// MARK: - Step 1: License Key Login View

struct LicenseLoginView: View {
    @ObservedObject var manager: LocationBridgeManager
    @State private var copiedDeviceFeedback: Bool = false

    var body: some View {
        ZStack {
            Color.midnightBlue.ignoresSafeArea()

            RadialGradient(
                colors: [Color.brandPurpleAccent.opacity(0.24), Color.clear],
                center: .top,
                startRadius: 20,
                endRadius: 360
            )
            .ignoresSafeArea()

            if manager.isCheckingLicense {
                checkingSplash
            } else {
                loginScrollContent
            }
        }
    }

    private var checkingSplash: some View {
        VStack(spacing: 16) {
            brandBadgeEmblem
            ProgressView()
                .tint(.brandPurpleAccent)
                .scaleEffect(1.2)
            Text("جاري التحقق من مفتاح التفعيل...")
                .font(.subheadline.weight(.semibold))
                .foregroundColor(.white.opacity(0.85))
        }
    }

    private var loginScrollContent: some View {
        ScrollView {
            VStack(spacing: 24) {
                Spacer(minLength: 40)
                brandBadgeEmblem

                VStack(spacing: 6) {
                    Text("تسجيل الدخول • \(manager.appDisplayName)")
                        .font(.title2.weight(.black))
                        .foregroundColor(.white)

                    Text("أدخل مفتاح التفعيل الخاص بك للمتابعة إلى إعداد السيرفر")
                        .font(.footnote)
                        .foregroundColor(.gray)
                        .multilineTextAlignment(.center)
                }

                loginCard

                Spacer(minLength: 24)

                Text(manager.appDisplayName)
                    .font(.system(.caption2, design: .monospaced).weight(.bold))
                    .foregroundColor(.white.opacity(0.35))
                    .padding(.bottom, 12)
            }
            .padding(.horizontal, 20)
        }
    }

    private var loginCard: some View {
        VStack(spacing: 16) {
            licenseInputSection
            licenseErrorBanner
            activateButton
            deviceIDButton
        }
        .padding(18)
        .background(Color.black.opacity(0.6))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(Color.brandPurpleAccent.opacity(0.5), lineWidth: 1.5)
        )
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .shadow(color: .black.opacity(0.6), radius: 14, y: 6)
    }

    private var licenseInputSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("مفتاح التفعيل (License Key)")
                .font(.caption.weight(.bold))
                .foregroundColor(.gray)

            HStack(spacing: 8) {
                TextField("R6X9-XXXX-XXXX-XXXX", text: $manager.licenseKeyInput)
                    .font(.system(.subheadline, design: .monospaced).weight(.semibold))
                    .foregroundColor(.white)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.characters)
                    .environment(\.layoutDirection, .leftToRight)
                    .tint(.brandPurpleAccent)

                Button {
                    manager.pasteLicenseFromClipboard()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "doc.on.clipboard.fill")
                            .font(.caption)
                        Text("لصق")
                            .font(.caption.weight(.bold))
                    }
                    .foregroundColor(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(Color.brandPurple.opacity(0.6))
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 12)
            .background(Color.black.opacity(0.8))
            .overlay(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .stroke(Color.brandPurpleAccent.opacity(0.55), lineWidth: 1.2)
            )
            .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
        }
    }

    @ViewBuilder
    private var licenseErrorBanner: some View {
        if let err = manager.licenseErrorMessage, !err.isEmpty {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundColor(.orange)
                Text(err)
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.orange)
                    .multilineTextAlignment(.leading)
                Spacer()
            }
            .padding(10)
            .background(Color.orange.opacity(0.12))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(Color.orange.opacity(0.45), lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
    }

    private var activateButton: some View {
        Button {
            manager.activateLicenseKey()
        } label: {
            HStack(spacing: 8) {
                if manager.isActivatingLicense {
                    ProgressView()
                        .tint(.white)
                } else {
                    Image(systemName: "checkmark.shield.fill")
                }
                Text(manager.isActivatingLicense ? "جاري التحقق..." : "تسجيل الدخول والتفعيل")
                    .font(.headline.weight(.bold))
            }
            .foregroundColor(.white)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .background(
                LinearGradient(
                    colors: [Color.brandPurple, Color.brandPurpleAccent],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            )
            .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
            .shadow(color: Color.brandPurpleAccent.opacity(0.45), radius: 10, y: 4)
        }
        .disabled(manager.isActivatingLicense)
    }

    private var deviceIDButton: some View {
        Button {
            manager.copyDeviceID()
            copiedDeviceFeedback = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
                copiedDeviceFeedback = false
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: copiedDeviceFeedback ? "checkmark.circle.fill" : "iphone.gen3")
                    .font(.caption)
                    .foregroundColor(copiedDeviceFeedback ? .green : .gray)
                Text(copiedDeviceFeedback ? "تم نسخ معرّف الجهاز" : "HWID: \(manager.deviceID)")
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundColor(.gray)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .environment(\.layoutDirection, .leftToRight)
            }
            .padding(.top, 4)
        }
    }

    private var brandBadgeEmblem: some View {
        ZStack {
            Circle()
                .fill(Color.brandPurpleAccent.opacity(0.18))
                .frame(width: 96, height: 96)

            Circle()
                .fill(Color.black)
                .frame(width: 78, height: 78)
                .overlay(
                    Circle()
                        .stroke(
                            LinearGradient(
                                colors: [Color.brandPurple, Color.brandPurpleAccent],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 2.5
                        )
                )

            VStack(spacing: 2) {
                Image(systemName: "key.fill")
                    .font(.title3)
                    .foregroundColor(.brandPurpleAccent)
                Text(manager.appDisplayName)
                    .font(.system(size: 16, weight: .black, design: .rounded))
                    .tracking(1.4)
                    .foregroundColor(.white)
            }
        }
        .shadow(color: Color.brandPurpleAccent.opacity(0.4), radius: 12)
    }
}

// MARK: - Step 2: Post-Login Wi-Fi Server Setup View

struct ServerSetupView: View {
    @ObservedObject var manager: LocationBridgeManager
    @State private var serverInput: String = ""

    var body: some View {
        ZStack {
            Color.midnightBlue.ignoresSafeArea()

            RadialGradient(
                colors: [Color.brandPurpleAccent.opacity(0.2), Color.clear],
                center: .top,
                startRadius: 20,
                endRadius: 340
            )
            .ignoresSafeArea()

            ScrollView {
                VStack(spacing: 22) {
                    Spacer(minLength: 32)
                    serverEmblem

                    VStack(spacing: 6) {
                        Text("الاتصال بسيرفر Wi-Fi")
                            .font(.title2.weight(.black))
                            .foregroundColor(.white)

                        Text("أدخل عنوان IP أو رابط السيرفر على جهاز ويندوز (المنفذ 8765) أو استخدم الاكتشاف التلقائي عبر Wi-Fi")
                            .font(.footnote)
                            .foregroundColor(.gray)
                            .multilineTextAlignment(.center)
                    }

                    serverCard

                    Button {
                        manager.logoutLicense()
                    } label: {
                        Label("تغيير مفتاح التفعيل", systemImage: "arrow.uturn.backward")
                            .font(.caption.weight(.semibold))
                            .foregroundColor(.gray)
                    }

                    Spacer(minLength: 20)
                }
                .padding(.horizontal, 20)
            }
        }
        .onAppear {
            serverInput = manager.serverHost
            manager.startBonjourDiscovery()
        }
    }

    private var serverEmblem: some View {
        ZStack {
            Circle()
                .fill(Color.brandPurpleAccent.opacity(0.18))
                .frame(width: 90, height: 90)
            Circle()
                .fill(Color.black)
                .frame(width: 72, height: 72)
                .overlay(
                    Circle()
                        .stroke(Color.brandPurpleAccent, lineWidth: 2)
                )
            Image(systemName: "wifi")
                .font(.title.weight(.bold))
                .foregroundColor(.brandPurpleAccent)
        }
    }

    private var serverCard: some View {
        VStack(spacing: 14) {
            statusPillBox
            serverTextFieldBox
            connectPrimaryButton
            bonjourAutoButton
            skipToMapButton
        }
        .padding(18)
        .background(Color.black.opacity(0.6))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(Color.brandPurpleAccent.opacity(0.5), lineWidth: 1.5)
        )
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .shadow(color: .black.opacity(0.6), radius: 14, y: 6)
    }

    private var statusPillBox: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Circle()
                    .fill(manager.isConnected ? Color.green : Color.orange)
                    .frame(width: 9, height: 9)
                Text(manager.connectionStatusText)
                    .font(.caption.weight(.bold))
                    .foregroundColor(.white)
                Spacer()
                if manager.isConnecting {
                    ProgressView()
                        .tint(.brandPurpleAccent)
                        .scaleEffect(0.75)
                }
            }

            if let discovered = manager.discoveredServiceName {
                Text("تم اكتشاف جسر Wi-Fi تلقائياً: \(discovered)")
                    .font(.caption2.weight(.semibold))
                    .foregroundColor(.green)
            }

            if let err = manager.lastNetworkError, !err.isEmpty {
                Text(err)
                    .font(.caption2)
                    .foregroundColor(.orange)
                    .lineLimit(2)
            }
        }
        .padding(12)
        .background(Color.black.opacity(0.75))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var serverTextFieldBox: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("عنوان السيرفر (IP أو Host)")
                .font(.caption.weight(.bold))
                .foregroundColor(.gray)

            TextField("192.168.1.100", text: $serverInput)
                .keyboardType(.URL)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .environment(\.layoutDirection, .leftToRight)
                .font(.system(.body, design: .monospaced))
                .foregroundColor(.white)
                .padding(12)
                .background(Color.black.opacity(0.8))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(Color.brandPurpleAccent.opacity(0.6), lineWidth: 1.2)
                )
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }

    private var connectPrimaryButton: some View {
        Button {
            manager.saveServerAndConnect(serverInput)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "bolt.horizontal.circle.fill")
                    .font(.headline)
                Text("حفظ والاتصال عبر Wi-Fi")
                    .font(.headline.weight(.bold))
            }
            .foregroundColor(.white)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .background(
                LinearGradient(
                    colors: [Color.brandPurple, Color.brandPurpleAccent],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            )
            .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
            .shadow(color: Color.brandPurpleAccent.opacity(0.4), radius: 8, y: 3)
        }
    }

    private var bonjourAutoButton: some View {
        Button {
            manager.enableAutoDiscovery()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "dot.radiowaves.left.and.right")
                Text("بحث تلقائي عبر Wi-Fi (_sogps._tcp)")
            }
            .font(.subheadline.weight(.bold))
            .foregroundColor(.brandPurpleAccent)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .background(Color.black.opacity(0.7))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(Color.brandPurpleAccent.opacity(0.65), lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }

    private var skipToMapButton: some View {
        Button {
            if !serverInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                manager.saveServerAndConnect(serverInput)
            }
            manager.proceedToMapAfterServerSave()
        } label: {
            Text("الدخول إلى الخريطة والمتابعة في الخلفية")
                .font(.caption.weight(.semibold))
                .foregroundColor(.white.opacity(0.7))
                .padding(.top, 4)
        }
    }
}

// MARK: - Supporting Map Models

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
    case serverSettings
    case savedLocations

    var id: Int {
        switch self {
        case .serverSettings: return 0
        case .savedLocations: return 1
        }
    }
}

// MARK: - Step 3: Main Map Interface (ContentView)

struct ContentView: View {
    @ObservedObject var manager: LocationBridgeManager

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
            resetAlertLayer
        }
        .animation(.easeInOut(duration: 0.22), value: manager.mode)
        .animation(.easeInOut(duration: 0.22), value: manager.showResetAlert)
        .animation(.easeInOut(duration: 0.2), value: showSearchResults)
        .onChange(of: manager.realCoordinate?.latitude) { _, _ in
            if !didCenterOnInitialRealLocation, let real = manager.realCoordinate {
                didCenterOnInitialRealLocation = true
                centerMap(on: real, spanDelta: 0.025)
            }
        }
        .sheet(item: $activeSheet) { sheet in
            switch sheet {
            case .serverSettings:
                ServerSettingsSheet(manager: manager)
                    .environment(\.layoutDirection, .rightToLeft)
                    .preferredColorScheme(.dark)

            case .savedLocations:
                SavedLocationsSheet(manager: manager) { location in
                    manager.selectTarget(location.coordinate, name: location.name)
                    centerMap(on: location.coordinate, spanDelta: 0.015)
                    activeSheet = nil
                }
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
                            Color.brandPurpleAccent,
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

    // MARK: - Overlay Controls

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
    private var resetAlertLayer: some View {
        if manager.showResetAlert {
            ResetLocationAlertOverlay(
                countdown: manager.resetCountdown,
                distanceKm: manager.formattedDistanceKm,
                onDismiss: {
                    manager.dismissResetAlert()
                }
            )
            .transition(.opacity.combined(with: .scale(scale: 0.95)))
            .zIndex(100)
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
                // Connection Status Pill (Opens Server/IP Sheet on Tap)
                Button {
                    activeSheet = .serverSettings
                } label: {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(manager.isConnected ? Color.green : Color.orange)
                            .frame(width: 9, height: 9)
                            .shadow(color: (manager.isConnected ? Color.green : Color.orange).opacity(0.8), radius: 4)

                        Text(manager.connectionStatusText)
                            .font(.caption.weight(.semibold))
                            .foregroundColor(.white)
                            .lineLimit(1)

                        Image(systemName: "wifi")
                            .font(.caption2.weight(.bold))
                            .foregroundColor(.brandPurpleAccent)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Color.midnightBlue.opacity(0.94))
                    .overlay(
                        Capsule()
                            .stroke(manager.isConnected ? Color.brandPurpleAccent.opacity(0.7) : Color.black, lineWidth: 1.2)
                    )
                    .clipShape(Capsule())
                    .shadow(color: .black.opacity(0.45), radius: 6, y: 3)
                }

                Spacer()

                // Preserved App Brand Badge
                Text(manager.appDisplayName)
                    .font(.caption.weight(.black))
                    .tracking(1.4)
                    .foregroundColor(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color.black.opacity(0.88))
                    .overlay(
                        Capsule()
                            .stroke(Color.brandPurple.opacity(0.9), lineWidth: 1.2)
                    )
                    .clipShape(Capsule())

                // Favorites & Recents Sheet Button
                Button {
                    isSearchFocused = false
                    showSearchResults = false
                    activeSheet = .savedLocations
                } label: {
                    Image(systemName: "star.circle.fill")
                        .font(.title3)
                        .foregroundColor(.brandPurpleAccent)
                        .frame(width: 38, height: 38)
                        .background(Color.midnightBlue.opacity(0.95))
                        .overlay(
                            Circle()
                                .stroke(Color.black, lineWidth: 1.5)
                        )
                        .clipShape(Circle())
                        .shadow(color: .black.opacity(0.45), radius: 5, y: 3)
                }
                .accessibilityLabel("المفضلة وسجل البحث")
            }

            // Search Bar (Place names via MKLocalSearch & pasted lat, lon)
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundColor(.brandPurpleAccent)
                    .font(.subheadline.weight(.semibold))

                TextField("ابحث عن مكان أو الصق الإحداثيات (lat, lon)", text: $searchText)
                    .font(.subheadline)
                    .foregroundColor(.white)
                    .tint(.brandPurpleAccent)
                    .focused($isSearchFocused)
                    .submitLabel(.search)
                    .onSubmit {
                        performSearch()
                    }

                if isSearching {
                    ProgressView()
                        .tint(.brandPurpleAccent)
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
                        .background(
                            LinearGradient(
                                colors: [Color.brandPurple, Color.brandPurpleAccent],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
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
                                .foregroundColor(.brandPurpleAccent)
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
        .frame(maxHeight: 210)
        .background(Color.midnightBlue.opacity(0.97))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color.brandPurple.opacity(0.6), lineWidth: 1)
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
                        .foregroundColor(manager.isSpoofing ? .brandPurpleAccent : .gray)

                    Text(manager.formattedCoordinates)
                        .font(.system(.caption, design: .monospaced).weight(.semibold))
                        .foregroundColor(.white)
                        .environment(\.layoutDirection, .leftToRight)
                        .lineLimit(1)
                }

                HStack(spacing: 8) {
                    Label("\(manager.formattedDistanceKm) كم", systemImage: "ruler")
                        .font(.caption2.weight(.medium))
                        .foregroundColor(manager.distanceKm > 15.0 ? .orange : .gray)

                    if manager.mode == .route && manager.isSpoofing {
                        Text(manager.routeCompleted ? "• وصلت للوجهة" : "• \(Int(manager.routeProgress * 100))%")
                            .font(.caption2.weight(.bold))
                            .foregroundColor(.brandPurpleAccent)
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
                        .foregroundColor(manager.isCurrentTargetFavorite ? .brandPurpleAccent : .white)

                    Text(manager.isCurrentTargetFavorite ? "محفوظ" : "حفظ")
                        .font(.caption2.weight(.bold))
                        .foregroundColor(.white)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(manager.isCurrentTargetFavorite ? Color.brandPurple.opacity(0.45) : Color.black.opacity(0.7))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(Color.brandPurpleAccent.opacity(0.6), lineWidth: 1)
                )
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .accessibilityLabel("حفظ في المفضلة")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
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
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundColor(.brandPurpleAccent)
                    Text(mapStyleOption.title)
                        .font(.system(size: 9, weight: .bold))
                        .foregroundColor(.white)
                }
                .frame(width: 48, height: 48)
                .background(Color.midnightBlue.opacity(0.95))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(Color.black, lineWidth: 1.5)
                )
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .shadow(color: .black.opacity(0.55), radius: 6, y: 3)
            }
            .accessibilityLabel("تبديل نمط الخريطة")

            Button {
                if let real = manager.realCoordinate {
                    centerMap(on: real, spanDelta: 0.015)
                }
            } label: {
                Image(systemName: "location.fill")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundColor(manager.realCoordinate != nil ? .white : .gray)
                    .frame(width: 48, height: 48)
                    .background(Color.midnightBlue.opacity(0.95))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .stroke(Color.black, lineWidth: 1.5)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .shadow(color: .black.opacity(0.55), radius: 6, y: 3)
            }
            .accessibilityLabel("العودة للموقع الحقيقي")
        }
    }

    // MARK: - Bottom Control Card

    private var bottomControlCard: some View {
        VStack(spacing: 12) {
            modePickerRow
            speedSliderRow
            startStopButton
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
                    HStack(spacing: 6) {
                        Image(systemName: modeOption.iconName)
                            .font(.caption.weight(.bold))
                        Text(modeOption.rawValue)
                            .font(.subheadline.weight(.bold))
                    }
                    .foregroundColor(isSelected ? .white : .gray)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9)
                    .background(
                        Group {
                            if isSelected {
                                LinearGradient(
                                    colors: [Color.brandPurple, Color.brandPurpleAccent],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                            } else {
                                Color.black.opacity(0.65)
                            }
                        }
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                }
            }
        }
        .padding(4)
        .background(Color.black.opacity(0.75))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var speedSliderRow: some View {
        VStack(spacing: 4) {
            HStack {
                Label("السرعة", systemImage: "speedometer")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.gray)

                Spacer()

                Text("\(Int(manager.speedKmh)) كم/ساعة")
                    .font(.caption.weight(.bold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.black.opacity(0.7))
                    .clipShape(Capsule())
            }

            Slider(value: $manager.speedKmh, in: 5...120, step: 1)
                .tint(.brandPurpleAccent)
        }
    }

    private var startStopButton: some View {
        Button {
            isSearchFocused = false
            showSearchResults = false
            manager.toggleSpoofing()
        } label: {
            HStack(spacing: 10) {
                Image(systemName: manager.isSpoofing ? "stop.circle.fill" : "play.circle.fill")
                    .font(.title3.weight(.bold))

                Text(manager.isSpoofing ? "إيقاف التزوير والعودة للحقيقي" : "بدء التزوير الآن")
                    .font(.headline.weight(.bold))
            }
            .foregroundColor(.white)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .background(
                Group {
                    if manager.isSpoofing {
                        LinearGradient(
                            colors: [Color(red: 0.72, green: 0.08, blue: 0.16), Color.red],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    } else {
                        LinearGradient(
                            colors: [Color.brandPurple, Color.brandPurpleAccent],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    }
                }
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(Color.white.opacity(0.15), lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .shadow(
                color: (manager.isSpoofing ? Color.red : Color.brandPurpleAccent).opacity(0.45),
                radius: 10,
                y: 4
            )
        }
    }

    // MARK: - Actions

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

// MARK: - Map Annotations

private struct TargetMapPin: View {
    let isActive: Bool

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Circle()
                    .fill(isActive ? Color.brandPurpleAccent.opacity(0.3) : Color.brandPurple.opacity(0.25))
                    .frame(width: 40, height: 40)

                Circle()
                    .fill(
                        LinearGradient(
                            colors: [Color.brandPurple, Color.brandPurpleAccent],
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
                .fill(Color.brandPurple)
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
                .fill(Color.brandPurpleAccent.opacity(0.35))
                .frame(width: 28, height: 28)
            Circle()
                .fill(Color.white)
                .frame(width: 14, height: 14)
            Circle()
                .fill(Color.brandPurple)
                .frame(width: 9, height: 9)
        }
        .shadow(color: .brandPurpleAccent.opacity(0.7), radius: 5)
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
                                isSpoofing ? Color.brandPurpleAccent : Color.brandPurple.opacity(0.5),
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
                            colors: [Color.brandPurple, Color.brandPurpleAccent],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: knobRadius * 2, height: knobRadius * 2)
                    .overlay(
                        Circle()
                            .stroke(Color.white.opacity(0.7), lineWidth: 1.5)
                    )
                    .shadow(color: Color.brandPurpleAccent.opacity(0.65), radius: 6)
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

// MARK: - 5-Second Location Services Reset Modal Overlay (> 15 km)

private struct ResetLocationAlertOverlay: View {
    let countdown: Int
    let distanceKm: String
    let onDismiss: () -> Void

    var body: some View {
        ZStack {
            Color.black.opacity(0.78)
                .ignoresSafeArea()

            VStack(spacing: 18) {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.title2)
                        .foregroundColor(.orange)

                    Text("تحديث خدمات الموقع")
                        .font(.headline.weight(.bold))
                        .foregroundColor(.white)
                }

                ZStack {
                    Circle()
                        .stroke(Color.black, lineWidth: 8)
                        .frame(width: 86, height: 86)

                    Circle()
                        .trim(from: 0, to: CGFloat(max(0, min(5, countdown))) / 5.0)
                        .stroke(
                            LinearGradient(
                                colors: [Color.brandPurple, Color.brandPurpleAccent],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            style: StrokeStyle(lineWidth: 8, lineCap: .round)
                        )
                        .rotationEffect(.degrees(-90))
                        .frame(width: 86, height: 86)
                        .animation(.linear(duration: 0.9), value: countdown)

                    Text("\(countdown)")
                        .font(.system(size: 32, weight: .black, design: .rounded))
                        .foregroundColor(.white)
                }

                VStack(spacing: 6) {
                    Text("المسافة إلى الهدف (\(distanceKm) كم) تتجاوز 15 كم.")
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.orange)
                        .multilineTextAlignment(.center)

                    Text("لضمان استقرار التزوير وعدم ارتداد الإشارة، قم بإيقاف خدمات الموقع (Location Services) ثم إعادة تشغيلها الآن.")
                        .font(.footnote)
                        .foregroundColor(.white.opacity(0.88))
                        .multilineTextAlignment(.center)
                }

                Button(action: onDismiss) {
                    Text("تم، متابعة")
                        .font(.subheadline.weight(.bold))
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(
                            LinearGradient(
                                colors: [Color.brandPurple, Color.brandPurpleAccent],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
            }
            .padding(22)
            .background(Color.midnightBlue)
            .overlay(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .stroke(Color.brandPurpleAccent.opacity(0.8), lineWidth: 1.5)
            )
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .shadow(color: .black.opacity(0.75), radius: 20)
            .padding(.horizontal, 28)
        }
    }
}

// MARK: - Server / IP Settings Sheet (Tapped from Top Status Pill)

private struct ServerSettingsSheet: View {
    @ObservedObject var manager: LocationBridgeManager
    @Environment(\.dismiss) private var dismiss

    @State private var ipDraft: String = ""

    var body: some View {
        NavigationStack {
            ZStack {
                Color.midnightBlue.ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 16) {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Circle()
                                    .fill(manager.isConnected ? Color.green : Color.orange)
                                    .frame(width: 10, height: 10)
                                Text(manager.connectionStatusText)
                                    .font(.headline)
                                    .foregroundColor(.white)
                                Spacer()
                            }

                            Text("الخدمة التلقائية: _sogps._tcp • المنفذ: 8765")
                                .font(.caption)
                                .foregroundColor(.gray)

                            if let discovered = manager.discoveredServiceName {
                                Text("السيرفر المكتشف: \(discovered)")
                                    .font(.caption.weight(.semibold))
                                    .foregroundColor(.brandPurpleAccent)
                            }

                            if !manager.licenseRemainingDisplay.isEmpty {
                                Text("الاشتراك نشط • المتبقي: \(manager.licenseRemainingDisplay)")
                                    .font(.caption.weight(.semibold))
                                    .foregroundColor(.green)
                            }

                            if let err = manager.lastNetworkError, !err.isEmpty {
                                Text(err)
                                    .font(.caption2)
                                    .foregroundColor(.orange)
                                    .lineLimit(2)
                            }
                        }
                        .padding(14)
                        .background(Color.black.opacity(0.6))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .stroke(Color.brandPurple.opacity(0.5), lineWidth: 1)
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

                        VStack(alignment: .leading, spacing: 8) {
                            Text("عنوان السيرفر (IP أو Host)")
                                .font(.subheadline.weight(.semibold))
                                .foregroundColor(.white)

                            TextField("192.168.1.100", text: $ipDraft)
                                .keyboardType(.URL)
                                .autocorrectionDisabled()
                                .textInputAutocapitalization(.never)
                                .environment(\.layoutDirection, .leftToRight)
                                .font(.system(.body, design: .monospaced))
                                .foregroundColor(.white)
                                .padding(12)
                                .background(Color.black.opacity(0.75))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .stroke(Color.brandPurpleAccent.opacity(0.6), lineWidth: 1)
                                )
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }

                        Button {
                            manager.saveServerAndConnect(ipDraft)
                            dismiss()
                        } label: {
                            Text("حفظ والاتصال بالسيرفر")
                                .font(.headline)
                                .foregroundColor(.white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 13)
                                .background(
                                    LinearGradient(
                                        colors: [Color.brandPurple, Color.brandPurpleAccent],
                                        startPoint: .leading,
                                        endPoint: .trailing
                                    )
                                )
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }

                        Button {
                            manager.enableAutoDiscovery()
                            dismiss()
                        } label: {
                            HStack {
                                Image(systemName: "dot.radiowaves.left.and.right")
                                Text("استخدام الاكتشاف التلقائي (Bonjour)")
                            }
                            .font(.subheadline.weight(.bold))
                            .foregroundColor(.brandPurpleAccent)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(Color.black.opacity(0.65))
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .stroke(Color.brandPurpleAccent.opacity(0.7), lineWidth: 1)
                            )
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }

                        HStack {
                            Button {
                                manager.reconnect()
                            } label: {
                                Label("إعادة الاتصال", systemImage: "arrow.clockwise")
                                    .font(.footnote.weight(.semibold))
                                    .foregroundColor(.gray)
                            }

                            Spacer()

                            Button {
                                dismiss()
                                manager.logoutLicense()
                            } label: {
                                Label("تسجيل الخروج", systemImage: "lock.fill")
                                    .font(.footnote.weight(.semibold))
                                    .foregroundColor(.red)
                            }
                        }
                        .padding(.top, 4)
                    }
                    .padding(18)
                }
            }
            .navigationTitle("إعدادات السيرفر")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("إغلاق") {
                        dismiss()
                    }
                    .foregroundColor(.brandPurpleAccent)
                }
            }
            .onAppear {
                ipDraft = manager.serverHost
            }
        }
        .presentationDetents([.medium, .large])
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
                    .foregroundColor(.brandPurpleAccent)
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
                    .foregroundColor(.brandPurpleAccent.opacity(0.6))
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
                                        .foregroundColor(.brandPurpleAccent)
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
                                .stroke(Color.brandPurple.opacity(0.45), lineWidth: 1)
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
