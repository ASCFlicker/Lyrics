import Foundation

// Models only the Library feature needs. The shared ones (`SavedTrack`, `SavedAlbum`, `Show`,
// `Page`) live in `Models+Catalog.swift`.

/// An entry of `GET /me/shows`.
struct SavedShow: Decodable, Hashable {
    var addedAt: Date?
    var show: Show

    private enum CodingKeys: String, CodingKey {
        case show
        case addedAt = "added_at"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        addedAt = c.lenientDate(.addedAt)
        show = try c.decode(Show.self, forKey: .show)
    }
}

/// `GET /me/following?type=artist` wraps its (cursor-paged) page in an `artists` object, and so
/// does every `next` page it links to.
struct FollowedArtistsResponse: Decodable {
    var artists: Page<FullArtist>
}

/// Where a song was played from: an album, playlist, artist or show.
struct PlayContext: Decodable, Hashable {
    /// `album`, `playlist`, `artist` or `show`.
    var type: String?
    var uri: String?
}

/// An entry of `GET /me/player/recently-played`.
struct PlayHistoryItem: Decodable, Hashable {
    var track: Track
    var playedAt: Date?
    var context: PlayContext?

    private enum CodingKeys: String, CodingKey {
        case track, context
        case playedAt = "played_at"
    }

    init(track: Track, playedAt: Date? = nil, context: PlayContext? = nil) {
        self.track = track
        self.playedAt = playedAt
        self.context = context
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        track = try c.decode(Track.self, forKey: .track)
        playedAt = c.lenientDate(.playedAt)
        context = c.lenient(PlayContext.self, .context)
    }

    /// How to play this song again: from its place in the album or playlist it was played
    /// from, or on its own. Spotify only takes a track as the offset into an album or a
    /// playlist, so artist contexts (and none) play just the song.
    var replay: LibraryPlayRequest {
        if let uri = context?.uri, ["album", "playlist"].contains(context?.type ?? "") {
            return .context(uri: uri, offset: .uri(track.playURI))
        }
        return .tracks([track.playURI])
    }
}

/// What a tap in the library asks `PlayService` to play.
enum LibraryPlayRequest: Equatable {
    case context(uri: String, offset: PlayOffset?)
    case tracks([String])

    @MainActor
    func run(on playService: PlayService) async {
        switch self {
        case .context(let uri, let offset): await playService.play(contextURI: uri, offset: offset)
        case .tracks(let uris): await playService.play(trackURIs: uris)
        }
    }
}
