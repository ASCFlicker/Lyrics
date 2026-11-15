import Foundation

// Album and artist pages (feature 3): `GET /albums/{id}`, `GET /artists/{id}`,
// `GET /artists/{id}/albums`, and following an artist through `/me/library`.

/// The sections of an artist's discography, in the order the artist page shows them.
enum ArtistAlbumGroup: String, CaseIterable, Hashable, Sendable {
    case album
    case single
    case compilation
    case appearsOn = "appears_on"

    var title: String {
        switch self {
        case .album: return "Albums"
        case .single: return "Singles and EPs"
        case .compilation: return "Compilations"
        case .appearsOn: return "Appears On"
        }
    }
}

extension SpotifyAPI {
    /// Spotify's largest page for an artist's albums.
    static let artistAlbumsPageSize = 10

    /// An album with its first page of tracks. Get the rest with `nextPage(after: album.tracks)`.
    func album(id: String) async throws -> FullAlbum {
        guard let album: FullAlbum = try await get("albums/\(id)") else {
            throw SpotifyAPIError.badResponse
        }
        return album
    }

    func artist(id: String) async throws -> FullArtist {
        guard let artist: FullArtist = try await get("artists/\(id)") else {
            throw SpotifyAPIError.badResponse
        }
        return artist
    }

    /// One section of an artist's discography, newest first, a page at a time. Get the next
    /// page with `nextPage(after:)`.
    func artistAlbums(id: String, group: ArtistAlbumGroup, offset: Int = 0) async throws -> Page<SimplifiedAlbum> {
        let page: Page<SimplifiedAlbum>? = try await get("artists/\(id)/albums", query: [
            URLQueryItem(name: "include_groups", value: group.rawValue),
            URLQueryItem(name: "limit", value: String(Self.artistAlbumsPageSize)),
            URLQueryItem(name: "offset", value: String(offset)),
        ])
        return page ?? Page(items: [])
    }

    /// Whether the user follows the artist (`GET /me/library/contains`).
    func isFollowing(artistURI: String) async throws -> Bool {
        let answer: [Bool]? = try await get("me/library/contains", query: [URLQueryItem(name: "uris", value: artistURI)])
        return answer?.first ?? false
    }

    /// Follows (`PUT /me/library`) or unfollows (`DELETE /me/library`) an artist.
    func setFollowing(_ isFollowing: Bool, artistURI: String) async throws {
        try await send(isFollowing ? "PUT" : "DELETE", "me/library", query: [URLQueryItem(name: "uris", value: artistURI)])
    }
}
