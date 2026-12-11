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

    /// Adds `track` to the end of Spotify's queue. Returns whether it worked.
    @discardableResult
    func queue(_ track: Track) async -> Bool {
        await queue(uri: track.playURI)
    }

    /// Adds a song or episode to the end of Spotify's queue. Returns whether it worked.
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
        if library.savedState(for: uri) == nil, !library.isChanging(uri) {
            _ = try? await library.isSaved(uri)
        }
        // Read after the check: another swipe may have sent its like while this one waited.
        let wasLiked = library.savedState(for: uri) == true
        if wasLiked, library.isChanging(uri) {
            playService.announce(confirmation: Self.alreadyInLikedSongs)
            return .alreadyLiked
        }
        do {
            try await library.setSaved(true, uris: [uri])
            playService.announce(confirmation: wasLiked ? Self.alreadyInLikedSongs : Self.addedToLikedSongs)
            return wasLiked ? .alreadyLiked : .added
        } catch where error.isCancellation {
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
/// So a row whose song isn't known yet asks about itself and the songs after it
/// (`followedBy`, up to `lookahead` in all): scrolling then sends one request per 40 songs or
/// so, however slowly it goes, since the rows that follow are already known or on their way.
/// Questions from rows that show within `delay` of each other go out together, 40 per request
/// (`LibraryStore.refresh`). A failure leaves the songs unknown, so their rows ask again when
/// they next show, and a like asks first.
@MainActor
final class LikeCheckBatcher {
    /// How many songs a row asks about: itself and the ones after it. One request's worth.
    nonisolated static let lookahead = SpotifyAPI.libraryURIsPerRequest

    private let library: LibraryStore
    private let delay: Duration
    /// Songs waiting to be asked about, in the order their rows showed.
    private(set) var waiting: [String] = []
    /// Songs whose question has gone out and not come back.
    private var asking: Set<String> = []
    private var timer: Task<Void, Never>?

    init(library: LibraryStore = .shared, delay: Duration = .milliseconds(250)) {
        self.library = library
        self.delay = delay
    }

    /// Notes that `track`'s row is showing. If its song isn't known or being asked about, it's
    /// asked about along with `upcoming` (the songs after it in the list), with the others
    /// that show within `delay`.
    func rowAppeared(_ track: Track, followedBy upcoming: [Track] = []) {
        guard needsAsking(track) else { return }
        for song in [track] + upcoming.prefix(Self.lookahead - 1) where needsAsking(song) {
            waiting.append(song.playURI)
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
        guard !uris.isEmpty else { return }
        asking.formUnion(uris)
        defer { asking.subtract(uris) }
        try? await library.refresh(uris)
    }
}
