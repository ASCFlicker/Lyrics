import SwiftUI

/// The shelf replays songs. The filters below it apply only to the saved collections.
struct LibraryView: View {
    @ObservedObject var model: LibraryModel
    @ObservedObject private var store = LibraryStore.shared

    @AppStorage("library.filter") private var filter: LibraryFilter = .playlists
    @AppStorage("library.sort") private var sort: LibrarySort = .recents
    @Environment(\.isLargeLayout) private var isLarge
    @Environment(\.miniPlayerHeight) private var miniPlayerHeight
    // Let the scroll view follow a collection across changes in column count.
    @State private var position = ScrollPosition(idType: String.self)

    var body: some View {
        let inset = PlayerStyle.browseInset
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                LibraryRecentlyPlayedShelf(model: model, inset: inset)
                LibraryFilterBar(selection: $filter, inset: inset)
                    .padding(.bottom, PlayerStyle.artworkGap)
                section(for: filter)
                    .padding(.horizontal, inset)
            }
            .padding(.top, 12)
            // The scroll view accounts for the tab bar. Leave enough extra scroll room
            // to bring the last row and any retry button above the mini player's fade.
            .padding(.bottom, PlayerStyle.inset + miniPlayerHeight)
        }
        .scrollPosition($position)
        .fadesAboveMiniPlayer()
        .browseSurface()
        .navigationTitle("Library")
        #if os(iOS)
        .toolbarTitleDisplayMode(isLarge ? .large : .inlineLarge)
        #endif
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                sortMenu
                if filter == .playlists {
                    NewPlaylistButton()
                }
            }
            #if os(macOS)
            ToolbarItem {
                RefreshButton { await model.refresh(filter, sort: sort) }
            }
            #endif
        }
        .task(id: LoadKey(filter: filter, sort: sort)) {
            await model.load(filter, sort: sort)
        }
        .task {
            await model.loadRecentlyPlayedIfNeeded()
        }
        .refreshable {
            await model.refresh(filter, sort: sort)
        }
        // The model has the change already (`LibraryModel.apply`); this asks for new items.
        .onChange(of: store.revision) {
            Task { await model.load(filter, sort: sort) }
        }
        .libraryMessage(model, miniPlayerHeight: miniPlayerHeight)
    }

    private var sortMenu: some View {
        Menu {
            Picker("Sort By", selection: $sort) {
                ForEach(LibrarySort.allCases) { sort in
                    Text(sort.title).tag(sort)
                }
            }
        } label: {
            Label(sort.title, systemImage: "arrow.up.arrow.down")
        }
        .accessibilityLabel("Sort by")
        .accessibilityValue(sort.title)
        .help("Sort by \(sort.title)")
    }

    /// Try Again, for the section showing.
    private func retry() {
        Task { await model.retry(filter, sort: sort) }
    }

    @ViewBuilder
    private func section(for filter: LibraryFilter) -> some View {
        switch filter {
        case .playlists:
            LibraryPagedRows(pager: model.playlists, likedSongs: model.likedSongs, sort: sort, id: \.id, name: \.name, empty: .playlists, retry: retry) { playlist in
                NavigationLink(value: AppRoute.playlist(id: playlist.id)) {
                    LibraryItemRow(
                        artworkURL: playlist.images.url(fitting: LibraryItemRow.artworkSide),
                        title: playlist.name,
                        subtitle: Self.playlistSubtitle(playlist),
                        id: playlist.id, symbol: "music.note.list"
                    )
                }
            }
        case .albums:
            LibraryPagedRows(pager: model.albums, likedSongs: model.likedSongs, sort: sort, id: \.album.id, name: \.album.album.name, empty: .albums, retry: retry) { saved in
                let album = saved.album.album
                NavigationLink(value: AppRoute.album(id: album.id)) {
                    LibraryItemRow(
                        artworkURL: album.artworkURL(fitting: LibraryItemRow.artworkSide),
                        title: album.name,
                        subtitle: ["Album", album.artistNames].filter { !$0.isEmpty }.joined(separator: " · "),
                        id: album.id, symbol: "square.stack"
                    )
                }
                .libraryRemoval(uri: album.uri, title: "Remove from Library", model: model)
            }
        case .artists:
            LibraryPagedRows(pager: model.artists, likedSongs: model.likedSongs, sort: sort, id: \.id, name: \.name, empty: .artists, retry: retry) { artist in
                NavigationLink(value: AppRoute.artist(id: artist.id)) {
                    LibraryItemRow(
                        artworkURL: artist.images.url(fitting: LibraryItemRow.artworkSide),
                        title: artist.name,
                        subtitle: "Artist",
                        id: artist.id, symbol: "person.fill",
                        isRound: true
                    )
                }
                .libraryRemoval(uri: artist.uri, title: "Unfollow", model: model)
            }
        case .podcasts:
            LibraryPagedRows(pager: model.shows, likedSongs: model.likedSongs, sort: sort, id: \.show.id, name: \.show.name, empty: .podcasts, retry: retry) { saved in
                let show = saved.show
                LibraryItemRow(
                    artworkURL: show.images.url(fitting: LibraryItemRow.artworkSide),
                    title: show.name,
                    subtitle: ["Podcast", show.publisher].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "),
                    id: show.id, symbol: "mic.fill"
                )
                .rowTap { Task { await model.playShow(show) } }
                .accessibilityHint("Plays the podcast")
                .contextMenu {
                    Button("Play", systemImage: "play.fill") { Task { await model.playShow(show) } }
                    LibraryRemovalButton(uri: show.uri, title: "Remove from Library", model: model)
                }
                .accessibilityActions {
                    LibraryRemovalButton(uri: show.uri, title: "Remove from Library", model: model)
                }
            }
        }
    }

    static func playlistSubtitle(_ playlist: SimplifiedPlaylist) -> String {
        var parts = ["Playlist"]
        if let owner = playlist.owner?.displayName ?? playlist.owner?.id, !owner.isEmpty {
            parts.append(owner)
        }
        return parts.joined(separator: " · ")
    }

    private struct LoadKey: Equatable {
        let filter: LibraryFilter
        let sort: LibrarySort
    }
}

