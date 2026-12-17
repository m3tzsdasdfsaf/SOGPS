import SwiftUI
import UIKit
import MapKit
import CoreLocation
import NetworkExtension

// MARK: - Dark Minimalist Theme Palette (#000000 & #091220)

private extension Color {
    static let midnightBlue = Color(red: 9.0 / 255.0, green: 18.0 / 255.0, blue: 32.0 / 255.0)
    static let brandPurple = Color(red: 128.0 / 255.0, green: 0.0 / 255.0, blue: 128.0 / 255.0)
    static let brandPurpleAccent = Color.purple
}

// MARK: - Screen 1: License Key Login View

struct LicenseLoginView: View {
    @ObservedObject var manager: LocationBridgeManager
    @State private var copiedDeviceFeedback: Bool = false

    var body: some View {
        ZStack {
            Color.midnightBlue.ignoresSafeArea()

            RadialGradient(
                colors: [Color.brandPurpleAccent.opacity(0.22), Color.clear],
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
            brandEmblem
            ProgressView()
                .tint(.brandPurpleAccent)
                .scaleEffect(1.2)
            Text("جاري التحقق من مفتاح الترخيص...")
                .font(.subheadline.weight(.semibold))
                .foregroundColor(.white.opacity(0.85))
        }
    }

    private var loginScrollContent: some View {
        ScrollView {
            VStack(spacing: 24) {
                Spacer(minLength: 42)
                brandEmblem

                VStack(spacing: 6) {
                    Text("تسجيل الدخول • \(manager.appDisplayName)")
                        .font(.title2.weight(.black))
                        .foregroundColor(.white)

                    Text("أدخل مفتاح الترخيص للتحكم بالموقع عبر السيرفر")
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

    private var brandEmblem: some View {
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

    private var loginCard: some View {
        VStack(spacing: 16) {
            keyInputBox
            errorBanner
            activateButton
            deviceIDRow
        }
        .padding(18)
        .background(Color.black.opacity(0.75))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(Color.brandPurpleAccent.opacity(0.45), lineWidth: 1.4)
        )
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .shadow(color: .black.opacity(0.6), radius: 14, y: 6)
    }

    private var keyInputBox: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("مفتاح الترخيص (License Key)")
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
                    .background(Color.brandPurple.opacity(0.65))
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 12)
            .background(Color.midnightBlue.opacity(0.9))
            .overlay(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .stroke(Color.brandPurpleAccent.opacity(0.5), lineWidth: 1.2)
            )
            .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
        }
    }

    @ViewBuilder
    private var errorBanner: some View {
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
                Text(manager.isActivatingLicense ? "جاري التحقق..." : "تسجيل الدخول")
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
            .shadow(color: Color.brandPurpleAccent.opacity(0.4), radius: 10, y: 4)
        }
        .disabled(manager.isActivatingLicense)
    }

    private var deviceIDRow: some View {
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
                Text(copiedDeviceFeedback ? "تم نسخ معرّف الجهاز" : "ID: \(manager.deviceID)")
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundColor(.gray)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .environment(\.layoutDirection, .leftToRight)
            }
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
    case vpsSettings
    case savedLocations

    var id: Int {
        switch self {
        case .vpsSettings: return 0
        case .savedLocations: return 1
        }
    }
}

// MARK: - Screen 2: Main Map & Auto-VPN Control View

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

