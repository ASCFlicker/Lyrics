import SwiftUI

/// An album page, opened through `AppRoute.album`: the cover, title and artists, Play and
/// Shuffle, and the numbered tracks (under disc headers when there's more than one disc).
struct AlbumView: View {
    let id: String

    @StateObject private var model: AlbumPageModel

    init(id: String) {
        self.id = id
        _model = StateObject(wrappedValue: AlbumPageModel(id: id))
    }

    var body: some View {
        Group {
            switch model.state {
            case .idle, .loading:
                LoadingStateView()
            case .failed(let message):
                ErrorStateView(message: message) { Task { await model.load() } }
            case .loaded:
                if let album = model.album {
                    AlbumContent(model: model, album: album)
                }
            }
        }
        .navigationTitle(model.album?.name ?? "")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task { await model.loadIfNeeded() }
    }
}

private struct AlbumContent: View {
    @ObservedObject var model: AlbumPageModel
    let album: SimplifiedAlbum

    @ObservedObject private var player = SpotifyPlayerService.shared

    var body: some View {
        List {
            CollectionHeader(
                artworkURL: album.artworkURL(fitting: CollectionHeader.artworkSide),
                title: album.name,
                subtitle: album.artistNames,
                detail: model.detail,
                placeholderSymbol: "square.stack",
                onPlay: { Task { await model.play() } },
                onShuffle: { Task { await model.shuffle() } }
            )
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)

            ForEach(model.discs) { disc in
                Section {
                    ForEach(disc.tracks) { item in
                        TrackRow(
                            track: item.track,
                            number: item.number,
                            isPlaying: player.track?.id == item.track.id
                        ) {
                            Task { await model.play(trackAt: item.index) }
                        }
                    }
                } header: {
                    if model.showsDiscHeaders {
                        Label("Disc \(disc.number)", systemImage: "opticaldisc")
                            .font(.subheadline.weight(.semibold))
                    }
                }
            }

            if model.isLoadingMoreTracks {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                    .accessibilityLabel("Loading more songs")
            } else {
                if model.canRetryMoreTracks {
                    HStack {
                        Text("Couldn't load all songs")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Try Again") {
                            Task { await model.retryRemainingTracks() }
                        }
                        .font(.footnote.weight(.semibold))
                    }
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                }
                if let released = model.releaseDateText {
                    Text(released)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                }
            }
        }
        .listStyle(.plain)
        .refreshable { await model.load() }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                AlbumMenu(album: album)
            }
        }
    }
}

/// Links to the album's artists. Saving the album joins this menu once `LibraryStore`
/// (feature 2, Library) has merged.
private struct AlbumMenu: View {
    let album: SimplifiedAlbum

    @Environment(AppNavigation.self) private var navigation: AppNavigation?

    var body: some View {
        // TODO: Add "Save to Library" / "Remove from Library" through
        // `LibraryStore.isSaved(uri:)` and `toggleSaved(uri:)` once feature 2 (Library) merges.
        let artists = album.artists.filter { $0.id?.isEmpty == false }
        if !artists.isEmpty {
            Menu {
                ForEach(artists, id: \.id) { artist in
                    Button(artists.count == 1 ? "Go to Artist" : artist.name, systemImage: "music.microphone") {
                        navigation?.open(.artist(id: artist.id!))
                    }
                }
            } label: {
                Label("More", systemImage: "ellipsis")
            }
        }
    }
}
