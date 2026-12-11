#if DEBUG
import Foundation

/// Made-up library contents for `-DemoSong` launches, so the library can be tried (and
/// screenshotted) without Spotify. Shaped like Spotify's responses, without artwork.
enum LibraryDemo {
    static var playlists: Page<SimplifiedPlaylist>? {
        page(items: [
            playlist("demo-pl1", "Road Trip", owner: "You", count: 42),
            playlist("demo-pl2", "Late Night Coding", owner: "You", count: 88),
            playlist("demo-pl3", "Sunday Morning", owner: "A Friend", count: 23),
            playlist("demo-pl4", "Workout Mix", owner: "You", count: 31),
            playlist("demo-pl5", "Acoustic Covers", owner: "You", count: 57),
        ])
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
        #"{"id": "\#(id)", "name": "\#(name)", "duration_ms": \#(150_000 + name.count * 7_000), "uri": "spotify:track:\#(id)", "artists": [{"name": "\#(artist)"}], "album": {"id": "demo-al1", "name": "Night Drive", "images": []}}"#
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
