import SwiftUI
import UIKit
import MapKit
import CoreLocation
import UniformTypeIdentifiers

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
    case connectionControl
    case pastePairing
    case nativeDocumentPicker
    case hiddenDeveloper
    case savedLocations

    var id: Int {
        switch self {
        case .connectionControl: return 0
        case .pastePairing: return 1
        case .nativeDocumentPicker: return 2
        case .hiddenDeveloper: return 3
        case .savedLocations: return 4
        }
    }
}

// MARK: - Native UIKit Document Picker (Zero Freeze, asCopy: true)

private struct NativePairingDocumentPicker: UIViewControllerRepresentable {
    let onPickedURL: (URL) -> Void
    let onCancel: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onPickedURL: onPickedURL, onCancel: onCancel)
    }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: true)
        picker.allowsMultipleSelection = false
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPickedURL: (URL) -> Void
        let onCancel: () -> Void

        init(onPickedURL: @escaping (URL) -> Void, onCancel: @escaping () -> Void) {
            self.onPickedURL = onPickedURL
            self.onCancel = onCancel
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            guard let url = urls.first else {
                onCancel()
                return
            }
            onPickedURL(url)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            onCancel()
        }
    }
}

// MARK: - Main ContentView

struct ContentView: View {
    @ObservedObject var licenseManager: LicenseManager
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
    @State private var queuedNextSheet: ActiveMapSheet?
    @State private var isImportingPairing: Bool = false
    @State private var pairingAlertTitle: String = "حالة ملف الاقتران"
    @State private var pairingAlertMessage: String?
    @State private var pairingToastMessage: String?

    @State private var joystickContainerOffset: CGSize = .zero
    @State private var joystickContainerDrag: CGSize = .zero

    var body: some View {
        ZStack {
            Color.midnightBlue.ignoresSafeArea()
            mapLayer
            controlsOverlayLayer
            pairingToastLayer
            resetAlertLayer
        }
        .animation(.easeInOut(duration: 0.22), value: manager.mode)
        .animation(.easeInOut(duration: 0.22), value: manager.showResetAlert)
        .animation(.easeInOut(duration: 0.22), value: manager.showVPNDisconnectBanner)
        .animation(.easeInOut(duration: 0.2), value: showSearchResults)
        .animation(.easeInOut(duration: 0.22), value: pairingToastMessage)
        .onChange(of: manager.realCoordinate?.latitude) { _, _ in
            if !didCenterOnInitialRealLocation, let real = manager.realCoordinate {
                didCenterOnInitialRealLocation = true
                centerMap(on: real, spanDelta: 0.025)
            }
        }
        .sheet(
            item: $activeSheet,
            onDismiss: { openQueuedSheetIfNeeded() }
        ) { sheet in
            sheetContent(for: sheet)
        }
        .alert(pairingAlertTitle, isPresented: Binding(
            get: { pairingAlertMessage != nil },
            set: { if !$0 { pairingAlertMessage = nil } }
        )) {
            Button("حسناً", role: .cancel) {
                pairingAlertMessage = nil
            }
        } message: {
            Text(pairingAlertMessage ?? "")
        }
    }

