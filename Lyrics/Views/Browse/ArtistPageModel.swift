import Combine
import Foundation

/// What the artist page shows: the artist, a shelf per discography section (albums, singles
/// and EPs, compilations, appears on), a "Latest release" card, and whether the user follows
/// the artist. Spotify has no top-tracks list for apps in Development Mode, so the page's songs
/// are the ones its search puts first.
@MainActor
final class ArtistPageModel: ObservableObject {
    let id: String

    @Published private(set) var state = LoadState<Void>.idle
    @Published private(set) var artist: FullArtist?
    /// Up to ten of their songs, best match first; empty when there are none to show.
    @Published private(set) var songs: [Track] = []
    @Published private(set) var shelves: [ArtistAlbumGroup: Shelf] = [:]
    /// The sections are still loading.
    @Published private(set) var isLoadingShelves = false
    /// A section didn't load, so a page without any may not be all there is.
    @Published private(set) var releasesFailed = false
    /// `nil` until known, or when Spotify wouldn't say (the button is hidden then). Follows
    /// `LibraryStore`, so unfollowing in the Library shows here too.
    @Published private(set) var isFollowing: Bool?
    @Published private(set) var isUpdatingFollow = false
    @Published private(set) var followError: String?

    struct Shelf: Equatable {
        var albums: [SimplifiedAlbum] = []
        var lastPage: Page<SimplifiedAlbum>?
        /// A shelf can be replaced during a refresh even after its last tile asked for more.
        var pageRequest: UUID?
        var isLoadingMore: Bool { pageRequest != nil }
        /// The next page failed to load, so the row stops short of its end until it's tried again.
        var loadingMoreFailed = false
        var hasMore: Bool { lastPage?.hasMore ?? false }

        static func == (lhs: Shelf, rhs: Shelf) -> Bool {
            lhs.albums == rhs.albums && lhs.hasMore == rhs.hasMore && lhs.isLoadingMore == rhs.isLoadingMore
                && lhs.loadingMoreFailed == rhs.loadingMoreFailed
        }
    }

    private let api: SpotifyAPI
    private let playService: PlayService
    private let store: LibraryStore
    private let storeGeneration: Int
    private let isDemo: Bool
    private var followUpdates: AnyCancellable?
    /// Bumped by `load`, so an earlier load still filling in the page stops.
    private var generation = 0
    /// Not every section has loaded, so the next visit loads the page again: a load ends with
    /// the visit that asked for it. Set for as long as one runs, since someone who's quickly
    /// back may be there before the old load has found out that it's over.
    private var isIncomplete = false
    /// The rows a refresh cut off, or that had failed, partway along. Their last tile is on
    /// screen already, so the load asks for their next page itself once it's done.
    private var stoppedShort: Set<ArtistAlbumGroup> = []

    init(
        id: String,
        api: SpotifyAPI = .shared,
        playService: PlayService? = nil,
        store: LibraryStore? = nil,
        isDemo: Bool? = nil
    ) {
        #if DEBUG
        let isDemo = isDemo ?? DemoSong.isActive
        #else
        let isDemo = isDemo ?? false
        #endif
        self.id = id
        self.api = api
        self.playService = playService ?? .shared
        let store = store ?? (api === SpotifyAPI.shared ? .shared : LibraryStore(api: api, isDemo: isDemo))
        self.store = store
        self.storeGeneration = store.generation
        self.isDemo = isDemo
        let uri = "spotify:artist:\(id)"
        followUpdates = self.store.$savedStates
            .map { $0[uri] }
            .removeDuplicates()
            .sink { [weak self] in self?.followStateChanged(to: $0) }
    }

    /// The store lets go of old answers, and of a change Spotify refused when it didn't know the
    /// state before. The page keeps showing the last one while it asks again.
    private func followStateChanged(to following: Bool?) {
        // Clearing the account is different from evicting one old cache entry. This page
        // belongs to the previous sign-in and mustn't ask on the new account's behalf.
        guard storeGeneration == store.generation else {
            isFollowing = nil
            return
        }
        if let following {
            isFollowing = following
        } else if isFollowing != nil {
            Task { [weak self] in
                guard let self, self.storeGeneration == self.store.generation else { return }
                try? await self.store.refresh([self.followURI])
            }
        }
    }

    private var followURI: String { "spotify:artist:\(id)" }

    func loadIfNeeded() async {
        if case .idle = state {
            await load()
        } else if isIncomplete {
            await load()
        }
    }

