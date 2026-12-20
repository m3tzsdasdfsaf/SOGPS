import AVFAudio
import Combine
import Foundation
import os

/// Maintains silent audio playback via AVFAudioSession so iOS keeps background
/// timers, NMEA frames, and RSD/XPC refresh loops alive while backgrounded.
@MainActor
public final class K7BackgroundAudioKeeper: ObservableObject {
    @Published public private(set) var isActive: Bool = false

    private var player: AVAudioPlayer?
    private var interruptionObserver: NSObjectProtocol?
    private var routeChangeObserver: NSObjectProtocol?
    private let logger = Logger(subsystem: K7Constants.appBundleIdentifier, category: "BackgroundAudio")

    public init() {}

    deinit {
        if let observer = interruptionObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let observer = routeChangeObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    public func start() {
        guard !isActive else { return }

        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(
                .playback,
                mode: .default,
                options: [.mixWithOthers]
            )
            try session.setActive(true, options: [])

            let wavData = Self.makeSilentWAVData(durationSeconds: 1.0, sampleRate: 8_000)
            let audioPlayer = try AVAudioPlayer(data: wavData)
            audioPlayer.numberOfLoops = -1
            audioPlayer.volume = 0.0
            audioPlayer.prepareToPlay()
            audioPlayer.play()

            self.player = audioPlayer
            self.isActive = true
            registerObservers()
            logger.info("Background silent audio keeper started.")
        } catch {
            logger.error("Failed to start background audio keeper: \(error.localizedDescription)")
            self.isActive = false
        }
    }

    public func stop() {
        guard isActive else { return }
        player?.stop()
        player = nil
        isActive = false
        removeObservers()

        do {
            try AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
        } catch {
            logger.debug("Audio session deactivation note: \(error.localizedDescription)")
        }
        logger.info("Background silent audio keeper stopped.")
    }

    private func registerObservers() {
        removeObservers()

        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let userInfo = notification.userInfo,
                  let typeRaw = userInfo[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: typeRaw) else {
                return
            }
            Task { @MainActor [weak self] in
                guard let self, self.isActive else { return }
                if type == .ended {
                    try? AVAudioSession.sharedInstance().setActive(true)
                    self.player?.play()
                }
            }
        }

        routeChangeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isActive else { return }
                if self.player?.isPlaying == false {
                    self.player?.play()
                }
            }
        }
    }

    private func removeObservers() {
        if let observer = interruptionObserver {
            NotificationCenter.default.removeObserver(observer)
            interruptionObserver = nil
        }
        if let observer = routeChangeObserver {
            NotificationCenter.default.removeObserver(observer)
            routeChangeObserver = nil
        }
    }

    /// Generates an in-memory 16-bit mono PCM WAV buffer containing pure silence.
    private static func makeSilentWAVData(durationSeconds: Double, sampleRate: UInt32) -> Data {
        let numChannels: UInt16 = 1
        let bitsPerSample: UInt16 = 16
        let numSamples = UInt32(Double(sampleRate) * durationSeconds)
        let dataByteCount = numSamples * UInt32(numChannels) * UInt32(bitsPerSample / 8)
        let chunkSize = 36 + dataByteCount
        let byteRate = sampleRate * UInt32(numChannels) * UInt32(bitsPerSample / 8)
        let blockAlign = numChannels * (bitsPerSample / 8)

        var data = Data()
        data.reserveCapacity(Int(44 + dataByteCount))

        func appendASCII(_ string: String) {
            data.append(contentsOf: string.utf8)
        }
        func appendLE<T: FixedWidthInteger>(_ value: T) {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }

        appendASCII("RIFF")
        appendLE(chunkSize)
        appendASCII("WAVE")
        appendASCII("fmt ")
        appendLE(UInt32(16))         // Subchunk1Size (PCM)
        appendLE(UInt16(1))          // AudioFormat (PCM = 1)
        appendLE(numChannels)
        appendLE(sampleRate)
        appendLE(byteRate)
        appendLE(blockAlign)
        appendLE(bitsPerSample)
        appendASCII("data")
        appendLE(dataByteCount)
        data.append(Data(count: Int(dataByteCount)))

        return data
    }
}
