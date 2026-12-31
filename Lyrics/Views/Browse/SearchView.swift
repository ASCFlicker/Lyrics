import SwiftUI

/// Search: songs, artists, albums, playlists, podcasts and episodes. Empty, it offers recent
/// searches and what's in the library; while typing, it searches 300 ms after the last keystroke
/// and shows a section per type with "See All" for more.
struct SearchView: View {
    @State private var model = SearchModel()
    /// For the artists and albums offered before a search.
    @StateObject private var library = LibraryModel()
    /// The field is open for typing, which on iPhone moves it up to where the toast shows.
    @State private var isFieldActive = false
    /// Where the results start, just below the field (global).
    @State private var contentTop: CGFloat = 0
    @Environment(\.isLargeLayout) private var isLarge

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
            #if os(iOS)
            // As in Library, whether or not there's a list under it.
            .toolbarTitleDisplayMode(isLarge ? .large : .inlineLarge)
            #endif
            .searchable(
                text: $model.query,
                isPresented: $isFieldActive,
                placement: Self.fieldPlacement,
                prompt: "Songs, artists, kept lines"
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
        let query = model.trimmedQuery
        if query.isEmpty {
            SearchStart(history: model.history, artists: library.artists, albums: library.albums) { model.searchAgain($0) }
                .task(id: model.history.queries.isEmpty) {
                    await library.load(.artists, sort: .recents)
                    await library.load(.albums, sort: .recents)
                }
        } else {
            let kept = KeptLines.shared.search(query)
            switch model.state {
            case .idle, .loading:
                SearchPlaceholders(kept: kept)
            case .failed(let message):
                if kept.isEmpty {
                    ErrorStateView(message: message) { model.retry() }
                        .browseSurface()
                } else {
                    SearchPlaceholders(kept: kept, failure: message) { model.retry() }
                }
            case .loaded(let results):
                if results.isEmpty, kept.isEmpty {
                    if model.isSearching {
                        SearchPlaceholders(kept: [])
                    } else {
                        ContentUnavailableView.search(text: model.resultsQuery ?? query)
                            .fillsPage()
                            .browseSurface()
                    }
                } else {
                    SearchResultsList(results: results, model: model, kept: kept)
                }
            }
        }
    }
}

/// Over what Spotify found, the listener's own.
private struct FoundLines: View {
    let lines: [FoundLine]

    var body: some View {
        if !lines.isEmpty {
            Section {
                Text("Kept Lines")
                    .font(PlayerStyle.title)
                    .foregroundStyle(.ink)
                    .accessibilityAddTraits(.isHeader)
                    .frame(minHeight: 28)
                    .browseRow()
                ForEach(lines) { found in
                    KeptCard(line: found.line, place: .search, found: found.ranges)
                        .browseRow(vertical: 5)
                }
            }
            .listSectionSeparator(.hidden)
        }
    }
}

/// The first results on their way, or why they aren't, under the listener's own.
private struct SearchPlaceholders: View {
    let kept: [FoundLine]
    var failure: String?
    var retry: () -> Void = {}
    @Environment(\.verticalCreaseX) private var creaseX
    @State private var leftPage: CGFloat?

    var body: some View {
        // As they'll be.
        let isSplit = leftPage != nil && !kept.isEmpty
        HStack(spacing: 0) {
            if isSplit {
                list { FoundLines(lines: kept) }.frame(width: leftPage)
            }
            list {
                if !isSplit { FoundLines(lines: kept) }
                if let failure {
                    ErrorStateView(message: failure, retry: retry).browseRow()
                } else {
                    RowPlaceholders(count: 7)
                }
            }
        }
        .onGeometryChange(for: CGFloat?.self) { [creaseX] in
            FoldedPages.leftWidth(creaseX: creaseX, frame: $0.frame(in: .global))
        } action: { leftPage = $0 }
        .browseSurface()
    }

    private func list(@ViewBuilder _ rows: () -> some View) -> some View {
        List(content: rows).scrollDisabled(failure == nil).clearList()
    }
}

