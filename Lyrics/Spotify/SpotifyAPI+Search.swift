import CoreGraphics
import Foundation

// Search (feature 1): `GET /search`. In Development Mode Spotify returns at most 10 results per
// type and request, so "See all" pages through one type 10 at a time with `offset`.

extension SpotifyAPI {
    /// The most `GET /search` returns per type in Development Mode.
    static let searchPageSize = 10
    /// Spotify refuses search offsets past this.
    static let maxSearchOffset = 1000

    /// Searches `types` for `query`, `limit` results each from `offset`.
    func search(
        _ query: String,
        types: [SearchType] = SearchType.allCases,
        limit: Int = searchPageSize,
        offset: Int = 0
    ) async throws -> SearchResults {
        let response: SearchResults? = try await get("search", query: [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "type", value: types.map(\.rawValue).joined(separator: ",")),
            URLQueryItem(name: "limit", value: String(min(limit, Self.searchPageSize))),
            URLQueryItem(name: "offset", value: String(offset)),
        ])
        return response ?? SearchResults()
    }
}

/// What `GET /search` can look for, in the order the overview shows them.
enum SearchType: String, CaseIterable, Identifiable, Hashable, Sendable {
    case track, artist, album, playlist, show, episode

    var id: String { rawValue }

    /// The section heading.
    var title: String {
        switch self {
        case .track: return "Songs"
        case .artist: return "Artists"
        case .album: return "Albums"
        case .playlist: return "Playlists"
        case .show: return "Podcasts"
        case .episode: return "Episodes"
        }
    }

    /// How many results the overview shows before "See All".
    var overviewCount: Int {
        self == .track ? 5 : 3
    }

    /// The key Spotify answers under: `tracks`, `artists`, …
    fileprivate var resultsKey: String { rawValue + "s" }
}

/// One search result of any type.
enum SearchItem: Hashable, Identifiable {
    case track(Track)
    case artist(FullArtist)
    case album(SimplifiedAlbum)
    case playlist(SimplifiedPlaylist)
    case show(Show)
    case episode(Episode)

    var id: String { uri }

    var uri: String {
        switch self {
        case .track(let track): return track.playURI
        case .artist(let artist): return artist.uri
        case .album(let album): return album.uri
        case .playlist(let playlist): return playlist.uri
        case .show(let show): return show.uri
        case .episode(let episode): return episode.uri
        }
    }

    var title: String {
        switch self {
        case .track(let track): return track.name
        case .artist(let artist): return artist.name
        case .album(let album): return album.name
        case .playlist(let playlist): return playlist.name
        case .show(let show): return show.name
        case .episode(let episode): return episode.name
        }
    }

    /// The second line: what kind of thing it is, and by whom.
    var subtitle: String {
        switch self {
        case .track(let track):
            return track.artistNames
        case .artist:
            return "Artist"
        case .album(let album):
            let kind = album.albumType == "single" ? "Single" : album.albumType == "compilation" ? "Compilation" : "Album"
            return [kind, album.artistNames].filter { !$0.isEmpty }.joined(separator: " · ")
        case .playlist(let playlist):
            let owner = playlist.owner.flatMap { $0.displayName ?? $0.id }
            return ["Playlist", owner].compactMap { $0 }.joined(separator: " · ")
        case .show(let show):
            return ["Podcast", show.publisher].compactMap { $0 }.joined(separator: " · ")
        case .episode(let episode):
            let date = episode.releaseDate.flatMap(Self.formatReleaseDate)
            return ["Episode", date].compactMap { $0 }.joined(separator: " · ")
        }
    }

    func artworkURL(fitting points: CGFloat) -> URL? {
        switch self {
        case .track(let track): return track.artworkURL(fitting: points)
        case .artist(let artist): return artist.images.url(fitting: points)
        case .album(let album): return album.artworkURL(fitting: points)
        case .playlist(let playlist): return playlist.images.url(fitting: points)
        case .show(let show): return show.images.url(fitting: points)
        case .episode(let episode): return (episode.images.isEmpty ? episode.show?.images ?? [] : episode.images).url(fitting: points)
        }
    }