    var body: some View {
        ZStack {
            Color.midnightBlue.ignoresSafeArea()
            mapLayer
            controlsOverlayLayer
        }
        .animation(.easeInOut(duration: 0.2), value: manager.workflowPhase)
        .animation(.easeInOut(duration: 0.2), value: showSearchResults)
        .onChange(of: manager.realCoordinate?.latitude) { _, _ in
            if !didCenterOnInitialRealLocation, let real = manager.realCoordinate {
                didCenterOnInitialRealLocation = true
                centerMap(on: real, spanDelta: 0.025)
            }
        }
        .sheet(item: $activeSheet) { sheet in
            switch sheet {
            case .vpsSettings:
                VPSSettingsSheet(manager: manager)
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

                Annotation("الهدف", coordinate: manager.targetCoordinate) {
                    TargetMapPin(isActive: manager.isSpoofing)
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

            if manager.workflowPhase != .idle {
                workflowStatusBanner
            }

            if showSearchResults && !searchResults.isEmpty {
                searchResultsDropdown
            }

            Spacer()

            HStack(alignment: .bottom) {
                Spacer()
                floatingSideButtons
            }
            .padding(.bottom, 4)

            bottomControlCard
        }
        .padding(.horizontal, 14)
        .padding(.top, 8)
        .padding(.bottom, 10)
    }

    // MARK: - Top Bar

    private var topBarSection: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                // VPS & VPN Status Pill
                Button {
                    activeSheet = .vpsSettings
                } label: {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(vpnDotColor)
                            .frame(width: 8, height: 8)

                        Text(manager.vpnStatusText)
                            .font(.caption.weight(.bold))
                            .foregroundColor(.white)
                            .lineLimit(1)

                        Image(systemName: "server.rack")
                            .font(.caption2.weight(.bold))
                            .foregroundColor(.brandPurpleAccent)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Color.black.opacity(0.88))
                    .overlay(
                        Capsule()
                            .stroke(Color.brandPurpleAccent.opacity(0.65), lineWidth: 1.1)
                    )
                    .clipShape(Capsule())
                    .shadow(color: .black.opacity(0.45), radius: 6, y: 3)
                }

                Spacer()

                // Preserved Custom App Brand Badge
                Text(manager.appDisplayName)
                    .font(.caption.weight(.black))
                    .tracking(1.4)
                    .foregroundColor(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color.black.opacity(0.9))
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

            // Search Bar (Place names via MKLocalSearch & pasted lat, lon)
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundColor(.brandPurpleAccent)
                    .font(.subheadline.weight(.semibold))

                TextField("ابحث عن مكان أو الصق الإحداثيات (Lat, Lng)", text: $searchText)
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
                        .background(Color.brandPurple)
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

    private var vpnDotColor: Color {
        switch manager.vpnStatus {
        case .connected:
            return .green
        case .connecting, .reasserting, .disconnecting:
            return .orange
        default:
            return .gray
        }
    }

    // MARK: - Auto-VPN Workflow Status Banner

    private var workflowStatusBanner: some View {
        HStack(spacing: 10) {
            if manager.workflowPhase.isBusy {
                ProgressView()
                    .tint(.brandPurpleAccent)
                    .scaleEffect(0.85)
            } else if case .success = manager.workflowPhase {
                Image(systemName: "checkmark.shield.fill")
                    .foregroundColor(.green)
                    .font(.title3)
            } else if case .error = manager.workflowPhase {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundColor(.orange)
                    .font(.title3)
            }

            Text(manager.workflowPhase.displayMessage)
                .font(.caption.weight(.bold))
                .foregroundColor(.white)
                .multilineTextAlignment(.leading)

            Spacer(minLength: 4)

            if !manager.workflowPhase.isBusy {
                Button {
                    manager.dismissWorkflowStatus()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundColor(.white.opacity(0.65))
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(bannerBackgroundColor)
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(bannerBorderColor, lineWidth: 1.2)
        )
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .shadow(color: .black.opacity(0.55), radius: 8, y: 3)
        .transition(.move(edge: .top).combined(with: .opacity))
    }

    private var bannerBackgroundColor: Color {
        switch manager.workflowPhase {
        case .success:
            return Color(red: 0.04, green: 0.28, blue: 0.14).opacity(0.96)
        case .error:
            return Color(red: 0.32, green: 0.12, blue: 0.04).opacity(0.96)
        default:
            return Color.black.opacity(0.92)
        }
    }

    private var bannerBorderColor: Color {
        switch manager.workflowPhase {
        case .success:
            return Color.green.opacity(0.8)
        case .error:
            return Color.orange.opacity(0.8)
        default:
            return Color.brandPurpleAccent.opacity(0.8)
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
        .frame(maxHeight: 200)
        .background(Color.midnightBlue.opacity(0.97))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color.brandPurple.opacity(0.6), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .shadow(color: .black.opacity(0.6), radius: 10, y: 5)
    }

    // MARK: - Live Coordinates Info Bar

    private var infoBarSection: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Image(systemName: manager.isSpoofing ? "location.fill" : "scope")
                        .font(.caption)
                        .foregroundColor(manager.isSpoofing ? .green : .gray)

                    Text(manager.formattedCoordinates)
                        .font(.system(.caption, design: .monospaced).weight(.semibold))
                        .foregroundColor(.white)
                        .environment(\.layoutDirection, .leftToRight)
                        .lineLimit(1)
                }

                Label("\(manager.formattedDistanceKm) كم عن موقعك الحقيقي", systemImage: "ruler")
                    .font(.caption2.weight(.medium))
                    .foregroundColor(.gray)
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
                .background(manager.isCurrentTargetFavorite ? Color.brandPurple.opacity(0.45) : Color.black.opacity(0.75))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(Color.brandPurpleAccent.opacity(0.5), lineWidth: 1)
                )
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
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
                        .foregroundColor(.brandPurpleAccent)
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
        }
    }

