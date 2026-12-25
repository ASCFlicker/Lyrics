import SwiftUI

/// Your library: chips for Playlists, Albums, Artists and Podcasts, Liked Songs pinned at the
/// top, and a "Recently played" shelf. Lists load a page at a time as you scroll, sort by
/// Recents or Alphabetical, and refresh when pulled.
struct LibraryView: View {
    @ObservedObject var model: LibraryModel
    @ObservedObject private var store = LibraryStore.shared

    @AppStorage("library.filter") private var filter: LibraryFilter = .playlists
    @AppStorage("library.sort") private var sort: LibrarySort = .recents

    var body: some View {
        List {
            LibraryFilterBar(selection: $filter)
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)

            LibraryRecentlyPlayedShelf(model: model)

            Section {
                NavigationLink(value: AppRoute.likedSongs) {
                    LibraryLikedSongsRow(pager: model.likedSongs)
                }

                section(for: filter)
            } header: {
                LibrarySectionHeader(title: filter.title, sort: $sort)
            }
        }
        .listStyle(.plain)
        .navigationTitle("Library")
        .toolbar {
            if filter == .playlists {
                ToolbarItem(placement: .primaryAction) {
                    // Creates a playlist and opens it; the model puts it in the list.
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
        .libraryMessage(model)
    }

    /// Try Again, for the section showing.
    private func retry() {
        Task { await model.retry(filter, sort: sort) }
    }

    @ViewBuilder
    private func section(for filter: LibraryFilter) -> some View {
        switch filter {
        case .playlists:
            LibraryPagedRows(pager: model.playlists, sort: sort, id: \.id, name: \.name, empty: .playlists, retry: retry) { playlist in
                NavigationLink(value: AppRoute.playlist(id: playlist.id)) {
                    LibraryItemRow(
                        artworkURL: playlist.images.url(fitting: LibraryItemRow.artworkSide),
                        title: playlist.name,
                        subtitle: Self.playlistSubtitle(playlist),
                        placeholderSymbol: "music.note.list"
                    )
                }
            }
        case .albums:
            LibraryPagedRows(pager: model.albums, sort: sort, id: \.album.id, name: \.album.album.name, empty: .albums, retry: retry) { saved in
                let album = saved.album.album
                NavigationLink(value: AppRoute.album(id: album.id)) {
                    LibraryItemRow(
                        artworkURL: album.artworkURL(fitting: LibraryItemRow.artworkSide),
                        title: album.name,
                        subtitle: ["Album", album.artistNames].filter { !$0.isEmpty }.joined(separator: " · "),
                        placeholderSymbol: "square.stack"
                    )
                }
                .contextMenu {
                    removeButton(uri: album.uri, title: "Remove from Library")
                }
            }
        case .artists:
            LibraryPagedRows(pager: model.artists, sort: sort, id: \.id, name: \.name, empty: .artists, retry: retry) { artist in
                NavigationLink(value: AppRoute.artist(id: artist.id)) {
                    LibraryItemRow(
                        artworkURL: artist.images.url(fitting: LibraryItemRow.artworkSide),
                        title: artist.name,
                        subtitle: "Artist",
                        placeholderSymbol: "music.microphone",
                        isRound: true
                    )
                }
                .contextMenu {
                    removeButton(uri: artist.uri, title: "Unfollow")
                }
            }
        case .podcasts:
            LibraryPagedRows(pager: model.shows, sort: sort, id: \.show.id, name: \.show.name, empty: .podcasts, retry: retry) { saved in
                let show = saved.show
                LibraryItemRow(
                    artworkURL: show.images.url(fitting: LibraryItemRow.artworkSide),
                    title: show.name,
                    subtitle: ["Podcast", show.publisher].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "),
                    placeholderSymbol: "mic"
                )
                .rowTap { Task { await model.playShow(show) } }
                .accessibilityHint("Plays the podcast")
                .contextMenu {
                    Button("Play", systemImage: "play.fill") { Task { await model.playShow(show) } }
                    removeButton(uri: show.uri, title: "Remove from Library")
                }
            }
        }
    }

    private func removeButton(uri: String, title: String) -> some View {
        Button(title, systemImage: "minus.circle", role: .destructive) {
            Task { await model.remove(uri: uri) }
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

// MARK: Filter chips and header

/// Playlists, Albums, Artists, Podcasts: one is always picked.
struct LibraryFilterBar: View {
    @Binding var selection: LibraryFilter

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(LibraryFilter.allCases) { filter in
                    if filter == selection {
                        chip(filter)
                            .buttonStyle(.glassProminent)
                            .accessibilityAddTraits(.isSelected)
                    } else {
                        chip(filter)
                            .buttonStyle(.glass)
                    }
                }
            }
            .padding(.horizontal)
        }
        .scrollIndicators(.hidden)
    }

    private func chip(_ filter: LibraryFilter) -> some View {
        Button {
            selection = filter
        } label: {
            Text(filter.title)
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 4)
        }
    }
}

/// The section's name, and the sort order menu: beside it, or under it at large text sizes, where
/// there's no room for both.
struct LibrarySectionHeader: View {
    let title: String
    @Binding var sort: LibrarySort

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack {
                heading
                Spacer()
                sortMenu
            }
            VStack(alignment: .leading, spacing: 8) {
                heading
                sortMenu
            }
        }
    }

    private var heading: some View {
        Text(title)
            .accessibilityAddTraits(.isHeader)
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
                .font(.footnote.weight(.semibold))
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .fixedSize()
        .accessibilityLabel("Sort by \(sort.title)")
    }
}

// MARK: Rows

