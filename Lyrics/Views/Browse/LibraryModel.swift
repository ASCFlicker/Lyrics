import Combine
import Foundation
import SwiftUI

/// The library's sections, picked with the chips at the top of the library.
enum LibraryFilter: String, CaseIterable, Identifiable {
    case playlists, albums, artists, podcasts

    var id: Self { self }

    var title: String {
        switch self {
        case .playlists: "Playlists"
        case .albums: "Albums"
        case .artists: "Artists"
        case .podcasts: "Podcasts"
        }
    }
}

enum LibrarySort: String, CaseIterable, Identifiable {
    /// Spotify's own order: newest first for saved albums and podcasts, your library's order for
    /// playlists, and Spotify's order for followed artists.
    case recents
    case alphabetical

    var id: Self { self }

    var title: String {
        switch self {
        case .recents: "Recents"
        case .alphabetical: "Alphabetical"
        }
    }
}

/// The data behind the library: one lazily paged list per section plus Liked Songs, the
/// "Recently played" shelf, and playing from them. Nothing loads until it's shown.
@MainActor
final class LibraryModel: ObservableObject {
    let playlists: LibraryPager<SimplifiedPlaylist>
    let albums: LibraryPager<SavedAlbum>
    let artists: LibraryPager<FullArtist>
    let shows: LibraryPager<SavedShow>
    let likedSongs: LibraryPager<SavedTrack>

    @Published private(set) var recentlyPlayed = LoadState<[PlayHistoryItem]>.idle
    /// A short message after a failed removal or refresh, shown as a toast.
    @Published private(set) var message: String?

    /// Liked Songs has no context URI Spotify will play, so it plays a list of URIs. Play and a
    /// tap on a song hand `PlayService` the loaded songs, which it cuts to a window of this many
    /// (starting 10 before the tapped song).
    nonisolated static let playWindow = PlayService.maxURIs
    /// Shuffle picks `playWindow` songs at random from up to this many of the newest.
    nonisolated static let shufflePool = 250
    /// Alphabetical order needs the whole list; it loads at most this many.
    nonisolated static let alphabeticalLimit = 1000
    /// Songs on the "Recently played" shelf.
    nonisolated static let recentlyPlayedCount = 12

    private let messageTimer = MessageTimer()
    private let api: SpotifyAPI
    private let playService: PlayService
    private let store: LibraryStore
    private let loadRecentlyPlayed: (SpotifyAPI) async throws -> [PlayHistoryItem]
    private var recentLoad = 0
    /// The load the shelf shows, so an answer that comes late can't replace a newer one.
    private var shownRecentLoad = 0
    private var cancellables = Set<AnyCancellable>()

    /// Tests pass their own; the app uses the shared ones.
    init(
        api: SpotifyAPI = .shared,
        playService: PlayService? = nil,
        store: LibraryStore? = nil,
        playlistService: PlaylistService? = nil,
        isDemo: Bool? = nil
    ) {
        let store = store ?? .shared
        self.api = api
        self.playService = playService ?? .shared
        self.store = store

        #if DEBUG
        let isDemo = isDemo ?? DemoSong.isActive
        #else
        let isDemo = isDemo ?? false
        #endif
        if isDemo {
            #if DEBUG
            playlists = LibraryPager(api: api, itemID: \.id) { _ in LibraryDemo.playlists }
            albums = LibraryPager(api: api, itemID: \.album.id) { _ in LibraryDemo.albums }
            artists = LibraryPager(api: api, itemID: \.id) { _ in LibraryDemo.artists }
            shows = LibraryPager(api: api, itemID: \.show.id) { _ in LibraryDemo.shows }
            likedSongs = LibraryPager(api: api, itemID: \.track.id) { _ in LibraryDemo.likedSongs }
            loadRecentlyPlayed = { _ in LibraryDemo.recentlyPlayed }
            follow(store, playlistService ?? .shared)
            return
            #endif
        }

        playlists = LibraryPager(api: api, itemID: \.id) { try await $0.myPlaylists() }
        albums = LibraryPager(api: api, itemID: \.album.id) { try await $0.savedAlbums() }
        artists = LibraryPager(api: api, itemID: \.id, firstPage: { try await $0.followedArtists() }, nextPage: { try await $0.nextFollowedArtists(after: $1) })
        shows = LibraryPager(api: api, itemID: \.show.id) { try await $0.savedShows() }
        // Songs that come back from Liked Songs are saved, so the like button needn't ask.
        likedSongs = LibraryPager(
            api: api,
            itemID: \.track.id,
            firstPage: { api in
                let asked = store.snapshot()
                let page = try await api.savedTracks()
                store.remember(page?.items.map(\.track.playURI) ?? [], saved: true, asOf: asked)
                return page
            },
            nextPage: { api, previous in
                let asked = store.snapshot()
                let page = try await api.nextPage(after: previous)
                store.remember(page?.items.map(\.track.playURI) ?? [], saved: true, asOf: asked)
                return page
            }
        )
        loadRecentlyPlayed = { try await $0.recentlyPlayed(limit: 50) }
        follow(store, playlistService ?? .shared)
    }

