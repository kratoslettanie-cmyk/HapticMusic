import SwiftUI
import MediaPlayer
import AVFoundation
import CoreHaptics

final class AppleMusicSync: ObservableObject {
    @Published var active = false
    @Published var title = "Aucun morceau"
    @Published var status = "Desactive"
    @Published var intensity = 0.8
    @Published var position: Double = 0

    private let player = MPMusicPlayerController.systemMusicPlayer
    private var engine: CHHapticEngine?
    private var timer: Timer?
    private var analysisTask: Task<Void, Never>?
    private var envelope: [Float] = []
    private var currentID: MPMediaEntityPersistentID?
    private var lastIndex = -1

    func start() {
        MPMediaLibrary.requestAuthorization { result in
            DispatchQueue.main.async {
                guard result == .authorized else {
                    self.status = "Autorisation refusee"
                    return
                }

                guard CHHapticEngine.capabilitiesForHardware().supportsHaptics else {
                    self.status = "Vibrations incompatibles"
                    return
                }

                self.stop()

                do {
                    self.engine = try CHHapticEngine()
                    self.engine?.isAutoShutdownEnabled = false

                    self.engine?.stoppedHandler = { [weak self] reason in
                        DispatchQueue.main.async {
                            self?.status = "Moteur arrete : \(reason.rawValue)"
                        }
                    }

                    self.engine?.resetHandler = { [weak self] in
                        DispatchQueue.main.async {
                            guard let self, self.active else { return }
                            do {
                                try self.engine?.start()
                                self.status = "Moteur redemarre"
                            } catch {
                                self.status = error.localizedDescription
                            }
                        }
                    }
                    try self.engine?.start()
                } catch {
                    self.status = error.localizedDescription
                    return
                }

                self.active = true
                self.status = "Synchronisation active"

                self.player.beginGeneratingPlaybackNotifications()

                self.timer = Timer.scheduledTimer(
                    withTimeInterval: 0.05,
                    repeats: true
                ) { [weak self] _ in
                    self?.update()
                }
            }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        analysisTask?.cancel()
        analysisTask = nil

        if active {
            player.endGeneratingPlaybackNotifications()
        }

        engine?.stop(completionHandler: nil)
        active = false
        currentID = nil
        envelope = []
        lastIndex = -1
        status = "Desactive"
    }

    func recoverEngine() {
        guard active else { return }

        do {
            try engine?.start()
            lastIndex = -1
            status = "Synchronisation reprise"
        } catch {
            status = error.localizedDescription
        }
    }

    private func update() {
        guard active else { return }

        guard let item = player.nowPlayingItem else {
            title = "Aucun morceau"
            status = "Lancez une musique dans Apple Musique"
            return
        }

        title = item.title ?? "Titre inconnu"

        if currentID != item.persistentID {
            currentID = item.persistentID
            envelope = []
            lastIndex = -1
            analysisTask?.cancel()

            guard let url = item.assetURL else {
                status = "Morceau inaccessible ou protege"
                return
            }

            status = "Analyse du morceau..."

            let id = item.persistentID

            analysisTask = Task { [weak self] in
                do {
                    let values = try await Self.analyze(url)

                    guard !Task.isCancelled else { return }

                    await MainActor.run {
                        guard let self,
                              self.active,
                              self.currentID == id else { return }

                        self.envelope = values
                        self.status = "Morceau synchronise"
                    }
                } catch {
                    guard !Task.isCancelled else { return }

                    await MainActor.run {
                        guard self?.currentID == id else { return }
                        self?.status = "Analyse impossible"
                    }
                }
            }
        }

        position = player.currentPlaybackTime

        guard player.playbackState == .playing,
              position.isFinite,
              position >= 0,
              !envelope.isEmpty else { return }

        let index = Int(position / 0.05)

        guard envelope.indices.contains(index),
              index != lastIndex else { return }

        lastIndex = index
        pulse(envelope[index])
    }

    private static func analyze(_ url: URL) async throws -> [Float] {
        let asset = AVURLAsset(url: url)

        guard let track = try await asset.loadTracks(
            withMediaType: .audio
        ).first else {
            throw NSError(domain: "Audio", code: 1)
        }

        let reader = try AVAssetReader(asset: asset)

        let output = AVAssetReaderTrackOutput(
            track: track,
            outputSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: 8000,
                AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false
            ]
        )

        guard reader.canAdd(output) else {
            throw NSError(domain: "Audio", code: 2)
        }

        reader.add(output)

        guard reader.startReading() else {
            throw reader.error ?? NSError(domain: "Audio", code: 3)
        }

        var values: [Float] = []
        var low: Float = 0
        var energy: Float = 0
        var count = 0
        var previous: Float = 0

        while let sample = output.copyNextSampleBuffer() {
            if Task.isCancelled {
                reader.cancelReading()
                throw CancellationError()
            }

            guard let block = CMSampleBufferGetDataBuffer(sample) else {
                continue
            }

            let length = CMBlockBufferGetDataLength(block)
            var bytes = Data(count: length)

            let result = bytes.withUnsafeMutableBytes { raw in
                CMBlockBufferCopyDataBytes(
                    block,
                    atOffset: 0,
                    dataLength: length,
                    destination: raw.baseAddress!
                )
            }

            guard result == 0 else { continue }

            bytes.withUnsafeBytes { raw in
                for value in raw.bindMemory(to: Int16.self) {
                    let x = Float(value) / 32768
                    low += 0.118 * (x - low)
                    energy += low * low
                    count += 1

                    if count >= 400 {
                        let bass = sqrt(energy / Float(count))
                        let onset = max(0, bass - previous)

                        values.append(min(1, bass * 2 + onset * 5))

                        previous = bass
                        energy = 0
                        count = 0
                    }
                }
            }
        }

        if reader.status == .failed {
            throw reader.error ?? NSError(domain: "Audio", code: 4)
        }

        return values
    }

