#if DEBUG
import Foundation
import Synchronization

/// Made-up library contents for `-DemoSong` launches, so the library can be tried (and
/// screenshotted) without Spotify. Shaped like Spotify's responses, without artwork.
enum LibraryDemo {
    static var playlists: Page<SimplifiedPlaylist>? {
        guard var page: Page<SimplifiedPlaylist> = page(items: playlistEntries.map { playlist($0.0, $0.1, owner: $0.2, count: $0.3) }) else { return nil }
        // Newest first, as Spotify lists them.
        page.items = createdPlaylists.withLock { $0.reversed() } + page.items
        page.total = page.items.count
        return page
    }

    /// Playlists made with New Playlist in this launch, oldest first.
    private static let createdPlaylists = Mutex<[SimplifiedPlaylist]>([])

    /// Makes up a playlist of yours, without songs, which `playlists` and `playlist(id:)` know
    /// until the app quits.
    static func createPlaylist(_ details: PlaylistDetailsChange) throws -> SimplifiedPlaylist {
        try createdPlaylists.withLock { created in
            let id = "demo-new\(created.count + 1)"
            guard var made = decode(SimplifiedPlaylist.self, from: playlist(id, "", owner: userID, count: 0)) else {
                throw SpotifyAPIError.badResponse
            }
            // Set here rather than in the JSON, which what was typed could break.
            made.name = details.name ?? ""
            made.description = details.description.map(SimplifiedPlaylist.html(fromPlainText:))
            made.isPublic = details.isPublic
            made.snapshotID = "demo"
            created.append(made)
            return made
        }
    }

    static var albums: Page<SavedAlbum>? {
        page(items: [
            #"{"added_at": "2026-11-01T10:00:00Z", "album": {"id": "demo-al1", "name": "Night Drive", "album_type": "album", "release_date": "2025-06-01", "artists": [{"id": "demo-ar1", "name": "The Testers"}], "images": []}}"#,
            #"{"added_at": "2026-10-12T10:00:00Z", "album": {"id": "demo-al2", "name": "Paper Planes", "album_type": "album", "release_date": "2024", "artists": [{"id": "demo-ar2", "name": "Harbour Lights"}], "images": []}}"#,
            #"{"added_at": "2026-09-30T10:00:00Z", "album": {"id": "demo-al3", "name": "Chalk and Gasoline", "album_type": "single", "release_date": "2026-01-15", "artists": [{"id": "demo-ar3", "name": "Neon Avenue"}], "images": []}}"#,
        ])
    }

    static var artists: Page<FullArtist>? {
        page(items: [
            #"{"id": "demo-ar1", "name": "The Testers", "genres": ["indie pop"], "images": []}"#,
            #"{"id": "demo-ar2", "name": "Harbour Lights", "genres": [], "images": []}"#,
            #"{"id": "demo-ar3", "name": "Neon Avenue", "genres": ["synthwave"], "images": []}"#,
        ])
    }

    static var shows: Page<SavedShow>? {
        page(items: [
            #"{"added_at": "2026-08-01T10:00:00Z", "show": {"id": "demo-sh1", "name": "Songwriters on Songwriting", "publisher": "Demo Radio", "images": []}}"#,
            #"{"added_at": "2026-07-01T10:00:00Z", "show": {"id": "demo-sh2", "name": "The Lyric Sheet", "publisher": "Demo Radio", "images": []}}"#,
        ])
    }

    static var likedSongs: Page<SavedTrack>? {
        page(items: songs.enumerated().map { index, song in
            #"{"added_at": "2026-11-\#(String(format: "%02d", 14 - index))T10:00:00Z", "track": \#(track(song.0, song.1, artist: song.2))}"#
        })
    }

    static var recentlyPlayed: [PlayHistoryItem] {
        let items = songs.prefix(6).enumerated().map { index, song in
            #"{"played_at": "2026-11-15T0\#(9 - index):00:00Z", "context": {"type": "album", "uri": "spotify:album:demo-al1"}, "track": \#(track(song.0, song.1, artist: song.2))}"#
        }
        let page: Page<PlayHistoryItem>? = page(items: Array(items))
        return page?.items ?? []
    }

    // MARK: Pages

