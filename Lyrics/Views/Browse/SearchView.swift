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
            case .failed(let message):
                ErrorStateView(message: message) { model.retry() }
            case .loaded(let results):
                if results.isEmpty {
                    if model.isSearching {
                        LoadingStateView()
                    } else {
                        ContentUnavailableView.search(text: model.resultsQuery ?? model.trimmedQuery)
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

    /// The songs shown, whose place in Liked Songs is asked about (`checkLikes`).
    private var songURIs: [String] {
        SongQuickActions.urisToCheck(in: Array(results[.track].items.prefix(SearchType.track.overviewCount)))
    }

    var body: some View {
        List {
            ForEach(results.typesFound) { type in
                let page = results[type]
                Section {
                    ForEach(Array(page.items.prefix(type.overviewCount).enumerated()), id: \.offset) { _, item in
                        SearchResultRow(item: item, onUse: model.recordQuery)
                    }
                    if page.items.count > type.overviewCount || page.hasMore {
                        NavigationLink {
                            SearchCategoryView(
                                loader: SearchCategoryLoader(
                                    query: model.resultsQuery ?? model.trimmedQuery,
                                    type: type,
                                    firstPage: page,
                                    api: model.api
                                ),
                                onUse: model.recordQuery
                            )
                        } label: {
                            Text("See All \(type.title)")
                        }
                        .accessibilityHint("Shows more \(type.title.lowercased())")
                    }
                } header: {
                    Text(type.title)
                        .font(.title3.bold())
                        .foregroundStyle(.primary)
                        .textCase(nil)
                        .accessibilityAddTraits(.isHeader)
                }
            }
        }
        .listStyle(.plain)
        .scrollDismissesKeyboard(.immediately)
        .task(id: songURIs) { await checkLikes(songURIs) }
        .overlay(alignment: .top) {
            if model.isSearching {
                ProgressView()
                    .padding(8)
                    .accessibilityLabel("Searching")
            }
        }
    }
}

/// Every result of one type, loaded 10 at a time as you scroll.
struct SearchCategoryView: View {
    @State var loader: SearchCategoryLoader
    var onUse: () -> Void = {}

    var body: some View {
        Group {
            switch loader.state {
            case .idle, .loading:
                LoadingStateView()
            case .failed(let message):
                ErrorStateView(message: message) { Task { await loader.reload() } }
            case .loaded:
                if loader.items.isEmpty {
                    ContentUnavailableView.search(text: loader.query)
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
                SearchResultRow(item: item, onUse: onUse)
                    .task { await loader.loadMore(after: index) }
            }
            if loader.isLoadingMore {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .listRowSeparator(.hidden)
                    .accessibilityLabel("Loading more")
            }
        }
        .listStyle(.plain)
    }
}

/// One result. Songs, podcasts and episodes play when tapped; artists, albums and playlists
/// open their page. `onUse` runs on either, so the search is remembered.
///
/// Songs also swipe: from the left to add them to the queue, from the right to add them to
/// Liked Songs. Both are in the context menu too, for the Mac.
struct SearchResultRow: View {
    let item: SearchItem
    var onUse: () -> Void = {}

    @Environment(AppNavigation.self) private var navigation: AppNavigation?
    @ObservedObject private var library = LibraryStore.shared
    /// Bumped when a swipe action works or fails, for the haptic.
    @State private var successes = 0
    @State private var failures = 0

    var body: some View {
        switch item {
        case .track(let track):
            TrackRow(
                track: track,
                onPlay: {
                    onUse()
                    play()
                },
                onQueue: { queue(track) },
                onLike: SongQuickActions.canLike(track) ? { like(track) } : nil
            )
            .swipeActions(edge: .leading) {
                Button { queue(track) } label: {
                    Label("Queue", systemImage: "text.line.last.and.arrowtriangle.forward")
                }
                .tint(.indigo)
            }
            .swipeActions(edge: .trailing) {
                if SongQuickActions.canLike(track) {
                    let isLiked = library.savedState(for: track.playURI) == true
                    Button { like(track) } label: {
                        Label(isLiked ? "Liked" : "Like", systemImage: isLiked ? "heart.fill" : "heart")
                    }
                    .tint(.pink)
                }
            }
            .sensoryFeedback(.success, trigger: successes)
            .sensoryFeedback(.error, trigger: failures)
        default:
            Button(action: activate) {
                SearchResultLabel(item: item, isPlayable: item.route == nil)
            }
            .buttonStyle(.plain)
            .contextMenu {
                Button("Play", systemImage: "play.fill") {
                    onUse()
                    play()
                }
                // Spotify's queue takes songs and episodes, not whole albums or playlists.
                if case .episode = item {
                    Button("Add to Queue", systemImage: "text.line.last.and.arrowtriangle.forward") {
                        Task { await PlayService.shared.addToQueue(uri: item.uri) }
                    }
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(item.title), \(item.subtitle)")
            .accessibilityAddTraits(.isButton)
            .accessibilityHint(item.route == nil ? "Plays" : "Opens")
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

    private func queue(_ track: Track) {
        onUse()
        Task {
            let queued = await SongQuickActions().queue(track)
            if queued { successes += 1 } else { failures += 1 }
        }
    }

    private func like(_ track: Track) {
        onUse()
        Task {
            switch await SongQuickActions().like(track) {
            case .added, .alreadyLiked: successes += 1
            case .failed: failures += 1
            }
        }
    }
}

/// Asks Spotify which of Search's songs are in Liked Songs (40 per request, skipping the ones
/// already known), so their swipe buttons say Like or Liked. A failure just leaves them unknown.
@MainActor
private func checkLikes(_ uris: [String]) async {
    guard !uris.isEmpty else { return }
    try? await LibraryStore.shared.refresh(uris)
}

/// Artwork, title and subtitle, with a chevron for pages and a play symbol for things that play.
private struct SearchResultLabel: View {
    let item: SearchItem
    let isPlayable: Bool

    var body: some View {
        HStack(spacing: 12) {
            ArtworkView(
                url: item.artworkURL(fitting: 44),
                cornerRadius: item.isRound ? 22 : 4,
                placeholderSymbol: item.placeholderSymbol
            )
            .frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .font(.body)
                    .lineLimit(1)
                Text(item.subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Image(systemName: isPlayable ? "play.circle" : "chevron.forward")
                .font(isPlayable ? .title3 : .footnote.weight(.semibold))
                .foregroundStyle(.secondary)
        }
        .contentShape(.rect)
    }
}

/// Recent searches, newest first, with Clear; or a prompt when there are none.
private struct SearchHistoryList: View {
    let history: SearchHistory
    let onSelect: (String) -> Void

    var body: some View {
        if history.queries.isEmpty {
            EmptyStateView(
                title: "Search Spotify",
                systemImage: "magnifyingglass",
                message: "Find songs, artists, albums, playlists and podcasts."
            )
        } else {
            List {
                Section {
                    ForEach(history.queries, id: \.self) { query in
                        Button {
                            onSelect(query)
                        } label: {
                            Label(query, systemImage: "clock.arrow.circlepath")
                                .foregroundStyle(.primary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("Searches again")
                        .swipeActions {
                            Button("Remove", role: .destructive) { history.remove(query) }
                        }
                        .contextMenu {
                            Button("Remove", systemImage: "trash", role: .destructive) { history.remove(query) }
                        }
                    }
                } header: {
                    HStack {
                        Text("Recent Searches")
                            .font(.title3.bold())
                            .foregroundStyle(.primary)
                            .textCase(nil)
                            .accessibilityAddTraits(.isHeader)
                        Spacer()
                        Button("Clear") { history.clear() }
                            .font(.subheadline)
                            .textCase(nil)
                            .accessibilityLabel("Clear recent searches")
                    }
                }
            }
            .listStyle(.plain)
        }
    }
}

#Preview {
    NavigationStack {
        SearchView()
    }
}
