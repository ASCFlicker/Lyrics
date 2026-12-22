import CoreGraphics
import Foundation

// Shared catalogue models for browsing. Everything here decodes leniently: a missing or odd
// field falls back to a default instead of failing the whole response, since Spotify leaves
// fields out (or nulls them) more often than its reference says, and the February 2026 rules
// removed some (`popularity`, `followers`, `label`, `available_markets`), which aren't decoded.
// A feature that needs more adds its own `Models+<Feature>.swift`.

// MARK: Paging

/// Spotify's paging object. Offset-paged lists fill `offset` and `total`; cursor-paged ones
/// (followed artists, recently played) fill `cursors` instead. `next` is the URL of the
/// following page; hand the page to `SpotifyAPI.nextPage(after:)` to get it.
struct Page<Item: Decodable>: Decodable {
    var items: [Item]
    var next: String?
    var offset: Int?
    var limit: Int?
    var total: Int?
    var cursors: Cursors?

    struct Cursors: Decodable, Hashable {
        var after: String?
        var before: String?
    }

    var nextURL: URL? { next.flatMap(URL.init(string:)) }
    var hasMore: Bool { next != nil }

    init(items: [Item], next: String? = nil, offset: Int? = nil, limit: Int? = nil, total: Int? = nil, cursors: Cursors? = nil) {
        self.items = items
        self.next = next
        self.offset = offset
        self.limit = limit
        self.total = total
        self.cursors = cursors
    }

    /// The page with its next link starting `count` items later (or earlier), after some were
    /// added or removed ahead of it. Links that go by cursor stay as they are.
    func movingNext(by count: Int) -> Page {
        guard count != 0, let next, var link = URLComponents(string: next),
              let index = link.queryItems?.firstIndex(where: { $0.name == "offset" }),
              let offset = link.queryItems?[index].value.flatMap(Int.init)
        else { return self }
        link.queryItems?[index].value = String(max(0, offset + count))
        var page = self
        page.next = link.string
        return page
    }

    private enum CodingKeys: String, CodingKey {
        case items, next, offset, limit, total, cursors
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // One item that doesn't decode (a podcast where a track was expected, say) is dropped
        // rather than losing the page.
        items = (try c.decodeIfPresent([Lenient<Item>].self, forKey: .items) ?? []).compactMap(\.value)
        next = c.lenient(String.self, .next)
        offset = c.lenient(Int.self, .offset)
        limit = c.lenient(Int.self, .limit)
        total = c.lenient(Int.self, .total)
        cursors = c.lenient(Cursors.self, .cursors)
    }
}

// MARK: Albums

struct SimplifiedAlbum: Decodable, Hashable, Identifiable {
    var id: String
    var uri: String
    var name: String
    /// `album`, `single` or `compilation`.
    var albumType: String?
    /// On an artist's album list: `album`, `single`, `compilation` or `appears_on`.
    var albumGroup: String?
    var totalTracks: Int?
    /// `2024`, `2024-05` or `2024-05-17`, as `releaseDatePrecision` says.
    var releaseDate: String?
    var releaseDatePrecision: String?
    var images: [SpotifyImage]
    var artists: [Artist]

    private enum CodingKeys: String, CodingKey {
        case id, uri, name, images, artists
        case albumType = "album_type"
        case albumGroup = "album_group"
        case totalTracks = "total_tracks"
        case releaseDate = "release_date"
        case releaseDatePrecision = "release_date_precision"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        uri = c.lenient(String.self, .uri) ?? "spotify:album:\(id)"
        name = c.lenient(String.self, .name) ?? ""
        albumType = c.lenient(String.self, .albumType)
        albumGroup = c.lenient(String.self, .albumGroup)
        totalTracks = c.lenient(Int.self, .totalTracks)
        releaseDate = c.lenient(String.self, .releaseDate)
        releaseDatePrecision = c.lenient(String.self, .releaseDatePrecision)
        images = c.lenientArray(SpotifyImage.self, .images)
        artists = c.lenientArray(Artist.self, .artists)
    }

    var artistNames: String { artists.map(\.name).joined(separator: ", ") }
    var releaseYear: String? { releaseDate.map { String($0.prefix(4)) } }
}

/// An album with its first page of tracks (`GET /albums/{id}`). Page through the rest with
/// `SpotifyAPI.nextPage(after: album.tracks)`.
struct FullAlbum: Decodable, Hashable, Identifiable {
    var album: SimplifiedAlbum
    var tracks: Page<Track>

    var id: String { album.id }

    private enum CodingKeys: String, CodingKey {
        case tracks
    }

    init(from decoder: Decoder) throws {
        album = try SimplifiedAlbum(from: decoder)
        let c = try decoder.container(keyedBy: CodingKeys.self)
        tracks = c.lenient(Page<Track>.self, .tracks) ?? Page(items: [])
    }

    /// The album's tracks, which Spotify sends without their album, with it filled in, so
    /// rows and "Go to Album" work like anywhere else.
    var tracksWithAlbum: [Track] {
        tracks.items.map { $0.inAlbum(album) }
    }

