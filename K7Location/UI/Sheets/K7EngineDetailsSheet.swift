import SwiftUI

/// Live diagnostics & control sheet for Engine A (Virtual Accessory iAP2/NMEA + Kalman Burst)
/// and Engine B (On-Device Pairing Bonjour + UserNotification pairing code + RSD/XPC).
public struct K7EngineDetailsSheet: View {
    @EnvironmentObject private var appState: K7AppState
    @Environment(\.dismiss) private var dismiss

    @State private var manualPairingCode: String = ""
    @State private var pairingFeedback: String?

    public init() {}

    public var body: some View {
        NavigationStack {
            ZStack {
                K7Theme.background.ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 16) {
                        accessoryEngineCard
                        onDevicePairingCard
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
        }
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

    // MARK: - Engine B: On-Device Pairing (RSD / XPC)

    private var onDevicePairingCard: some View {
        let engine = appState.deviceEngine
        let pairing = engine.pairing

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Engine B: On-Device Pairing", systemImage: "link.circle.fill")
                    .font(.headline)
                    .foregroundStyle(.white)
                Spacer()
                Text(pairing.state.rawValue)
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundStyle(pairing.isPaired ? K7Theme.statusActive : K7Theme.statusWarning)
            }

            infoRow("RSD/XPC Backend", engine.backendLabel)
            infoRow("Bonjour Advertiser", pairing.isBonjourAdvertising ? "_remotepairing-pairable-host._tcp (:\(pairing.advertisedPort))" : "Inactive")
            infoRow("Pairing Record", pairing.isPaired ? pairing.pairingURL.lastPathComponent : "Not Created")
            infoRow("RSD Coordinate Pushes", "\(engine.pushCount)")

            Text(pairing.lastMessage)
                .font(.caption)
                .foregroundStyle(.white.opacity(0.7))

            HStack(spacing: 8) {
                Button {
                    Task {
                        await pairing.beginOnDevicePairing()
                    }
                } label: {
                    Label("Start Bonjour + Notify", systemImage: "bell.badge.fill")
                        .font(.caption.bold())
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(K7Theme.accent, in: RoundedRectangle(cornerRadius: 10))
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

            // Direct in-app pairing code entry fallback
            HStack(spacing: 8) {
                TextField("6-digit pairing code", text: $manualPairingCode)
                    .keyboardType(.numberPad)
                    .textFieldStyle(.roundedBorder)

                Button("Pair") {
                    do {
                        try pairing.completePairing(withCode: manualPairingCode)
                        manualPairingCode = ""
                        pairingFeedback = "Local pairing record saved."
                    } catch {
                        pairingFeedback = error.localizedDescription
                    }
                }
                .font(.caption.bold())
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(K7Theme.accentBright, in: RoundedRectangle(cornerRadius: 8))
            }

            if let pairingFeedback {
                Text(pairingFeedback)
                    .font(.caption2)
                    .foregroundStyle(K7Theme.statusActive)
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
