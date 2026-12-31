import Foundation

/// The two quick actions on a song in Search, a playlist or Liked Songs: swipe from the left to
/// add it to the queue, from the right to add it to Liked Songs (also in the row's context menu,
/// for the Mac). `SwipeableTrackRow` puts them on a row.
///
/// Both report through `PlayService`'s message, the toast along the top of the screen: "Added to
/// queue" and "Added to Liked Songs", or what went wrong. Saving goes through `LibraryStore`, so
/// Now Playing's heart and the Library's Liked Songs see the change.
@MainActor
struct SongQuickActions {
    var playService: PlayService = .shared
    var library: LibraryStore = .shared

    /// How a like went, for the row's haptic.
    enum LikeOutcome: Equatable {
        case added
        /// It was already in Liked Songs as far as the app knew, or a like for it was already on
        /// its way.
        case alreadyLiked
        case failed
    }

    nonisolated static let addedToLikedSongs = "Added to Liked Songs"
    nonisolated static let alreadyInLikedSongs = "Already in Liked Songs"

    /// Queues `track`: into the app's Up Next list while a song plays, where it can still be
    /// moved, otherwise straight to Spotify (`PlayService.addToQueue(_:)`). Returns whether it
    /// worked.
    @discardableResult
    func queue(_ track: Track) async -> Bool {
        await playService.addToQueue(track)
    }

    /// Adds a song or episode to the end of Spotify's queue by its URI, for entries the Up Next
    /// list can't hold (podcast episodes). Returns whether it worked.
    @discardableResult
    func queue(uri: String) async -> Bool {
        await playService.addToQueue(uri: uri)
    }

    /// Adds `track` to Liked Songs. The save is sent even when the app thinks the song is
    /// liked already (saving is harmless then), because that answer may be stale: it could have
    /// been removed in Spotify since. Only a like still on its way is not sent twice.
    ///
    /// When the app doesn't know yet (Search asks about its songs as they show, so this is
    /// rare), it asks Spotify first, or waits for the question already on its way, so the
    /// message can say "Already in Liked Songs" rather than "Added". If that check fails, the
    /// save goes ahead anyway.
    @discardableResult
    func like(_ track: Track) async -> LikeOutcome {
        let uri = track.playURI
        guard Self.canLike(track) else {
            playService.announce(error: "Local files can't be added to Liked Songs")
            return .failed
        }
        let generation = library.generation
        if library.savedState(for: uri) == nil, !library.isChanging(uri) {
            _ = try? await library.isSaved(uri)
            guard generation == library.generation else { return .failed }
        }
        // Read after the check: another swipe may have sent its like while this one waited.
        let wasLiked = library.savedState(for: uri) == true
        if wasLiked, library.isChanging(uri) {
            playService.announce(confirmation: Self.alreadyInLikedSongs)
            return .alreadyLiked
        }
        do {
            try await library.setSaved(true, uris: [uri])
            guard generation == library.generation else { return .failed }
            playService.announce(confirmation: wasLiked ? Self.alreadyInLikedSongs : Self.addedToLikedSongs)
            return wasLiked ? .alreadyLiked : .added
        } catch where error.isCancellation || generation != library.generation {
            return .failed
        } catch {
            playService.announce(error: Self.likeFailureMessage(error))
            return .failed
        }
    }

    /// Songs can be liked; local files can't.
    static func canLike(_ track: Track) -> Bool {
        LikedTracks.canSave(track.playURI)
    }

    /// The songs among `items` whose place in Liked Songs Search asks about as they show, so
    /// the swipe's button says Like or Liked and a like can say whether it was there already.
    static func urisToCheck(in items: [SearchItem]) -> [String] {
        items.compactMap { item in
            guard case .track(let track) = item, canLike(track) else { return nil }
            return track.playURI
        }
    }

    /// Asks Spotify which of `uris` are in Liked Songs (40 per request, skipping the ones already
    /// known), for their hearts and swipe buttons. A failure just leaves them unknown.
    static func checkLikes(_ uris: [String]) async {
        guard !uris.isEmpty else { return }
        try? await LibraryStore.shared.refresh(uris)
    }

    /// How long a page's first songs wait for `checkLikes`, to come in with their hearts.
    nonisolated static let likesPatience = Duration.seconds(0.3)

