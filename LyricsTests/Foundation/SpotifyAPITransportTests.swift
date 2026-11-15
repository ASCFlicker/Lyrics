import Foundation
import Testing
@testable import Lyrics

@Suite("SpotifyAPI transport")
struct SpotifyAPITransportTests {
    let spotify = StubSpotify()

    @Test func getDecodesPlaylistsPageOne() async throws {
        spotify.stub("GET", "me/playlists", fixture: "playlists_page")

        let page: Page<SimplifiedPlaylist>? = try await spotify.api.get(
            "me/playlists",
            query: [URLQueryItem(name: "limit", value: "2")]
        )

        let playlists = try #require(page)
        #expect(playlists.items.map(\.name) == ["Road Trip", "Shared Mix"])
        #expect(playlists.total == 3)
        #expect(playlists.hasMore)
        let request = try #require(spotify.requests.first)
        #expect(request.query["limit"] == "2")
        #expect(request.headers["Authorization"] == "Bearer test-token")
    }

    @Test func nextPageFollowsTheNextURL() async throws {
        spotify.stub("GET", "me/playlists", fixture: "playlists_page")
        let first: Page<SimplifiedPlaylist> = try #require(try await spotify.api.get("me/playlists"))
        spotify.stub("GET", "me/playlists", fixture: "playlists_page2")

        let second = try #require(try await spotify.api.nextPage(after: first))

        #expect(second.items.map(\.id) == ["pl3"])
        #expect(spotify.requests.last?.query["offset"] == "2")
        #expect(try await spotify.api.nextPage(after: second) == nil)
    }

    @Test func emptyBodyDecodesToNil() async throws {
        spotify.stub("GET", "me/player/currently-playing", .noContent)
        let playing = try await spotify.api.currentlyPlaying()
        #expect(playing == nil)
    }

    @Test func queryValuesArePercentEncoded() {
        let url = SpotifyAPI.url(for: "search", query: [
            URLQueryItem(name: "q", value: "AC/DC + friends & co=1"),
            URLQueryItem(name: "type", value: "track,artist")
        ])
        #expect(url.absoluteString == "https://api.spotify.com/v1/search?q=AC%2FDC%20%2B%20friends%20%26%20co%3D1&type=track,artist")
    }

    @Test func seekSendsPositionAsQuery() async throws {
        spotify.stub("PUT", "me/player/seek", .noContent)
        try await spotify.api.seek(to: -5)
        #expect(spotify.requests.first?.query["position_ms"] == "0")
    }

    @Test func playSendsOnlyTheFieldsThatAreSet() async throws {
        spotify.stub("PUT", "me/player/play", .noContent)

        try await spotify.api.play(contextURI: "spotify:album:al1", offset: .uri("spotify:track:tr2"), deviceID: "dev1")

        let request = try #require(spotify.requests.first)
        #expect(request.query["device_id"] == "dev1")
        #expect(request.headers["Content-Type"] == "application/json")
        let json = try #require(request.json)
        #expect(json["context_uri"] as? String == "spotify:album:al1")
        #expect((json["offset"] as? [String: String]) == ["uri": "spotify:track:tr2"])
        #expect(json["uris"] == nil)
        #expect(json["position_ms"] == nil)
    }

    @Test func sendWithJSONBody() async throws {
        struct Body: Encodable { let name: String }
        spotify.stub("POST", "me/playlists", json: #"{"id": "new"}"#, status: 201)

        let data = try await spotify.api.send("POST", "me/playlists", json: Body(name: "New"))

        #expect(String(decoding: data, as: UTF8.self).contains("new"))
        #expect(spotify.requests.first?.json?["name"] as? String == "New")
    }

    @Test func bodylessPutSendsNoJSON() async throws {
        spotify.stub("PUT", "me/player/pause", .noContent)
        try await spotify.api.pause()
        let request = try #require(spotify.requests.first)
        // URLProtocol hands an empty body over as `nil`.
        #expect((request.body ?? Data()).isEmpty)
        #expect(request.headers["Content-Type"] == nil)
    }

    // MARK: Errors

    @Test func unauthorizedInvalidatesTheToken() async throws {
        spotify.stub("GET", "me", .error(401, message: "The access token expired"))

        await #expect(throws: SpotifyAPIError.unauthorized) {
            _ = try await spotify.api.currentUser()
        }
        #expect(await spotify.tokens.invalidated == ["test-token"])
    }

    @Test func rateLimitBlocksFurtherRequestsUntilRetryAfter() async throws {
        spotify.stub("GET", "me", .rateLimited(retryAfter: 30))

        await #expect(throws: SpotifyAPIError.rateLimited(seconds: 30)) {
            _ = try await spotify.api.currentUser()
        }
        // The next request fails without reaching Spotify.
        await #expect(throws: SpotifyAPIError.self) {
            _ = try await spotify.api.currentUser()
        }
        #expect(spotify.requests.count == 1)
    }

    @Test(arguments: [
        ("NO_ACTIVE_DEVICE", SpotifyAPIError.noActiveDevice),
        ("PREMIUM_REQUIRED", SpotifyAPIError.premiumRequired)
    ])
    func playerReasonsMapToErrors(reason: String, expected: SpotifyAPIError) async throws {
        spotify.stub("PUT", "me/player/play", .error(403, reason: reason))
        await #expect(throws: expected) {
            try await spotify.api.play()
        }
    }

    @Test func noActiveDeviceInTheMessageAlone() async throws {
        spotify.stub("PUT", "me/player/play", .error(404, message: "Player command failed: No active device found"))
        await #expect(throws: SpotifyAPIError.noActiveDevice) {
            try await spotify.api.play()
        }
    }

    @Test func otherErrorsKeepStatusAndMessage() async throws {
        spotify.stub("GET", "playlists/x", .error(403, message: "Forbidden"))
        await #expect(throws: SpotifyAPIError.server(403, "Forbidden")) {
            let _: Playlist? = try await spotify.api.get("playlists/x")
        }
    }

    @Test func tokenFailureSendsNothing() async throws {
        await spotify.tokens.fail(with: AuthError.missingToken)
        await #expect(throws: AuthError.self) {
            _ = try await spotify.api.currentUser()
        }
        #expect(spotify.requests.isEmpty)
    }
}
