import Foundation
import Testing
@testable import Lyrics

@Suite("Library API")
struct LibraryAPITests {
    let spotify = StubSpotify()

    @Test func playlistsAskForFullPages() async throws {
        spotify.stub("GET", "me/playlists", fixture: "playlists_page")

        let page = try #require(try await spotify.api.myPlaylists())

        #expect(page.items.map(\.id) == ["pl1", "pl2"])
        #expect(spotify.requests.first?.query["limit"] == "50")
    }

    @Test func likedSongsDecode() async throws {
        spotify.stub("GET", "me/tracks", fixture: "saved_tracks")

        let page = try #require(try await spotify.api.savedTracks())

        #expect(page.items.map(\.track.id) == ["tr2"])
        #expect(page.items.first?.addedAt != nil)
        #expect(spotify.requests.first?.query["limit"] == "50")
    }

    @Test func savedAlbumsDecode() async throws {
        spotify.stub("GET", "me/albums", fixture: "saved_albums")

        let page = try #require(try await spotify.api.savedAlbums())

        #expect(page.items.map(\.album.album.name) == ["A Single"])
    }

    @Test func savedShowsDecodeLeniently() async throws {
        spotify.stub("GET", "me/shows", fixture: "saved_shows")

        let page = try #require(try await spotify.api.savedShows())

        #expect(page.items.map(\.show.id) == ["sh1", "sh2"])
        #expect(page.items[0].show.publisher == "Test Radio")
        #expect(page.items[0].addedAt != nil)
        // `images: null` and no uri still decode.
        #expect(page.items[1].show.images.isEmpty)
        #expect(page.items[1].show.uri == "spotify:show:sh2")
    }

    @Test func followedArtistsUnwrapAndFollowTheCursor() async throws {
        spotify.stub("GET", "me/following", fixture: "followed_artists")

        let first = try #require(try await spotify.api.followedArtists())
        #expect(first.items.map(\.id) == ["ar1"])
        #expect(first.hasMore)
        let request = try #require(spotify.requests.first)
        #expect(request.query["type"] == "artist")
        #expect(request.query["limit"] == "50")

        spotify.stub("GET", "me/following", fixture: "followed_artists_page2")
        let second = try #require(try await spotify.api.nextFollowedArtists(after: first))

        #expect(second.items.map(\.id) == ["ar2"])
        #expect(!second.hasMore)
        #expect(spotify.requests.last?.query["after"] == "ar1")
    }

    @Test func recentlyPlayedDecodesContexts() async throws {
        spotify.stub("GET", "me/player/recently-played", fixture: "recently_played")

        let items = try await spotify.api.recentlyPlayed(limit: 50)

        #expect(items.map(\.track.id) == ["tr1", "tr2", "tr1", "tr3"])
        #expect(items[0].context == PlayContext(type: "album", uri: "spotify:album:al1"))
        #expect(items[2].context == nil)
        #expect(items[0].playedAt != nil)
        #expect(spotify.requests.first?.query["limit"] == "50")
    }

    @Test func pageSizeIsClampedToSpotifysMaximum() async throws {
        spotify.stub("GET", "me/player/recently-played", json: #"{"items": []}"#)

        _ = try await spotify.api.recentlyPlayed(limit: 500)

        #expect(spotify.requests.first?.query["limit"] == "50")
    }

    @Test func containsSendsURIsAndReadsBooleans() async throws {
        spotify.stub("GET", "me/library/contains", json: "[true, false]")

        let answers = try await spotify.api.libraryContains(["spotify:track:a", "spotify:album:b"])

        #expect(answers == [true, false])
        let request = try #require(spotify.requests.first)
        #expect(request.query["uris"] == "spotify:track:a,spotify:album:b")
        // Colons stay readable and commas separate, as Spotify's examples show.
        #expect(request.url.absoluteString.contains("uris=spotify:track:a,spotify:album:b"))
    }

    @Test func saveAndRemoveUseTheGenericLibraryEndpoint() async throws {
        spotify.stub("PUT", "me/library", .json("", status: 200))
        spotify.stub("DELETE", "me/library", .json("", status: 200))

        try await spotify.api.saveToLibrary(["spotify:track:a", "spotify:show:b"])
        try await spotify.api.removeFromLibrary(["spotify:artist:c"])

        let put = try #require(spotify.requests("PUT", "me/library").first)
        #expect(put.query["uris"] == "spotify:track:a,spotify:show:b")
        let delete = try #require(spotify.requests("DELETE", "me/library").first)
        #expect(delete.query["uris"] == "spotify:artist:c")
    }

    @Test func emptyListsSendNothing() async throws {
        #expect(try await spotify.api.libraryContains([]) == [])
        try await spotify.api.saveToLibrary([])
        try await spotify.api.removeFromLibrary([])

        #expect(spotify.requests.isEmpty)
    }
}