    @ViewBuilder
    private func sheetContent(for sheet: ActiveMapSheet) -> some View {
        switch sheet {
        case .connectionControl:
            ConnectionControlSheet(
                manager: manager,
                onOpenPasteSheet: {
                    queuedNextSheet = .pastePairing
                    activeSheet = nil
                },
                onOpenNativePicker: {
                    queuedNextSheet = .nativeDocumentPicker
                    activeSheet = nil
                },
                onScanDocumentsFolder: {
                    scanDocumentsFolderManually()
                }
            )
            .environment(\.layoutDirection, .rightToLeft)
            .preferredColorScheme(.dark)

        case .pastePairing:
            PastePairingSheet(
                onSaveText: { rawText in
                    activeSheet = nil
                    importPairingText(rawText)
                }
            )
            .environment(\.layoutDirection, .rightToLeft)
            .preferredColorScheme(.dark)

        case .nativeDocumentPicker:
            NativePairingDocumentPicker(
                onPickedURL: { url in
                    activeSheet = nil
                    importPairingURL(url)
                },
                onCancel: {
                    activeSheet = nil
                }
            )
            .ignoresSafeArea()

        case .hiddenDeveloper:
            HiddenDeveloperSheet(
                manager: manager,
                licenseManager: licenseManager,
                onOpenPasteSheet: {
                    queuedNextSheet = .pastePairing
                    activeSheet = nil
                },
                onOpenNativePicker: {
                    queuedNextSheet = .nativeDocumentPicker
                    activeSheet = nil
                }
            )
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

            if manager.showVPNDisconnectBanner && manager.transportMode == .cellular5G {
                vpnDisconnectReminderBanner
            }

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

    private var vpnDisconnectReminderBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "checkmark.shield.fill")
                .font(.title3)
                .foregroundColor(.green)

            Text(manager.vpnDisconnectMessage)
                .font(.caption.weight(.bold))
                .foregroundColor(.white)
                .multilineTextAlignment(.leading)

            Spacer(minLength: 4)

            Button {
                manager.dismissVPNDisconnectBanner()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.subheadline)
                    .foregroundColor(.white.opacity(0.75))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Color(red: 0.05, green: 0.34, blue: 0.16).opacity(0.96))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color.green.opacity(0.85), lineWidth: 1.4)
        )
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .shadow(color: Color.green.opacity(0.35), radius: 8, y: 3)
        .transition(.move(edge: .top).combined(with: .opacity))
    }

    @ViewBuilder
    private var pairingToastLayer: some View {
        if let toast = pairingToastMessage {
            VStack {
                HStack(spacing: 8) {
                    if isImportingPairing {
                        ProgressView()
                            .tint(.r6x9PurpleAccent)
                            .scaleEffect(0.85)
                    } else {
                        Image(systemName: "checkmark.seal.fill")
                            .foregroundColor(.green)
                    }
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
                        .stroke(Color.r6x9PurpleAccent.opacity(0.8), lineWidth: 1.2)
                )
                .clipShape(Capsule())
                .shadow(color: .black.opacity(0.6), radius: 10, y: 4)
                .padding(.top, 12)
                .padding(.horizontal, 16)

                Spacer()
            }
            .transition(.move(edge: .top).combined(with: .opacity))
            .zIndex(90)
        }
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
                // Dual-Mode Status Pill (Opens Wi-Fi / 5G Control Sheet)
                Button {
                    activeSheet = .connectionControl
                } label: {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(manager.isTransportReady ? Color.green : Color.orange)
                            .frame(width: 9, height: 9)
                            .shadow(color: (manager.isTransportReady ? Color.green : Color.orange).opacity(0.8), radius: 4)

                        Text(manager.activeStatusPillText)
                            .font(.caption.weight(.semibold))
                            .foregroundColor(.white)
                            .lineLimit(1)

                        Image(systemName: manager.transportMode.iconName)
                            .font(.caption2.weight(.bold))
                            .foregroundColor(.r6x9PurpleAccent)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Color.midnightBlue.opacity(0.94))
                    .overlay(
                        Capsule()
                            .stroke(manager.isTransportReady ? Color.r6x9PurpleAccent.opacity(0.7) : Color.black, lineWidth: 1.2)
                    )
                    .clipShape(Capsule())
                    .shadow(color: .black.opacity(0.45), radius: 6, y: 3)
                }

                Spacer()

                // R6X9 Brand Badge (Long-press opens hidden developer menu)
                Text("R6X9")
                    .font(.caption.weight(.black))
                    .tracking(1.6)
                    .foregroundColor(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color.black.opacity(0.88))
                    .overlay(
                        Capsule()
                            .stroke(Color.r6x9Purple.opacity(0.9), lineWidth: 1.2)
                    )
                    .clipShape(Capsule())
                    .onLongPressGesture(minimumDuration: 1.5) {
                        activeSheet = .hiddenDeveloper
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
                    .foregroundColor(.r6x9PurpleAccent)
                    .font(.subheadline.weight(.semibold))

                TextField("ابحث عن مكان أو الصق الإحداثيات (lat, lon)", text: $searchText)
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
                        .background(
                            LinearGradient(
                                colors: [Color.r6x9Purple, Color.r6x9PurpleAccent],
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
        .frame(maxHeight: 210)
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
                        .foregroundColor(manager.distanceKm > 15.0 ? .orange : .gray)

                    if manager.mode == .route && manager.isSpoofing {
                        Text(manager.routeCompleted ? "• وصلت للوجهة" : "• \(Int(manager.routeProgress * 100))%")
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
                .background(manager.isCurrentTargetFavorite ? Color.r6x9Purple.opacity(0.45) : Color.black.opacity(0.7))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(Color.r6x9PurpleAccent.opacity(0.6), lineWidth: 1)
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
                        .foregroundColor(.r6x9PurpleAccent)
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
            primarySpoofButton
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
                                    colors: [Color.r6x9Purple, Color.r6x9PurpleAccent],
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
                .tint(.r6x9PurpleAccent)
        }
    }

    private var primarySpoofButton: some View {
        Button {
            isSearchFocused = false
            showSearchResults = false
            manager.toggleSpoofing()
        } label: {
            HStack(spacing: 10) {
                Image(systemName: manager.isSpoofing ? "stop.circle.fill" : "location.north.circle.fill")
                    .font(.title3.weight(.bold))

                Text(manager.isSpoofing ? "إيقاف تزييف الموقع" : "تثبيت الموقع الآن")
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
                            colors: [Color.r6x9Purple, Color.r6x9PurpleAccent],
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
                color: (manager.isSpoofing ? Color.red : Color.r6x9PurpleAccent).opacity(0.45),
                radius: 10,
                y: 4
            )
        }
    }

    private var creditFooterRow: some View {
        HStack {
            Text("R6X9")
                .font(.system(size: 10, weight: .black, design: .monospaced))
                .tracking(1.5)
                .foregroundColor(.r6x9PurpleAccent.opacity(0.85))

            Text("•")
                .font(.system(size: 10))
                .foregroundColor(.gray.opacity(0.5))

            Text(licenseManager.remainingDisplay.isEmpty ? manager.transportMode.shortTitle : "المتبقي: \(licenseManager.remainingDisplay)")
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(.white.opacity(0.45))
                .lineLimit(1)
        }
        .padding(.top, 2)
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

    private func openQueuedSheetIfNeeded() {
        guard let next = queuedNextSheet else { return }
        queuedNextSheet = nil
        DispatchQueue.main.async {
            activeSheet = next
        }
    }

    private func importPairingText(_ rawText: String) {
        isImportingPairing = true
        pairingToastMessage = "جاري التحقق من محتوى pairing.plist..."

        manager.importPairingFromTextAsync(rawText) { result in
            handlePairingCompletion(result)
        }
    }

    private func importPairingURL(_ url: URL) {
        isImportingPairing = true
        pairingToastMessage = "جاري قراءة وحفظ ملف الاقتران..."

        manager.importPairingFileAsync(from: url) { result in
            handlePairingCompletion(result)
        }
    }

    private func scanDocumentsFolderManually() {
        manager.autoScanDocumentsPairing { record in
            let msg = "تم اكتشاف واستيراد pairing.plist من مجلد R6X9 تلقائياً (\(record.shortUDID))"
            pairingToastMessage = msg
            pairingAlertTitle = "تم تفعيل ملف الاقتران"
            pairingAlertMessage = msg
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) {
                if pairingToastMessage == msg {
                    pairingToastMessage = nil
                }
            }
        }
    }

    private func handlePairingCompletion(_ result: Result<PairingRecordInfo, Error>) {
        isImportingPairing = false
        switch result {
        case .success(let record):
            let successMsg = "تم حفظ وتفعيل pairing.plist بنجاح (\(record.shortUDID))"
            pairingToastMessage = successMsg
            pairingAlertTitle = "تم تفعيل ملف الاقتران"
            pairingAlertMessage = "تم حفظ ملف pairing.plist وتفعيله بنجاح (\(record.shortUDID)). يمكنك الآن التثبيت عبر الشريحة (5G/LTE)."
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) {
                if pairingToastMessage == successMsg {
                    pairingToastMessage = nil
                }
            }
        case .failure(let error):
            pairingToastMessage = nil
            pairingAlertTitle = "خطأ في ملف الاقتران"
            pairingAlertMessage = error.localizedDescription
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

// MARK: - 5-Second Location Services Reset Modal Overlay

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
                                colors: [Color.r6x9Purple, Color.r6x9PurpleAccent],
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

                    Text("لضمان استقرار التثبيت وعدم ارتداد الإشارة، قم بإيقاف خدمات الموقع (Location Services) ثم إعادة تشغيلها الآن.")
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
                                colors: [Color.r6x9Purple, Color.r6x9PurpleAccent],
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
                    .stroke(Color.r6x9PurpleAccent.opacity(0.8), lineWidth: 1.5)
            )
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .shadow(color: .black.opacity(0.75), radius: 20)
            .padding(.horizontal, 28)
        }
    }
}