/// The overview: a few of each type, with "See All" for the rest.
private struct SearchResultsList: View {
    let results: SearchResults
    let model: SearchModel
    let kept: [FoundLine]
    @Environment(\.miniPlayerHeight) private var miniPlayerHeight
    @Environment(\.verticalCreaseX) private var creaseX
    @Environment(\.isLargeLayout) private var isLarge
    /// How wide the left page is on an open iPhone Duo, which has the listener's own lines there and
    /// Spotify's results on the right; or without any, the songs and then the rest.
    @State private var leftPage: CGFloat?

    /// The songs shown, whose place in Liked Songs is asked about (`checkLikes`).
    private var songURIs: [String] {
        SongQuickActions.urisToCheck(in: Array(results[.track].items.prefix(SearchType.track.overviewCount)))
    }

    var body: some View {
        let types = results.typesFound
        let isSplit = leftPage != nil && (kept.isEmpty ? types.contains(.track) && types.count > 1 : !types.isEmpty)
        HStack(spacing: 0) {
            list(of: !isSplit ? types : kept.isEmpty ? [.track] : [], kept: kept)
                .frame(width: isSplit ? leftPage : nil)
            if isSplit {
                list(of: kept.isEmpty ? types.filter { $0 != .track } : types)
            }
        }
        .onGeometryChange(for: CGFloat?.self) { [creaseX] in
            FoldedPages.leftWidth(creaseX: creaseX, frame: $0.frame(in: .global))
        } action: { leftPage = $0 }
        .browseSurface()
        .task(id: songURIs) { await SongQuickActions.checkLikes(songURIs) }
        .overlay(alignment: .top) {
            if model.isSearching {
                ProgressView()
                    .tint(.white)
                    .padding(8)
                    .accessibilityLabel("Searching")
            }
        }
    }

    private func list(of types: [SearchType], kept: [FoundLine] = []) -> some View {
        List {
            FoundLines(lines: kept)
            // Whose the rest are, after the listener's own.
            if !types.isEmpty, !kept.isEmpty {
                Text("Results from Spotify")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.paleInk)
                    .padding(.top, 12)
                    .browseRow(vertical: 2)
            }
            ForEach(types) { type in
                let page = results[type]
                // Few enough on a phone that a song, an artist and an album all show over its keyboard.
                let count = isLarge || types.count == 1 ? type.overviewCount : type == .artist ? 1 : 2
                Section {
                    heading(type, page: page, hasMore: page.items.count > count || page.hasMore)
                    ForEach(Array(page.items.prefix(count).enumerated()), id: \.offset) { _, item in
                        SearchResultRow(item: item, onUse: model.recordQuery)
                            .browseRow()
                    }
                }
                .listSectionSeparator(.hidden)
            }
        }
        // The line at the top is shorter than a row.
        .environment(\.defaultMinListRowHeight, 0)
        .contentMargins(.bottom, PlayerStyle.inset + miniPlayerHeight, for: .scrollContent)
        .fadesAboveMiniPlayer()
        .clearList()
        .scrollDismissesKeyboard(.immediately)
    }

    /// A row rather than a section header, which would pin with results scrolling behind its clear
    /// background. With more to see, the whole row opens them.
    @ViewBuilder
    private func heading(_ type: SearchType, page: SearchPage, hasMore: Bool) -> some View {
        let title = Text(type.title)
            .font(PlayerStyle.title)
            .foregroundStyle(.ink)
            .accessibilityAddTraits(.isHeader)
        if hasMore {
            NavigationLink(value: AppRoute.searchCategory(SearchCategoryLoader(
                query: model.resultsQuery ?? model.trimmedQuery,
                type: type,
                firstPage: page,
                api: model.api
            ))) {
                HStack(alignment: .firstTextBaseline) {
                    title
                    Spacer()
                    SeeAllLabel()
                }
                .frame(minHeight: 28)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("See All \(type.title)")
                .accessibilityAddTraits(.isHeader)
                .accessibilityHint("Shows more \(type.title.lowercased())")
            }
            // It has an arrow of its own.
            .navigationLinkIndicatorVisibility(.hidden)
            .browseRow()
        } else {
            title.frame(minHeight: 28).browseRow()
        }
    }
}