/// A playlist, album, artist or podcast in the library.
struct LibraryItemRow: View {
    let artworkURL: URL?
    let title: String
    let subtitle: String
    var placeholderSymbol = "music.note"
    var isRound = false

    static let artworkSide: CGFloat = 56

    var body: some View {
        HStack(spacing: 12) {
            ArtworkView(
                url: artworkURL,
                cornerRadius: isRound ? Self.artworkSide / 2 : 6,
                placeholderSymbol: placeholderSymbol
            )
            .frame(width: Self.artworkSide, height: Self.artworkSide)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.body)
                    .lineLimit(2)
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

/// The pinned Liked Songs entry.
struct LibraryLikedSongsRow: View {
    @ObservedObject var pager: LibraryPager<SavedTrack>

    var body: some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 6)
                .fill(LinearGradient(colors: [.indigo, .purple, .pink.opacity(0.8)], startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay {
                    Image(systemName: "heart.fill")
                        .font(.title3)
                        .foregroundStyle(.white)
                }
                .frame(width: LibraryItemRow.artworkSide, height: LibraryItemRow.artworkSide)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Liked Songs")
                    .font(.body)
                Text(LibraryLikedSongsView.subtitle(total: pager.total))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

/// The list for one section, loading more as its last rows appear. In alphabetical order the
/// whole list is loaded up front instead (see `LibraryModel.load`).
struct LibraryPagedRows<Item: Decodable & Sendable, ID: Hashable, Row: View>: View {
    @ObservedObject var pager: LibraryPager<Item>
    let sort: LibrarySort
    let id: KeyPath<Item, ID>
    let name: (Item) -> String
    let empty: LibraryFilter
    let retry: () -> Void
    @ViewBuilder let row: (Item) -> Row

    var body: some View {
        switch pager.state {
        case .idle, .loading:
            ProgressView()
                .frame(maxWidth: .infinity)
                .padding()
                .listRowSeparator(.hidden)
                .accessibilityLabel("Loading")
        case .failed(let message):
            ErrorStateView(message: message, retry: retry)
            .listRowSeparator(.hidden)
        case .loaded:
            if pager.items.isEmpty && !pager.hasMore {
                EmptyStateView(title: "No \(empty.title)", systemImage: Self.emptySymbol(empty), message: Self.emptyMessage(empty))
                    .listRowSeparator(.hidden)
            } else {
                ForEach(rows) { entry in
                    row(entry.item)
                        .onAppear {
                            guard sort == .recents else { return }
                            Task { await pager.loadMore(after: entry.index) }
                        }
                }
                LibraryPagerFooter(pager: pager, retry: retry)
            }
        }
    }

    private struct Entry: Identifiable {
        let index: Int
        let id: ID
        let item: Item
    }

    private var rows: [Entry] {
        LibraryModel.sorted(pager.items, by: sort, name: name)
            .enumerated()
            .map { Entry(index: $0.offset, id: $0.element[keyPath: id], item: $0.element) }
    }

    static func emptySymbol(_ filter: LibraryFilter) -> String {
        switch filter {
        case .playlists: "music.note.list"
        case .albums: "square.stack"
        case .artists: "music.microphone"
        case .podcasts: "mic"
        }
    }

    static func emptyMessage(_ filter: LibraryFilter) -> String {
        switch filter {
        case .playlists: "Playlists you make or follow in Spotify show up here."
        case .albums: "Albums you save in Spotify show up here."
        case .artists: "Artists you follow in Spotify show up here."
        case .podcasts: "Podcasts you follow in Spotify show up here."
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

    var body: some View {
        if isLoading {
            ProgressView()
                .frame(maxWidth: .infinity)
                .listRowSeparator(.hidden)
                .accessibilityLabel("Loading more")
        } else if hasFailed {
            VStack(spacing: 8) {
                Text("Couldn't load everything")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Button("Try Again", action: retry)
                    .buttonStyle(.glass)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .listRowSeparator(.hidden)
        } else if hasPaused {
            Button("Load More", action: retry)
                .buttonStyle(.glass)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .listRowSeparator(.hidden)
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
    func libraryMessage(_ model: LibraryModel) -> some View {
        overlay(alignment: .bottom) {
            if let message = model.message {
                Toast(text: message, isError: true)
                    .padding(.bottom, 12)
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: model.message)
    }
}

// MARK: Recently played

/// The last songs played, as a row of cards; tapping one plays it again where it was played
/// from. Hidden when there's nothing to show.
struct LibraryRecentlyPlayedShelf: View {
    @ObservedObject var model: LibraryModel

    static let cardSide: CGFloat = 120

    var body: some View {
        if case .loaded(let items) = model.recentlyPlayed, !items.isEmpty {
            Section {
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 14) {
                        ForEach(items, id: \.track.playURI) { item in
                            card(item)
                        }
                    }
                    .padding(.horizontal)
                }
                .scrollIndicators(.hidden)
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 8, trailing: 0))
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
            } header: {
                Text("Recently Played")
                    .accessibilityAddTraits(.isHeader)
            }
        }
    }

    private func card(_ item: PlayHistoryItem) -> some View {
        Button {
            Task { await model.play(item.replay) }
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                ArtworkView(url: item.track.artworkURL(fitting: Self.cardSide), cornerRadius: 8)
                    .frame(width: Self.cardSide, height: Self.cardSide)
                Text(item.track.name)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Text(item.track.artistNames)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(width: Self.cardSide, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        // On the button itself: an element of its own would lose the button's press on the Mac.
        .accessibilityLabel("\(item.track.name), \(item.track.artistNames)")
        .accessibilityHint("Plays this song again")
    }
}

#Preview {
    NavigationStack {
        LibraryView(model: LibraryModel())
    }
}