    nonisolated static func likeFailureMessage(_ error: Error) -> String {
        "Couldn't add to Liked Songs. \(error.localizedDescription)"
    }
}

/// Asks Spotify which songs are in Liked Songs as their rows show, so a long list's Like
/// buttons can say Like or Liked. A playlist can hold thousands of songs: asking about every
/// one it has loaded would spend requests on songs nobody scrolls to (and ask again for the
/// ones `LibraryStore`'s 500-answer cache let go), and asking row by row would send a request
/// per song.
///
/// So a row whose song isn't known yet asks about itself and the unknown songs near it
/// (`nearby`, the ones after it first, then the ones before: `songs(around:count:song:)`), up
/// to `lookahead` in all. Scrolling either way then sends about one request per 40 songs,
/// however slowly it goes, since the rows coming into view are already known or on their way.
/// Only loaded songs can be asked about, so where a page of the list ends the last few go in a
/// shorter request of their own. Questions from rows that show within `delay` of each other go
/// out together, 40 per request (`LibraryStore.refresh`). A failure leaves the songs unknown,
/// so the next row that shows asks about them again, and a like asks first.
@MainActor
final class LikeCheckBatcher {
    /// How many songs a row asks about: itself and the ones near it. One request's worth.
    nonisolated static let lookahead = SpotifyAPI.libraryURIsPerRequest

    /// The songs near row `index` of a list of `count` rows that a like check can take along,
    /// in the order to take them: the `lookahead - 1` after it, then the `lookahead - 1` before
    /// it, nearest first. Scrolling down finds the ones after it unknown; scrolling back up,
    /// once the cache has let go of songs further up, finds the ones before it unknown.
    /// `song(i)` gives row `i`'s song, or nil for a row without one (an episode, say).
    static func songs(around index: Int, count: Int, song: (Int) -> Track?) -> [Track] {
        guard index >= 0, index < count else { return [] }
        let reach = lookahead - 1
        let after = (index + 1)..<min(count, index + 1 + reach)
        let before = stride(from: index - 1, through: max(0, index - reach), by: -1)
        return (Array(after) + Array(before)).compactMap(song)
    }

    private let library: LibraryStore
    private let delay: Duration
    private var generation: Int
    /// Songs waiting to be asked about, in the order their rows showed.
    private(set) var waiting: [String] = []
    /// Songs whose question has gone out and not come back.
    private var asking: Set<String> = []
    private var timer: Task<Void, Never>?

    init(library: LibraryStore? = nil, delay: Duration = .milliseconds(250)) {
        self.library = library ?? .shared
        self.generation = self.library.generation
        self.delay = delay
    }

    /// Notes that `track`'s row is showing. If its song isn't known or being asked about, it's
    /// asked about along with the unknown songs among `nearby` (in that order, up to
    /// `lookahead` in all), with the others that show within `delay`.
    func rowAppeared(_ track: Track, nearby: @autoclosure () -> [Track] = []) {
        // A list can survive a change of account. Old requests mustn't hide a new miss.
        if generation != library.generation {
            generation = library.generation
            timer?.cancel()
            timer = nil
            waiting = []
            asking = []
        }
        guard needsAsking(track) else { return }
        waiting.append(track.playURI)
        var taken = 1
        for song in nearby() where taken < Self.lookahead && needsAsking(song) {
            waiting.append(song.playURI)
            taken += 1
        }
        guard timer == nil else { return }
        timer = Task { [weak self, delay] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await self?.flush()
        }
    }

    /// Asks about the songs waiting now rather than when the delay is up.
    func send() async {
        timer?.cancel()
        await flush()
    }

    private func needsAsking(_ track: Track) -> Bool {
        guard SongQuickActions.canLike(track) else { return false }
        let uri = track.playURI
        return library.savedState(for: uri) == nil && !waiting.contains(uri) && !asking.contains(uri)
    }

    private func flush() async {
        timer = nil
        let uris = waiting
        waiting = []
        let generation = generation
        guard generation == library.generation, !uris.isEmpty else { return }
        asking.formUnion(uris)
        defer {
            if generation == self.generation { asking.subtract(uris) }
        }
        try? await library.refresh(uris)
    }
}
