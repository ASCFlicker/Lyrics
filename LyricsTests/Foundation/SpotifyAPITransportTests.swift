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

    /// The sign-in goes along with every request.
    @Test(arguments: ["https://example.com/v1/me/playlists?offset=2", "http://api.spotify.com/v1/me/playlists?offset=2"])
    func onlySpotifyIsAskedForTheNextPage(next: String) async throws {
        let url = try #require(URL(string: next))
        await #expect(throws: SpotifyAPIError.self) {
            let _: Page<SimplifiedPlaylist>? = try await spotify.api.get(url: url)
        }
        #expect(spotify.requests.isEmpty)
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

    @Test func anExpiredTokenIsReplacedAndTheRequestSentAgain() async throws {
        spotify.stub("GET", "me", .error(401), .json(#"{"id": "me"}"#))
        spotify.stub("POST", "me/player/next", .error(401), .noContent)

        #expect(try await spotify.api.currentUser()?.id == "me")
        try await spotify.api.next()

        #expect(spotify.requests("GET", "me").count == 2)
        #expect(spotify.requests("POST", "me/player/next").count == 2)
        #expect(await spotify.tokens.invalidated.count == 2)
    }

    @Test func unauthorizedCommandIsNeverRetriedOnAnotherAccount() async {
        spotify.stub("POST", "me/player/next", .error(401), .noContent)
        await spotify.tokens.hold(after: 1)
        let send = Task { try await spotify.api.next() }
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })
        await spotify.tokens.switchAccount()
        await spotify.tokens.releaseAll()
        await #expect(throws: CancellationError.self) { try await send.value }
        #expect(spotify.requests("POST", "me/player/next").count == 1)
    }

    @Test(arguments: ["nan", "-1", "inf", "1e100"])
    func malformedRetryDelayUsesTheDefault(_ value: String) async {
        spotify.stub("GET", "me", StubResponse(status: 429, headers: ["Retry-After": value]))
        await #expect(throws: SpotifyAPIError.rateLimited(seconds: 5)) {
            _ = try await spotify.api.currentUser()
        }
    }

    @Test func aNewRateLimitAlsoAppliesToRequestsWaitingForTokens() async {
        spotify.stub("GET", "me", .noContent)
        spotify.stub("GET", "me/player", .rateLimited(retryAfter: 60))
        await spotify.tokens.hold()
        let waiting = Task { try await spotify.api.currentUser() }
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })
        let limited = Task { try await spotify.api.playbackState() }
        #expect(await waitUntil { await spotify.tokens.waiting == 2 })
        await spotify.tokens.releaseNewest()
        await #expect(throws: SpotifyAPIError.rateLimited(seconds: 60)) { _ = try await limited.value }
        await spotify.tokens.releaseAll()
        await #expect(throws: SpotifyAPIError.self) { _ = try await waiting.value }
        #expect(spotify.requests("GET", "me").isEmpty)
    }

    @Test func aFreshTokenRefusedTooIsLeftAlone() async throws {
        spotify.stub("POST", "me/player/next", .error(401))

        await #expect(throws: SpotifyAPIError.unauthorized) { try await spotify.api.next() }

        #expect(spotify.requests.count == 2)
        #expect(await spotify.tokens.invalidated.count == 1)
    }

    @Test func aUsedUpQuotaStopsOnlyItsOwnEndpoints() async throws {
        spotify.stub("GET", "search", .rateLimited(retryAfter: 3600, reason: "QUOTA_EXCEEDED"))
        spotify.stub("GET", "me/player", .noContent)
        func search() async throws { _ = try await spotify.api.send("GET", "search") }

        await #expect(throws: SpotifyAPIError.rateLimited(seconds: 3600)) { try await search() }

        // The player carries on; search waits.
        #expect(try await spotify.api.playbackState() == nil)
        await #expect(throws: SpotifyAPIError.self) { try await search() }
        #expect(spotify.requests("GET", "search").count == 1)
        #expect(spotify.requests("GET", "me/player").count == 1)
    }

    @Test func aShortWaitDoesntCutALongOneShort() async throws {
        spotify.stub("GET", "me", .rateLimited(retryAfter: 3600))
        spotify.stub("GET", "me/player", .rateLimited(retryAfter: 1))
        await spotify.tokens.hold()
        // Both on their way before either is answered.
        let long = Task { try? await spotify.api.currentUser() }
        let short = Task { try? await spotify.api.playbackState() }
        #expect(await waitUntil { await spotify.tokens.waiting == 2 })
        await spotify.tokens.releaseAll()
        _ = await (long.value, short.value)

        do {
            _ = try await spotify.api.devices()
            Issue.record("Still limited")
        } catch SpotifyAPIError.rateLimited(let seconds) {
            #expect(seconds > 3000)
        }
    }

    @Test(arguments: [
        ("search?q=a", "search"), ("me", "me"), ("me/player/queue", "me/player"),
        ("me/library/contains", "me/library"), ("playlists/x/items", "playlists")
    ])
    func endpointFamilies(path: String, family: String) throws {
        let url = try #require(URL(string: path, relativeTo: SpotifyAPI.baseURL))
        #expect(SpotifyAPI.family(of: url) == family)
    }

    @Test func aLongWaitIsSaidInMinutesOrHours() {
        #expect(SpotifyAPIError.wait(seconds: 0) == "1 s")
        #expect(SpotifyAPIError.wait(seconds: 45) == "45 s")
        #expect(SpotifyAPIError.wait(seconds: 700) == "12 min")
        #expect(SpotifyAPIError.wait(seconds: 40_000) == "about 11 hours")
    }

    @Test func aStalledPlayerRequestGivesUpSoon() async throws {
        spotify.stub("GET", "me/player", .noContent)
        spotify.stub("PUT", "me/player/pause", .noContent)
        spotify.stub("POST", "me/player/queue", .noContent)
        _ = try await spotify.api.playbackState()
        try await spotify.api.pause()
        try await spotify.api.addToQueue(uri: "spotify:track:a")

        // Queueing may have worked before it timed out, so it isn't hurried.
        #expect(spotify.requests.map(\.timeout) == [10, 15, 30])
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