private struct LibraryRemovalButton: View {
    let uri: String
    let title: String
    let model: LibraryModel

    var body: some View {
        Button(title, systemImage: "minus.circle", role: .destructive) {
            Task { await model.remove(uri: uri) }
        }
    }
}

private extension View {
    func libraryRemoval(uri: String, title: String, model: LibraryModel) -> some View {
        let remove = LibraryRemovalButton(uri: uri, title: title, model: model)
        return contextMenu { remove }
            .accessibilityActions { remove }
    }
}

/// The selected filter remains visible after relaunch, even when larger text needs scrolling.
private struct LibraryFilterBar: View {
    @Binding var selection: LibraryFilter
    let inset: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                GlassEffectContainer(spacing: 6) {
                    HStack(spacing: 6) {
                        ForEach(LibraryFilter.allCases) { filter in
                            let selected = filter == selection
                            Button {
                                selection = filter
                            } label: {
                                Text(filter.title)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(selected ? Color.black : .white)
                                    .fixedSize()
                                    .padding(.horizontal, 11)
                                    .padding(.vertical, 8)
                                    .frame(minHeight: 36)
                                    .background(selected ? Color.white : .clear, in: .capsule)
                                    .glassEffect(.regular.interactive(), in: .capsule)
                                    .frame(minHeight: 44)
                                    .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(selected ? [.isSelected, .isHeader] : [])
                            .id(filter)
                        }
                    }
                }
            }
            .contentMargins(.horizontal, inset, for: .scrollContent)
            .scrollIndicators(.hidden)
            .onAppear { proxy.scrollTo(selection) }
            .onChange(of: selection) {
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
                    proxy.scrollTo(selection)
                }
            }
        }
    }
}

/// With no rows left after a removal, the footer itself asks for the next page.
struct LibraryPagerFooter<Item: Decodable & Sendable>: View {
    @ObservedObject var pager: LibraryPager<Item>
    let retry: () -> Void

    var body: some View {
        LibraryPagingRow(isLoading: pager.isLoadingMore, hasFailed: pager.loadingMoreFailed,
                         hasPaused: pager.loadingMorePaused || pager.items.isEmpty, retry: retry)
            .task(id: pager.items.isEmpty) {
                if pager.items.isEmpty, !pager.loadingMorePaused, !pager.loadingMoreFailed { await pager.loadMore() }
            }
    }
}

/// The end of a list that's still loading, or that stopped short because a page failed.
struct LibraryPagingRow: View {
    let isLoading: Bool
    let hasFailed: Bool
    /// Nothing went wrong, but it takes a tap to go on.
    var hasPaused = false
    let retry: () -> Void

    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        if isLoading {
            ProgressView()
                .tint(.white)
                .frame(maxWidth: .infinity)
                .browseRow()
                .accessibilityLabel("Loading more")
        } else if hasFailed {
            VStack(spacing: 8) {
                Text("Couldn't load everything")
                    .font(.subheadline)
                    .foregroundStyle(PlayerStyle.secondaryText(contrast))
                Button("Try Again", action: retry)
                    .buttonStyle(.glass)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .browseRow()
        } else if hasPaused {
            Button("Load More", action: retry)
                .buttonStyle(.glass)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .browseRow()
        }
    }
}

#if os(macOS)
/// Loads a list again: the Mac has no pull to refresh.
struct RefreshButton: View {
    let refresh: () async -> Void

    var body: some View {
        Button("Refresh", systemImage: "arrow.clockwise") {
            Task { await refresh() }
        }
        .keyboardShortcut("r")
        .help("Refresh")
    }
}
#endif

extension View {
    /// The Library's own messages, along the bottom.
    func libraryMessage(_ model: LibraryModel, miniPlayerHeight: CGFloat) -> some View {
        overlay(alignment: .bottom) {
            if let message = model.message {
                Toast(text: message, isError: true)
                    .padding(.bottom, 12 + miniPlayerHeight)
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: model.message)
    }
}

#Preview {
    NavigationStack {
        LibraryView(model: LibraryModel(isDemo: true))
    }
    .environment(NowPlayingArtwork())
    .preferredColorScheme(.dark)
}
