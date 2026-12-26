import SwiftUI

/// Search: songs, artists, albums, playlists, podcasts and episodes. Empty, it lists recent
/// searches; while typing, it searches 300 ms after the last keystroke and shows a section per
/// type with "See All" for more.
struct SearchView: View {
    @State private var model = SearchModel()
    /// The field is open for typing, which on iPhone moves it up to where the toast shows.
    @State private var isFieldActive = false
    /// Where the results start, just below the field (global).
    @State private var contentTop: CGFloat = 0

    var body: some View {
        @Bindable var model = model
        content
            .overlay(alignment: .top) {
                // Sits at the top of the safe area, just below the field when it's open.
                Color.clear
                    .frame(height: 0)
                    .onGeometryChange(for: CGFloat.self, of: { $0.frame(in: .global).minY }) { contentTop = $0 }
            }
            .navigationTitle("Search")
            .searchable(
                text: $model.query,
                isPresented: $isFieldActive,
                placement: Self.fieldPlacement,
                prompt: "Songs, artists, albums, podcasts"
            )
            .onSubmit(of: .search) { model.submit() }
            // "Added to queue" and the like go below the open field rather than over it.
            .preference(key: ToastClearanceKey.self, value: Self.toastClearance(isFieldActive: isFieldActive, contentTop: contentTop))
    }

    /// What the toast should stay below: the open field, whose bottom is where the results
    /// start. The Mac keeps its field in the toolbar, out of the toast's way.
    static func toastClearance(isFieldActive: Bool, contentTop: CGFloat) -> CGFloat? {
        #if os(iOS)
        isFieldActive ? contentTop : nil
        #else
        nil
        #endif
    }

    /// Always shown on iPhone and iPad. With the default placement, the field slides away
    /// under the title as a list scrolls, and when the screen swaps one list for another (results
    /// back to recent searches) it stays hidden, leaving no way to search again short of
    /// pulling the list down.
    static var fieldPlacement: SearchFieldPlacement {
        #if os(iOS)
        .navigationBarDrawer(displayMode: .always)
        #else
        .automatic
        #endif
    }

    @ViewBuilder
    private var content: some View {
        if model.trimmedQuery.isEmpty {
            SearchHistoryList(history: model.history) { model.searchAgain($0) }
        } else {
            switch model.state {
            case .idle, .loading:
                LoadingStateView()
                    .browseSurface()
            case .failed(let message):
                ErrorStateView(message: message) { model.retry() }
                    .browseSurface()
            case .loaded(let results):
                if results.isEmpty {
                    if model.isSearching {
                        LoadingStateView()
                            .browseSurface()
                    } else {
                        ContentUnavailableView.search(text: model.resultsQuery ?? model.trimmedQuery)
                            .fillsPage()
                            .browseSurface()
                    }
                } else {
                    SearchResultsList(results: results, model: model)
                }
            }
        }
    }
}

/// The overview: a few of each type, with "See All" for the rest.
private struct SearchResultsList: View {
    let results: SearchResults
    let model: SearchModel
    @Environment(\.miniPlayerHeight) private var miniPlayerHeight

    /// The songs shown, whose place in Liked Songs is asked about (`checkLikes`).
    private var songURIs: [String] {
        SongQuickActions.urisToCheck(in: Array(results[.track].items.prefix(SearchType.track.overviewCount)))
    }

    var body: some View {
        List {
            ForEach(results.typesFound) { type in
                let page = results[type]
                Section {
                    // A row rather than a section header, which would pin with results scrolling
                    // behind its clear background.
                    Text(type.title)
                        .font(PlayerStyle.title)
                        .foregroundStyle(.white)
                        .accessibilityAddTraits(.isHeader)
                        .browseRow()
                    ForEach(Array(page.items.prefix(type.overviewCount).enumerated()), id: \.offset) { _, item in
                        SearchResultRow(item: item, onUse: model.recordQuery)
                            .browseRow()
                    }
                    if page.items.count > type.overviewCount || page.hasMore {
                        NavigationLink(value: AppRoute.searchCategory(SearchCategoryLoader(
                            query: model.resultsQuery ?? model.trimmedQuery,
                            type: type,
                            firstPage: page,
                            api: model.api
                        ))) {
                            Text("See All \(type.title)")
                                .font(PlayerStyle.subtitle.weight(.semibold))
                                .foregroundStyle(.white)
                                .frame(minHeight: 44)
                        }
                        .accessibilityHint("Shows more \(type.title.lowercased())")
                        .browseRow()
                    }
                }
                .listSectionSeparator(.hidden)
            }
        }
        .contentMargins(.bottom, PlayerStyle.inset + miniPlayerHeight, for: .scrollContent)
        .fadesAboveMiniPlayer()
        .browseList()
        .scrollDismissesKeyboard(.immediately)
        .task(id: songURIs) { await checkLikes(songURIs) }
        .overlay(alignment: .top) {
            if model.isSearching {
                ProgressView()
                    .tint(.white)
                    .padding(8)
                    .accessibilityLabel("Searching")
            }
        }
    }
}

