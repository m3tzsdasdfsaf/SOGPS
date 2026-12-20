import SwiftUI
import UniformTypeIdentifiers

/// Live diagnostics & control sheet for Engine B (Native iOS 17–26 `idevice` RSD/DVT + Pairing File Importer)
/// and Engine A (Virtual Accessory iAP2/NMEA + Kalman Burst).
public struct K7EngineDetailsSheet: View {
    @EnvironmentObject private var appState: K7AppState
    @Environment(\.dismiss) private var dismiss

    @State private var showPairingImporter: Bool = false
    @State private var manualPairingCode: String = ""
    @State private var pairingFeedback: String?
    @State private var pairingFeedbackIsError: Bool = false

    public init() {}

    public var body: some View {
        NavigationStack {
            ZStack {
                K7Theme.background.ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 16) {
                        onDevicePairingCard
                        accessoryEngineCard
                        backgroundExecutionCard
                    }
                    .padding(16)
                }
            }
            .navigationTitle("Simulation Engines")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .foregroundStyle(K7Theme.accentBright)
                }
            }
            .fileImporter(
                isPresented: $showPairingImporter,
                allowedContentTypes: [.data, .propertyList, .xml, .item],
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    guard let fileURL = urls.first else { return }
                    do {
                        try appState.deviceEngine.pairing.importPairingFile(from: fileURL)
                        pairingFeedback = "Verified Apple pairing file imported successfully!"
                        pairingFeedbackIsError = false
                    } catch {
                        pairingFeedback = error.localizedDescription
                        pairingFeedbackIsError = true
                    }
                case .failure(let error):
                    pairingFeedback = "Import cancelled: \(error.localizedDescription)"
                    pairingFeedbackIsError = true
                }
            }
        }
    }

    // MARK: - Engine B: On-Device Pairing (iOS 17–26 Native RSD / DVT)

    private var onDevicePairingCard: some View {
        let engine = appState.deviceEngine
        let pairing = engine.pairing

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Engine B: On-Device RSD/DVT", systemImage: "link.circle.fill")
                    .font(.headline)
                    .foregroundStyle(.white)
                Spacer()
                Text(pairing.state.rawValue)
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundStyle(pairing.isPaired ? K7Theme.statusActive : K7Theme.statusWarning)
            }

            infoRow("RSD/XPC Backend", engine.backendLabel)
            infoRow("Loopback Endpoint", "\(K7Constants.tunnelLoopbackPeerIP):\(K7Constants.lockdowndPort)")
            infoRow("K7Tunnel VPN", appState.tunnelManager.connectionState.rawValue)
            infoRow("Pairing File", pairing.isPaired ? "Verified (.mobiledevicepairing)" : "Missing — Import Below")
            infoRow("RSD Coordinate Pushes", "\(engine.pushCount)")

            Text(pairing.lastMessage)
                .font(.caption)
                .foregroundStyle(.white.opacity(0.76))

            // Primary CTA: Import Real iOS Pairing File (.mobiledevicepairing / .plist)
            Button {
                showPairingImporter = true
            } label: {
                Label("Import Pairing File (.mobiledevicepairing / .plist)", systemImage: "doc.badge.plus")
                    .font(.caption.bold())
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                    .background(
                        LinearGradient(
                            colors: [K7Theme.accent, K7Theme.accentBright],
                            startPoint: .leading,
                            endPoint: .trailing
                        ),
                        in: RoundedRectangle(cornerRadius: 10)
                    )
            }

            HStack(spacing: 8) {
                Button {
                    Task {
                        await pairing.beginOnDevicePairing()
                    }
                } label: {
                    Label("Bonjour + Notify", systemImage: "bell.badge.fill")
                        .font(.caption.bold())
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(K7Theme.surfaceElevated, in: RoundedRectangle(cornerRadius: 10))
                }

                if pairing.isPaired {
                    Button(role: .destructive) {
                        pairing.deletePairingRecord()
                    } label: {
                        Image(systemName: "trash")
                            .font(.caption.bold())
                            .foregroundStyle(.white)
                            .padding(9)
                            .background(K7Theme.statusDanger.opacity(0.8), in: RoundedRectangle(cornerRadius: 10))
                    }
                }
            }

            // Direct in-app pairing code entry
            HStack(spacing: 8) {
                TextField("6-digit pairing code", text: $manualPairingCode)
                    .keyboardType(.numberPad)
                    .textFieldStyle(.roundedBorder)

                Button("Pair") {
                    do {
                        try pairing.completePairing(withCode: manualPairingCode)
                        manualPairingCode = ""
                        pairingFeedback = pairing.lastMessage
                        pairingFeedbackIsError = false
                    } catch {
                        pairingFeedback = error.localizedDescription
                        pairingFeedbackIsError = true
                    }
                }
                .font(.caption.bold())
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(K7Theme.surfaceElevated, in: RoundedRectangle(cornerRadius: 8))
            }

            if let pairingFeedback {
                Text(pairingFeedback)
                    .font(.caption2)
                    .foregroundStyle(pairingFeedbackIsError ? K7Theme.statusDanger : K7Theme.statusActive)
            }

            // Quick iOS 17–26 Setup Guide
            VStack(alignment: .leading, spacing: 4) {
                Text("iOS 17 – LATEST CHECKLIST")
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundStyle(K7Theme.accentBright)
                Text("1. Enable Developer Mode in iOS Settings → Privacy & Security.\n2. Import your iPhone's .mobiledevicepairing / .plist file above.\n3. Ensure K7Tunnel VPN shield is ON (Protected), then tap Start Simulation.")
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.68))
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.black.opacity(0.32), in: RoundedRectangle(cornerRadius: 10))
        }
        .padding(14)
        .background(K7Theme.surface, in: RoundedRectangle(cornerRadius: 16))
    }

    // MARK: - Engine A: Virtual Accessory (iAP2 / NMEA)

    private var accessoryEngineCard: some View {
        let mgr = appState.accessoryManager
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Engine A: Virtual Accessory", systemImage: "antenna.radiowaves.left.and.right")
                    .font(.headline)
                    .foregroundStyle(.white)
                Spacer()
                Text(mgr.linkState.rawValue)
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundStyle(mgr.isSimulating ? K7Theme.statusActive : .white.opacity(0.6))
            }

            infoRow("Transport Backend", mgr.transportBackendName)
            infoRow("CarKit Bonjour Server", mgr.carKitServerRunning ? "Port \(mgr.carKitPort) (\(mgr.carKitClients) clients)" : "Stopped")
            infoRow("NMEA Frames Sent", "\(mgr.framesSent)")
            infoRow("isProducedByAccessory", mgr.isProducedByAccessory ? "true" : "false")
            infoRow("locationd Adoption", mgr.isAdoptedByLocationd ? "Converged" : (mgr.convergenceDistanceMeters.map { String(format: "Δ %.1fm", $0) } ?? "Waiting"))

            Button {
                mgr.triggerFastBurst()
            } label: {
                Label("Trigger Kalman Reset Fast Burst", systemImage: "bolt.fill")
                    .font(.caption.bold())
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(K7Theme.accent, in: RoundedRectangle(cornerRadius: 10))
            }
            .disabled(!mgr.isSimulating)

            if !mgr.latestNMEASentences.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("LIVE NMEA-0183 STREAM")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundStyle(K7Theme.accentBright)

                    ForEach(mgr.latestNMEASentences, id: \.self) { sentence in
                        Text(sentence)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.green.opacity(0.9))
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 10))
            }
        }
        .padding(14)
        .background(K7Theme.surface, in: RoundedRectangle(cornerRadius: 16))
    }

    // MARK: - Background Keep-Alive Status

    private var backgroundExecutionCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Background Execution Guard", systemImage: "speaker.wave.2.circle.fill")
                .font(.headline)
                .foregroundStyle(.white)
            infoRow("Silent AVFAudio Keep-Alive", appState.backgroundAudio.isActive ? "Running (.playback / .mixWithOthers)" : "Standby")
            infoRow("Background Modes", "location, audio")
        }
        .padding(14)
        .background(K7Theme.surface, in: RoundedRectangle(cornerRadius: 16))
    }

    private func infoRow(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title)
                .font(.caption)
                .foregroundStyle(.white.opacity(0.68))
            Spacer()
            Text(value)
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.white)
                .lineLimit(1)
        }
    }
}
