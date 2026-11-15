import Foundation

/// Your library: saved songs, albums, podcasts, followed artists, your playlists, recently
/// played, and the generic `/me/library` save, remove and "is this saved?" calls that replaced
/// the per-type ones in February 2026.
extension SpotifyAPI {
    /// The most Spotify returns per page of a library list.
    static let libraryPageSize = 50
    /// The most URIs `/me/library` and `/me/library/contains` take per request.
    static let libraryURIsPerRequest = 40

    /// `GET /me/playlists`: playlists you own, collaborate on or follow, in your library's order.
    func myPlaylists(limit: Int = libraryPageSize) async throws -> Page<SimplifiedPlaylist>? {
        try await get("me/playlists", query: [Self.limit(limit)])
    }

    /// `GET /me/tracks`: Liked Songs, most recently added first.
    func savedTracks(limit: Int = libraryPageSize) async throws -> Page<SavedTrack>? {
        try await get("me/tracks", query: [Self.limit(limit)])
    }

    /// `GET /me/albums`: saved albums, most recently added first.
    func savedAlbums(limit: Int = libraryPageSize) async throws -> Page<SavedAlbum>? {
        try await get("me/albums", query: [Self.limit(limit)])
    }

    /// `GET /me/shows`: saved podcasts, most recently added first.
    func savedShows(limit: Int = libraryPageSize) async throws -> Page<SavedShow>? {
        try await get("me/shows", query: [Self.limit(limit)])
    }

    /// `GET /me/following?type=artist`, cursor-paged. Page on with `nextFollowedArtists(after:)`,
    /// not `nextPage(after:)`, since each page comes wrapped in an `artists` object.
    func followedArtists(limit: Int = libraryPageSize) async throws -> Page<FullArtist>? {
        let response: FollowedArtistsResponse? = try await get(
            "me/following",
            query: [URLQueryItem(name: "type", value: "artist"), Self.limit(limit)]
        )
        return response?.artists
    }

    func nextFollowedArtists(after page: Page<FullArtist>) async throws -> Page<FullArtist>? {
        guard let next = page.nextURL else { return nil }
        let response: FollowedArtistsResponse? = try await get(url: next)
        return response?.artists
    }

    /// `GET /me/player/recently-played`: the last songs played, newest first. One page only.
    func recentlyPlayed(limit: Int = 20) async throws -> [PlayHistoryItem] {
        let page: Page<PlayHistoryItem>? = try await get("me/player/recently-played", query: [Self.limit(limit)])
        return page?.items ?? []
    }

    // MARK: Saving (generic /me/library)

    /// Whether each of `uris` is in your library (saved songs, albums, shows, episodes, or
    /// followed artists and playlists), in the same order. At most `libraryURIsPerRequest`.
    func libraryContains(_ uris: [String]) async throws -> [Bool] {
        guard !uris.isEmpty else { return [] }
        let result: [Bool]? = try await get("me/library/contains", query: [Self.uris(uris)])
        return result ?? []
    }

    /// Saves `uris` (at most `libraryURIsPerRequest`) to your library.
    func saveToLibrary(_ uris: [String]) async throws {
        guard !uris.isEmpty else { return }
        try await send("PUT", "me/library", query: [Self.uris(uris)])
    }

    /// Removes `uris` (at most `libraryURIsPerRequest`) from your library.
    func removeFromLibrary(_ uris: [String]) async throws {
        guard !uris.isEmpty else { return }
        try await send("DELETE", "me/library", query: [Self.uris(uris)])
    }

    private static func limit(_ limit: Int) -> URLQueryItem {
        URLQueryItem(name: "limit", value: String(min(max(1, limit), libraryPageSize)))
    }

    private static func uris(_ uris: [String]) -> URLQueryItem {
        URLQueryItem(name: "uris", value: uris.joined(separator: ","))
    }
}