    private func pulse(_ value: Float) {
        let strength = min(1, value * Float(intensity))

        guard strength > 0.035,
              let engine else { return }

        let event = CHHapticEvent(
            eventType: .hapticTransient,
            parameters: [
                CHHapticEventParameter(
                    parameterID: .hapticIntensity,
                    value: strength
                ),
                CHHapticEventParameter(
                    parameterID: .hapticSharpness,
                    value: 0.25
                )
            ],
            relativeTime: 0
        )

        do {
            let pattern = try CHHapticPattern(
                events: [event],
                parameters: []
            )

            try engine.makePlayer(with: pattern)
                .start(atTime: CHHapticTimeImmediate)
        } catch {
            try? engine.start()
        }
    }
}

struct AppleMusicSyncView: View {
    @StateObject private var sync = AppleMusicSync()

    var body: some View {
        VStack(spacing: 22) {
            Image(systemName: "music.note")
                .font(.system(size: 65))
                .foregroundStyle(.pink)

            Text("Apple Musique")
                .font(.largeTitle.bold())

            Text("Synchronisation experimentale")
                .foregroundStyle(.secondary)

            Text(sync.title)
                .font(.title2.bold())

            Text(sync.status)
                .foregroundStyle(.secondary)

            Text("Position : \(Int(max(0, sync.position.isFinite ? sync.position : 0))) s")

            Button {
                if sync.active {
                    sync.stop()
                } else {
                    sync.start()
                }
            } label: {
                Label(
                    sync.active ? "Arreter" : "Synchroniser",
                    systemImage: sync.active ? "stop.fill" : "waveform"
                )
            }
            .buttonStyle(.borderedProminent)

            Text("Intensite : \(Int(sync.intensity * 100)) %")

            Slider(value: $sync.intensity, in: 0...1)

            Text("Lancez un morceau dans Apple Musique. Les vibrations en arriere-plan dependent des restrictions iOS.")
                .font(.caption)
                .multilineTextAlignment(.center)

            Spacer()
        }
        .padding(28)
        .onReceive(NotificationCenter.default.publisher(
            for: UIApplication.didBecomeActiveNotification
        )) { _ in
            sync.recoverEngine()
        }
        .onDisappear {
            sync.stop()
        }
    }
}