// MARK: - Dual-Mode Connection Control Sheet (Wi-Fi Bridge vs. Cellular 5G)

private struct ConnectionControlSheet: View {
    @ObservedObject var manager: LocationBridgeManager
    let onOpenPasteSheet: () -> Void
    let onOpenNativePicker: () -> Void
    let onScanDocumentsFolder: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var manualIPDraft: String = ""

    var body: some View {
        NavigationStack {
            ZStack {
                Color.midnightBlue.ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 16) {
                        modeSwitcherCard

                        if manager.transportMode == .wifiBridge {
                            wifiBridgeSection
                        } else {
                            cellular5GSection
                        }

                        Text("R6X9 • Dual-Mode GPS Engine")
                            .font(.system(.caption2, design: .monospaced))
                            .foregroundColor(.white.opacity(0.35))
                            .padding(.top, 4)
                    }
                    .padding(18)
                }
            }
            .navigationTitle("وضع التحضير والاتصال")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("إغلاق") {
                        dismiss()
                    }
                    .foregroundColor(.r6x9PurpleAccent)
                }
            }
            .onAppear {
                manualIPDraft = manager.wifiManualIP
            }
        }
        .presentationDetents([.large])
    }

    private var modeSwitcherCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("اختر طريقة التشغيل")
                .font(.caption.weight(.bold))
                .foregroundColor(.gray)

            VStack(spacing: 8) {
                ForEach(ConnectionTransportMode.allCases) { option in
                    let isSelected = manager.transportMode == option
                    Button {
                        manager.setTransportMode(option)
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: option.iconName)
                                .font(.headline)
                                .foregroundColor(isSelected ? .white : .r6x9PurpleAccent)
                                .frame(width: 26)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(option.title)
                                    .font(.subheadline.weight(.bold))
                                    .foregroundColor(.white)
                                Text(option == .wifiBridge
                                     ? "اتصال تلقائي عبر Bonjour (_r6x9._tcp) أو IP محلي"
                                     : "تثبيت مباشر بدون كمبيوتر عبر pairing.plist و LocalDevVPN")
                                    .font(.caption2)
                                    .foregroundColor(isSelected ? .white.opacity(0.85) : .gray)
                            }

                            Spacer()

                            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                .foregroundColor(isSelected ? .white : .gray)
                        }
                        .padding(12)
                        .background(
                            Group {
                                if isSelected {
                                    LinearGradient(
                                        colors: [Color.r6x9Purple, Color.r6x9PurpleAccent],
                                        startPoint: .leading,
                                        endPoint: .trailing
                                    )
                                } else {
                                    Color.black.opacity(0.65)
                                }
                            }
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 13, style: .continuous)
                                .stroke(isSelected ? Color.white.opacity(0.25) : Color.r6x9Purple.opacity(0.35), lineWidth: 1)
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                    }
                }
            }
        }
        .padding(14)
        .background(Color.black.opacity(0.45))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    // MARK: Mode 1 — Wi-Fi Network Bridge

    private var wifiBridgeSection: some View {
        VStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Circle()
                        .fill(manager.isWifiConnected ? Color.green : Color.orange)
                        .frame(width: 10, height: 10)
                    Text(manager.wifiConnectionStatusText)
                        .font(.subheadline.weight(.bold))
                        .foregroundColor(.white)
                    Spacer()
                }

                Text("البحث التلقائي: _r6x9._tcp • المنفذ 8765")
                    .font(.caption2)
                    .foregroundColor(.gray)

                if let bridgeName = manager.discoveredBridgeName {
                    Text("الجسر المكتشف: \(bridgeName)")
                        .font(.caption.weight(.semibold))
                        .foregroundColor(.green)
                }

                if let err = manager.wifiLastError, !err.isEmpty {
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
                    .stroke(Color.r6x9Purple.opacity(0.5), lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

            VStack(alignment: .leading, spacing: 8) {
                Text("عنوان IP المحلي للكمبيوتر (اختياري)")
                    .font(.caption.weight(.bold))
                    .foregroundColor(.gray)

                TextField("192.168.1.100", text: $manualIPDraft)
                    .keyboardType(.decimalPad)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .environment(\.layoutDirection, .leftToRight)
                    .font(.system(.body, design: .monospaced))
                    .foregroundColor(.white)
                    .padding(12)
                    .background(Color.black.opacity(0.75))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(Color.r6x9PurpleAccent.opacity(0.6), lineWidth: 1)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }

            Button {
                manager.saveWifiManualIP(manualIPDraft)
                dismiss()
            } label: {
                Text("حفظ والاتصال اليدوي")
                    .font(.headline.weight(.bold))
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
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }

            HStack(spacing: 10) {
                Button {
                    manager.enableWifiAutoDiscovery()
                } label: {
                    Label("بحث تلقائي", systemImage: "dot.radiowaves.left.and.right")
                        .font(.caption.weight(.bold))
                        .foregroundColor(.r6x9PurpleAccent)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .background(Color.black.opacity(0.65))
                        .overlay(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .stroke(Color.r6x9PurpleAccent.opacity(0.6), lineWidth: 1)
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                }

                Button {
                    manager.reconnectWifi()
                } label: {
                    Label("إعادة الاتصال", systemImage: "arrow.clockwise")
                        .font(.caption.weight(.bold))
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .background(Color.black.opacity(0.65))
                        .overlay(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .stroke(Color.white.opacity(0.2), lineWidth: 1)
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                }
            }
        }
    }

    // MARK: Mode 2 — Cellular 5G (3-Way pairing.plist Input)

    private var cellular5GSection: some View {
        VStack(spacing: 12) {
            // Pairing Status Card
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Circle()
                        .fill(manager.isOnDeviceReady ? Color.green : Color.orange)
                        .frame(width: 10, height: 10)
                    Text(manager.onDeviceStatusText)
                        .font(.subheadline.weight(.bold))
                        .foregroundColor(.white)
                    Spacer()
                }

                if !manager.onDeviceNote.isEmpty {
                    Text(manager.onDeviceNote)
                        .font(.caption)
                        .foregroundColor(.white.opacity(0.82))
                }

                if let pairing = manager.pairingInfo {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.seal.fill")
                            .foregroundColor(.green)
                        Text("ملف الاقتران مفعّل: \(pairing.shortUDID)")
                            .font(.caption.weight(.semibold))
                            .foregroundColor(.green)
                    }
                }
            }
            .padding(14)
            .background(Color.black.opacity(0.6))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(Color.r6x9Purple.opacity(0.55), lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

            // Option 1 (Primary Fast): Paste Raw XML or Base64 Plist
            Button(action: onOpenPasteSheet) {
                HStack(spacing: 10) {
                    Image(systemName: "doc.on.clipboard.fill")
                        .font(.headline)
                    Text("لصق محتوى الملف نصياً (Paste Plist)")
                        .font(.subheadline.weight(.bold))
                }
                .foregroundColor(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .background(
                    LinearGradient(
                        colors: [Color.r6x9Purple, Color.r6x9PurpleAccent],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
                .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
            }

            // Option 2 (Secondary): Native UIKit Document Picker (Zero Freeze)
            Button(action: onOpenNativePicker) {
                HStack(spacing: 10) {
                    Image(systemName: "folder.badge.plus")
                        .font(.headline)
                    Text("اختيار ملف pairing.plist من الملفات")
                        .font(.subheadline.weight(.bold))
                }
                .foregroundColor(.r6x9PurpleAccent)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 13)
                .background(Color.black.opacity(0.65))
                .overlay(
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .stroke(Color.r6x9PurpleAccent.opacity(0.7), lineWidth: 1.2)
                )
                .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
            }

            // Option 3 (Tertiary): Auto-Folder Documents/pairing.plist
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "folder.fill")
                        .foregroundColor(.r6x9PurpleAccent)
                    Text("الاستيراد التلقائي من مجلد R6X9")
                        .font(.caption.weight(.bold))
                        .foregroundColor(.white)
                }

                Text("يمكنك نسخ ملف pairing.plist داخل تطبيق الملفات في المسار: «على هذا الـ iPhone > R6X9» وسيتم تفعيله تلقائياً عند فتح التطبيق.")
                    .font(.caption2)
                    .foregroundColor(.gray)

                Button {
                    onScanDocumentsFolder()
                } label: {
                    Label("فحص مجلد R6X9 الآن", systemImage: "arrow.triangle.2.circlepath")
                        .font(.caption.weight(.bold))
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(Color.white.opacity(0.08))
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            }
            .padding(12)
            .background(Color.black.opacity(0.5))
            .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
        }
    }
}