    static func == (lhs: FullAlbum, rhs: FullAlbum) -> Bool {
        lhs.album == rhs.album && lhs.tracks.items == rhs.tracks.items
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(album)
    }
}

extension Track {
    /// This track with `album` filled in, for tracks from an album's own listing.
    func inAlbum(_ album: SimplifiedAlbum) -> Track {
        var track = Track(
            id: id,
            name: name,
            durationMs: durationMs,
            artists: artists,
            album: Album(name: album.name, images: album.images, id: album.id, uri: album.uri)
        )
        track.uri = uri
        track.trackNumber = trackNumber
        track.discNumber = discNumber
        track.explicit = explicit
        return track
    }
}

// MARK: Artists

/// `GET /artists/{id}`. No followers or popularity, which Development Mode no longer returns.
struct FullArtist: Decodable, Hashable, Identifiable {
    var id: String
    var uri: String
    var name: String
    var genres: [String]
    var images: [SpotifyImage]

    private enum CodingKeys: String, CodingKey {
        case id, uri, name, genres, images
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        uri = c.lenient(String.self, .uri) ?? "spotify:artist:\(id)"
        name = c.lenient(String.self, .name) ?? ""
        genres = c.lenient([String].self, .genres) ?? []
        images = c.lenientArray(SpotifyImage.self, .images)
    }
}

// MARK: Playlists

/// A playlist in a list (`GET /me/playlists`, search). `itemCount` comes from the `items`
/// (formerly `tracks`) reference, which only carries a link and a total here.
struct SimplifiedPlaylist: Decodable, Hashable, Identifiable {
    var id: String
    var uri: String
    var name: String
    var description: String?
    var images: [SpotifyImage]
    var owner: SpotifyUser?
    var collaborative: Bool
    /// `nil` when Spotify doesn't say.
    var isPublic: Bool?
    var snapshotID: String?
    var itemCount: Int?

    fileprivate enum CodingKeys: String, CodingKey {
        case id, uri, name, description, images, owner, collaborative, items, tracks
        case isPublic = "public"
        case snapshotID = "snapshot_id"
    }

    private struct ItemsReference: Decodable {
        var total: Int?
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        uri = c.lenient(String.self, .uri) ?? "spotify:playlist:\(id)"
        name = c.lenient(String.self, .name) ?? ""
        description = c.lenient(String.self, .description).flatMap { $0.isEmpty ? nil : $0 }
        // `null` for playlists without a cover.
        images = c.lenientArray(SpotifyImage.self, .images)
        owner = c.lenient(SpotifyUser.self, .owner)
        collaborative = c.lenient(Bool.self, .collaborative) ?? false
        isPublic = c.lenient(Bool.self, .isPublic)
        snapshotID = c.lenient(String.self, .snapshotID)
        itemCount = (c.lenient(ItemsReference.self, .items) ?? c.lenient(ItemsReference.self, .tracks))?.total
    }

    /// Spotify only returns the songs of playlists the user owns or collaborates on.
    func isEditable(byUserID userID: String?) -> Bool {
        collaborative || (userID != nil && owner?.id == userID)
    }
}

/// `GET /playlists/{id}`, with its first page of items when Spotify sends them. Playlists the
/// user neither owns nor collaborates on come without items; that's not an error.
struct Playlist: Decodable, Hashable, Identifiable {
    var playlist: SimplifiedPlaylist
    var items: Page<PlaylistItem>?

    var id: String { playlist.id }

    init(from decoder: Decoder) throws {
        playlist = try SimplifiedPlaylist(from: decoder)
        let c = try decoder.container(keyedBy: SimplifiedPlaylist.CodingKeys.self)
        items = c.lenient(Page<PlaylistItem>.self, .items) ?? c.lenient(Page<PlaylistItem>.self, .tracks)
    }

    static func == (lhs: Playlist, rhs: Playlist) -> Bool {
        lhs.playlist == rhs.playlist && lhs.items?.items == rhs.items?.items
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(playlist)
    }
}

/// A playlist entry. `item` is `nil` when Spotify has nothing to show for it (a removed song).
struct PlaylistItem: Decodable, Hashable {
    var addedAt: Date?
    var addedBy: SpotifyUser?
    var isLocal: Bool
    var item: PlayableItem?

    private enum CodingKeys: String, CodingKey {
        case item, track
        case addedAt = "added_at"
        case addedBy = "added_by"
        case isLocal = "is_local"
    }

    init(addedAt: Date? = nil, addedBy: SpotifyUser? = nil, isLocal: Bool = false, item: PlayableItem?) {
        self.addedAt = addedAt
        self.addedBy = addedBy
        self.isLocal = isLocal
        self.item = item
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        addedAt = c.lenientDate(.addedAt)
        addedBy = c.lenient(SpotifyUser.self, .addedBy)
        isLocal = c.lenient(Bool.self, .isLocal) ?? false
        // February 2026 renamed `track` to `item`.
        item = c.lenient(PlayableItem.self, .item) ?? c.lenient(PlayableItem.self, .track)
    }

