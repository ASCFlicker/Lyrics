import Foundation

// Playlist endpoints (feature 4). Under the February 2026 rules, a playlist's songs come only
// for playlists the user owns or collaborates on, writes go through `/playlists/{id}/items`,
// and new playlists are created with `POST /me/playlists`.
extension SpotifyAPI {
    /// Spotify sends at most this many playlist entries per page, and takes at most this many
    /// URIs per add or remove.
    nonisolated static let playlistPageLimit = 50
    nonisolated static let playlistURIsPerRequest = 100

    /// Asks for podcast episodes as they are. Without it, Spotify sends them dressed up as tracks,
    /// with their show in `album`.
    private static let withEpisodes = URLQueryItem(name: "additional_types", value: "track,episode")

    /// `GET /playlists/{id}`: the details, with the first page of songs when the user may see them.
    func playlist(id: String) async throws -> Playlist? {
        try await get("playlists/\(id)", query: [Self.withEpisodes])
    }

    /// Request only the version when disambiguating a stale page before a move.
    func playlistSnapshot(id: String) async throws -> String? {
        let snapshot: PlaylistSnapshot? = try await get("playlists/\(id)", query: [
            URLQueryItem(name: "fields", value: "snapshot_id")
        ])
        return snapshot?.snapshotID
    }

    /// `GET /playlists/{id}/items` from `offset`. Paged by offset rather than by Spotify's `next`
    /// link, so a page asked for after removing songs still lines up with what's on screen.
    func playlistItems(id: String, offset: Int, limit: Int = SpotifyAPI.playlistPageLimit) async throws -> Page<PlaylistItem>? {
        try await get("playlists/\(id)/items", query: [
            URLQueryItem(name: "offset", value: String(offset)),
            URLQueryItem(name: "limit", value: String(limit)),
            Self.withEpisodes,
        ])
    }

    /// A page of the user's playlists (`GET /me/playlists`), in the order Spotify lists them.
    func playlistsOfCurrentUser(offset: Int, limit: Int = SpotifyAPI.playlistPageLimit) async throws -> Page<SimplifiedPlaylist>? {
        try await get("me/playlists", query: [
            URLQueryItem(name: "offset", value: String(offset)),
            URLQueryItem(name: "limit", value: String(limit)),
        ])
    }

    /// `POST /me/playlists`.
    func createPlaylist(_ details: PlaylistDetailsChange) async throws -> SimplifiedPlaylist {
        let data = try await send("POST", "me/playlists", json: details)
        return try JSONDecoder().decode(SimplifiedPlaylist.self, from: data)
    }

    /// `PUT /playlists/{id}`: renames it, changes its description, or makes it public or private.
    /// Only the owner may.
    func updatePlaylistDetails(id: String, _ details: PlaylistDetailsChange) async throws {
        try await send("PUT", "playlists/\(id)", json: details)
    }

    /// `POST /playlists/{id}/items`, at the end unless `position` is given. Returns the new
    /// snapshot ID.
    @discardableResult
    func addToPlaylist(id: String, uris: [String], position: Int? = nil) async throws -> String? {
        var snapshot: String?
        var position = position
        for chunk in uris.chunked(into: Self.playlistURIsPerRequest) {
            let data = try await send("POST", "playlists/\(id)/items", json: PlaylistAddRequest(uris: chunk, position: position))
            snapshot = Self.snapshotID(in: data) ?? snapshot
            position = position.map { $0 + chunk.count }
        }
        return snapshot
    }

    /// `DELETE /playlists/{id}/items`. Spotify removes every occurrence of each URI. Returns the
    /// new snapshot ID.
    @discardableResult
    func removeFromPlaylist(id: String, uris: [String], snapshotID: String?) async throws -> String? {
        var snapshot = snapshotID
        for chunk in uris.chunked(into: Self.playlistURIsPerRequest) {
            let body = PlaylistRemoveRequest(items: chunk.map { .init(uri: $0) }, snapshotID: snapshot)
            let data = try await send("DELETE", "playlists/\(id)/items", json: body)
            snapshot = Self.snapshotID(in: data) ?? snapshot
        }
        return snapshot
    }

    /// `PUT /playlists/{id}/items`: moves `rangeLength` entries from `rangeStart` to before the
    /// entry at `insertBefore` (positions counted before the move). Returns the new snapshot ID.
    @discardableResult
    func reorderPlaylist(id: String, rangeStart: Int, rangeLength: Int = 1, insertBefore: Int, snapshotID: String?) async throws -> String? {
        let body = PlaylistReorderRequest(rangeStart: rangeStart, insertBefore: insertBefore, rangeLength: rangeLength, snapshotID: snapshotID)
        return Self.snapshotID(in: try await send("PUT", "playlists/\(id)/items", json: body))
    }

    private nonisolated static func snapshotID(in data: Data) -> String? {
        (try? JSONDecoder().decode(PlaylistSnapshot.self, from: data))?.snapshotID
    }
}

fileprivate extension Array {
    /// Consecutive slices of at most `size` elements.
    func chunked(into size: Int) -> [[Element]] {
        stride(from: 0, to: count, by: Swift.max(1, size)).map {
            Array(self[$0..<Swift.min($0 + size, count)])
        }
    }
}
