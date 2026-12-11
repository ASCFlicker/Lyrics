import Foundation

/// One row of a playlist page. Entries keep their place even when Spotify has nothing to show
/// for them, so a row's index is its position in the playlist, which playing from a row,
/// removing and reordering all count by.
struct PlaylistEntry: Identifiable, Hashable {
    /// Local to this screen: a playlist can hold the same song twice.
    let id = UUID()
    var item: PlaylistItem
}

/// The data and actions behind `PlaylistView`: loading the playlist and its songs a page at a
/// time, playing, and (for playlists the user owns or collaborates on) editing.
@MainActor
final class PlaylistPageModel: ObservableObject {
    enum Songs: Equatable {
        /// The songs, in `entries`.
        case visible
        /// Spotify only shares the songs of playlists the user owns or collaborates on. Not an
        /// error: the page shows the details and an Open in Spotify button.
        case hiddenBySpotify
    }

    let id: String
    @Published private(set) var state = LoadState<Songs>.idle
    @Published private(set) var playlist: SimplifiedPlaylist?
    @Published private(set) var entries: [PlaylistEntry] = []
    /// Spotify's count of entries, which may be more than are loaded.
    @Published private(set) var total: Int?
    @Published private(set) var isLoadingMore = false
    /// The last edit that failed, for an alert.
    @Published var editError: String?
    @Published private(set) var userID: String?

    private let service: PlaylistService
    private let playService: PlayService
    /// `-DemoSong` launches show made-up playlists (`LibraryDemo.playlist(id:)`), whose edits
    /// aren't sent to Spotify (they last until the page reloads), so the page and its swipes
    /// can be tried without Spotify.
    private let isDemo: Bool
    private var api: SpotifyAPI { service.api }
    /// Bumped by `reload`, so a page still loading for the old list is dropped.
    private var generation = 0
    /// Edits run one at a time, in order, so each sends the snapshot the previous one returned.
    private var editQueue: Task<Void, Never>?
    /// Bumped when an edit fails, so the edits queued behind it, made against the list it had
    /// changed, are dropped.
    private var editGeneration = 0

    /// Starts loading more this many rows before the end.
    static let prefetchDistance = 5

    init(id: String, service: PlaylistService? = nil, playService: PlayService? = nil, isDemo: Bool? = nil) {
        self.id = id
        self.service = service ?? .shared
        self.playService = playService ?? .shared
        #if DEBUG
        self.isDemo = isDemo ?? DemoSong.isActive
        #else
        self.isDemo = isDemo ?? false
        #endif
    }

    // MARK: What the user may do

    /// Owned or collaborative: songs can be removed and reordered.
    var canEditSongs: Bool {
        state.value == .visible && (playlist?.isEditable(byUserID: userID) ?? false)
    }

    /// Owned: the name, description and visibility can change.
    var canEditDetails: Bool {
        playlist?.isOwned(byUserID: userID) ?? false
    }

    var hasMore: Bool {
        guard state.value == .visible else { return false }
        return entries.count < (total ?? entries.count)
    }

    /// The loaded songs' length, for the header.
    var loadedDurationMs: Int {
        entries.reduce(0) { $0 + $1.item.durationMs }
    }

    // MARK: Loading

    func loadIfNeeded() async {
        if case .idle = state { await reload() }
    }

    func reload() async {
        await reload(waitForEdits: true)
    }

    private func reload(waitForEdits: Bool) async {
        // Edits made while this waits still go out: the list loads after them.
        if waitForEdits {
            await editQueue?.value
        }
        generation += 1
        let generation = generation
        // A page still loading for the old list won't clear this itself, and would otherwise
        // stop the new list from ever loading more.
        isLoadingMore = false
        if playlist == nil { state = .loading }
        do {
            let (user, loaded) = try await fetchPlaylist()
            guard generation == self.generation else { return }
            guard let loaded else { throw SpotifyAPIError.badResponse }

            // Without access to the songs, Spotify leaves them out or sends only their count.
            var page = loaded.items.flatMap { $0.items.isEmpty && ($0.total ?? 0) > 0 ? nil : $0 }
            if page == nil, loaded.playlist.isEditable(byUserID: user) {
                // Some responses leave the songs out even for the user's own playlists.
                // Let cancellations and failures propagate rather than mistaking them for hidden songs.
                page = try await api.playlistItems(id: id, offset: 0)
                guard generation == self.generation else { return }
            }
            self.userID = user
            playlist = loaded.playlist
            if let page {
                entries = page.items.map { PlaylistEntry(item: $0) }
                total = page.total ?? loaded.playlist.itemCount
                state = .loaded(.visible)
            } else {
                entries = []
                total = loaded.playlist.itemCount
                state = .loaded(.hiddenBySpotify)
            }
        } catch {
            guard generation == self.generation else { return }
            if error.isCancellation {
                // The page went away. That isn't a failure: the next `loadIfNeeded` starts over.
                if state.isLoading { state = .idle }
                return
            }
            state = .failed(error.localizedDescription)
        }
    }

    /// The user's ID and the playlist with its first page, from Spotify or the demo.
    private func fetchPlaylist() async throws -> (user: String?, playlist: Playlist?) {
        #if DEBUG
        if isDemo { return (LibraryDemo.userID, LibraryDemo.playlist(id: id)) }
        #endif
        let user = await service.currentUserID()
        return (user, try await api.playlist(id: id))
    }

