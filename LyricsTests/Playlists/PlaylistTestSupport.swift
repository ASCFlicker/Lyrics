import Foundation
@testable import Lyrics

/// Builds playlist responses for tests, shaped like `GET /playlists/{id}` under the February
/// 2026 rules.
enum PlaylistJSON {
    static let me = #"{"id": "me", "display_name": "Test User"}"#

    static func track(_ id: String) -> String {
        #"{"type": "track", "id": "\#(id)", "name": "Song \#(id)", "duration_ms": 60000, "artists": [{"id": "ar1", "name": "Artist"}], "album": {"id": "al1", "name": "Album", "images": []}, "uri": "spotify:track:\#(id)"}"#
    }

    static func page(_ trackIDs: [String], offset: Int = 0, total: Int? = nil) -> String {
        let items = trackIDs.map { #"{"added_at": "2026-02-01T10:00:00Z", "is_local": false, "item": \#(track($0))}"# }
        return #"{"offset": \#(offset), "limit": 50, "total": \#(total ?? trackIDs.count), "next": null, "items": [\#(items.joined(separator: ","))]}"#
    }

    /// A playlist; `items` is the raw JSON for its `items` field, or `nil` to leave it out.
    static func playlist(
        id: String = "pl1",
        owner: String = "me",
        collaborative: Bool = false,
        isPublic: Bool = false,
        description: String = "Songs",
        snapshot: String = "snap1",
        items: String?
    ) -> String {
        let itemsField = items.map { #", "items": \#($0)"# } ?? ""
        return #"{"id": "\#(id)", "uri": "spotify:playlist:\#(id)", "name": "Playlist \#(id)", "description": "\#(description)", "images": [], "owner": {"id": "\#(owner)", "display_name": "Owner"}, "collaborative": \#(collaborative), "public": \#(isPublic), "snapshot_id": "\#(snapshot)"\#(itemsField)}"#
    }

    static func simplified(id: String, owner: String, collaborative: Bool = false) -> String {
        playlist(id: id, owner: owner, collaborative: collaborative, items: #"{"href": "x", "total": 3}"#)
    }

    static func playlistsPage(_ playlists: [String], offset: Int, next: Bool) -> String {
        let nextField = next ? #""https://api.spotify.com/v1/me/playlists?offset=\#(offset + playlists.count)""# : "null"
        return #"{"offset": \#(offset), "limit": 50, "total": 999, "next": \#(nextField), "items": [\#(playlists.joined(separator: ","))]}"#
    }
}

@MainActor
extension StubSpotify {
    func playlistService(generation: @escaping @MainActor () -> Int = { 0 }) -> PlaylistService {
        PlaylistService(api: api, signInGeneration: generation)
    }

    func playlistPage(_ id: String = "pl1") -> PlaylistPageModel {
        PlaylistPageModel(
            id: id,
            service: playlistService(),
            playService: PlayService(api: api, onPlaybackChanged: {})
        )
    }
}
