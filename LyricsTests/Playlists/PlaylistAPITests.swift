import Foundation
import Testing
@testable import Lyrics

@Suite("Playlist endpoints")
struct PlaylistAPITests {
    let spotify = StubSpotify()

    @Test func itemsArePagedByOffset() async throws {
        spotify.stub("GET", "playlists/pl1/items", json: PlaylistJSON.page(["a", "b"], offset: 50, total: 52))

        let page = try #require(try await spotify.api.playlistItems(id: "pl1", offset: 50))

        #expect(page.items.compactMap(\.track?.id) == ["a", "b"])
        let request = try #require(spotify.requests.first)
        #expect(request.query["offset"] == "50")
        #expect(request.query["limit"] == String(SpotifyAPI.playlistPageLimit))
    }

    @Test func createPostsToMePlaylists() async throws {
        spotify.stub("POST", "me/playlists", json: PlaylistJSON.playlist(id: "new1", items: #"{"href": "x", "total": 0}"#), status: 201)

        let playlist = try await spotify.api.createPlaylist(PlaylistDetailsChange(name: "Mix", description: nil, isPublic: false))

        #expect(playlist.id == "new1")
        let json = try #require(spotify.requests.first?.json)
        #expect(json["name"] as? String == "Mix")
        #expect(json["public"] as? Bool == false)
        // Unset fields aren't sent as nulls.
        #expect(json.keys.contains("description") == false)
    }

    @Test func detailsChangeSendsOnlyWhatChanged() async throws {
        spotify.stub("PUT", "playlists/pl1", .noContent)

        try await spotify.api.updatePlaylistDetails(id: "pl1", PlaylistDetailsChange(description: "New words"))

        let json = try #require(spotify.requests.first?.json)
        #expect(json as NSDictionary == ["description": "New words"] as NSDictionary)
    }

    @Test func addingManySongsIsSplitIntoRequestsOf100() async throws {
        spotify.stub("POST", "playlists/pl1/items", .json(#"{"snapshot_id": "s1"}"#, status: 201), .json(#"{"snapshot_id": "s2"}"#, status: 201))
        let uris = (0..<150).map { "spotify:track:\($0)" }

        let snapshot = try await spotify.api.addToPlaylist(id: "pl1", uris: uris, position: 3)

        #expect(snapshot == "s2")
        let bodies = spotify.requests.compactMap(\.json)
        #expect(bodies.count == 2)
        #expect((bodies[0]["uris"] as? [String])?.count == 100)
        #expect((bodies[1]["uris"] as? [String])?.first == "spotify:track:100")
        // The second chunk goes after the first.
        #expect(bodies[0]["position"] as? Int == 3)
        #expect(bodies[1]["position"] as? Int == 103)
    }

    @Test func removeSendsItemsAndSnapshot() async throws {
        spotify.stub("DELETE", "playlists/pl1/items", .json(#"{"snapshot_id": "snap2"}"#))

        let snapshot = try await spotify.api.removeFromPlaylist(id: "pl1", uris: ["spotify:track:a"], snapshotID: "snap1")

        #expect(snapshot == "snap2")
        let json = try #require(spotify.requests.first?.json)
        #expect((json["items"] as? [[String: String]]) == [["uri": "spotify:track:a"]])
        #expect(json["snapshot_id"] as? String == "snap1")
    }

    @Test func reorderSendsRangeAndSnapshot() async throws {
        spotify.stub("PUT", "playlists/pl1/items", .json(#"{"snapshot_id": "snap2"}"#))

        let snapshot = try await spotify.api.reorderPlaylist(id: "pl1", rangeStart: 4, rangeLength: 2, insertBefore: 0, snapshotID: "snap1")

        #expect(snapshot == "snap2")
        let json = try #require(spotify.requests.first?.json)
        #expect(json["range_start"] as? Int == 4)
        #expect(json["range_length"] as? Int == 2)
        #expect(json["insert_before"] as? Int == 0)
        #expect(json["snapshot_id"] as? String == "snap1")
    }

    @Test func playlistsOfCurrentUserDecode() async throws {
        spotify.stub("GET", "me/playlists", fixture: "playlists_page")

        let page = try #require(try await spotify.api.playlistsOfCurrentUser(offset: 0))

        #expect(page.items.map(\.id) == ["pl1", "pl2"])
        #expect(spotify.requests.first?.query["offset"] == "0")
    }
}

@Suite("Playlist models")
struct PlaylistModelTests {
    @Test func descriptionsLoseTheirHTML() {
        #expect(SimplifiedPlaylist.plainText(fromHTML: "Rock &amp; roll, it&#x27;s <a href=\"spotify:x\">here</a>&#39;s") == "Rock & roll, it's here's")
        #expect(SimplifiedPlaylist.plainText(fromHTML: "&amp;lt; stays escaped") == "&lt; stays escaped")
        #expect(SimplifiedPlaylist.plainText(fromHTML: "  ") == "")
    }

    @Test func removedSongsAndLocalFilesCantBeRemoved() throws {
        let playlist = try Fixtures.decode(Playlist.self, from: "playlist_owned")
        let items = try #require(playlist.items?.items)

        #expect(items.map(\.removableURI) == ["spotify:track:tr1", "spotify:episode:ep1", nil, nil])
    }

    @Test func openInSpotifyLinks() throws {
        let playlist = try Fixtures.decode(Playlist.self, from: "playlist_not_owned").playlist

        #expect(playlist.spotifyAppURL?.absoluteString == "spotify:playlist:pl9")
        #expect(playlist.webURL?.absoluteString == "https://open.spotify.com/playlist/pl9")
    }

    @Test func ownershipAndEditing() throws {
        let owned = try Fixtures.decode(Playlist.self, from: "playlist_owned").playlist
        #expect(owned.isOwned(byUserID: "me"))
        #expect(!owned.isOwned(byUserID: nil))

        let page = try Fixtures.decode(Page<SimplifiedPlaylist>.self, from: "playlists_page")
        let collaborative = try #require(page.items.first { $0.id == "pl2" })
        #expect(collaborative.isEditable(byUserID: "me"))
        #expect(!collaborative.isOwned(byUserID: "me"))
    }

    @MainActor @Test func totalLength() {
        #expect(PlaylistView.formatTotal(ms: 48 * 60_000) == "48 min")
        #expect(PlaylistView.formatTotal(ms: 130 * 60_000) == "2 hr 10 min")
        #expect(PlaylistView.formatTotal(ms: 1000) == "1 min")
        // As on album pages.
        #expect(PlaylistView.formatTotal(ms: 60 * 60_000) == "1 hr")
        #expect(PlaylistView.formatTotal(ms: 60 * 60_000) == AlbumPageModel.formatTotal(ms: 60 * 60_000))
    }
}
