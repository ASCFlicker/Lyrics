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
        /// It was already in Liked Songs, so nothing was sent.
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

    /// Adds `track` to Liked Songs, unless it's known to be there already.
    @discardableResult
    func like(_ track: Track) async -> LikeOutcome {
        let uri = track.playURI
        guard Self.canLike(track) else {
            playService.announce(error: "Local files can't be added to Liked Songs")
            return .failed
        }
        if library.savedState(for: uri) == true {
            playService.announce(confirmation: Self.alreadyInLikedSongs)
            return .alreadyLiked
        }
        do {
            try await library.setSaved(true, uris: [uri])
            playService.announce(confirmation: Self.addedToLikedSongs)
            return .added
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

    nonisolated static func likeFailureMessage(_ error: Error) -> String {
        "Couldn't add to Liked Songs. \(error.localizedDescription)"
    }
}
