import SwiftUI
import UniformTypeIdentifiers

/// Engine diagnostics & real On-Device RemotePairing sheet for `r6x9`.
public struct R6X9EngineDetailsSheet: View {
    @EnvironmentObject private var appState: R6X9AppState
    @Environment(\.dismiss) private var dismiss

    @State private var pinInput: String = ""
    @State private var showFallbackImporter: Bool = false
    @State private var fallbackMessage: String?

    public init() {}

    public var body: some View {
        NavigationStack {
            ZStack {
                R6X9Theme.background.ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 16) {
                        onDevicePairingCard
                        accessoryEngineCard
                        backgroundExecutionCard
                    }
                    .padding(16)
                }
            }
            .navigationTitle("r6x9 Engines & Pairing")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") {
                        R6X9DiscordLogger.shared.logButton("Done", screen: "EnginesAndPairingSheet")
                        dismiss()
                    }
                        .foregroundStyle(R6X9Theme.accentBright)
                }
            }
            .onAppear {
                Task { await appState.tunnelManager.refreshStatus() }
            }
            .fileImporter(
                isPresented: $showFallbackImporter,
                allowedContentTypes: [.data, .propertyList, .xml, .item],
                allowsMultipleSelection: false
            ) { result in
                if case .success(let urls) = result, let url = urls.first {
                    do {
                        try appState.deviceEngine.pairing.importVerifiedPairingFallback(from: url)
                        fallbackMessage = "Verified pairing record loaded."
                    } catch {
                        fallbackMessage = error.localizedDescription
                    }
                }
            }
        }
    }

    // MARK: - On-Device RemotePairing Card

    private var onDevicePairingCard: some View {
        let engine = appState.deviceEngine
        let pairing = engine.pairing

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("On-Device RemotePairing", systemImage: "link.circle.fill")
                    .font(.headline)
                    .foregroundStyle(.white)
                Spacer()
                Text(pairing.stage.rawValue)
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundStyle(stageColor(pairing.stage))
            }

            // Live 5-step pipeline indicator
            pairingPipelineBar(current: pairing.stage)

            infoRow("Native Core", engine.backendLabel)
            infoRow("Wi-Fi Local Network", pairing.localNetworkDenied ? "Permission Denied" : (pairing.isWiFiConnected ? "Connected (\(pairing.localWiFiIP))" : "Off (Wi-Fi Required)"))
            infoRow("r6x9Tunnel Loopback", appState.tunnelManager.statusDisplayText)
            infoRow("Tunnel NEVPNStatus", appState.tunnelManager.rawNEVPNStatusLabel)
            infoRow("Tunnel Extension ID", appState.tunnelManager.resolvedExtensionBundleID)
            infoRow("Pairing Record", pairing.pairingRecordKind)
            if pairing.isPairingInProgress || pairing.advertisedPort > 0 {
                infoRow("Bonjour Status", pairing.bonjourPublishStatus)
                infoRow("Bonjour Host Name", pairing.advertisedHostName)
                if pairing.advertisedPort > 0 {
                    infoRow("Bonjour Host Port", ":\(pairing.advertisedPort) (\(pairing.advertisedTXTKeyCount) TXT)")
                }
            } else if let endpoint = pairing.discoveredRemotePairing {
                infoRow("Bonjour Endpoint", "\(endpoint.hostIP):\(endpoint.port)")
            }
            infoRow("RSD Coordinate Pushes", "\(engine.pushCount)")

            if appState.tunnelManager.hasExternalVPNActive {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(R6X9Theme.statusWarning)
                    Text("iOS VPN icon is active from another VPN (\(appState.tunnelManager.detectedTunnelInterfaceSummary)). Turn off other VPNs or enable r6x9Tunnel to use 10.7.0.1 loopback.")
                        .font(.system(size: 10))
                        .foregroundStyle(R6X9Theme.statusWarning)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(R6X9Theme.statusWarning.opacity(0.14), in: RoundedRectangle(cornerRadius: 8))
            }

            if !pairing.advertisedTXTRecords.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    Text("PUBLISHED BONJOUR TXT RECORDS (\(pairing.advertisedTXTKeyCount))")
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundStyle(R6X9Theme.accentBright)
                    ForEach(pairing.advertisedTXTRecords) { item in
                        Text("\(item.key)=\(item.value)")
                            .font(.system(size: 9, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.85))
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.black.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
            }

            if !pairing.pairingLogs.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    Text("LIVE PAIRING & TUNNEL LOG")
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundStyle(R6X9Theme.accentBright)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(Array(pairing.pairingLogs.suffix(18).enumerated()), id: \.offset) { _, line in
                                Text(line)
                                    .font(.system(size: 9, design: .monospaced))
                                    .foregroundStyle(.green.opacity(0.9))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                    .frame(maxHeight: 110)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.black.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
            }

            Text(pairing.statusMessage)
                .font(.caption)
                .foregroundStyle(pairing.stage == .failed ? R6X9Theme.statusDanger : .white.opacity(0.8))

            // Exact Apple Developer Mode pairing guidance
            if pairing.stage == .advertisingBonjour || pairing.stage == .unpaired {
                VStack(alignment: .leading, spacing: 4) {
                    Text("HOW TO PAIR ON-DEVICE")
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundStyle(R6X9Theme.accentBright)
                    Text("1. Keep r6x9 running after tapping Pair.\n2. Open Settings → Privacy & Security → Developer Mode.\n3. Under \"Other Devices\", tap \"\(pairing.advertisedHostName)\" → Pair.\n4. Enter the 6-digit PIN from the r6x9 notification banner.")
                        .font(.system(size: 10))
                        .foregroundStyle(.white.opacity(0.75))
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.black.opacity(0.32), in: RoundedRectangle(cornerRadius: 10))
            }

            if pairing.localNetworkDenied {
                Button {
                    R6X9DiscordLogger.shared.logButton("Open iOS Settings -> Local Network", screen: "EnginesAndPairingSheet")
                    pairing.openAppSettings()
                } label: {
                    Label("Open iOS Settings → Local Network", systemImage: "gearshape.fill")
                        .font(.caption.bold())
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(R6X9Theme.statusWarning.opacity(0.9), in: RoundedRectangle(cornerRadius: 10))
                }
            }

            // Primary CTA: Pair This iPhone (On-Device)
            HStack(spacing: 8) {
                Button {
                    R6X9DiscordLogger.shared.logButton(pairing.isPaired ? "Re-Pair This iPhone (On-Device)" : "Pair This iPhone (On-Device)", screen: "EnginesAndPairingSheet")
                    Task { await appState.pairThisDevice() }
                } label: {
                    HStack(spacing: 8) {
                        if pairing.isPairingInProgress {
                            ProgressView()
                                .tint(.white)
                                .scaleEffect(0.85)
                        } else {
                            Image(systemName: pairing.isPaired ? "arrow.clockwise.circle.fill" : "iphone.radiowaves.left.and.right")
                        }
                        Text(pairing.isPaired ? "Re-Pair This iPhone (On-Device)" : "Pair This iPhone (On-Device)")
                            .font(.caption.bold())
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(
                        LinearGradient(
                            colors: [R6X9Theme.accent, R6X9Theme.accentBright],
                            startPoint: .leading,
                            endPoint: .trailing
                        ),
                        in: RoundedRectangle(cornerRadius: 12)
                    )
                }
                .disabled(pairing.isPairingInProgress)

                if pairing.isPairingInProgress {
                    Button {
                        R6X9DiscordLogger.shared.logButton("Cancel Pairing", screen: "EnginesAndPairingSheet")
                        pairing.cancelActivePairing()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption.bold())
                            .foregroundStyle(.white)
                            .padding(12)
                            .background(R6X9Theme.statusDanger.opacity(0.85), in: RoundedRectangle(cornerRadius: 12))
                    }
                    .accessibilityLabel("Cancel Pairing")
                } else if pairing.isPaired {
                    Button(role: .destructive) {
                        R6X9DiscordLogger.shared.logButton("Delete Pairing Record", screen: "EnginesAndPairingSheet")
                        pairing.deletePairingRecord()
                    } label: {
                        Image(systemName: "trash")
                            .font(.caption.bold())
                            .foregroundStyle(.white)
                            .padding(12)
                            .background(R6X9Theme.statusDanger.opacity(0.8), in: RoundedRectangle(cornerRadius: 12))
                    }
                    .accessibilityLabel("Delete Pairing Record")
                }
            }

            // Displayed when PairableHost generates a real SRP PIN for the user to type into iOS
            if !pairing.generatedHostPIN.isEmpty && pairing.stage == .awaitingPIN {
                VStack(spacing: 4) {
                    Text("ENTER THIS PIN ON THE iOS PROMPT")
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundStyle(R6X9Theme.accentBright)
                    Text(pairing.generatedHostPIN)
                        .font(.system(size: 28, weight: .heavy, design: .monospaced))
                        .tracking(6)
                        .foregroundStyle(.white)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .background(R6X9Theme.accent.opacity(0.25), in: RoundedRectangle(cornerRadius: 12))
            }

            // In-app 6-digit PIN entry (shown when acting in RemotePairingClient mode)
            if pairing.isClientPINMode && (pairing.stage == .awaitingPIN || pairing.stage == .completingHandshake) {
                HStack(spacing: 8) {
                    TextField("Enter 6-digit iOS PIN", text: $pinInput)
                        .keyboardType(.numberPad)
                        .textFieldStyle(.roundedBorder)

                    Button("Verify PIN") {
                        R6X9DiscordLogger.shared.logButton("Verify PIN", screen: "EnginesAndPairingSheet")
                        pairing.submitPairingPIN(pinInput)
                        pinInput = ""
                    }
                    .font(.caption.bold())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(R6X9Theme.accentBright, in: RoundedRectangle(cornerRadius: 8))
                    .disabled(pinInput.trimmingCharacters(in: .whitespaces).count != 6)
                }
            }

            if let fallbackMessage {
                Text(fallbackMessage)
                    .font(.caption2)
                    .foregroundStyle(R6X9Theme.accentBright)
            }

            // Subtle secondary fallback link (not part of the primary on-device flow)
            HStack {
                Spacer()
                Button("Advanced: Use Existing Pairing File…") {
                    R6X9DiscordLogger.shared.logButton("Use Existing Pairing File", screen: "EnginesAndPairingSheet")
                    showFallbackImporter = true
                }
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.white.opacity(0.45))
            }
        }
        .padding(14)
        .background(R6X9Theme.surface, in: RoundedRectangle(cornerRadius: 16))
    }

    private func pairingPipelineBar(current: R6X9PairingStage) -> some View {
        let steps: [(String, R6X9PairingStage)] = [
            ("Tunnel", .startingTunnel),
            ("Bonjour", .advertisingBonjour),
            ("PIN", .awaitingPIN),
            ("SRP", .completingHandshake),
            ("Verified", .verified)
        ]
        let currentRank = stageRank(current)

        return HStack(spacing: 4) {
            ForEach(Array(steps.enumerated()), id: \.offset) { idx, item in
                let stepRank = idx + 1
                let active = currentRank >= stepRank && current != .failed
                VStack(spacing: 4) {
                    Capsule()
                        .fill(active ? R6X9Theme.accentBright : Color.white.opacity(0.15))
                        .frame(height: 4)
                    Text(item.0)
                        .font(.system(size: 9, weight: active ? .bold : .medium, design: .rounded))
                        .foregroundStyle(active ? .white : .white.opacity(0.45))
                }
                .frame(maxWidth: .infinity)
            }
        }
        .padding(.vertical, 4)
    }

    private func stageRank(_ stage: R6X9PairingStage) -> Int {
        switch stage {
        case .unpaired, .failed: return 0
        case .startingTunnel: return 1
        case .advertisingBonjour: return 2
        case .awaitingPIN: return 3
        case .completingHandshake: return 4
        case .verified: return 5
        }
    }

    private func stageColor(_ stage: R6X9PairingStage) -> Color {
        switch stage {
        case .verified: return R6X9Theme.statusActive
        case .failed: return R6X9Theme.statusDanger
        case .unpaired: return .white.opacity(0.6)
        default: return R6X9Theme.statusWarning
        }
    }

    // MARK: - Virtual Accessory Engine Card

    private var accessoryEngineCard: some View {
        let mgr = appState.accessoryManager
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Virtual Accessory (iAP2 / NMEA)", systemImage: "antenna.radiowaves.left.and.right")
                    .font(.headline)
                    .foregroundStyle(.white)
                Spacer()
                Text(mgr.linkState.rawValue)
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundStyle(mgr.isSimulating ? R6X9Theme.statusActive : .white.opacity(0.6))
            }

            infoRow("Transport Backend", mgr.transportBackendName)
            infoRow("CarKit Bonjour Server", mgr.carKitServerRunning ? "Port \(mgr.carKitPort) (\(mgr.carKitClients) clients)" : "Stopped")
            infoRow("NMEA Frames Sent", "\(mgr.framesSent)")
            infoRow("isProducedByAccessory", mgr.isProducedByAccessory ? "true" : "false")
            infoRow("locationd Adoption", mgr.isAdoptedByLocationd ? "Converged" : (mgr.convergenceDistanceMeters.map { String(format: "Δ %.1fm", $0) } ?? "Waiting"))

            if mgr.isSimulating && !mgr.isProducedByAccessory {
                Text("Note: Stock iOS blocks unentitled CoreAccessories XPC without an Apple MFi hardware coprocessor. Use On-Device Pairing (RSD) for system-wide locationd adoption.")
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.65))
            }

            Button {
                R6X9DiscordLogger.shared.logButton("Trigger Kalman Reset Fast Burst", screen: "EnginesAndPairingSheet")
                mgr.triggerFastBurst()
            } label: {
                Label("Trigger Kalman Reset Fast Burst", systemImage: "bolt.fill")
                    .font(.caption.bold())
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(R6X9Theme.accent, in: RoundedRectangle(cornerRadius: 10))
            }
            .disabled(!mgr.isSimulating)

            if !mgr.latestNMEASentences.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("LIVE NMEA-0183 STREAM")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundStyle(R6X9Theme.accentBright)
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
        .background(R6X9Theme.surface, in: RoundedRectangle(cornerRadius: 16))
    }

    private var backgroundExecutionCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Background Execution Guard", systemImage: "speaker.wave.2.circle.fill")
                .font(.headline)
                .foregroundStyle(.white)
            infoRow("Silent AVFAudio Keep-Alive", appState.backgroundAudio.isActive ? "Running (.playback / .mixWithOthers)" : "Standby")
            infoRow("Background Modes", "location, audio")
        }
        .padding(14)
        .background(R6X9Theme.surface, in: RoundedRectangle(cornerRadius: 16))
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