    /// Keeps the lists up with what the rest of the app saves, removes, creates and renames.
    private func follow(_ store: LibraryStore, _ playlistService: PlaylistService) {
        store.changes
            .sink { [weak self] in self?.apply($0) }
            .store(in: &cancellables)
        playlistService.updates
            .sink { [weak self] update in
                switch update {
                case .created(let playlist): self?.playlists.insert(playlist)
                case .changed(let playlist): self?.playlists.update(playlist)
                }
            }
            .store(in: &cancellables)
    }

    // MARK: Loading

    /// Loads `filter`'s list if it hasn't been (or is out of date), all of it for alphabetical
    /// order.
    func load(_ filter: LibraryFilter, sort: LibrarySort) async {
        switch filter {
        case .playlists: await load(playlists, sort: sort)
        case .albums: await load(albums, sort: sort)
        case .artists: await load(artists, sort: sort)
        case .podcasts: await load(shows, sort: sort)
        }
    }

    private func load<Item>(_ pager: LibraryPager<Item>, sort: LibrarySort) async {
        if sort == .alphabetical {
            await pager.loadAll(upTo: Self.alphabeticalLimit)
        } else {
            await pager.loadIfNeeded()
        }
    }

    /// Try Again, after a list or part of it failed to load.
    func retry(_ filter: LibraryFilter, sort: LibrarySort) async {
        async let recent: Void = loadRecentlyPlayedIfNeeded()
        switch filter {
        case .playlists: await retry(playlists, sort: sort)
        case .albums: await retry(albums, sort: sort)
        case .artists: await retry(artists, sort: sort)
        case .podcasts: await retry(shows, sort: sort)
        }
        await recent
    }

    private func retry<Item>(_ pager: LibraryPager<Item>, sort: LibrarySort) async {
        // Asked first, as loading refreshes a list that's out of date and forgets where it stopped.
        let stoppedShort = pager.loadingMoreFailed || pager.loadingMorePaused
        await load(pager, sort: sort)
        if sort == .recents, stoppedShort || pager.items.isEmpty { await pager.loadMore() }
    }

    func loadRecentlyPlayedIfNeeded() async {
        switch recentlyPlayed {
        case .idle, .failed: await reloadRecentlyPlayed()
        case .loading, .loaded: break
        }
    }

    /// A refresh that fails keeps the shelf as it was.
    func reloadRecentlyPlayed() async {
        recentLoad += 1
        let load = recentLoad
        do {
            let items = try await loadRecentlyPlayed(api)
            // Only a newer answer beats this one, not a newer load that failed.
            guard load > shownRecentLoad else { return }
            shownRecentLoad = load
            recentlyPlayed = .loaded(Self.recentSongs(from: items))
        } catch {
            // Interrupted (the Library closed): left as it was, so the next visit tries again.
            guard load == recentLoad, !error.isCancellation, recentlyPlayed.value == nil else { return }
            recentlyPlayed = .failed(error.localizedDescription)
        }
    }

    /// Pull to refresh, or the Mac's Refresh: the shelf and the section showing.
    func refresh(_ filter: LibraryFilter, sort: LibrarySort) async {
        async let recent: Void = reloadRecentlyPlayed()
        let failure = switch filter {
        case .playlists: await playlists.reload()
        case .albums: await albums.reload()
        case .artists: await artists.reload()
        case .podcasts: await shows.reload()
        }
        await recent
        if let failure {
            // The list says so itself when it has nothing to show.
            if hasLoaded(filter) { show(message: failure) }
        } else {
            await load(filter, sort: sort)
        }
    }

