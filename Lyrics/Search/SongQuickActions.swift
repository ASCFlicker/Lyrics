import Foundation

/// The two quick actions on a song in Search: swipe from the left to add it to the queue, from
/// the right to add it to Liked Songs (also in the row's context menu, for the Mac).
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
        await playService.addToQueue(uri: track.playURI)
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