    /// Loads the next page once `index` is within a few rows of the end.
    func loadMore(after index: Int) async {
        guard index >= entries.count - Self.prefetchDistance else { return }
        await loadMore()
    }

    func loadMore() async {
        guard hasMore, !isLoadingMore else { return }
        let generation = generation
        isLoadingMore = true
        defer { if generation == self.generation { isLoadingMore = false } }
        do {
            // By what's loaded rather than Spotify's `next` link, which removals would throw off.
            guard let page = try await api.playlistItems(id: id, offset: entries.count),
                  generation == self.generation else { return }
            entries += page.items.map { PlaylistEntry(item: $0) }
            total = page.total ?? total
            if page.items.isEmpty { total = entries.count }
        } catch {
            // Leaves the list as it is; scrolling to the end tries again.
        }
    }

    // MARK: Playing

    func play() async {
        guard let playlist else { return }
        await playService.play(contextURI: playlist.uri)
    }

    func shuffle() async {
        guard let playlist else { return }
        await playService.shuffle(contextURI: playlist.uri)
    }

    /// Plays the playlist from the entry at `index`, by position, which also works for
    /// local files and repeated songs.
    func play(at index: Int) async {
        guard let playlist, entries.indices.contains(index), entries[index].item.item != nil else { return }
        await playService.play(contextURI: playlist.uri, offset: .position(index))
    }

    // MARK: Editing

    /// Renames the playlist, changes its description or makes it public or private.
    func updateDetails(name: String, description: String, isPublic: Bool) async -> Bool {
        guard let playlist else { return false }
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let description = description.trimmingCharacters(in: .whitespacesAndNewlines)
        var change = PlaylistDetailsChange()
        if !name.isEmpty, name != playlist.name { change.name = name }
        if description != (playlist.plainDescription ?? "") { change.description = description }
        // Collaborative playlists can't be public.
        if !playlist.collaborative, isPublic != (playlist.isPublic ?? false) { change.isPublic = isPublic }
        guard change != PlaylistDetailsChange() else { return true }
        do {
            // The demo's details change on the device only.
            if !isDemo {
                try await api.updatePlaylistDetails(id: id, change)
            }
            var updated = playlist
            if let name = change.name { updated.name = name }
            if let description = change.description { updated.description = description.isEmpty ? nil : description }
            if let isPublic = change.isPublic { updated.isPublic = isPublic }
            self.playlist = updated
            return true
        } catch {
            editError = error.localizedDescription
            return false
        }
    }

    /// Removes the entries at `offsets`. Spotify removes every copy of a song, so every row of
    /// it goes; removed songs and local files can't be removed and stay.
    func remove(at offsets: IndexSet) {
        let uris = Set(offsets.compactMap { entries.indices.contains($0) ? entries[$0].item.removableURI : nil })
        guard canEditSongs, !uris.isEmpty else { return }
        let before = (entries, total)
        entries.removeAll { $0.item.removableURI.map(uris.contains) ?? false }
        total = total.map { $0 - (before.0.count - entries.count) }
        let ordered = before.0.compactMap(\.item.removableURI).filter(uris.contains)
        let uniqueURIs = NSOrderedSet(array: ordered).array as! [String]
        enqueueEdit(restoring: before) { [api, id] snapshot in
            try await api.removeFromPlaylist(id: id, uris: uniqueURIs, snapshotID: snapshot)
        }
    }

    /// Moves entries the way `List.onMove` reports it: `destination` counts positions before
    /// the move, as Spotify's `insert_before` does. Spotify moves one contiguous range at a time.
    func move(from source: IndexSet, to destination: Int) {
        guard canEditSongs, let first = source.first, let last = source.last,
              last - first + 1 == source.count,
              destination < first || destination > last + 1,
              destination <= entries.count else { return }
        let before = (entries, total)
        entries.move(fromOffsets: source, toOffset: destination)
        enqueueEdit(restoring: before) { [api, id] snapshot in
            try await api.reorderPlaylist(id: id, rangeStart: first, rangeLength: source.count, insertBefore: destination, snapshotID: snapshot)
        }
    }

    /// Waits for every edit sent so far, for tests and for "Done".
    func finishEdits() async {
        await editQueue?.value
    }

    /// Runs `edit` after the edits before it, with the latest snapshot ID. On failure, puts
    /// the list back as it was before this edit and reloads, since Spotify may have applied
    /// part of it.
    private func enqueueEdit(
        restoring before: ([PlaylistEntry], Int?),
        _ edit: @escaping @Sendable (_ snapshotID: String?) async throws -> String?
    ) {
        // The demo's list has already changed, and there's no Spotify to tell.
        guard !isDemo else { return }
        let previous = editQueue
        let expectedEditGeneration = editGeneration
        editQueue = Task { [weak self] in
            await previous?.value
            guard let self, expectedEditGeneration == self.editGeneration else { return }
            do {
                let snapshot = try await edit(playlist?.snapshotID)
                if let snapshot { playlist?.snapshotID = snapshot }
            } catch {
                // Drop any later queued edits made against the pre-reload list.
                self.editGeneration += 1
                entries = before.0
                total = before.1
                editError = error.localizedDescription
                await reload(waitForEdits: false)
            }
        }
    }
}