/// Every result of one type, loaded 10 at a time as you scroll.
struct SearchCategoryView: View {
    let loader: SearchCategoryLoader
    @Environment(\.miniPlayerHeight) private var miniPlayerHeight

    var body: some View {
        Group {
            switch loader.state {
            case .idle, .loading:
                LoadingStateView()
                    .browseSurface()
            case .failed(let message):
                ErrorStateView(message: message) { Task { await loader.reload() } }
                    .browseSurface()
            case .loaded:
                if loader.items.isEmpty {
                    ContentUnavailableView.search(text: loader.query)
                        .fillsPage()
                        .browseSurface()
                } else {
                    list
                }
            }
        }
        .navigationTitle(loader.type.title)
        .task { await loader.loadIfNeeded() }
        .task(id: SongQuickActions.urisToCheck(in: loader.items)) {
            await checkLikes(SongQuickActions.urisToCheck(in: loader.items))
        }
    }

    private var list: some View {
        List {
            ForEach(Array(loader.items.enumerated()), id: \.element.id) { index, item in
                SearchResultRow(item: item) { SearchHistory.shared.add(loader.query) }
                    .browseRow()
                    // Keep the page request running when the row scrolls out of view.
                    .onAppear { Task { await loader.loadMore(after: index) } }
            }
            LibraryPagingRow(isLoading: loader.isLoadingMore, hasFailed: loader.stoppedShort == .failed, hasPaused: loader.stoppedShort == .nothingNew) {
                Task { await loader.loadMore() }
            }
        }
        .contentMargins(.bottom, PlayerStyle.inset + miniPlayerHeight, for: .scrollContent)
        .fadesAboveMiniPlayer()
        .browseList()
    }
}

/// One result. Songs, podcasts and episodes play when tapped; artists, albums and playlists
/// open their page. `onUse` runs on either, so the search is remembered.
///
/// Songs also swipe (`SwipeableTrackRow`): from the left to add them to the queue, from the
/// right to add them to Liked Songs. Both are in the context menu too, for the Mac.
struct SearchResultRow: View {
    let item: SearchItem
    var onUse: () -> Void = {}

    @Environment(AppNavigation.self) private var navigation: AppNavigation?

    var body: some View {
        // One view per result, whatever its kind: `List` would otherwise make every row to count them.
        VStack(spacing: 0) {
            switch item {
            case .track(let track):
                SwipeableTrackRow(track: track, onUse: onUse, onPlay: play)
            case .episode(let episode):
                EpisodeRow(episode: episode, subtitle: item.subtitle, onPlay: activate)
            default:
                SearchResultLabel(item: item, isPlayable: item.route == nil)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(item.title), \(item.subtitle)")
                    .accessibilityHint(item.route == nil ? "Plays" : "Opens")
                    .rowTap(perform: activate)
                    .contextMenu {
                        Button("Play", systemImage: "play.fill") {
                            onUse()
                            play()
                        }
                    }
            }
        }
    }

    private func activate() {
        onUse()
        if let route = item.route {
            navigation?.open(route)
        } else {
            play()
        }
    }

    private func play() {
        Task { await item.play(with: PlayService.shared) }
    }
}

/// Asks Spotify which of Search's songs are in Liked Songs (40 per request, skipping the ones
/// already known), so their swipe buttons say Like or Liked. A failure just leaves them unknown.
@MainActor
private func checkLikes(_ uris: [String]) async {
    guard !uris.isEmpty else { return }
    try? await LibraryStore.shared.refresh(uris)
}