// MARK: - Paste Raw XML / Base64 Plist Sheet

private struct PastePairingSheet: View {
    let onSaveText: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var plistText: String = ""

    var body: some View {
        NavigationStack {
            ZStack {
                Color.midnightBlue.ignoresSafeArea()

                VStack(spacing: 14) {
                    HStack {
                        Text("الصق محتوى XML أو Base64 الخاص بـ pairing.plist")
                            .font(.caption.weight(.semibold))
                            .foregroundColor(.gray)
                        Spacer()
                        Button {
                            if let clip = UIPasteboard.general.string {
                                plistText = clip
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "doc.on.clipboard")
                                Text("لصق من الحافظة")
                            }
                            .font(.caption.weight(.bold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color.r6x9Purple.opacity(0.6))
                            .clipShape(Capsule())
                        }
                    }

                    TextEditor(text: $plistText)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundColor(.white)
                        .scrollContentBackground(.hidden)
                        .environment(\.layoutDirection, .leftToRight)
                        .padding(10)
                        .background(Color.black.opacity(0.78))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .stroke(Color.r6x9PurpleAccent.opacity(0.65), lineWidth: 1.2)
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

                    Button {
                        onSaveText(plistText)
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "checkmark.shield.fill")
                            Text("حفظ وتفعيل")
                                .font(.headline.weight(.bold))
                        }
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(
                            LinearGradient(
                                colors: [Color.r6x9Purple, Color.r6x9PurpleAccent],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                    }
                    .disabled(plistText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .padding(16)
            }
            .navigationTitle("لصق pairing.plist")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("إلغاء") {
                        dismiss()
                    }
                    .foregroundColor(.r6x9PurpleAccent)
                }
            }
        }
        .presentationDetents([.large])
    }
}

