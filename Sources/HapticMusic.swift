import MediaPlayer
import SwiftUI
import AVFoundation
import CoreHaptics
import UniformTypeIdentifiers

@main
struct HapticMusicApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
                .preferredColorScheme(.dark)
        }
    }
}

final class MusicPlayer: ObservableObject {
    @Published var title = "Aucun morceau"
    @Published var playing = false
    @Published var intensity = 0.8
    @Published var sensitivity = 0.65
    @Published var enabled = true
    @Published var level: Float = 0
    @Published var errorMessage = ""

    private let audio = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private var haptics: CHHapticEngine?
    private var file: AVAudioFile?
    private var tapped = false
    private var generation = UUID()

    init() {
        audio.attach(player)
    }

    func load(_ url: URL) {
        stop()

        let access = url.startAccessingSecurityScopedResource()
        defer {
            if access {
                url.stopAccessingSecurityScopedResource()
            }
        }

        do {
            let local = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString)
                .appendingPathExtension(url.pathExtension)

            try FileManager.default.copyItem(at: url, to: local)
            file = try AVAudioFile(forReading: local)
            title = url.deletingPathExtension().lastPathComponent
            errorMessage = ""
            play()
        } catch {
            errorMessage = error.localizedDescription
        }
    }


    func loadMediaItem(_ item: MPMediaItem) {
        stop()

        guard let url = item.assetURL else {
            errorMessage = "Ce morceau est inaccessible ou protege."
            return
        }

        do {
            file = try AVAudioFile(forReading: url)
            title = item.title ?? "Titre inconnu"
            errorMessage = ""
            play()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func stop() {
        generation = UUID()
        player.stop()
        audio.stop()

        if tapped {
            audio.mainMixerNode.removeTap(onBus: 0)
            tapped = false
        }

        haptics?.stop(completionHandler: nil)
        playing = false
        level = 0
    }

    func toggle() {
        if playing {
            player.pause()
            playing = false
            level = 0
        } else if audio.isRunning {
            player.play()
            playing = true
        } else {
            play()
        }
    }

    func play() {
        guard let file else { return }
        stop()

        do {
            try AVAudioSession.sharedInstance()
                .setCategory(.playback)

            try AVAudioSession.sharedInstance()
                .setActive(true)

            audio.disconnectNodeOutput(player)

            audio.connect(
                player,
                to: audio.mainMixerNode,
                format: file.processingFormat
            )

            if CHHapticEngine.capabilitiesForHardware().supportsHaptics {
                haptics = try? CHHapticEngine()
                try? haptics?.start()
            }

            var low: Float = 0
            var previous: Float = 0

            audio.mainMixerNode.installTap(
                onBus: 0,
                bufferSize: 2048,
                format: nil
            ) { [weak self] buffer, _ in

                guard let samples = buffer.floatChannelData?[0],
                      buffer.frameLength > 0 else { return }

                let alpha = Float(
                    1 - exp(-2 * Double.pi * 160 /
                    buffer.format.sampleRate)
                )

                var sum: Float = 0

                for i in 0..<Int(buffer.frameLength) {
                    low += alpha * (samples[i] - low)
                    sum += low * low
                }

                let bass = sqrt(sum / Float(buffer.frameLength))
                let onset = max(0, bass - previous)
                previous = bass

                let strength = min(1, bass * 2 + onset * 5)

                DispatchQueue.main.async {
                    self?.pulse(strength)
                }
            }

            tapped = true
            let token = generation

            player.scheduleFile(
                file,
                at: nil,
                completionCallbackType: .dataPlayedBack
            ) { [weak self] _ in
                DispatchQueue.main.async {
                    if self?.generation == token {
                        self?.stop()
                    }
                }
            }

            try audio.start()
            player.play()
            playing = true

        } catch {
            stop()
            errorMessage = error.localizedDescription
        }
    }

    private func pulse(_ value: Float) {
        guard playing else { return }

        level = min(1, value * Float(sensitivity * 2))

        guard enabled,
              intensity > 0,
              level > 0.035,
              let haptics else { return }

        let event = CHHapticEvent(
            eventType: .hapticTransient,
            parameters: [
                CHHapticEventParameter(
                    parameterID: .hapticIntensity,
                    value: min(1, level * Float(intensity))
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

            let hapticPlayer = try haptics.makePlayer(
                with: pattern
            )

            try hapticPlayer.start(
                atTime: CHHapticTimeImmediate
            )
        } catch {
            try? haptics.start()
        }
    }
}

struct ContentView: View {
    @StateObject private var music = MusicPlayer()
    @State private var importing = false
    @State private var showAppleSync = false
    @State private var showLibrary = false

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {

                Button {
                    showLibrary = true
                } label: {
                    Label("Ma bibliothèque", systemImage: "music.note.list")
                }
                .buttonStyle(.borderedProminent)
                .sheet(isPresented: $showLibrary) {
                    MusicLibraryView(music: music)
                }

                Button {
                    music.stop()
                    showAppleSync = true
                } label: {
                    Label("Synchroniser avec Apple Musique", systemImage: "waveform")
                }
                .buttonStyle(.borderedProminent)
                .tint(.pink)
                .sheet(isPresented: $showAppleSync) {
                    AppleMusicSyncView()
                }

                Text("Haptic Music")
                    .font(.largeTitle.bold())

                HStack(spacing: 4) {
                    ForEach(0..<30) { i in
                        RoundedRectangle(cornerRadius: 3)
                            .fill(
                                LinearGradient(
                                    colors: [.purple, .blue],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                            .frame(
                                width: 5,
                                height: 10 + CGFloat(music.level)
                                    * CGFloat(40 + abs(sin(Double(i))) * 80)
                            )
                    }
                }
                .frame(height: 150)
                .animation(.linear(duration: 0.08), value: music.level)

                Text(music.title)
                    .font(.title2.bold())
                    .multilineTextAlignment(.center)

                Button {
                    importing = true
                } label: {
                    Label(
                        "Importer une musique",
                        systemImage: "folder.fill"
                    )
                }
                .buttonStyle(.borderedProminent)

                HStack(spacing: 40) {
                    Button {
                        music.stop()
                    } label: {
                        Image(systemName: "stop.fill")
                    }

                    Button {
                        music.toggle()
                    } label: {
                        Image(systemName: music.playing
                            ? "pause.circle.fill"
                            : "play.circle.fill")
                    }
                }
                .font(.system(size: 48))

                Divider()

                Toggle(
                    "Musique tactile",
                    isOn: $music.enabled
                )

                Text("IntensitÃ© : \(Int(music.intensity * 100)) %")

                Slider(value: $music.intensity, in: 0...1)

                Text("SensibilitÃ© : \(Int(music.sensitivity * 100)) %")

                Slider(value: $music.sensitivity, in: 0...1)

                if !music.errorMessage.isEmpty {
                    Text(music.errorMessage)
                        .foregroundStyle(.red)
                }
            }
            .padding(28)
        }
        .tint(.purple)
        .fileImporter(
            isPresented: $importing,
            allowedContentTypes: [.audio]
        ) { result in
            switch result {
            case .success(let url):
                music.load(url)
            case .failure(let error):
                music.errorMessage = error.localizedDescription
            }
        }
    }
}




