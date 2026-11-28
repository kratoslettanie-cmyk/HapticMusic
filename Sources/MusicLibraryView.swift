import SwiftUI
import MediaPlayer

struct MusicLibraryView: View {
    @ObservedObject var music: MusicPlayer
    @Environment(\.dismiss) private var dismiss
    @State private var songs: [MPMediaItem] = []
    @State private var search = ""
    @State private var status = ""

    var filtered: [MPMediaItem] {
        if search.isEmpty { return songs }

        return songs.filter {
            ($0.title ?? "").localizedCaseInsensitiveContains(search) ||
            ($0.artist ?? "").localizedCaseInsensitiveContains(search) ||
            ($0.albumTitle ?? "").localizedCaseInsensitiveContains(search)
        }
    }

    var body: some View {
        NavigationStack {
            List {
                if !status.isEmpty {
                    Text(status)
                }

                ForEach(filtered, id: \.persistentID) { song in
                    Button {
                        music.loadMediaItem(song)
                        dismiss()
                    } label: {
                        HStack(spacing: 12) {
                            if let artwork = song.artwork?.image(
                                at: CGSize(width: 100, height: 100)
                            ) {
                                Image(uiImage: artwork)
                                    .resizable()
                                    .frame(width: 50, height: 50)
                                    .cornerRadius(8)
                            } else {
                                Image(systemName: "music.note")
                                    .frame(width: 50, height: 50)
                            }

                            VStack(alignment: .leading) {
                                Text(song.title ?? "Titre inconnu")
                                    .foregroundStyle(.primary)

                                Text(song.artist ?? "Artiste inconnu")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }

                            Spacer()

                            Image(systemName: "play.circle")
                        }
                    }
                }
            }
            .navigationTitle("Bibliotheque")
            .searchable(text: $search, prompt: "Rechercher")
            .toolbar {
                Button("Fermer") { dismiss() }
            }
            .onAppear {
                MPMediaLibrary.requestAuthorization { result in
                    DispatchQueue.main.async {
                        if result == .authorized {
                            songs = MPMediaQuery.songs().items ?? []
                            status = "\(songs.count) morceaux"
                        } else {
                            status = "Acces a la bibliotheque refuse"
                        }
                    }
                }
            }
        }
    }
}
