import Foundation

/// One row of a playlist page. Entries keep their place even when Spotify has nothing to show
/// for them, so a row's index is its position in the playlist, which playing from a row,
/// removing and reordering all count by.
struct PlaylistEntry: Identifiable, Hashable {
    /// Local to this screen: a playlist can hold the same song twice.
    var id = UUID()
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
    /// Whether the page is showing. While it isn't (closed, or behind another page), a failed
    /// edit is told in the toast, since nobody would see the page's alert.
    var isOnScreen = true

    private let service: PlaylistService
    private let playService: PlayService
    /// `-DemoSong` launches show made-up playlists (`LibraryDemo.playlist(id:)`), whose edits
    /// aren't sent to Spotify (they last until the page reloads), so the page and its swipes
    /// can be tried without Spotify.
    private let isDemo: Bool
    private var api: SpotifyAPI { service.api }
    /// Counts the loads started, so only the latest one shows what it got.
    private var loads = 0
    /// Bumped when a load replaces the list, so a page still loading for the old list is dropped.
    private var generation = 0
    /// Edits run one at a time, in order, so each sends the snapshot the previous one returned.
    private var editQueue: Task<Void, Never>?
    /// Counts the edits made. An answer Spotify was asked for before an edit may not match the
    /// playlist after it, so it's asked for again when this has changed meanwhile.
    private var editCount = 0
    /// Edits of the list Spotify hasn't answered yet.
    private var pendingEdits = 0
    /// When Spotify last accepted an edit of this list. What it says about the playlist can lag
    /// behind that by up to a minute.
    private var lastEditAccepted: ContinuousClock.Instant?
    /// The snapshots before this page's own edits. An answer with one of them is out of date.
    private var pastSnapshots: Set<String> = []
    /// The load that follows a failed edit.
    private var recovery: Task<Void, Never>?
    /// Set when an edit failed with the page out of sight: it loads again if it's shown again.
    private var needsReload = false
    /// Bumped when an edit fails, so the edits queued behind it, made against the list it had
    /// changed, are dropped.
    private var editGeneration = 0