/// Every result of one type, loaded 10 at a time as you scroll.
struct SearchCategoryView: View {
    let loader: SearchCategoryLoader
    @Environment(\.miniPlayerHeight) private var miniPlayerHeight
    @ObservedObject private var auth = SpotifyAuthService.shared
    // One search page fits in a single check. Start it without waiting for more rows.
    @State private var likeChecks = LikeCheckBatcher(delay: .zero)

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
    }

    private var list: some View {
        let signIn = auth.currentSignIn, pages = loader.pages
        return List {
            ForEach(LibraryRows(items: loader.items, id: \.id)) { entry in
                SearchResultRow(item: entry.item) { SearchHistory.shared.add(loader.query) }
                    .browseRow()
                    // Keep the page request running when the row scrolls out of view.
                    .onAppear { Task { await loader.loadMore(after: entry.index) } }
                    .task(id: LikeCheck(signIn: signIn, pages: pages)) {
                        guard signIn == auth.currentSignIn else { return }
                        SpotifyAPI.$expectedSignIn.withValue(signIn) {
                            Self.checkLikes(at: entry.index, in: loader.items, using: likeChecks)
                        }
                    }
            }
            LibraryPagingRow(isLoading: loader.isLoadingMore, hasFailed: loader.stoppedShort == .failed, hasPaused: loader.stoppedShort == .nothingNew) {
                Task { await loader.loadMore() }
            }
        }
        .contentMargins(.bottom, PlayerStyle.inset + miniPlayerHeight, for: .scrollContent)
        .fadesAboveMiniPlayer()
        .browseList()
        // The page that just came, so that its likes are known by the time it's scrolled to.
        .task(id: LikeCheck(signIn: signIn, pages: pages)) {
            guard signIn == auth.currentSignIn else { return }
            SpotifyAPI.$expectedSignIn.withValue(signIn) {
                Self.checkLastPage(of: loader.items, using: likeChecks)
            }
        }
    }

    /// When a row asks about its song's like, unless that's known by then.
    private struct LikeCheck: Equatable {
        let signIn: Int?
        let pages: Int
    }

    static func checkLastPage(of items: [SearchItem], using batcher: LikeCheckBatcher) {
        for case .track(let track) in items.suffix(10) { batcher.rowAppeared(track) }
    }

    static func checkLikes(at index: Int, in items: [SearchItem], using batcher: LikeCheckBatcher) {
        guard items.indices.contains(index), case .track(let track) = items[index] else { return }
        batcher.rowAppeared(track, nearby: LikeCheckBatcher.songs(around: index, count: items.count) {
            guard case .track(let song) = items[$0] else { return nil }
            return song
        })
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
    @Environment(CoverZoom.self) private var zoom: CoverZoom?

    var body: some View {
        // One view per result, whatever its kind: `List` would otherwise make every row to count them.
        VStack(spacing: 0) {
            switch item {
            case .track(let track):
                SwipeableTrackRow(track: track, showsLiked: true, onUse: onUse, onPlay: play)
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
            zoom?.opensAtTop(route)
            // The system takes the cover as it was drawn last, so that comes first.
            DispatchQueue.main.async { navigation?.open(route) }
        } else {
            play()
        }
    }

    private func play() {
        Task { await item.play(with: PlayService.shared) }
    }
}

/// Laid out like `TrackRow`, so every section's covers and titles line up with the songs', with a
/// chevron for pages and a play symbol for things that play.
private struct SearchResultLabel: View {
    let item: SearchItem
    let isPlayable: Bool
    @Environment(\.dynamicTypeSize) private var type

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
                .zoomsInto(item.route, showing: item)
                VStack(alignment: .leading, spacing: PlayerStyle.metadataGap) {
                    Text(item.title)
                        .font(PlayerStyle.rowTitle)
                        .foregroundStyle(.ink)
                        .lineLimit(isStacked ? nil : 2)
                    // Without what it is, which the heading over it says.
                    if let subtitle = item.maker {
                        Text(subtitle)
                            .font(PlayerStyle.subtitle)
                            .foregroundStyle(.paleInk)
                            .lineLimit(isStacked ? nil : 1)
                    }
                }
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: isPlayable ? "play.circle" : "chevron.forward")
                .font(isPlayable ? .title3 : .footnote.weight(.semibold))
                .foregroundStyle(.paleInk)
        }
        .contentShape(.rect)
    }
}