    var track: Track? {
        if case .track(let track) = item { return track }
        return nil
    }
}

/// A track or a podcast episode, as playlists, queues and search mix them.
enum PlayableItem: Decodable, Hashable {
    case track(Track)
    case episode(Episode)

    private enum CodingKeys: String, CodingKey {
        case type
    }

    init(from decoder: Decoder) throws {
        let type = try decoder.container(keyedBy: CodingKeys.self).decodeIfPresent(String.self, forKey: .type)
        if type == "episode" {
            self = .episode(try Episode(from: decoder))
        } else {
            self = .track(try Track(from: decoder))
        }
    }

    var uri: String {
        switch self {
        case .track(let track): return track.playURI
        case .episode(let episode): return episode.uri
        }
    }

    var name: String {
        switch self {
        case .track(let track): return track.name
        case .episode(let episode): return episode.name
        }
    }
}

// MARK: Library

/// An entry of `GET /me/tracks`.
struct SavedTrack: Decodable, Hashable {
    var addedAt: Date?
    var track: Track

    private enum CodingKeys: String, CodingKey {
        case track
        case addedAt = "added_at"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        addedAt = c.lenientDate(.addedAt)
        track = try c.decode(Track.self, forKey: .track)
    }
}

/// An entry of `GET /me/albums`.
struct SavedAlbum: Decodable, Hashable {
    var addedAt: Date?
    var album: FullAlbum

    private enum CodingKeys: String, CodingKey {
        case album
        case addedAt = "added_at"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        addedAt = c.lenientDate(.addedAt)
        album = try c.decode(FullAlbum.self, forKey: .album)
    }
}

// MARK: Podcasts

/// Just enough of a podcast for search results and the library to show and play it.
struct Show: Decodable, Hashable, Identifiable {
    var id: String
    var uri: String
    var name: String
    var publisher: String?
    var description: String?
    var images: [SpotifyImage]
    var totalEpisodes: Int?

    private enum CodingKeys: String, CodingKey {
        case id, uri, name, publisher, description, images
        case totalEpisodes = "total_episodes"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        uri = c.lenient(String.self, .uri) ?? "spotify:show:\(id)"
        name = c.lenient(String.self, .name) ?? ""
        publisher = c.lenient(String.self, .publisher)
        description = c.lenient(String.self, .description)
        images = c.lenientArray(SpotifyImage.self, .images)
        totalEpisodes = c.lenient(Int.self, .totalEpisodes)
    }
}

struct Episode: Decodable, Hashable, Identifiable {
    var id: String
    var uri: String
    var name: String
    var description: String?
    var durationMs: Int
    var releaseDate: String?
    var images: [SpotifyImage]
    /// Missing when the episode is listed under its own show.
    var show: Show?

    private enum CodingKeys: String, CodingKey {
        case id, uri, name, description, images, show, album
        case durationMs = "duration_ms"
        case releaseDate = "release_date"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        uri = c.lenient(String.self, .uri) ?? "spotify:episode:\(id)"
        name = c.lenient(String.self, .name) ?? ""
        description = c.lenient(String.self, .description)
        durationMs = c.lenient(Int.self, .durationMs) ?? 0
        releaseDate = c.lenient(String.self, .releaseDate)
        images = c.lenientArray(SpotifyImage.self, .images)
        // An episode dressed up as a track, as Spotify sends it to apps that don't ask for
        // episodes, has its show in `album`.
        show = c.lenient(Show.self, .show) ?? c.lenient(Show.self, .album)
    }
}

// MARK: Images

extension Array where Element == SpotifyImage {
    /// The smallest image at least `points` wide on a 3x screen, or the largest there is.
    /// Spotify lists sizes largest first, but not always, and some come without sizes.
    func url(fitting points: CGFloat) -> URL? {
        let pixels = Int(points * 3)
        let sized = sorted { ($0.width ?? 0) < ($1.width ?? 0) }
        let image = sized.first { ($0.width ?? 0) >= pixels } ?? sized.last
        return image?.url.flatMap(URL.init(string:))
    }
}

extension SimplifiedAlbum {
    func artworkURL(fitting points: CGFloat) -> URL? { images.url(fitting: points) }
}

extension Track {
    func artworkURL(fitting points: CGFloat) -> URL? { album.images.url(fitting: points) }
}

// MARK: Lenient decoding

extension KeyedDecodingContainer {
    /// The value, or `nil` when it's missing, `null` or the wrong type.
    func lenient<T: Decodable>(_ type: T.Type, _ key: Key) -> T? {
        (try? decodeIfPresent(T.self, forKey: key)) ?? nil
    }

    /// The array, skipping elements that don't decode; empty when missing or `null`.
    func lenientArray<T: Decodable>(_ type: T.Type, _ key: Key) -> [T] {
        (lenient([Lenient<T>].self, key) ?? []).compactMap(\.value)
    }

    /// An ISO 8601 date such as Spotify's `added_at`.
    func lenientDate(_ key: Key) -> Date? {
        lenient(String.self, key).flatMap { try? Date($0, strategy: .iso8601) }
    }
}
