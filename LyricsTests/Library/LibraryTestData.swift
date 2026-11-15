import Foundation

/// Generated pages for library tests that need many items or several pages.
enum LibraryTestData {
    static func trackURI(_ index: Int) -> String { "spotify:track:t\(index)" }

    /// A `GET /me/tracks` page holding songs `range`, with a `next` link when `hasNext`.
    static func savedTracksPage(_ range: Range<Int>, total: Int, hasNext: Bool) -> String {
        let items = range.map { index in
            #"{"added_at": "2026-01-01T00:00:00Z", "track": {"id": "t\#(index)", "name": "Song \#(index)", "duration_ms": 1000, "uri": "\#(trackURI(index))", "artists": [{"name": "Band"}], "album": {"name": "Album", "images": []}}}"#
        }
        let next = hasNext ? #""https://api.spotify.com/v1/me/tracks?offset=\#(range.upperBound)&limit=50""# : "null"
        return #"{"items": [\#(items.joined(separator: ","))], "next": \#(next), "offset": \#(range.lowerBound), "limit": 50, "total": \#(total)}"#
    }

    /// A `GET /me/albums` page of albums with the given names.
    static func savedAlbumsPage(_ names: [String], hasNext: Bool) -> String {
        let items = names.enumerated().map { index, name in
            #"{"added_at": "2026-01-01T00:00:00Z", "album": {"id": "al-\#(name)", "name": "\#(name)", "artists": [], "images": []}}"#
        }
        let next = hasNext ? #""https://api.spotify.com/v1/me/albums?offset=50&limit=50""# : "null"
        return #"{"items": [\#(items.joined(separator: ","))], "next": \#(next), "total": 3}"#
    }
}
