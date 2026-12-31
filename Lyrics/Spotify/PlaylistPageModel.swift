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
    /// A later page failed to load, so the list stops short of its end until it's tried again.
    @Published private(set) var loadingMoreFailed = false
    /// The last edit that failed, for an alert.
    @Published var editError: String?
    @Published private(set) var userID: String?
    /// The views showing this playlist now: the Library and Search can each have it open, and
    /// share this model (`PlaylistService.page(for:)`). While there are none (they're closed, or
    /// behind another page), a failed edit is told in the toast, since nobody would see an alert.
    private var viewers: Set<UUID>?
    private var isOnScreen: Bool { viewers?.isEmpty != true }

    private let service: PlaylistService
    /// Edits can outlive their window, but belong to the sign-in that opened it.
    private let signIn: Int?
    private var isCurrentSignIn: Bool { signIn != nil && service.currentSignIn == signIn }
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
    /// An edit of this list Spotify has accepted.
    private struct PastEdit {
        /// The songs' URIs before it.
        var list: [String?]
        let snapshot: String?
        /// What it removed.
        let removed: Set<String>
        let accepted: ContinuousClock.Instant
    }

    /// The edits accepted since the list was loaded, for as long as Spotify's answers may not
    /// include them.
    private var pastEdits: [PastEdit] = []
    /// The names, descriptions and visibilities changed here, with the playlist before each, for
    /// the same reason.
    private var pastDetails: [(before: SimplifiedPlaylist, change: PlaylistDetailsChange, accepted: ContinuousClock.Instant)] = []
    /// The rows are the ones Spotify sent with the playlist's snapshot ID. An edit's answer
    /// brings a newer ID that also covers what was changed elsewhere before it, which the rows
    /// don't show.
    private var rowsMatchSnapshot = false
    /// The snapshots before the app's own edits. An answer with one of them is out of date.
    private var pastSnapshots: [String: ContinuousClock.Instant] = [:]
    /// The load that follows a failed edit.
    private var recovery: Task<Void, Never>?
    /// Set when an edit failed with the page out of sight: it loads again if it's shown again.
    private var needsReload = false
    /// Changes made elsewhere are still to be looked for, once the page shows.
    private var needsLook = false
    /// The last `PlaylistService.changes` count this has loaded the playlist for.
    private var changesSeen = 0
    /// Bumped when an edit fails, so the edits queued behind it, made against the list it had
    /// changed, are dropped.
    private var editGeneration = 0

    /// Starts loading more this many rows before the end.
    static let prefetchDistance = 5
    /// Right after an edit, how many of the last songs are loaded again with the next page.
    static let pageOverlap = 10
    /// How often a page is asked for again because of edits before that counts as a failure.
    static let maxTriesForPage = 20
    /// How long Spotify's answers can take to include an edit.
    static let answerLag: Duration = .seconds(60)
    /// How long to wait before looking again for songs just added to the playlist.
    private let lookAgainAfter: [Duration]

    init(
        id: String,
        service: PlaylistService? = nil,
        playService: PlayService? = nil,
        isDemo: Bool? = nil,
        lookAgainAfter: [Duration] = [.seconds(3), .seconds(10), .seconds(30)]
    ) {
        self.id = id
        self.lookAgainAfter = lookAgainAfter
        let service = service ?? .shared
        self.service = service
        self.signIn = service.currentSignIn
        self.playService = playService ?? .shared
        #if DEBUG
        self.isDemo = isDemo ?? DemoSong.isActive
        #else
        self.isDemo = isDemo ?? false
        #endif
        userID = service.knownUserID
    }

    // MARK: What the user may do

    /// Owned or collaborative: songs can be removed and reordered.
    var canEditSongs: Bool {
        isCurrentSignIn && state.value == .visible && (playlist?.isEditable(byUserID: userID) ?? false)
    }

    /// Whether the page has a button for that. Until the songs are here it goes by `known`, the
    /// playlist as the Library lists it, so the button doesn't come in late and move the others.
    func offersEditing(of known: SimplifiedPlaylist) -> Bool {
        switch state {
        case .idle, .loading: isCurrentSignIn && known.itemCount != 0 && known.isEditable(byUserID: userID)
        case .loaded, .failed: canEditSongs && !entries.isEmpty
        }
    }

    /// Owned: the name, description and visibility can change.
    var canEditDetails: Bool {
        isCurrentSignIn && (playlist?.isOwned(byUserID: userID) ?? false)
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

    /// `isOpening` is for a page just opened, whose playlist may have been loaded for another
    /// one a while ago.
    func loadIfNeeded(isOpening: Bool = false) async {
        switch state {
        case .idle, .loading:
            // While it's loading too: whoever asked first may have left the page, and their load
            // ends with them.
            await reload()
        default:
            if needsReload {
                await load(tellsFailure: false)
            } else if needsLook || isOpening {
                await refreshIfChanged()
            }
        }
    }

    func appeared(_ viewer: UUID) {
        viewers = (viewers ?? []).union([viewer])
    }

    func disappeared(_ viewer: UUID) {
        viewers?.remove(viewer)
    }

    /// The app changed the playlist's songs from outside its page (`PlaylistService.changes`):
    /// it added some, which Spotify's answers may take a while to include.
    func reload(forChange count: Int) async {
        guard count > changesSeen else { return }
        changesSeen = count
        if !isDemo, let shown = playlist?.snapshotID, shown != service.addedSnapshots[id] {
            pastSnapshots[shown] = .now
            // Until an answer with the songs has shown.
            needsLook = true
        }
        await reload()
        for pause in lookAgainAfter {
            // An older answer can also be one this page has never seen.
            if let added = service.addedSnapshots[id], playlist?.snapshotID != added { needsLook = true }
            guard needsLook, isOnScreen, count == changesSeen else { return }
            do {
                try await Task.sleep(for: pause)
            } catch {
                return
            }
            guard needsLook, isOnScreen, count == changesSeen else { return }
            await refreshIfChanged()
        }
    }

    /// Loads the playlist again, replacing the list with its first page.
    func reload() async {
        await load()
    }

    /// Looks for changes made elsewhere while another app was in front, since tapping and
    /// dragging a row go by its place in the list. The list only changes if the playlist did,
    /// and then loads as many songs as it had, so it stays where it was scrolled to.
    func refreshIfChanged() async {
        guard state.value != nil else { return }
        // Until it has worked out.
        needsLook = true
        guard pendingEdits == 0 else { return }
        await load(keepsPlace: true, tellsFailure: false)
    }

    /// The app is in front again. A page behind another one only looks for changes when it shows.
    func cameBack(isVisible: Bool) async {
        if isVisible {
            await refreshIfChanged()
        } else {
            needsLook = true
        }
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
                guard isCurrentSignIn, load == loads else { return }
                let edits = editCount
                let (user, loaded) = try await fetchPlaylist()
                guard isCurrentSignIn, load == loads else { return }
                guard let loaded else { throw SpotifyAPIError.badResponse }
                if edits == editCount, state.value != nil, let snapshot = loaded.playlist.snapshotID {
                    // Spotify hasn't caught up with an edit made here: the list on screen is newer.
                    pastSnapshots = pastSnapshots.filter { Self.maySpotifyLag(since: $0.value) }
                    if pastSnapshots[snapshot] != nil { return }
                    // Knowing the account can restore edit rights even when the songs
                    // haven't changed. If that unlocks hidden rows, load them too.
                    if keepsPlace, rowsMatchSnapshot, snapshot == playlist?.snapshotID,
                       state.value != .hiddenBySpotify || !loaded.playlist.isEditable(byUserID: user) {
                        userID = user
                        playlist = withPastDetails(loaded.playlist)
                        needsLook = false
                        return
                    }
                }

                // Without access to the songs, Spotify leaves them out or sends only their count.
                var page = loaded.items.flatMap { $0.items.isEmpty && ($0.total ?? 0) > 0 ? nil : $0 }
                if page == nil, loaded.playlist.isEditable(byUserID: user) {
                    // Some responses leave the songs out even for the user's own playlists.
                    // Let cancellations and failures propagate rather than mistaking them for hidden songs.
                    page = try await api.playlistItems(id: id, offset: 0)
                    guard isCurrentSignIn, load == loads else { return }
                }
                while keepsPlace, let count = page?.items.count, count < min(entries.count, page?.total ?? 0) {
                    let next = try await api.playlistItems(id: id, offset: count)
                    guard isCurrentSignIn, load == loads else { return }
                    guard let next, !next.items.isEmpty else { break }
                    page?.items += next.items
                }
                // Spotify may have answered from before an edit made meanwhile, which would bring
                // a removed song back or undo a move: ask again once it has the edit.
                guard edits == editCount else { continue }

                let wasLoadingMore = isLoadingMore
                show(withPastDetails(loaded.playlist), songs: page, userID: user, keepsRows: keepsPlace)
                // Rows that stay won't ask again for the page this dropped.
                if keepsPlace, wasLoadingMore { await loadMore() }
                return
            }
        } catch {
            guard isCurrentSignIn, load == loads else { return }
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
        loadingMoreFailed = false
        needsReload = false
        needsLook = false
        pastEdits = []
        rowsMatchSnapshot = true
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

    /// `loaded`, with the details changed here where Spotify still answers with the old ones.
    private func withPastDetails(_ loaded: SimplifiedPlaylist) -> SimplifiedPlaylist {
        pastDetails.removeAll { !Self.maySpotifyLag(since: $0.accepted) }
        return pastDetails.reduce(loaded) { playlist, past in
            var change = past.change
            if playlist.name != past.before.name { change.name = nil }
            if playlist.description != past.before.description { change.description = nil }
            if playlist.isPublic != past.before.isPublic { change.isPublic = nil }
            return playlist.applying(change)
        }
    }

    /// Whether Spotify's answers may not include an edit it accepted then.
    private static func maySpotifyLag(since accepted: ContinuousClock.Instant) -> Bool {
        accepted.duration(to: .now) < answerLag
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
        // Only a page from this same sign-in can reuse the previous answer.
        var user = await service.currentUserID() ?? userID
        guard isCurrentSignIn else { throw CancellationError() }
        let playlist = try await api.playlist(id: id)
        guard isCurrentSignIn else { throw CancellationError() }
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
        loadingMoreFailed = false
        defer { if generation == self.generation { isLoadingMore = false } }
        do {
            // Further on than the end of the list, when Spotify still has more songs before there.
            var ahead: Int?
            for _ in 0..<Self.maxTriesForPage {
                // The list already leaves out songs Spotify hasn't removed yet, so its length is
                // only the next page's place once Spotify has every edit.
                await waitForEdits()
                guard isCurrentSignIn, generation == self.generation, hasMore, !Task.isCancelled else { return }
                let edits = editCount
                // Right after an edit, Spotify may still answer with the list before it. Then this
                // asks for the last songs that are loaded too, which say where the answer goes on.
                pastEdits.removeAll { !Self.maySpotifyLag(since: $0.accepted) }
                // By what's loaded rather than Spotify's `next` link, which removals would throw off.
                let offset = ahead ?? (pastEdits.isEmpty ? entries.count : max(0, entries.count - Self.pageOverlap))
                let response: Page<PlaylistItem>?
                do {
                    response = try await api.playlistItems(id: id, offset: offset)
                } catch where edits != editCount && !Task.isCancelled {
                    // Even a failed request was for the old positions. Retry after the edit.
                    ahead = nil
                    continue
                }
                guard isCurrentSignIn, generation == self.generation else { return }
                // An edit made meanwhile moved the songs along, so this page may repeat one or
                // miss one. The row that asked won't ask again, so do it here.
                guard edits == editCount else {
                    ahead = nil
                    continue
                }
                guard let page = response else { throw SpotifyAPIError.badResponse }
                // A short, empty response with a non-empty remainder cannot locate
                // the next row. Leave a retry instead of looping or truncating the list.
                if page.items.isEmpty, let total = page.total, offset < total { throw SpotifyAPIError.badResponse }
                // At the end of the only possible list, there's no overlap to compare.
                // Avoid reading every loaded row's URI again for each ordinary page.
                if pastEdits.isEmpty, offset == entries.count {
                    entries += page.items.map { PlaylistEntry(item: $0) }
                    total = page.items.isEmpty ? entries.count : page.total ?? total
                    return
                }
                let lists = pastEdits.map(\.list) + [entries.map { $0.item.item?.uri }]
                let answer = page.items.map { $0.item?.uri }
                let match = Self.listAnswered(by: answer, at: offset, among: lists)
                if match == nil, offset + answer.count < page.total ?? 0,
                   let list = lists.first(where: { $0.count > offset + answer.count && $0.dropFirst(offset).starts(with: answer) }) {
                    // So many songs were removed that these are all from before that.
                    ahead = max(offset + 1, list.count - Self.pageOverlap)
                    continue
                }
                if match == nil, ahead != nil {
                    // Spotify has caught up meanwhile.
                    ahead = nil
                    continue
                }
                guard let missed = match else {
                    // A collaborator shifted the rows. Appending by the old offset
                    // would skip or repeat songs. Rebuild the visible prefix first.
                    needsLook = true
                    await load(keepsPlace: true, tellsFailure: false)
                    if generation == self.generation { loadingMoreFailed = true }
                    return
                }
                var items = Array(page.items.dropFirst(lists[missed].count - offset))
                // The lists go on the same way, but for what the edits after each one removed.
                for index in 0..<missed { pastEdits[index].list += items.map { $0.item?.uri } }
                for index in missed..<pastEdits.count {
                    pastEdits[index].list += items.map { $0.item?.uri }
                    let removed = pastEdits[index].removed
                    items.removeAll { $0.removableURI.map(removed.contains) ?? false }
                }
                entries += items.map { PlaylistEntry(item: $0) }
                if missed == pastEdits.count {
                    total = items.isEmpty ? entries.count : page.total ?? total
                } else if let count = page.total, offset + page.items.count >= count {
                    // The count here still has the removed songs' other copies further down.
                    total = entries.count
                } else if items.isEmpty, !page.items.isEmpty {
                    // This page added only copies of a removed song. No new row will appear
                    // to ask for the next page, so continue from the old list's end.
                    ahead = max(offset + 1, offset + page.items.count - Self.pageOverlap)
                    continue
                }
                return
            }
            loadingMoreFailed = true
        } catch {
            // Leaves the list as it is; scrolling to the end or Try Again asks again.
            if generation == self.generation, !error.isCancellation { loadingMoreFailed = true }
        }
    }

    /// Which of `lists`, the loaded songs before each past edit and then as they are now,
    /// `answer` goes on from: the one with the songs it starts with, from `offset` on. `nil` when
    /// it's none of them, as when the playlist was changed elsewhere.
    ///
    /// The longest one, as a list also fits what Spotify had before its last songs were removed.
    /// Among equals it's the latest.
    static func listAnswered(by answer: [String?], at offset: Int, among lists: [[String?]]) -> Int? {
        lists.indices
            .filter { lists[$0].count >= offset && answer.starts(with: lists[$0].dropFirst(offset)) }
            .max { (lists[$0].count, $0) < (lists[$1].count, $1) }
    }

    // MARK: Playing

    // These two don't wait for the songs.
    func play() async { await playService.play(contextURI: "spotify:playlist:\(id)") }

    func shuffle() async { await playService.shuffle(contextURI: "spotify:playlist:\(id)") }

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
        guard canEditDetails, let playlist else { return false }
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
                    try await service.edit { try await api.updatePlaylistDetails(id: id, change) }
                } catch SpotifyAPIError.server(400, _) where change.description?.isEmpty == true {
                    // Spotify may refuse an empty description, and everything sent with it.
                    guard isCurrentSignIn else { return false }
                    keptDescription = true
                    change.description = nil
                    if change != PlaylistDetailsChange() {
                        try await service.edit { try await api.updatePlaylistDetails(id: id, change) }
                    }
                }
            }
            guard isCurrentSignIn else { return false }
            let savedAny = change != PlaylistDetailsChange()
            if savedAny {
                // A load on its way may bring the old details.
                editCount += 1
                // From the playlist as it is now: an edit may have changed its snapshot meanwhile.
                let before = self.playlist ?? playlist
                let updated = before.applying(change)
                pastDetails.append((before, change, .now))
                self.playlist = updated
                service.noteDetailsChange(of: updated)
            }
            if keptDescription {
                editError = Self.keptDescriptionMessage(savedOthers: savedAny)
            }
            return !keptDescription
        } catch where error.isCancellation {
            // The form was cancelled, but Spotify may have the change already: show what it has.
            guard isCurrentSignIn else { return false }
            recovery = Task {
                await load(tellsFailure: false)
                if isCurrentSignIn, let now = self.playlist,
                   now.name != playlist.name || now.description != playlist.description || now.isPublic != playlist.isPublic {
                    service.noteDetailsChange(of: now)
                }
            }
            return false
        } catch {
            guard isCurrentSignIn else { return false }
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
        enqueueEdit(restoring: before, removing: uris) { [api, id] snapshot in
            try await api.removeFromPlaylist(id: id, uris: uniqueURIs, snapshotID: snapshot)
        }
    }

    /// Moves entries the way `List.onMove` reports it: `destination` counts positions before
    /// the move, as Spotify's `insert_before` does. Spotify moves one contiguous range at a time.
    ///
    /// Spotify reads the positions from the playlist as it is now, whatever snapshot is sent with
    /// them. If it was changed elsewhere, a different song would move, so this first checks that
    /// the ones dragged are still there, once Spotify has the edits before this one. It compares
    /// the songs around them too: with one removed here and another added elsewhere, a repeated
    /// or a neighboring song could be in the right place by chance.
    func move(from source: IndexSet, to destination: Int, in displayed: [PlaylistEntry]? = nil) {
        guard canEditSongs, let first = source.first, let last = source.last,
              entries.indices.contains(first), entries.indices.contains(last), destination >= 0,
              last - first + 1 == source.count,
              destination < first || destination > last + 1,
              destination <= entries.count else { return }
        // A drag can end after a refresh or an edit in another window. Appending another
        // page is fine, but the positions in the list the user dragged must still match.
        if let displayed {
            guard last < displayed.count, destination <= displayed.count,
                  entries.starts(with: displayed, by: { $0.id == $1.id }) else { return }
        }
        let before = (entries, total)
        let list = entries.map { $0.item.item?.uri }
        let limit = min(list.count, SpotifyAPI.playlistPageLimit)
        let offset = max(0, min(first - (limit - min(source.count, limit)) / 2, list.count - limit))
        entries.move(fromOffsets: source, toOffset: destination)
        enqueueEdit(restoring: before) { [api, id] snapshot in
            // A move is positional at both ends. Check the insertion point even if
            // it is pages away, without downloading every song between the two.
            var starts = Array(stride(from: offset, through: last, by: limit))
            let end = (starts.last ?? offset) + limit
            if destination <= offset && offset > 0 || destination >= end && end < list.count {
                starts.insert(max(0, min(destination - limit / 2, list.count - limit)), at: 0)
            }
            var lagging: Set<String>?
            for start in starts {
                let count = min(limit, list.count - start)
                let there = try await api.playlistItems(id: id, offset: start, limit: count)?.items.map { $0.item?.uri }
                guard self.isCurrentSignIn, let there else { throw PlaylistChangedElsewhere() }
                if there.elementsEqual(list.dropFirst(start).prefix(count)) { continue }
                let versions = Set(self.pastEdits.compactMap { edit -> String? in
                    guard Self.maySpotifyLag(since: edit.accepted),
                          there.elementsEqual(edit.list.dropFirst(start).prefix(count)) else { return nil }
                    return edit.snapshot
                })
                guard !versions.isEmpty else { throw PlaylistChangedElsewhere() }
                lagging = lagging?.intersection(versions) ?? versions
            }
            // A collaborator can move a song back to precisely its old position.
            // Only accept the old order if Spotify still reports that old snapshot.
            if let lagging {
                guard let version = try await api.playlistSnapshot(id: id), lagging.contains(version),
                      self.isCurrentSignIn else { throw PlaylistChangedElsewhere() }
            }
            return try await api.reorderPlaylist(id: id, rangeStart: first, rangeLength: source.count, insertBefore: destination, snapshotID: snapshot)
        }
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
        removing removed: Set<String> = [],
        _ edit: @escaping @MainActor (_ snapshotID: String?) async throws -> String?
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
            guard expectedEditGeneration == editGeneration, isCurrentSignIn else { return }
            do {
                let snapshot = try await service.edit { try await edit(playlist?.snapshotID) }
                guard isCurrentSignIn else { return }
                pastEdits.removeAll { !Self.maySpotifyLag(since: $0.accepted) }
                pastEdits.append(PastEdit(list: before.0.map { $0.item.item?.uri }, snapshot: playlist?.snapshotID,
                                          removed: removed, accepted: .now))
                rowsMatchSnapshot = false
                if let snapshot, snapshot != playlist?.snapshotID {
                    if let past = playlist?.snapshotID { pastSnapshots[past] = .now }
                    playlist?.snapshotID = snapshot
                }
            } catch {
                guard isCurrentSignIn else { return }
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