    /// Starts loading more this many rows before the end.
    static let prefetchDistance = 5
    /// How long Spotify's answers can take to include an edit.
    static let answerLag: Duration = .seconds(60)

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
        if case .idle = state {
            await reload()
        } else if needsReload {
            await load(tellsFailure: false)
        }
    }

    /// Loads the playlist again, replacing the list with its first page.
    func reload() async {
        await load()
    }

    /// Looks for changes made elsewhere while the app was in the background, since tapping and
    /// dragging a row go by its place in the list. The list only changes if the playlist did,
    /// and then loads as many songs as it had, so it stays where it was scrolled to.
    func refreshIfChanged() async {
        guard state.value != nil, pendingEdits == 0 else { return }
        await load(keepsPlace: true, tellsFailure: false)
    }

    /// With songs already on screen, a load that fails leaves them there and says so in the
    /// toast, unless `tellsFailure` is off (nobody asked for it, or an alert is already up).
    private func load(keepsPlace: Bool = false, tellsFailure: Bool = true) async {
        loads += 1
        let load = loads
        if playlist == nil { state = .loading }
        do {
            while true {
                // Edits made while this waits still go out: the list loads after them.
                await waitForEdits()
                guard load == loads else { return }
                let edits = editCount
                let (user, loaded) = try await fetchPlaylist()
                guard load == loads else { return }
                guard let loaded else { throw SpotifyAPIError.badResponse }
                if edits == editCount, state.value != nil, let snapshot = loaded.playlist.snapshotID {
                    // Spotify hasn't caught up with an edit made here: the list on screen is newer.
                    if pastSnapshots.contains(snapshot) { return }
                    if keepsPlace, snapshot == playlist?.snapshotID { return }
                }

                // Without access to the songs, Spotify leaves them out or sends only their count.
                var page = loaded.items.flatMap { $0.items.isEmpty && ($0.total ?? 0) > 0 ? nil : $0 }
                if page == nil, loaded.playlist.isEditable(byUserID: user) {
                    // Some responses leave the songs out even for the user's own playlists.
                    // Let cancellations and failures propagate rather than mistaking them for hidden songs.
                    page = try await api.playlistItems(id: id, offset: 0)
                    guard load == loads else { return }
                }
                while keepsPlace, let count = page?.items.count, count < min(entries.count, page?.total ?? 0) {
                    let next = try await api.playlistItems(id: id, offset: count)
                    guard load == loads else { return }
                    guard let next, !next.items.isEmpty else { break }
                    page?.items += next.items
                }
                // Spotify may have answered from before an edit made meanwhile, which would bring
                // a removed song back or undo a move: ask again once it has the edit.
                guard edits == editCount else { continue }

                let wasLoadingMore = isLoadingMore
                show(loaded.playlist, songs: page, userID: user, keepsRows: keepsPlace)
                // Rows that stay won't ask again for the page this dropped.
                if keepsPlace, wasLoadingMore { await loadMore() }
                return
            }
        } catch {
            guard load == loads else { return }
            if error.isCancellation {
                // The page went away. That isn't a failure: the next `loadIfNeeded` starts over.
                if state.isLoading { state = .idle }
                return
            }
            guard playlist != nil else {
                state = .failed(error.localizedDescription)
                return
            }
            if tellsFailure {
                playService.announce(error: "Couldn't refresh the playlist. \(error.localizedDescription)")
            }
        }
    }

    /// Replaces what's on screen. `songs` is `nil` when Spotify doesn't share them.
    private func show(_ playlist: SimplifiedPlaylist, songs: Page<PlaylistItem>?, userID: String?, keepsRows: Bool) {
        // A page still loading belongs to the list before. It won't clear `isLoadingMore` itself
        // then, which would stop the new list from ever loading more.
        generation += 1
        isLoadingMore = false
        needsReload = false
        lastEditAccepted = nil
        self.userID = userID
        self.playlist = playlist
        if let songs {
            entries = Self.entries(for: songs.items, keeping: keepsRows ? entries : [])
            total = songs.total ?? playlist.itemCount
            state = .loaded(.visible)
        } else {
            entries = []
            total = playlist.itemCount
            state = .loaded(.hiddenBySpotify)
        }
    }

    /// Rows for `items`. A song that was in `old` keeps its row, so the list stays where it's
    /// scrolled to when only some of it changed.
    static func entries(for items: [PlaylistItem], keeping old: [PlaylistEntry]) -> [PlaylistEntry] {
        // Last row first, so taking from the end gives a repeated song its rows in order.
        var rows = Dictionary(grouping: old.reversed()) { $0.item.item?.uri }
        return items.map { item in
            guard let row = rows[item.item?.uri]?.popLast() else { return PlaylistEntry(item: item) }
            return PlaylistEntry(id: row.id, item: item)
        }
    }

    /// The user's ID and the playlist with its first page, from Spotify or the demo.
    private func fetchPlaylist() async throws -> (user: String?, playlist: Playlist?) {
        #if DEBUG
        if isDemo { return (LibraryDemo.userID, LibraryDemo.playlist(id: id)) }
        #endif
        // If Spotify won't say who's signed in this time, it's still who it was before.
        var user = await service.currentUserID() ?? userID
        let playlist = try await api.playlist(id: id)
        if user == nil {
            // Spotify answers now, so ask once more: without the ID, the user's own playlist
            // couldn't be edited.
            user = await service.currentUserID()
        }
        return (user, playlist)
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
            while true {
                // The list already leaves out songs Spotify hasn't removed yet, so its length is
                // only the next page's place once Spotify has every edit.
                await waitForEdits()
                guard generation == self.generation, hasMore else { return }
                let edits = editCount
                // By what's loaded rather than Spotify's `next` link, which removals would throw off.
                guard let page = try await api.playlistItems(id: id, offset: entries.count),
                      generation == self.generation else { return }
                // An edit made meanwhile moved the songs along, so this page may repeat one or
                // miss one. The row that asked won't ask again, so do it here.
                guard edits == editCount else { continue }
                entries += page.items.map { PlaylistEntry(item: $0) }
                total = page.total ?? total
                if page.items.isEmpty { total = entries.count }
                return
            }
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

    /// Plays the playlist from the entry at `index`.
    func play(at index: Int) async {
        guard let playlist, entries.indices.contains(index), entries[index].item.item != nil else { return }
        let offset = Self.playOffset(at: index, in: entries, hasPendingEdits: pendingEdits > 0)
        await playService.play(contextURI: playlist.uri, offset: offset)
    }

    /// Where to start playing for the entry at `index`: by position, which also works for local
    /// files and repeated songs. Until Spotify has the latest edits its positions are still the
    /// old ones, so a song that's in the list once goes by its URI then.
    static func playOffset(at index: Int, in entries: [PlaylistEntry], hasPendingEdits: Bool) -> PlayOffset {
        guard hasPendingEdits, let uri = entries[index].item.removableURI,
              entries.count(where: { $0.item.item?.uri == uri }) == 1 else { return .position(index) }
        return .uri(uri)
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
            var keptDescription = false
            // The demo's details change on the device only.
            if !isDemo {
                do {
                    try await api.updatePlaylistDetails(id: id, change)
                } catch SpotifyAPIError.server(400, _) where change.description?.isEmpty == true {
                    // Spotify may refuse an empty description, and everything sent with it.
                    keptDescription = true
                    change.description = nil
                    if change != PlaylistDetailsChange() {
                        try await api.updatePlaylistDetails(id: id, change)
                    }
                }
            }
            let savedAny = change != PlaylistDetailsChange()
            if savedAny {
                // A load on its way may bring the old details.
                editCount += 1
                // From the playlist as it is now: an edit may have changed its snapshot meanwhile.
                var updated = self.playlist ?? playlist
                if let name = change.name { updated.name = name }
                if let description = change.description {
                    updated.description = description.isEmpty ? nil : SimplifiedPlaylist.html(fromPlainText: description)
                }
                if let isPublic = change.isPublic { updated.isPublic = isPublic }
                self.playlist = updated
                service.noteDetailsChange(of: updated)
            }
            if keptDescription {
                editError = Self.keptDescriptionMessage(savedOthers: savedAny)
            }
            return !keptDescription
        } catch where error.isCancellation {
            // The form was cancelled, but Spotify may have the change already: show what it has.
            recovery = Task { await load(tellsFailure: false) }
            return false
        } catch {
            editError = error.localizedDescription
            return false
        }
    }

    static func keptDescriptionMessage(savedOthers: Bool) -> String {
        "Spotify didn't accept an empty description, so the old one stays."
            + (savedOthers ? " Your other changes were saved." : "")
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
    ///
    /// Spotify reads the positions from the playlist as it is now, whatever snapshot is sent with
    /// them. If it was changed elsewhere, a different song would move, so this first checks that
    /// the ones dragged are still there, once Spotify has the edits before this one.
    func move(from source: IndexSet, to destination: Int) {
        guard canEditSongs, let first = source.first, let last = source.last,
              last - first + 1 == source.count,
              destination < first || destination > last + 1,
              destination <= entries.count else { return }
        let before = (entries, total)
        let checked = min(source.count, SpotifyAPI.playlistPageLimit)
        let dragged = entries[first..<(first + checked)].map { $0.item.item?.uri }
        entries.move(fromOffsets: source, toOffset: destination)
        enqueueEdit(restoring: before) { [api, id] snapshot in
            // Right after an edit made here, Spotify may still answer with the list before it,
            // and the songs were just seen to be in place.
            if await !self.justEdited {
                let there = try await api.playlistItems(id: id, offset: first, limit: checked)
                guard there?.items.map({ $0.item?.uri }) == dragged else { throw PlaylistChangedElsewhere() }
            }
            return try await api.reorderPlaylist(id: id, rangeStart: first, rangeLength: source.count, insertBefore: destination, snapshotID: snapshot)
        }
    }

    private var justEdited: Bool {
        lastEditAccepted.map { $0.duration(to: .now) < Self.answerLag } ?? false
    }

    /// Waits for every edit made so far, and for the load after one that failed, for tests.
    func finishEdits() async {
        await waitForEdits()
        await recovery?.value
    }

    /// Waits until Spotify has answered every edit, also the ones made while this waits. Never
    /// call it from an edit's own task, which would then wait for itself.
    private func waitForEdits() async {
        while pendingEdits > 0 {
            await editQueue?.value
        }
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
        editCount += 1
        pendingEdits += 1
        // Holds on to the model, so edits still waiting go out after the page has closed. It's
        // let go once the last one is done.
        editQueue = Task {
            await previous?.value
            defer { pendingEdits -= 1 }
            guard expectedEditGeneration == editGeneration else { return }
            do {
                let snapshot = try await edit(playlist?.snapshotID)
                lastEditAccepted = .now
                if let snapshot, snapshot != playlist?.snapshotID {
                    if let past = playlist?.snapshotID { pastSnapshots.insert(past) }
                    playlist?.snapshotID = snapshot
                }
            } catch {
                // Drop any later queued edits made against the pre-reload list.
                editGeneration += 1
                entries = before.0
                total = before.1
                reportFailedEdit(error)
            }
        }
    }

    /// Says what went wrong, in an alert on the page or in the toast when it isn't showing, and
    /// loads the list again now or when the page shows again.
    private func reportFailedEdit(_ error: Error) {
        guard isOnScreen else {
            needsReload = true
            playService.announce(error: "Couldn't change \(playlist?.name ?? "the playlist"). \(error.localizedDescription)")
            return
        }
        editError = error.localizedDescription
        // In a task of its own: a load waits for the edits, and this is called from one.
        recovery = Task { await load(tellsFailure: false) }
    }
}

/// The songs dragged aren't where the list shows them any more, so the move wasn't sent.
struct PlaylistChangedElsewhere: LocalizedError {
    var errorDescription: String? {
        "The playlist was changed somewhere else, so nothing was moved. Try again with the list as it is now."
    }
}
