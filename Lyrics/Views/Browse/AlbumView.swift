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
                    .browseSurface()
            case .failed(let message):
                ErrorStateView(message: message) { Task { await model.load() } }
                    .browseSurface()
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

    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.miniPlayerHeight) private var miniPlayerHeight

    var body: some View {
        List {
            CollectionHeader(
                artworkURL: album.artworkURL(fitting: CollectionHeader.artworkSide),
                title: album.name,
                subtitle: album.artistNames,
                detail: model.detail,
                placeholderSymbol: "square.stack",
                artworkID: album.id,
                onPlay: { Task { await model.play() } },
                onShuffle: { Task { await model.shuffle() } }
            )
            .browseRow()

            ForEach(model.discs) { disc in
                Section {
                    // A row rather than a section header, which would pin with songs scrolling
                    // behind its clear background.
                    if model.showsDiscHeaders {
                        Label("Disc \(disc.number)", systemImage: "opticaldisc")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(PlayerStyle.secondaryText(contrast))
                            .accessibilityAddTraits(.isHeader)
                            .browseRow()
                    }
                    ForEach(disc.tracks) { item in
                        TrackRow(track: item.track, number: item.number) {
                            Task { await model.play(trackAt: item.index) }
                        }
                        .browseRow()
                    }
                }
                .listSectionSeparator(.hidden)
            }

            if model.isLoadingMoreTracks {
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
                            .foregroundStyle(PlayerStyle.secondaryText(contrast))
                        Spacer()
                        Button("Try Again") {
                            Task { await model.retryRemainingTracks() }
                        }
                        .font(.footnote.weight(.semibold))
                        .buttonStyle(.glass)
                    }
                    .browseRow()
                }
                if let released = model.releaseDateText {
                    Text(released)
                        .font(.footnote)
                        .foregroundStyle(PlayerStyle.secondaryText(contrast))
                        .browseRow()
                }
            }
        }
        .contentMargins(.bottom, PlayerStyle.inset + miniPlayerHeight, for: .scrollContent)
        .fadesAboveMiniPlayer()
        .browseList()
        .refreshable { await model.load() }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                AlbumMenu(album: album)
            }
        }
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