private extension SearchItem {
    /// Who it's by; for a single, that it's one too. Nil for an artist.
    var maker: String? {
        switch self {
        case .artist: nil
        case .album(let album) where album.albumType == "album" || album.albumType == nil: album.artistNames
        case .playlist(let playlist): playlist.owner.flatMap { $0.displayName ?? $0.id }
        case .show(let show): show.publisher
        default: subtitle
        }
    }

    /// The bare Spotify ID, which the Library colors a missing cover by, so it looks the same here.
    var coverID: String {
        uri.split(separator: ":").last.map(String.init) ?? uri
    }
}

/// Search before anything is typed: recent searches, newest first, the newest kept lines, and artists and
/// albums from the library to go straight to, which an open iPhone Duo has on a page each. Or a prompt,
/// when there are none.
private struct SearchStart: View {
    let history: SearchHistory
    @ObservedObject var artists: LibraryPager<FullArtist>
    @ObservedObject var albums: LibraryPager<SavedAlbum>
    let onSelect: (String) -> Void
    @Environment(\.miniPlayerHeight) private var miniPlayerHeight
    @Environment(\.verticalCreaseX) private var creaseX
    /// How wide the left page is on an open iPhone Duo.
    @State private var leftPage: CGFloat?
    @State private var width: CGFloat = 0
    @Environment(\.browseInset) private var inset
    @Environment(AppNavigation.self) private var navigation: AppNavigation?

    private enum Part {
        case searches, lines, artists, albums
    }

    private var parts: [Part] {
        [
            history.queries.isEmpty ? nil : .searches,
            KeptLines.shared.lines.isEmpty ? nil : .lines,
            artists.items.isEmpty ? nil : .artists,
            albums.items.isEmpty ? nil : .albums
        ].compactMap { $0 }
    }

    /// The library has said what it has.
    private var hasAnswer: Bool {
        (artists.state.value != nil || artists.state.failureMessage != nil)
            && (albums.state.value != nil || albums.state.failureMessage != nil)
    }

    var body: some View {
        let parts = parts
        Group {
            if !parts.isEmpty {
                list(of: parts)
            } else if hasAnswer {
                EmptyStateView(
                    title: "Search Spotify",
                    systemImage: "magnifyingglass",
                    message: "Find songs, artists, albums, playlists and podcasts."
                )
            } else {
                Color.clear
            }
        }
        .animation(.easeOut(duration: 0.25), value: parts)
        .onGeometryChange(for: CGFloat?.self) { [creaseX] in
            FoldedPages.leftWidth(creaseX: creaseX, frame: $0.frame(in: .global))
        } action: { leftPage = $0 }
        .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { width = $0 }
        .browseSurface()
    }