    /// Loads the artist and whether the user follows them together, then a few songs and the
    /// first page of each section, one after another in page order so the shelves fill in from the top and
    /// the page never fires a burst of requests. Only the artist itself has to load; a section
    /// or the follow check that fails is left out.
    func load() async {
        generation += 1
        let generation = generation
        followError = nil
        stoppedShort.formUnion(shelves.filter { $0.value.isLoadingMore || $0.value.loadingMoreFailed }.keys)
        defer {
            if generation == self.generation, !Task.isCancelled {
                for group in stoppedShort { Task { await loadMore(group) } }
                stoppedShort = []
            }
        }
        // A row's next page still loading for the old load stops without clearing its flag, and
        // this load replaces only the rows whose first page comes back, so clear them here.
        if shelves.values.contains(where: \.isLoadingMore) {
            shelves = shelves.mapValues { shelf in
                var shelf = shelf
                shelf.pageRequest = nil
                return shelf
            }
        }
        let wasIncomplete = isIncomplete
        isIncomplete = true
        if artist == nil { state = .loading }
        #if DEBUG
        if isDemo {
            isIncomplete = false
            return await loadDemo()
        }
        #endif
        async let following: Void = checkFollowing()
        do {
            let loaded = try await api.artist(id: id)
            guard generation == self.generation else { return }
            artist = loaded
            // Along with the state, or the page says there are none while the follow check runs.
            isLoadingShelves = true
            state = .loaded(())
        } catch {
            guard generation == self.generation else { return }
            // The load this one took over from may have been at the sections.
            isLoadingShelves = false
            if !error.isCancellation {
                releasesFailed = releasesFailed || (wasIncomplete && artist != nil)
            }
            if artist != nil {
                // A refresh that didn't work out. What's shown stays, and is as complete as it was.
                isIncomplete = wasIncomplete
            } else if error.isCancellation {
                // The page went away before the artist came. That isn't a failure: the next
                // `loadIfNeeded` starts over.
                state = .idle
            } else {
                state = .failed(error.localizedDescription)
                isIncomplete = false
            }
            return
        }

        releasesFailed = false
        defer { if generation == self.generation { isLoadingShelves = false } }
        do {
            try await following
            guard generation == self.generation else { return }
            if let artist, let found = try await someSongs(by: artist) {
                guard generation == self.generation else { return }
                songs = found
            }
            for group in ArtistAlbumGroup.allCases {
                try Task.checkCancellation()
                let shelf = try await firstShelf(group)
                guard generation == self.generation else { return }
                if let shelf {
                    // Its last tile may have asked for more, or shown it, while this was loading.
                    if let old = shelves[group], old.isLoadingMore || old.loadingMoreFailed || old.albums.count > shelf.albums.count {
                        stoppedShort.insert(group)
                    }
                    shelves[group] = shelf
                } else {
                    releasesFailed = true
                }
            }
            isIncomplete = false
        } catch {
            // Only an interruption gets here: what loaded stays, and the next visit fills in
            // the rest, as the page is still incomplete.
        }
    }

    /// The songs Spotify's search answers the artist's name with; `nil` when it fails, which leaves
    /// the page as it was. Throws only when interrupted, as `firstShelf`.
    private func someSongs(by artist: FullArtist) async throws -> [Track]? {
        do {
            let name = artist.name.replacing("\"", with: "")
            return Self.songs(in: try await api.search("artist:\"\(name)\"", types: [.track]), by: artist.id)
        } catch {
            if error.isCancellation { throw error }
            return nil
        }
    }

    /// At most ten, without other artists of the same name, or a song's other versions of it.
    static func songs(in results: SearchResults, by artistID: String) -> [Track] {
        var names = Set<String>()
        let songs = results[.track].items.compactMap { item -> Track? in
            guard case .track(let track) = item, track.artists.contains(where: { $0.id == artistID }),
                  names.insert(track.name.lowercased()).inserted else { return nil }
            return track
        }
        return Array(songs.prefix(10))
    }

    /// The first page of a section; `nil` when it fails, which leaves the section out. Throws
    /// only when interrupted, so the section isn't mistaken for an empty one.
    private func firstShelf(_ group: ArtistAlbumGroup) async throws -> Shelf? {
        do {
            let page = try await api.artistAlbums(id: id, group: group)
            var known = Set<String>()
            return Shelf(albums: page.items.filter { known.insert($0.id).inserted }, lastPage: page)
        } catch {
            if error.isCancellation { throw error }
            return nil
        }
    }

