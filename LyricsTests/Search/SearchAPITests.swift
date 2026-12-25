import Foundation
import Testing
@testable import Lyrics

@Suite("Search API and results")
struct SearchAPITests {
    let spotify = StubSpotify()

    @Test func searchesEveryTypeTenAtATime() async throws {
        spotify.stub("GET", "search", fixture: "search_empty")

        _ = try await spotify.api.search("night & day+")

        let request = try #require(spotify.requests.first)
        #expect(request.path == "search")
        #expect(request.query["q"] == "night & day+")
        #expect(request.query["type"] == "track,artist,album,playlist,show,episode")
        #expect(request.query["limit"] == "10")
        #expect(request.query["offset"] == "0")
        // `&` and `+` are encoded, so Spotify doesn't split the query or read a space.
        #expect(request.url.absoluteString.contains("q=night%20%26%20day%2B"))
    }

    @Test func limitIsCappedAtDevelopmentModesTen() async throws {
        spotify.stub("GET", "search", fixture: "search_empty")

        _ = try await spotify.api.search("night", types: [.track], limit: 50, offset: 20)

        let request = try #require(spotify.requests.first)
        #expect(request.query["type"] == "track")
        #expect(request.query["limit"] == "10")
        #expect(request.query["offset"] == "20")
    }

    @Test func decodesEveryTypeAndDropsNulls() async throws {
        spotify.stub("GET", "search", fixture: "search_all")

        let results = try await spotify.api.search("night")

        #expect(!results.isEmpty)
        #expect(results.typesFound == SearchType.allCases)
        #expect(results[.track].items.map(\.id) == ["spotify:track:tr1", "spotify:track:tr9"])
        #expect(results[.track].total == 25)
        #expect(results[.track].hasMore)
        #expect(results[.track].nextOffset == 10)
        #expect(results[.artist].items.map(\.title) == ["The Testers"])
        #expect(results[.artist].nextOffset == nil)
        #expect(results[.album].items.map(\.title) == ["Night Single"])
        // Spotify sends `null` for some playlists in search; they're skipped.
        #expect(results[.playlist].items.map(\.title) == ["Night Mix"])
        #expect(results[.show].items.map(\.title) == ["Night Talk"])
        #expect(results[.episode].items.map(\.title) == ["First Night"])
    }

    @Test func emptyResults() async throws {
        spotify.stub("GET", "search", fixture: "search_empty")

        let results = try await spotify.api.search("zzzzqx")

        #expect(results.isEmpty)
        #expect(results.typesFound.isEmpty)
        #expect(results[.track] == .empty)
    }

    @Test func invalidPaginationCannotRepeatOrOverflow() {
        for (offset, limit) in [(10, 0), (-1, 10), (10, -1), (10, Int.max), (Int.max, 1)] {
            let page = SearchPage(items: [], offset: offset, limit: limit, total: nil, hasMore: true)
            #expect(page.nextOffset == nil)
        }
    }

    @Test func pagingStopsAtSpotifysOffsetCeiling() {
        let page = SearchPage(items: [], offset: 990, limit: 10, total: 5000, hasMore: true)
        #expect(page.nextOffset == nil)

        let earlier = SearchPage(items: [], offset: 980, limit: 10, total: 5000, hasMore: true)
        #expect(earlier.nextOffset == 990)
    }

    @Test func rateLimitErrorComesFromTheTransport() async {
        spotify.stub("GET", "search", .rateLimited(retryAfter: 7))

        await #expect(throws: SpotifyAPIError.rateLimited(seconds: 7)) {
            try await spotify.api.search("night")
        }
    }
}

@MainActor
@Suite("Search results")
struct SearchItemTests {
    let spotify = StubSpotify()

    func results() async throws -> SearchResults {
        spotify.stub("GET", "search", fixture: "search_all")
        return try await spotify.api.search("night")
    }

    func makePlayService() -> PlayService {
        PlayService(api: spotify.api) {}
    }

    @Test func subtitlesSayWhatEachResultIs() async throws {
        let results = try await results()

        #expect(results[.track].items[0].subtitle == "The Testers")
        #expect(results[.artist].items[0].subtitle == "Artist")
        #expect(results[.album].items[0].subtitle == "Single · The Testers")
        #expect(results[.playlist].items[0].subtitle == "Playlist · Someone")
        #expect(results[.show].items[0].subtitle == "Podcast · Night Media")
        #expect(results[.episode].items[0].subtitle.hasPrefix("Episode · "))
    }

    @Test func artistsAlbumsAndPlaylistsOpenTheirPages() async throws {
        let results = try await results()

        #expect(results[.artist].items[0].route == .artist(id: "ar1"))
        #expect(results[.album].items[0].route == .album(id: "al2"))
        #expect(results[.playlist].items[0].route == .playlist(id: "pl9"))
        #expect(results[.track].items[0].route == nil)
        #expect(results[.show].items[0].route == nil)
        #expect(results[.episode].items[0].route == nil)
        #expect(results[.artist].items[0].isRound)
    }

    @Test func aSongPlaysInItsAlbumFromThatSong() async throws {
        let track = try await results()[.track].items[0]
        spotify.stub("PUT", "me/player/play", .noContent)

        await track.play(with: makePlayService())

        let json = try #require(spotify.requests("PUT", "me/player/play").first?.json)
        #expect(json["context_uri"] as? String == "spotify:album:al1")
        #expect((json["offset"] as? [String: String]) == ["uri": "spotify:track:tr1"])
        #expect(json["uris"] == nil)
    }

    @Test func aSongWithoutAnAlbumLinkPlaysOnItsOwn() async throws {
        let track = try await results()[.track].items[1]
        spotify.stub("PUT", "me/player/play", .noContent)

        await track.play(with: makePlayService())

        let json = try #require(spotify.requests("PUT", "me/player/play").first?.json)
        #expect(json["uris"] as? [String] == ["spotify:track:tr9"])
        #expect(json["context_uri"] == nil)
    }

    @Test func podcastsAndEpisodesPlayDirectly() async throws {
        let results = try await results()
        spotify.stub("PUT", "me/player/play", .noContent)
        let service = makePlayService()

        await results[.show].items[0].play(with: service)
        await results[.episode].items[0].play(with: service)

        let bodies = spotify.requests("PUT", "me/player/play").compactMap(\.json)
        #expect(bodies.count == 2)
        #expect(bodies[0]["context_uri"] as? String == "spotify:show:sh1")
        #expect(bodies[1]["uris"] as? [String] == ["spotify:episode:ep1"])
    }
}