    /// The demo's albums, each holding the demo songs by its artist.
    private static let albumEntries = [
        ("demo-al1", "Night Drive", "album", "2025-06-01", "demo-ar1", "The Testers"),
        ("demo-al2", "Paper Planes", "album", "2024", "demo-ar2", "Harbour Lights"),
        ("demo-al3", "Chalk and Gasoline", "single", "2026-01-15", "demo-ar3", "Neon Avenue"),
    ]

    /// An album page for `-DemoSong` launches.
    static func album(id: String) -> FullAlbum? {
        guard let entry = albumEntries.first(where: { $0.0 == id }) else { return nil }
        let tracks = songs.filter { $0.2 == entry.5 }.map { track($0.0, $0.1, artist: $0.2) }
        let list = #"{"items": [\#(tracks.joined(separator: ","))], "offset": 0, "limit": 50, "total": \#(tracks.count), "next": null}"#
        return decode(FullAlbum.self, from: album(entry, extra: #", "total_tracks": \#(tracks.count), "tracks": \#(list)"#))
    }

    /// An artist page for `-DemoSong` launches.
    static func artist(id: String) -> FullArtist? {
        artists?.items.first { $0.id == id }
    }

    static func artistAlbums(id: String) -> [ArtistAlbumGroup: [SimplifiedAlbum]] {
        let albums = albumEntries.filter { $0.4 == id }.compactMap { decode(SimplifiedAlbum.self, from: album($0)) }
        return Dictionary(grouping: albums) { ArtistAlbumGroup(rawValue: $0.albumType ?? "") ?? .album }
    }

    private static func album(_ entry: (String, String, String, String, String, String), extra: String = "") -> String {
        let (id, name, type, date, artistID, artist) = entry
        return #"{"id": "\#(id)", "name": "\#(name)", "album_type": "\#(type)", "release_date": "\#(date)", "release_date_precision": "\#(date.count > 4 ? "day" : "year")", "artists": [{"id": "\#(artistID)", "name": "\#(artist)"}], "images": []\#(extra)}"#
    }

    /// The demo user's ID: the playlists "You" own can be edited.
    static let userID = "You"

    /// A playlist page for `-DemoSong` launches. Your own playlists hold the demo songs plus a
    /// podcast episode, a local file and a song Spotify no longer has, so every kind of row's
    /// swipes can be tried; "A Friend"'s comes without songs, as Spotify sends it.
    static func playlist(id: String) -> Playlist? {
        if let made = createdPlaylists.withLock({ $0.first { $0.id == id } }) {
            var playlist = decode(Playlist.self, from: #"{"id": "\#(id)", "items": {"items": [], "total": 0}}"#)
            playlist?.playlist = made
            return playlist
        }
        guard let entry = playlistEntries.first(where: { $0.0 == id }) else { return nil }
        let (_, name, owner, count) = entry
        let items: String
        if owner == userID {
            var rows = songs.prefix(6).map { #"{"added_at": "2026-11-01T10:00:00Z", "is_local": false, "item": \#(track($0.0, $0.1, artist: $0.2))}"# }
            rows.append(#"{"added_at": "2026-11-02T10:00:00Z", "is_local": false, "item": {"type": "episode", "id": "demo-ep1", "uri": "spotify:episode:demo-ep1", "name": "Writing the Bridge", "duration_ms": 1860000, "images": [], "show": {"id": "demo-sh1", "uri": "spotify:show:demo-sh1", "name": "Songwriters on Songwriting", "images": []}}}"#)
            rows.append(#"{"added_at": "2026-11-03T10:00:00Z", "is_local": true, "item": {"id": null, "name": "Kitchen Demo", "duration_ms": 95000, "uri": "spotify:local:Me:Voice+Memos:Kitchen+Demo:95", "artists": [{"name": "Me"}], "album": {"name": "Voice Memos", "images": []}}}"#)
            rows.append(#"{"added_at": "2026-11-04T10:00:00Z", "is_local": false, "item": null}"#)
            rows += songs.dropFirst(6).map { #"{"added_at": "2026-11-05T10:00:00Z", "is_local": false, "item": \#(track($0.0, $0.1, artist: $0.2))}"# }
            items = #"{"items": [\#(rows.joined(separator: ","))], "offset": 0, "limit": 50, "total": \#(rows.count), "next": null}"#
        } else {
            items = #"{"total": \#(count)}"#
        }
        let json = #"{"id": "\#(id)", "uri": "spotify:playlist:\#(id)", "name": "\#(name)", "owner": {"id": "\#(owner)", "display_name": "\#(owner)"}, "collaborative": false, "public": false, "snapshot_id": "demo", "images": [], "items": \#(items)}"#
        return decode(Playlist.self, from: json)
    }

    private static let playlistEntries = [
        ("demo-pl1", "Road Trip", "You", 42),
        ("demo-pl2", "Late Night Coding", "You", 88),
        ("demo-pl3", "Sunday Morning", "A Friend", 23),
        ("demo-pl4", "Workout Mix", "You", 31),
        ("demo-pl5", "Acoustic Covers", "You", 57),
    ]

    /// Search results for `-DemoSong` launches: the demo songs, artists and albums whose name
    /// (or a song's artist) contains `query`, so Search and its swipe actions can be tried
    /// without Spotify.
    static func search(_ query: String) -> SearchResults {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        func matches(_ fields: String...) -> Bool {
            needle.isEmpty || fields.contains { $0.lowercased().contains(needle) }
        }
        let tracks = songs.filter { matches($0.1, $0.2) }.map { track($0.0, $0.1, artist: $0.2) }
        let artistItems = [("demo-ar1", "The Testers"), ("demo-ar2", "Harbour Lights"), ("demo-ar3", "Neon Avenue")]
            .filter { matches($0.1) }
            .map { #"{"id": "\#($0.0)", "name": "\#($0.1)", "uri": "spotify:artist:\#($0.0)", "images": []}"# }
        let albumItems = [("demo-al1", "Night Drive", "The Testers"), ("demo-al2", "Paper Planes", "Harbour Lights")]
            .filter { matches($0.1, $0.2) }
            .map { #"{"id": "\#($0.0)", "name": "\#($0.1)", "uri": "spotify:album:\#($0.0)", "album_type": "album", "release_date": "2025", "artists": [{"id": "demo-ar1", "name": "\#($0.2)"}], "images": []}"# }
        func section(_ key: String, _ items: [String]) -> String {
            #""\#(key)": {"items": [\#(items.joined(separator: ","))], "offset": 0, "limit": 10, "total": \#(items.count), "next": null}"#
        }
        let json = "{" + [section("tracks", tracks), section("artists", artistItems), section("albums", albumItems)].joined(separator: ",") + "}"
        return decode(SearchResults.self, from: json) ?? SearchResults()
    }

    private static let songs = [
        ("demo-tr1", "Streetlights", "The Testers"),
        ("demo-tr2", "Avenue Shadows", "Neon Avenue"),
        ("demo-tr3", "Window Open Wide", "Harbour Lights"),
        ("demo-tr4", "Paper Planes", "Harbour Lights"),
        ("demo-tr5", "Coffee Cups", "The Testers"),
        ("demo-tr6", "Borrowed Time", "Neon Avenue"),
        ("demo-tr7", "Spinning Round", "The Testers"),
        ("demo-tr8", "Never Coming Down", "Neon Avenue"),
    ]

    private static func track(_ id: String, _ name: String, artist: String) -> String {
        // On its artist's album, so Go to Album and Go to Artist open pages the demo has.
        let album = albumEntries.first { $0.5 == artist } ?? albumEntries[0]
        return #"{"id": "\#(id)", "name": "\#(name)", "duration_ms": \#(150_000 + name.count * 7_000), "uri": "spotify:track:\#(id)", "artists": [{"id": "\#(album.4)", "name": "\#(artist)"}], "album": {"id": "\#(album.0)", "name": "\#(album.1)", "images": []}}"#
    }

    private static func playlist(_ id: String, _ name: String, owner: String, count: Int) -> String {
        #"{"id": "\#(id)", "name": "\#(name)", "owner": {"id": "\#(owner)", "display_name": "\#(owner)"}, "images": [], "items": {"total": \#(count)}}"#
    }

    private static func page<Item: Decodable>(items: [String]) -> Page<Item>? {
        decode(Page<Item>.self, from: #"{"items": [\#(items.joined(separator: ","))], "total": \#(items.count)}"#)
    }

    private static func decode<T: Decodable>(_ type: T.Type, from json: String) -> T? {
        try? JSONDecoder().decode(T.self, from: Data(json.utf8))
    }
}
#endif