    /// Asks even when the store knows, as it may have changed in Spotify. The store passes the
    /// answer on, unless the user followed or unfollowed meanwhile. Without one the button stays
    /// as it was, or hidden. Throws only when interrupted.
    private func checkFollowing() async throws {
        guard storeGeneration == store.generation else { return }
        do {
            try await store.refresh([followURI], force: true)
        } catch {
            if error.isCancellation { throw error }
        }
    }

    #if DEBUG
    /// The page for `-DemoSong` launches, made up in `LibraryDemo`.
    private func loadDemo() async {
        guard let demo = LibraryDemo.artist(id: id) else {
            state = .failed("Not in the demo")
            return
        }
        try? await store.refresh([followURI])
        artist = demo
        songs = Self.songs(in: LibraryDemo.search(demo.name), by: id)
        shelves = LibraryDemo.artistAlbums(id: id).mapValues { Shelf(albums: $0) }
        state = .loaded(())
    }
    #endif

    /// Loads the next page of a section, from its last album's `onAppear`.
    func loadMore(_ group: ArtistAlbumGroup) async {
        guard var shelf = shelves[group], shelf.hasMore, !shelf.isLoadingMore else { return }
        let request = UUID()
        shelf.pageRequest = request
        shelf.loadingMoreFailed = false
        shelves[group] = shelf
        let count = shelf.albums.count
        var known = Set(shelf.albums.map(\.id))
        do {
            // A page of repeats adds no tile whose appearance could request the next page.
            for _ in 0..<LibraryPager<SimplifiedAlbum>.maxPagesWithoutNew {
                guard let page = shelf.lastPage, page.hasMore else { break }
                guard let next = try await api.nextPage(after: page) else { throw SpotifyAPIError.badResponse }
                guard shelves[group]?.pageRequest == request else { return }
                shelf.lastPage = next
                let fresh = next.items.filter { known.insert($0.id).inserted }
                shelf.albums += fresh
                if !fresh.isEmpty { break }
            }
            shelf.loadingMoreFailed = shelf.hasMore && shelf.albums.count == count
        } catch {
            shelf.loadingMoreFailed = !error.isCancellation
        }
        guard shelves[group]?.pageRequest == request else { return }
        shelf.pageRequest = nil
        shelves[group] = shelf
    }

    // MARK: Display

    /// The sections that have albums, in page order.
    var visibleGroups: [ArtistAlbumGroup] {
        ArtistAlbumGroup.allCases.filter { !(shelves[$0]?.albums.isEmpty ?? true) }
    }

    func albums(in group: ArtistAlbumGroup) -> [SimplifiedAlbum] {
        shelves[group]?.albums ?? []
    }

    /// The artist's newest album or single. Each section is newest first, so only the first of each counts.
    var latestRelease: SimplifiedAlbum? {
        [ArtistAlbumGroup.album, .single]
            .compactMap { shelves[$0]?.albums.first }
            .max { ($0.releaseDate ?? "") < ($1.releaseDate ?? "") }
    }

    /// "Indie Pop, Dream Pop", from the first few genres.
    static func genresText(of artist: FullArtist) -> String? {
        guard !artist.genres.isEmpty else { return nil }
        return artist.genres.prefix(3).map(\.localizedCapitalized).joined(separator: ", ")
    }

    // MARK: Actions

    /// In its album, so that Next carries on through that, as from Search.
    func play(_ song: Track) async { await SearchItem.track(song).play(with: playService) }

    // These two don't wait for the releases.
    func play() async { await playService.play(contextURI: "spotify:artist:\(id)") }

    func shuffle() async { await playService.shuffle(contextURI: "spotify:artist:\(id)") }

    /// Follows or unfollows. The store shows the new state straight away and puts it back if
    /// Spotify refuses.
    func toggleFollow() async {
        guard storeGeneration == store.generation, let artist, let current = isFollowing, !isUpdatingFollow else { return }
        isUpdatingFollow = true
        defer { isUpdatingFollow = false }
        followError = nil
        do {
            try await store.setSaved(!current, uris: [followURI])
        } catch where error.isCancellation {
            // Signed out meanwhile.
        } catch {
            guard storeGeneration == store.generation else { return }
            // Back to what it was, even if the store had let go of the answer.
            isFollowing = store.savedState(for: followURI) ?? current
            followError = current ? "Couldn't unfollow \(artist.name)" : "Couldn't follow \(artist.name)"
        }
    }
}