    // MARK: - Dark Minimalist Bottom Control Card

    private var bottomControlCard: some View {
        VStack(spacing: 10) {
            // Primary Button: Connect VPN -> Set Location -> Disconnect VPN
            Button {
                isSearchFocused = false
                showSearchResults = false
                manager.setLocationWithAutoVPN()
            } label: {
                HStack(spacing: 10) {
                    if manager.workflowPhase.isBusy {
                        ProgressView()
                            .tint(.white)
                    } else {
                        Image(systemName: "location.north.circle.fill")
                            .font(.title3.weight(.bold))
                    }
                    Text("تثبيت الموقع الآن")
                        .font(.headline.weight(.black))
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
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .shadow(color: Color.brandPurpleAccent.opacity(0.42), radius: 10, y: 4)
            }
            .disabled(manager.workflowPhase.isBusy)

            // Separate Clear Button: Temporary Connect -> Clear -> Auto Disconnect VPN
            Button {
                isSearchFocused = false
                showSearchResults = false
                manager.clearLocationWithAutoVPN()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.uturn.backward.circle.fill")
                        .font(.subheadline.weight(.bold))
                        .foregroundColor(.red)
                    Text("إلغاء المحاكاة / العودة للموقع الحقيقي")
                        .font(.subheadline.weight(.bold))
                        .foregroundColor(.white)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(Color.black.opacity(0.85))
                .overlay(
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .stroke(Color.red.opacity(0.55), lineWidth: 1.2)
                )
                .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
            }
            .disabled(manager.workflowPhase.isBusy)

            HStack {
                Text(manager.appDisplayName)
                    .font(.system(size: 10, weight: .black, design: .monospaced))
                    .tracking(1.5)
                    .foregroundColor(.brandPurpleAccent.opacity(0.85))

                Text("•")
                    .font(.system(size: 10))
                    .foregroundColor(.gray.opacity(0.5))

                Text("Auto VPN Connect & Hide")
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundColor(.white.opacity(0.45))
            }
            .padding(.top, 2)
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

    // MARK: - Helpers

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

// MARK: - Map Pin Annotation

private struct TargetMapPin: View {
    let isActive: Bool

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Circle()
                    .fill((isActive ? Color.green : Color.brandPurpleAccent).opacity(0.28))
                    .frame(width: 40, height: 40)

                Circle()
                    .fill(
                        LinearGradient(
                            colors: isActive ? [Color.green, Color(red: 0.05, green: 0.55, blue: 0.25)] : [Color.brandPurple, Color.brandPurpleAccent],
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
                .fill(isActive ? Color.green : Color.brandPurple)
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

// MARK: - VPS Server & Tunnel Configuration Sheet

private struct VPSSettingsSheet: View {
    @ObservedObject var manager: LocationBridgeManager
    @Environment(\.dismiss) private var dismiss

    @State private var urlDraft: String = ""
    @State private var udidDraft: String = ""
    @State private var portDraft: String = ""

    var body: some View {
        NavigationStack {
            ZStack {
                Color.midnightBlue.ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 16) {
                        statusCard
                        urlField
                        pairingUDIDField
                        tunnelPortField
                        saveButton
                        logoutButton
                    }
                    .padding(18)
                }
            }
            .navigationTitle("إعدادات السيرفر (VPS)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("إغلاق") { dismiss() }
                        .foregroundColor(.brandPurpleAccent)
                }
            }
            .onAppear {
                urlDraft = manager.vpsServerURL
                udidDraft = manager.pairingUDID
                portDraft = String(manager.tunnelPort)
            }
        }
        .presentationDetents([.medium, .large])
    }

    private var statusCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("حالة النفق والاشتراك")
                .font(.caption.weight(.bold))
                .foregroundColor(.brandPurpleAccent)

            Text("الـ VPN: \(manager.vpnStatusText)")
                .font(.subheadline.weight(.semibold))
                .foregroundColor(.white)

            if !manager.licenseRemainingDisplay.isEmpty {
                Text("الاشتراك نشط • المتبقي: \(manager.licenseRemainingDisplay)")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.green)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color.black.opacity(0.75))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var urlField: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("رابط سيرفر VPS")
                .font(.caption.weight(.bold))
                .foregroundColor(.gray)

            TextField("http://185.227.69.163:5050", text: $urlDraft)
                .keyboardType(.URL)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .environment(\.layoutDirection, .leftToRight)
                .font(.system(.subheadline, design: .monospaced))
                .foregroundColor(.white)
                .padding(12)
                .background(Color.black.opacity(0.8))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(Color.brandPurpleAccent.opacity(0.55), lineWidth: 1)
                )
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }

    private var pairingUDIDField: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("معرّف الاقتران / UDID الجهاز (اختياري)")
                .font(.caption.weight(.bold))
                .foregroundColor(.gray)

            TextField("00008030-XXXXXXXXXXXXXXXX", text: $udidDraft)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .environment(\.layoutDirection, .leftToRight)
                .font(.system(.caption, design: .monospaced))
                .foregroundColor(.white)
                .padding(12)
                .background(Color.black.opacity(0.8))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(Color.white.opacity(0.15), lineWidth: 1)
                )
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }

    private var tunnelPortField: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("منفذ نفق VPN / WireGuard")
                .font(.caption.weight(.bold))
                .foregroundColor(.gray)

            TextField("51820", text: $portDraft)
                .keyboardType(.numberPad)
                .environment(\.layoutDirection, .leftToRight)
                .font(.system(.subheadline, design: .monospaced))
                .foregroundColor(.white)
                .padding(12)
                .background(Color.black.opacity(0.8))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(Color.white.opacity(0.15), lineWidth: 1)
                )
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }

    private var saveButton: some View {
        Button {
            manager.saveVPSConfiguration(
                url: urlDraft,
                pairingUDID: udidDraft,
                tunnelPort: Int(portDraft) ?? 51820
            )
            dismiss()
        } label: {
            Text("حفظ إعدادات السيرفر")
                .font(.headline.weight(.bold))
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
    }

    private var logoutButton: some View {
        Button {
            dismiss()
            manager.logoutLicense()
        } label: {
            Label("تسجيل الخروج", systemImage: "lock.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundColor(.red)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 11)
                .background(Color.black.opacity(0.75))
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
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
                    Button("إغلاق") { dismiss() }
                        .foregroundColor(.brandPurpleAccent)
                }

                if selectedTab == 1 && !manager.recentSearches.isEmpty {
                    ToolbarItem(placement: .primaryAction) {
                        Button("مسح السجل") { manager.clearRecentSearches() }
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