    private func list(of parts: [Part]) -> some View {
        // Side by side they needn't be more than a row each.
        let count = parts.count > 2 ? 3 : 6
        return List {
            Group {
                if parts.contains(.searches) {
                    RecentSearches(history: history, onSelect: onSelect)
                }
                if parts.contains(.lines) {
                    heading("Kept Lines", isFirst: parts.first == .lines, opens: .keptLines).browseRow()
                    KeptLinesShelf(lines: Array(KeptLines.shared.lines.prefix(8)))
                }
                if let leftPage, parts.contains(.artists), parts.contains(.albums) {
                    HStack(alignment: .top, spacing: 0) {
                        // As wide as the ones beside them, whose page is narrower, so that their rows are level.
                        shortcuts("Artists You Follow", artists.items.prefix(count).map { .artist($0) }, isFirst: parts.first == .artists)
                            .frame(width: max(width - leftPage - PlayerStyle.inset - inset, 0))
                            .frame(width: max(leftPage - inset, 0), alignment: .leading)
                        shortcuts("Your Albums", albums.items.prefix(count).map { .album($0.album.album) }, isFirst: parts.first == .artists)
                            .padding(.leading, PlayerStyle.inset)
                    }
                    .browseRow()
                } else {
                    if parts.contains(.artists) {
                        shortcuts("Artists You Follow", artists.items.prefix(count).map { .artist($0) }, isFirst: parts.first == .artists)
                            .browseRow()
                    }
                    if parts.contains(.albums) {
                        shortcuts("Your Albums", albums.items.prefix(count).map { .album($0.album.album) }, isFirst: parts.first == .albums)
                            .browseRow()
                    }
                }
            }
            .listSectionSeparator(.hidden)
        }
        .contentMargins(.bottom, PlayerStyle.inset + miniPlayerHeight, for: .scrollContent)
        .fadesAboveMiniPlayer()
        .clearList()
    }

    private func shortcuts(_ title: String, _ items: [SearchItem], isFirst: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            heading(title, isFirst: isFirst)
            SearchShortcuts(items: items)
        }
    }

    /// A row rather than a section header, as in the results.
    private func heading(_ title: String, isFirst: Bool, opens route: AppRoute? = nil) -> some View {
        HStack {
            Text(title)
                .font(PlayerStyle.title)
                .foregroundStyle(.ink)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            if let route {
                Button { navigation?.open(route) } label: { SeeAllLabel().contentShape(.rect) }
                    .buttonStyle(.pressable)
                    .accessibilityLabel("See All \(title)")
            }
        }
        .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
        .padding(.top, isFirst ? 0 : 6)
    }
}

/// What was searched for lately, newest first, to search for again. On one row with its name where that's
/// as wide as a page or more.
private struct RecentSearches: View {
    let history: SearchHistory
    let onSelect: (String) -> Void
    @Environment(\.browseInset) private var inset
    @Environment(\.isLargeLayout) private var isLarge
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if isLarge, !type.isAccessibilitySize {
                HStack(spacing: 14) {
                    title
                    searches
                    clear.padding(.trailing, inset)
                }
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        title
                        Spacer(minLength: 0)
                        clear.padding(.trailing, inset)
                    }
                    searches
                }
            }
        }
        // From edge to edge, unlike other rows.
        .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 8, trailing: 0))
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
    }

    private var title: some View {
        Text("Recent Searches")
            .font(PlayerStyle.title)
            .foregroundStyle(.ink)
            .fixedSize()
            .accessibilityAddTraits(.isHeader)
            .padding(.leading, inset)
    }

    private var clear: some View {
        Button { withAnimation(.easeOut(duration: 0.2)) { history.clear() } } label: {
            Text("Clear")
                .font(PlayerStyle.subtitle.weight(.semibold))
                .foregroundStyle(.white.opacity(0.8))
                .frame(minHeight: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.pressable)
        .frame(height: 30)
        .accessibilityLabel("Clear recent searches")
    }

    private var searches: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(history.queries, id: \.self) { query in
                    Button { onSelect(query) } label: {
                        HStack(spacing: 7) {
                            Image(systemName: "clock.arrow.circlepath")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.paleInk)
                            Text(query)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.ink)
                        }
                        .padding(.horizontal, 14)
                        .frame(minHeight: 38)
                        .background(.white.opacity(0.1), in: .capsule)
                        .contentShape(.capsule)
                    }
                    .buttonStyle(.pressable)
                    #if os(iOS)
                    .contentShape(.contextMenuPreview, .capsule)
                    #endif
                    .contextMenu {
                        Button("Remove", systemImage: "trash", role: .destructive) { remove(query) }
                    }
                    .accessibilityLabel(query)
                    .accessibilityHint("Searches again")
                    .accessibilityAction(named: "Remove") { remove(query) }
                    .transition(reduceMotion ? .opacity : .scale(scale: 0.8).combined(with: .opacity))
                }
            }
            .padding(.leading, isLarge ? 0 : inset)
            .padding(.trailing, inset)
        }
        .scrollIndicators(.hidden)
        // On under what an iPhone Duo has down the side.
        .scrollClipDisabled(!isLarge)
    }

    private func remove(_ query: String) {
        withAnimation(.easeOut(duration: 0.2)) { history.remove(query) }
    }
}