    var placeholderSymbol: String {
        switch self {
        case .track: return "music.note"
        case .artist: return "music.microphone"
        case .album: return "square.stack"
        case .playlist: return "music.note.list"
        case .show, .episode: return "mic"
        }
    }

    /// Artists have round pictures.
    var isRound: Bool {
        if case .artist = self { return true }
        return false
    }

    /// The page this result opens; `nil` for songs, podcasts and episodes, which play instead.
    var route: AppRoute? {
        switch self {
        case .artist(let artist): return .artist(id: artist.id)
        case .album(let album): return .album(id: album.id)
        case .playlist(let playlist): return .playlist(id: playlist.id)
        case .track, .show, .episode: return nil
        }
    }

    /// Plays this result: a song in its album from that song when its album is known (so
    /// Next carries on through the album), otherwise on its own; a podcast from its newest
    /// episode; an episode in its show when known; albums, artists and playlists as a whole.
    func play(with playService: PlayService) async {
        switch self {
        case .track(let track):
            if let albumURI = track.album.uri ?? track.album.id.map({ "spotify:album:\($0)" }) {
                await playService.play(contextURI: albumURI, offset: .uri(track.playURI))
            } else {
                await playService.play(trackURIs: [track.playURI])
            }
        case .episode(let episode):
            if let showURI = episode.show?.uri {
                await playService.play(contextURI: showURI, offset: .uri(episode.uri))
            } else {
                await playService.play(trackURIs: [episode.uri])
            }
        case .artist, .album, .playlist, .show:
            await playService.play(contextURI: uri)
        }
    }

    /// `2024-05-17` as a short date; years and months as they are.
    private static func formatReleaseDate(_ date: String) -> String? {
        guard date.count == 10, let parsed = try? Date(date, strategy: .iso8601.year().month().day()) else {
            return date.isEmpty ? nil : date
        }
        return parsed.formatted(date: .abbreviated, time: .omitted)
    }
}

/// One type's results from a search: the items and where the page sits.
struct SearchPage: Hashable {
    var items: [SearchItem]
    var offset: Int
    var limit: Int
    var total: Int?
    /// Spotify has more after this page.
    var hasMore: Bool

    static let empty = SearchPage(items: [], offset: 0, limit: SpotifyAPI.searchPageSize, total: 0, hasMore: false)

    /// Where the next page starts. Counted from Spotify's offset and limit rather than the
    /// items, since results that don't decode (Spotify sends `null`s) are dropped.
    var nextOffset: Int? {
        guard hasMore, offset >= 0, offset < SpotifyAPI.maxSearchOffset,
              limit > 0, limit < SpotifyAPI.maxSearchOffset - offset else { return nil }
        return offset + limit
    }
}

/// `GET /search`'s answer: a page for each type asked for.
struct SearchResults: Decodable, Hashable {
    private var pages: [SearchType: SearchPage] = [:]

    init(pages: [SearchType: SearchPage] = [:]) {
        self.pages = pages
    }

    subscript(type: SearchType) -> SearchPage {
        pages[type] ?? .empty
    }

    /// Nothing found of any type.
    var isEmpty: Bool {
        pages.values.allSatisfy(\.items.isEmpty)
    }

    /// The types with results, in overview order.
    var typesFound: [SearchType] {
        SearchType.allCases.filter { !self[$0].items.isEmpty }
    }

    private struct Key: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        var pages: [SearchType: SearchPage] = [:]
        func page<T: Decodable>(_ type: SearchType, _ item: T.Type, _ wrap: (T) -> SearchItem) {
            guard let page = c.lenient(Page<T>.self, Key(stringValue: type.resultsKey)) else { return }
            pages[type] = SearchPage(
                items: page.items.map(wrap),
                offset: page.offset ?? 0,
                limit: page.limit ?? SpotifyAPI.searchPageSize,
                total: page.total,
                hasMore: page.hasMore
            )
        }
        page(.track, Track.self, SearchItem.track)
        page(.artist, FullArtist.self, SearchItem.artist)
        page(.album, SimplifiedAlbum.self, SearchItem.album)
        page(.playlist, SimplifiedPlaylist.self, SearchItem.playlist)
        page(.show, Show.self, SearchItem.show)
        page(.episode, Episode.self, SearchItem.episode)
        self.pages = pages
    }
}