    func refreshLikedSongs() async {
        if let failure = await likedSongs.reload(), likedSongs.state.value != nil {
            show(message: failure)
        }
    }

    private func hasLoaded(_ filter: LibraryFilter) -> Bool {
        switch filter {
        case .playlists: playlists.state.value != nil
        case .albums: albums.state.value != nil
        case .artists: artists.state.value != nil
        case .podcasts: shows.state.value != nil
        }
    }

    /// Something was saved or removed: what was removed leaves its list at once, and the list
    /// something was added to asks for its newest items the next time it shows. The other lists
    /// aren't affected.
    func apply(_ change: LibraryChange) {
        let uris = Set(change.uris)
        func apply<Item>(to pager: LibraryPager<Item>, kind: String, uri: (Item) -> String) {
            let count = uris.count(where: { $0.hasPrefix("spotify:\(kind):") })
            guard count > 0 else { return }
            if change.saved {
                pager.markStale()
            } else {
                pager.remove(count) { uris.contains(uri($0)) }
            }
        }
        apply(to: playlists, kind: "playlist", uri: \.uri)
        apply(to: albums, kind: "album", uri: \.album.album.uri)
        apply(to: artists, kind: "artist", uri: \.uri)
        apply(to: shows, kind: "show", uri: \.show.uri)
        apply(to: likedSongs, kind: "track", uri: \.track.playURI)
    }

    // MARK: Playing

    /// Plays Liked Songs from the top, loading enough of it to fill `playWindow`.
    func playLikedSongs() async {
        let generation = store.generation, isWanted = playService.reserve()
        await likedSongs.loadAll(upTo: Self.playWindow)
        // Signed out meanwhile: these are the songs of the account before. Or something else was played.
        guard generation == store.generation, isWanted() else { return }
        await playService.play(trackURIs: likedSongURIs, startingAt: 0)
    }

    /// Plays Liked Songs from the song at `index`.
    func playLikedSong(at index: Int) async {
        await playService.play(trackURIs: likedSongURIs, startingAt: index)
    }

    /// Turns shuffle on and plays `playWindow` songs picked at random from the newest
    /// `shufflePool` liked songs.
    func shuffleLikedSongs() async {
        let generation = store.generation, isWanted = playService.reserve()
        await likedSongs.loadAll(upTo: Self.shufflePool)
        guard generation == store.generation, isWanted() else { return }
        let pool = Array(likedSongURIs.prefix(Self.shufflePool))
        await playService.shuffle(trackURIs: Array(pool.shuffled().prefix(Self.playWindow)))
    }

    func play(_ request: LibraryPlayRequest) async {
        await request.run(on: playService)
    }

    func playShow(_ show: Show) async {
        await playService.play(contextURI: show.uri)
    }

    /// Removes an album, podcast, followed artist or followed playlist from the library.
    func remove(uri: String) async {
        do {
            try await store.setSaved(false, uris: [uri])
        } catch where error.isCancellation {
            // Signed out meanwhile.
        } catch {
            show(message: error.localizedDescription)
        }
    }

    private var likedSongURIs: [String] {
        likedSongs.items.map(\.track.playURI)
    }

    private func show(message: String) {
        self.message = message
        messageTimer.shown(message) { [weak self] in self?.message = nil }
    }

    // MARK: Helpers

    /// `items` in `sort` order: as Spotify sent them, or by `name` the way Finder sorts.
    nonisolated static func sorted<Item>(_ items: [Item], by sort: LibrarySort, name: (Item) -> String) -> [Item] {
        switch sort {
        case .recents:
            return items
        case .alphabetical:
            return items
                .map { (name: name($0), item: $0) }
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
                .map(\.item)
        }
    }

    /// The newest play of each song, newest first, at most `recentlyPlayedCount`.
    nonisolated static func recentSongs(from items: [PlayHistoryItem]) -> [PlayHistoryItem] {
        var seen = Set<String>()
        let sorted = items.enumerated().sorted { a, b in
            switch (a.element.playedAt, b.element.playedAt) {
            case let (x?, y?) where x != y: return x > y
            default: return a.offset < b.offset
            }
        }
        return Array(sorted.map(\.element).filter { seen.insert($0.track.playURI).inserted }.prefix(recentlyPlayedCount))
    }
}

extension EnvironmentValues {
    /// The Library's lists, for the pages pushed onto it.
    @Entry var libraryModel: LibraryModel?
}