/// The newest kept lines side by side, each on the color of its page.
private struct KeptLinesShelf: View {
    let lines: [KeptLine]
    @Environment(\.browseInset) private var inset
    @Environment(\.verticalCreaseX) private var creaseX

    /// There's always a piece of the next one to be seen. On an open iPhone Duo there are two on the left
    /// page, with the crease after them.
    private var width: CGFloat { creaseX.map { ($0 - inset - 15) / 2 } ?? 292 }

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 10) {
                ForEach(lines) { KeptCard(line: $0, place: .search, size: .shelf(width: width)) }
            }
            .scrollTargetLayout()
        }
        .contentMargins(.horizontal, inset, for: .scrollContent)
        .scrollTargetBehavior(.viewAligned)
        .scrollIndicators(.hidden)
        // On under what an iPhone Duo has down the side.
        .scrollClipDisabled()
        // From edge to edge, unlike other rows.
        .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
    }
}

/// Artists or albums to go to without typing, three across.
private struct SearchShortcuts: View {
    let items: [SearchItem]
    @Environment(\.dynamicTypeSize) private var type
    @Environment(AppNavigation.self) private var navigation: AppNavigation?
    @Environment(CoverZoom.self) private var zoom: CoverZoom?

    var body: some View {
        let column = GridItem(.flexible(), spacing: PlayerStyle.artworkGap, alignment: .top)
        LazyVGrid(columns: Array(repeating: column, count: type.isAccessibilitySize ? 2 : 3), spacing: PlayerStyle.compactInset) {
            ForEach(items) { item in
                Button {
                    guard let route = item.route else { return }
                    zoom?.opensAtTop(route)
                    DispatchQueue.main.async { navigation?.open(route) }
                } label: {
                    label(item)
                }
                .buttonStyle(.pressable)
                .accessibilityLabel("\(item.title), \(item.subtitle)")
                .accessibilityHint("Opens")
            }
        }
        // Wider than a phone, the covers would take the whole screen for six of them.
        .frame(maxWidth: 520, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func label(_ item: SearchItem) -> some View {
        VStack(alignment: item.isRound ? .center : .leading, spacing: 8) {
            ArtworkView(url: item.artworkURL(fitting: 160), cornerRadius: item.isRound ? 200 : PlayerStyle.coverRadius) {
                LibraryArtwork(id: item.coverID, symbol: item.placeholderSymbol)
            }
            .aspectRatio(1, contentMode: .fit)
            .zoomsInto(item.route, showing: item)
            VStack(alignment: item.isRound ? .center : .leading, spacing: PlayerStyle.metadataGap) {
                Text(item.title)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.ink)
                    .lineLimit(type.isAccessibilitySize ? 3 : item.isRound ? 2 : 1)
                if case .album(let album) = item {
                    Text(album.artistNames)
                        .font(.footnote)
                        .foregroundStyle(.paleInk)
                        .lineLimit(1)
                }
            }
            .multilineTextAlignment(item.isRound ? .center : .leading)
            // Centered names of neighbors would nearly touch.
            .padding(.horizontal, item.isRound ? 4 : 0)
        }
        .contentShape(.rect)
    }
}

#Preview {
    NavigationStack {
        SearchView()
    }
    .environment(NowPlayingArtwork())
    .preferredColorScheme(.dark)
}