/// Laid out like `TrackRow`, so every section's covers and titles line up with the songs', with a
/// chevron for pages and a play symbol for things that play.
private struct SearchResultLabel: View {
    let item: SearchItem
    let isPlayable: Bool
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let isStacked = type.isAccessibilitySize
        let layout = isStacked
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: PlayerStyle.artworkGap))
        HStack(spacing: PlayerStyle.artworkGap) {
            layout {
                ArtworkView(
                    url: item.artworkURL(fitting: PlayerStyle.rowArtworkSide),
                    cornerRadius: item.isRound ? PlayerStyle.rowArtworkSide / 2 : PlayerStyle.thumbnailRadius,
                    cache: .rowThumbnails
                ) {
                    LibraryArtwork(id: item.coverID, symbol: item.placeholderSymbol)
                }
                .frame(width: PlayerStyle.rowArtworkSide, height: PlayerStyle.rowArtworkSide)
                VStack(alignment: .leading, spacing: PlayerStyle.metadataGap) {
                    Text(item.title)
                        .font(.headline)
                        .foregroundStyle(.white)
                        .lineLimit(isStacked ? nil : 2)
                    if !item.subtitle.isEmpty {
                        Text(item.subtitle)
                            .font(PlayerStyle.subtitle)
                            .foregroundStyle(PlayerStyle.secondaryText(contrast))
                            .lineLimit(isStacked ? nil : 1)
                    }
                }
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: isPlayable ? "play.circle" : "chevron.forward")
                .font(isPlayable ? .title3 : .footnote.weight(.semibold))
                .foregroundStyle(PlayerStyle.secondaryText(contrast))
        }
        .contentShape(.rect)
    }
}

private extension SearchItem {
    /// The bare Spotify ID, which the Library colors a missing cover by, so it looks the same here.
    var coverID: String {
        uri.split(separator: ":").last.map(String.init) ?? uri
    }
}

/// Recent searches, newest first, with Clear; or a prompt when there are none.
private struct SearchHistoryList: View {
    let history: SearchHistory
    let onSelect: (String) -> Void
    @Environment(\.miniPlayerHeight) private var miniPlayerHeight
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        if history.queries.isEmpty {
            EmptyStateView(
                title: "Search Spotify",
                systemImage: "magnifyingglass",
                message: "Find songs, artists, albums, playlists and podcasts."
            )
            .browseSurface()
        } else {
            List {
                Section {
                    // A row rather than a section header, as in the results.
                    let layout = type.isAccessibilitySize
                        ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout())
                    layout {
                        Text("Recent Searches")
                            .font(PlayerStyle.title)
                            .foregroundStyle(.white)
                            .accessibilityAddTraits(.isHeader)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button("Clear") { history.clear() }
                            .font(PlayerStyle.subtitle.weight(.semibold))
                            .buttonStyle(.glass)
                            .accessibilityLabel("Clear recent searches")
                    }
                    .browseRow()
                    ForEach(history.queries, id: \.self) { query in
                        SearchHistoryLabel(query: query)
                            .accessibilityElement(children: .combine)
                            .accessibilityHint("Searches again")
                            .rowTap { onSelect(query) }
                        .swipeActions {
                            Button("Remove", role: .destructive) { history.remove(query) }
                        }
                        .contextMenu {
                            Button("Remove", systemImage: "trash", role: .destructive) { history.remove(query) }
                        }
                        .browseRow()
                    }
                }
                .listSectionSeparator(.hidden)
            }
            .contentMargins(.bottom, PlayerStyle.inset + miniPlayerHeight, for: .scrollContent)
            .fadesAboveMiniPlayer()
            .browseList()
        }
    }
}

/// A recent search, laid out like the Library's rows.
private struct SearchHistoryLabel: View {
    let query: String

    var body: some View {
        HStack(spacing: PlayerStyle.artworkGap) {
            ArtworkPlaceholder(symbol: "clock.arrow.circlepath")
                .frame(width: 44, height: 44)
                .clipShape(.rect(cornerRadius: PlayerStyle.thumbnailRadius))
                // The symbol stays inside its tile; the query beside it grows as far as it likes.
                .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                .accessibilityHidden(true)
            Text(query)
                .font(.headline)
                .foregroundStyle(.white)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

#Preview {
    NavigationStack {
        SearchView()
    }
    .environment(NowPlayingArtwork())
    .preferredColorScheme(.dark)
}
