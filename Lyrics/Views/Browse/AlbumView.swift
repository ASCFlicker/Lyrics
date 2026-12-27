import SwiftUI

/// An album page, opened through `AppRoute.album`: the cover, title and artists, Play and
/// Shuffle, and the numbered tracks (under disc headers when there's more than one disc).
struct AlbumView: View {
    let id: String

    @StateObject private var model: AlbumPageModel
    @Environment(\.knownPages) private var known

    init(id: String) {
        self.id = id
        _model = StateObject(wrappedValue: AlbumPageModel(id: id))
    }

    var body: some View {
        Group {
            if let message = model.state.failureMessage {
                ErrorStateView(message: message) { Task { await model.load() } }
                    .browseSurface()
            } else if let album = model.album ?? known?.album(id: id) {
                AlbumContent(model: model, album: album)
            } else {
                LoadingStateView()
                    .browseSurface()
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
    /// The model's, or until that has loaded, the one its row had.
    let album: SimplifiedAlbum

    @ObservedObject private var library = LibraryStore.shared
    @Environment(\.miniPlayerHeight) private var miniPlayerHeight
    @Environment(AppNavigation.self) private var navigation: AppNavigation?

    /// The songs and their hearts have loaded.
    @State private var isReady = false

    private var songURIs: [String]? {
        model.album == nil ? nil : model.tracks.filter(SongQuickActions.canLike).map(\.playURI)
    }

    var body: some View {
        let artworkURL = album.artworkURL(fitting: CollectionHeader.artworkSide)
        let standIn = ArtworkCache.standIn(for: album.images)
        let artist = album.artists.count == 1 ? album.artists[0].id.flatMap { $0.isEmpty ? nil : $0 } : nil
        CollectionPage(artworkURL: artworkURL, standIn: standIn) {
            CollectionHeader(
                artworkURL: artworkURL,
                standIn: standIn,
                title: album.name,
                subtitle: album.artistNames,
                onSubtitle: artist.map { id in { navigation?.open(.artist(id: id)) } },
                notes: model.notes(of: album),
                length: model.lengthText,
                placeholderSymbol: "square.stack",
                artworkID: album.id,
                contextURI: album.uri,
                onPlay: { Task { await model.play() } },
                onShuffle: { Task { await model.shuffle() } }
            )
        } content: { header in
            songs(under: header)
        }
        .loadsLikes(of: songURIs, isReady: $isReady)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                AlbumMenu(album: album)
            }
        }
    }

    private func songs(under header: (some View)?) -> some View {
        List {
            if let header {
                header.browseRow()
            }

            ForEach(isReady ? model.discs : []) { disc in
                Section {
                    // A row rather than a section header, which would pin with songs scrolling
                    // behind its clear background.
                    if model.showsDiscHeaders {
                        Label("Disc \(disc.number)", systemImage: "opticaldisc")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.paleInk)
                            .accessibilityAddTraits(.isHeader)
                            .browseRow()
                    }
                    ForEach(disc.tracks) { item in
                        TrackRow(
                            track: item.track, number: item.number, albumArtists: album.artistNames,
                            onPlay: { Task { await model.play(trackAt: item.index) } },
                            isLiked: library.savedState(for: item.track.playURI) == true
                        )
                        // Mostly one line each, without covers to keep apart.
                        .browseRow(vertical: 4, isRuled: true)
                    }
                }
                .listSectionSeparator(.hidden)
            }

            if !isReady {
                RowPlaceholders(count: min(album.totalTracks ?? 8, 8), cover: nil, vertical: 4)
            } else if model.isLoadingMoreTracks {
                ProgressView()
                    .tint(.white)
                    .frame(maxWidth: .infinity)
                    .browseRow()
                    .accessibilityLabel("Loading more songs")
            } else {
                if model.canRetryMoreTracks {
                    HStack {
                        Text("Couldn't load all songs")
                            .font(.footnote)
                            .foregroundStyle(.paleInk)
                        Spacer()
                        Button("Try Again") {
                            Task { await model.retryRemainingTracks() }
                        }
                        .font(.footnote.weight(.semibold))
                        .buttonStyle(.glass)
                    }
                    .browseRow()
                }
                if let date = model.releaseDateText {
                    CollectionFooter(date: date)
                        .browseRow()
                }
            }
        }
        .contentMargins(.bottom, PlayerStyle.inset + miniPlayerHeight, for: .scrollContent)
        .fadesAboveMiniPlayer()
        .clearList()
        .refreshable { await model.load() }
    }
}

/// Links to the album's artists.
private struct AlbumMenu: View {
    let album: SimplifiedAlbum

    @Environment(AppNavigation.self) private var navigation: AppNavigation?

    var body: some View {
        // TODO: Add "Save to Library" / "Remove from Library", through `LibraryStore`.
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
