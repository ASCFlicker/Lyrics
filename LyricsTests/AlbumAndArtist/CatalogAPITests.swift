import Foundation
import Testing
@testable import Lyrics

@Suite("Catalog API (albums and artists)")
struct CatalogAPITests {
    let spotify = StubSpotify()

    @Test func albumDecodesWithItsFirstPageOfTracks() async throws {
        spotify.stub("GET", "albums/al1", fixture: "album")

        let album = try await spotify.api.album(id: "al1")

        #expect(spotify.requests.map(\.path) == ["albums/al1"])
        #expect(album.album.name == "Night Drive")
        #expect(album.album.uri == "spotify:album:al1")
        #expect(album.tracks.items.map(\.id) == ["tr1", "tr2"])
        #expect(album.tracks.hasMore)
        // Tracks come without their album; the page fills it in.
        #expect(album.tracksWithAlbum.allSatisfy { $0.album.id == "al1" })
    }

    @Test func missingAlbumIsAnError() async {
        spotify.stub("GET", "albums/nope", .error(404, message: "Non existing id"))

        await #expect(throws: SpotifyAPIError.server(404, "Non existing id")) {
            try await spotify.api.album(id: "nope")
        }
    }

    @Test func artistDecodesWithoutRemovedFields() async throws {
        spotify.stub("GET", "artists/ar1", fixture: "artist")

        let artist = try await spotify.api.artist(id: "ar1")

        #expect(artist.name == "The Testers")
        #expect(artist.uri == "spotify:artist:ar1")
        #expect(artist.genres == ["indie pop", "dream pop"])
    }

    @Test func artistAlbumsAsksForOneGroupTenAtATime() async throws {
        spotify.stub("GET", "artists/ar1/albums", fixture: "artist_albums_single")

        let page = try await spotify.api.artistAlbums(id: "ar1", group: .single, offset: 20)

        let request = try #require(spotify.requests.first)
        #expect(request.path == "artists/ar1/albums")
        #expect(request.query["include_groups"] == "single")
        #expect(request.query["limit"] == "10")
        #expect(request.query["offset"] == "20")
        #expect(page.items.map(\.id) == ["sg1"])
        #expect(page.items.first?.albumGroup == "single")
    }

    @Test func appearsOnUsesSpotifysGroupName() {
        #expect(ArtistAlbumGroup.appearsOn.rawValue == "appears_on")
        #expect(ArtistAlbumGroup.allCases == [.album, .single, .compilation, .appearsOn])
    }

    @Test func followCheckGoesThroughLibraryContains() async throws {
        spotify.stub("GET", "me/library/contains", json: "[true]")

        let following = try await spotify.api.isFollowing(artistURI: "spotify:artist:ar1")

        #expect(following)
        let request = try #require(spotify.requests.first)
        #expect(request.path == "me/library/contains")
        #expect(request.query["uris"] == "spotify:artist:ar1")
    }

    @Test func followAndUnfollowUseLibraryPutAndDelete() async throws {
        spotify.stub("PUT", "me/library", .noContent)
        spotify.stub("DELETE", "me/library", .noContent)

        try await spotify.api.setFollowing(true, artistURI: "spotify:artist:ar1")
        try await spotify.api.setFollowing(false, artistURI: "spotify:artist:ar1")

        #expect(spotify.requests.map(\.method) == ["PUT", "DELETE"])
        #expect(spotify.requests.allSatisfy { $0.path == "me/library" && $0.query["uris"] == "spotify:artist:ar1" })
        // The URI goes in the query, not the old per-type endpoints.
        #expect(spotify.requests("PUT", "me/following").isEmpty)
    }
}