// MARK: - Hidden Developer Diagnostics Sheet (Long-Press R6X9 Logo)

private struct HiddenDeveloperSheet: View {
    @ObservedObject var manager: LocationBridgeManager
    @ObservedObject var licenseManager: LicenseManager
    let onOpenPasteSheet: () -> Void
    let onOpenNativePicker: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ZStack {
                Color.midnightBlue.ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 14) {
                        diagnosticsCard
                        licenseCard
                        actionsSection
                    }
                    .padding(18)
                }
            }
            .navigationTitle("R6X9 Developer Menu")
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
        .presentationDetents([.medium, .large])
    }

    private var diagnosticsCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Active Transport")
                .font(.caption.weight(.bold))
                .foregroundColor(.r6x9PurpleAccent)

            Text("Mode: \(manager.transportMode.title)")
                .font(.caption.weight(.semibold))
                .foregroundColor(.white)

            Text(manager.onDeviceDiagnosticText)
                .font(.system(.caption2, design: .monospaced))
                .foregroundColor(.gray)
                .environment(\.layoutDirection, .leftToRight)

            if let pairing = manager.pairingInfo {
                Text("Pairing UDID: \(pairing.udid)")
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundColor(.green)
                    .environment(\.layoutDirection, .leftToRight)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color.black.opacity(0.65))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var licenseCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Subscription & HWID")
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
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color.black.opacity(0.65))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var actionsSection: some View {
        VStack(spacing: 10) {
            Button(action: onOpenPasteSheet) {
                Label("لصق محتوى pairing.plist نصياً", systemImage: "doc.on.clipboard.fill")
                    .font(.subheadline.weight(.bold))
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(Color.r6x9Purple)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }

            Button(action: onOpenNativePicker) {
                Label("اختيار ملف pairing.plist", systemImage: "folder.badge.plus")
                    .font(.subheadline.weight(.bold))
                    .foregroundColor(.r6x9PurpleAccent)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(Color.black.opacity(0.6))
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }

            if manager.pairingInfo != nil {
                Button {
                    manager.removePairingFile()
                } label: {
                    Label("حذف ملف pairing.plist", systemImage: "trash")
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.orange)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(Color.black.opacity(0.6))
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
            }

            Button {
                dismiss()
                licenseManager.logoutAndLock()
            } label: {
                Label("تسجيل الخروج وقفل التطبيق", systemImage: "lock.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.red)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(Color.black.opacity(0.6))
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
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
