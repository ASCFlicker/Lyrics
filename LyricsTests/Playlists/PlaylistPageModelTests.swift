import Foundation
import Testing
@testable import Lyrics

@MainActor
@Suite("Playlist page")
struct PlaylistPageModelTests {
    let spotify = StubSpotify()

    init() {
        spotify.stub("GET", "me", json: PlaylistJSON.me)
    }

    // MARK: Loading

    @Test func ownPlaylistShowsEveryEntryAndCanBeEdited() async throws {
        spotify.stub("GET", "playlists/pl1", fixture: "playlist_owned")
        let model = spotify.playlistPage()

        await model.loadIfNeeded()

        #expect(model.state == .loaded(.visible))
        // The removed song keeps its place, so rows match playlist positions.
        #expect(model.entries.count == 4)
        #expect(model.entries[2].item.item == nil)
        #expect(model.total == 4)
        #expect(model.canEditSongs)
        #expect(model.canEditDetails)
        #expect(model.loadedDurationMs == 187_000 + 1_800_000 + 120_000)
        #expect(!model.hasMore)
        // Songs came with the playlist, so no separate items request.
        #expect(spotify.requests("GET", "playlists/pl1/items").isEmpty)
    }

    @Test func someoneElsesPlaylistShowsItsDetailsWithoutAnError() async throws {
        spotify.stub("GET", "playlists/pl9", fixture: "playlist_not_owned")
        let model = spotify.playlistPage("pl9")

        await model.loadIfNeeded()

        #expect(model.state == .loaded(.hiddenBySpotify))
        #expect(model.playlist?.name == "Their Playlist")
        #expect(model.entries.isEmpty)
        #expect(!model.canEditSongs)
        #expect(!model.canEditDetails)
        // Doesn't ask for songs Spotify won't share.
        #expect(spotify.requests("GET", "playlists/pl9/items").isEmpty)
    }

    @Test func aCountWithoutSongsCountsAsHidden() async throws {
        spotify.stub("GET", "playlists/pl9", json: PlaylistJSON.playlist(id: "pl9", owner: "someone", items: #"{"href": "x", "total": 12}"#))
        let model = spotify.playlistPage("pl9")

        await model.loadIfNeeded()

        #expect(model.state == .loaded(.hiddenBySpotify))
        #expect(model.total == 12)
    }

    @Test func ownPlaylistWithoutSongsInTheResponseFetchesThem() async throws {
        spotify.stub("GET", "playlists/pl1", json: PlaylistJSON.playlist(items: nil))
        spotify.stub("GET", "playlists/pl1/items", json: PlaylistJSON.page(["a", "b"]))
        let model = spotify.playlistPage()

        await model.loadIfNeeded()

        #expect(model.state == .loaded(.visible))
        #expect(model.entries.compactMap(\.item.track?.id) == ["a", "b"])
        #expect(spotify.requests("GET", "playlists/pl1/items").first?.query["offset"] == "0")
    }

    @Test func collaboratorsCanEditSongsButNotDetails() async throws {
        spotify.stub("GET", "playlists/pl2", json: PlaylistJSON.playlist(id: "pl2", owner: "friend", collaborative: true, items: PlaylistJSON.page(["a"])))
        let model = spotify.playlistPage("pl2")

        await model.loadIfNeeded()

        #expect(model.canEditSongs)
        #expect(!model.canEditDetails)
    }

    @Test func aFailedLoadIsAnError() async throws {
        spotify.stub("GET", "playlists/pl1", .error(500, message: "Boom"))
        let model = spotify.playlistPage()

        await model.loadIfNeeded()

        guard case .failed(let message) = model.state else {
            Issue.record("Expected a failure, got \(model.state)")
            return
        }
        #expect(message.contains("Boom"))
    }

    @Test func laterPagesStartAfterWhatsLoaded() async throws {
        spotify.stub("GET", "playlists/pl1", json: PlaylistJSON.playlist(items: PlaylistJSON.page(["a", "b", "c"], total: 5)))
        spotify.stub("GET", "playlists/pl1/items", json: PlaylistJSON.page(["d", "e"], offset: 3, total: 5))
        let model = spotify.playlistPage()
        await model.loadIfNeeded()
        #expect(model.hasMore)

        await model.loadMore(after: 2)

        #expect(model.entries.compactMap(\.item.track?.id) == ["a", "b", "c", "d", "e"])
        #expect(spotify.requests("GET", "playlists/pl1/items").first?.query["offset"] == "3")
        #expect(!model.hasMore)
        // Nothing left to ask for.
        await model.loadMore()
        #expect(spotify.requests("GET", "playlists/pl1/items").count == 1)
    }

    @Test func pagingAfterARemovalCountsWhatsLeft() async throws {
        spotify.stub("GET", "playlists/pl1", json: PlaylistJSON.playlist(items: PlaylistJSON.page(["a", "b", "c"], total: 5)))
        spotify.stub("DELETE", "playlists/pl1/items", .json(#"{"snapshot_id": "snap2"}"#))
        spotify.stub("GET", "playlists/pl1/items", json: PlaylistJSON.page(["d", "e"], offset: 2, total: 4))
        let model = spotify.playlistPage()
        await model.loadIfNeeded()

        model.remove(at: [0])
        await model.finishEdits()
        await model.loadMore()

        // Spotify's positions shifted by one, and so did the next page's offset.
        #expect(spotify.requests("GET", "playlists/pl1/items").first?.query["offset"] == "2")
        #expect(model.entries.compactMap(\.item.track?.id) == ["b", "c", "d", "e"])
    }

    // MARK: Playing

    @Test func playingFromARowUsesItsPosition() async throws {
        spotify.stub("GET", "playlists/pl1", fixture: "playlist_owned")
        spotify.stub("PUT", "me/player/play", .noContent)
        let model = spotify.playlistPage()
        await model.loadIfNeeded()

        await model.play(at: 3)

        let json = try #require(spotify.requests("PUT", "me/player/play").first?.json)
        #expect(json["context_uri"] as? String == "spotify:playlist:pl1")
        #expect((json["offset"] as? [String: Int]) == ["position": 3])
    }

    @Test func unavailableRowsDontPlay() async throws {
        spotify.stub("GET", "playlists/pl1", fixture: "playlist_owned")
        let model = spotify.playlistPage()
        await model.loadIfNeeded()

        await model.play(at: 2)
        await model.play(at: 99)

        #expect(spotify.requests("PUT", "me/player/play").isEmpty)
    }

    @Test func playAndShufflePlayTheWholePlaylist() async throws {
        spotify.stub("GET", "playlists/pl1", fixture: "playlist_owned")
        spotify.stub("PUT", "me/player/play", .noContent)
        spotify.stub("PUT", "me/player/shuffle", .noContent)
        let model = spotify.playlistPage()
        await model.loadIfNeeded()

        await model.play()
        await model.shuffle()

        let plays = spotify.requests("PUT", "me/player/play").compactMap(\.json)
        #expect(plays.count == 2)
        #expect(plays.allSatisfy { $0["context_uri"] as? String == "spotify:playlist:pl1" && $0["offset"] == nil })
        #expect(spotify.requests("PUT", "me/player/shuffle").first?.query["state"] == "true")
    }

    // MARK: Editing

    @Test func removingASongRemovesEveryCopy() async throws {
        spotify.stub("GET", "playlists/pl1", json: PlaylistJSON.playlist(items: PlaylistJSON.page(["a", "b", "a", "c"])))
        spotify.stub("DELETE", "playlists/pl1/items", .json(#"{"snapshot_id": "snap2"}"#))
        let model = spotify.playlistPage()
        await model.loadIfNeeded()

        model.remove(at: [2])
        // Shown straight away, before Spotify answers.
        #expect(model.entries.compactMap(\.item.track?.id) == ["b", "c"])
        #expect(model.total == 2)
        await model.finishEdits()

        let json = try #require(spotify.requests("DELETE", "playlists/pl1/items").first?.json)
        #expect((json["items"] as? [[String: String]]) == [["uri": "spotify:track:a"]])
        #expect(json["snapshot_id"] as? String == "snap1")
        #expect(model.playlist?.snapshotID == "snap2")
    }

    @Test func localFilesAndRemovedSongsStay() async throws {
        spotify.stub("GET", "playlists/pl1", fixture: "playlist_owned")
        let model = spotify.playlistPage()
        await model.loadIfNeeded()

        model.remove(at: [2, 3])
        await model.finishEdits()

        #expect(model.entries.count == 4)
        #expect(spotify.requests("DELETE", "playlists/pl1/items").isEmpty)
    }

    @Test func someoneElsesPlaylistCantBeChanged() async throws {
        spotify.stub("GET", "playlists/pl3", json: PlaylistJSON.playlist(id: "pl3", owner: "someone", items: PlaylistJSON.page(["a", "b"])))
        let model = spotify.playlistPage("pl3")
        await model.loadIfNeeded()

        model.remove(at: [0])
        model.move(from: [0], to: 2)
        await model.finishEdits()

        #expect(model.entries.compactMap(\.item.track?.id) == ["a", "b"])
        #expect(spotify.requests.allSatisfy { $0.method == "GET" })
    }

    @Test func movesAreSentInOrderWithTheLatestSnapshot() async throws {
        spotify.stub("GET", "playlists/pl1", json: PlaylistJSON.playlist(items: PlaylistJSON.page(["a", "b", "c", "d"])))
        spotify.stub("PUT", "playlists/pl1/items", .json(#"{"snapshot_id": "snap2"}"#), .json(#"{"snapshot_id": "snap3"}"#))
        let model = spotify.playlistPage()
        await model.loadIfNeeded()

        // Drag "a" down below "c", then "d" to the top.
        model.move(from: [0], to: 3)
        model.move(from: [3], to: 0)
        await model.finishEdits()

        #expect(model.entries.compactMap(\.item.track?.id) == ["d", "b", "c", "a"])
        let bodies = spotify.requests("PUT", "playlists/pl1/items").compactMap(\.json)
        #expect(bodies.count == 2)
        #expect(bodies[0]["range_start"] as? Int == 0)
        #expect(bodies[0]["insert_before"] as? Int == 3)
        #expect(bodies[0]["snapshot_id"] as? String == "snap1")
        #expect(bodies[1]["range_start"] as? Int == 3)
        #expect(bodies[1]["insert_before"] as? Int == 0)
        #expect(bodies[1]["snapshot_id"] as? String == "snap2")
        #expect(model.playlist?.snapshotID == "snap3")
    }

    @Test func movesThatChangeNothingArentSent() async throws {
        spotify.stub("GET", "playlists/pl1", json: PlaylistJSON.playlist(items: PlaylistJSON.page(["a", "b"])))
        let model = spotify.playlistPage()
        await model.loadIfNeeded()

        model.move(from: [0], to: 0)
        model.move(from: [0], to: 1)
        await model.finishEdits()

        #expect(spotify.requests("PUT", "playlists/pl1/items").isEmpty)
    }

    @Test func aFailedMoveIsUndoneAndReported() async throws {
        spotify.stub("GET", "playlists/pl1", json: PlaylistJSON.playlist(items: PlaylistJSON.page(["a", "b", "c"])))
        spotify.stub("PUT", "playlists/pl1/items", .error(500, message: "Nope"))
        let model = spotify.playlistPage()
        await model.loadIfNeeded()

        model.move(from: [0], to: 3)
        await model.finishEdits()

        #expect(model.entries.compactMap(\.item.track?.id) == ["a", "b", "c"])
        #expect(model.editError?.contains("Nope") == true)
        // Reloaded in case Spotify applied part of it.
        #expect(spotify.requests("GET", "playlists/pl1").count == 2)
    }

    @Test func detailsSendOnlyWhatChanged() async throws {
        spotify.stub("GET", "playlists/pl1", fixture: "playlist_owned")
        spotify.stub("PUT", "playlists/pl1", .noContent)
        let model = spotify.playlistPage()
        await model.loadIfNeeded()

        let saved = await model.updateDetails(name: "  Night Drive ", description: "Songs for the drive", isPublic: true)

        #expect(saved)
        let json = try #require(spotify.requests("PUT", "playlists/pl1").first?.json)
        #expect(json as NSDictionary == ["name": "Night Drive", "public": true] as NSDictionary)
        #expect(model.playlist?.name == "Night Drive")
        #expect(model.playlist?.isPublic == true)
    }

    @Test func unchangedDetailsArentSent() async throws {
        spotify.stub("GET", "playlists/pl1", fixture: "playlist_owned")
        let model = spotify.playlistPage()
        await model.loadIfNeeded()

        let saved = await model.updateDetails(name: "Road Trip", description: "Songs for the drive", isPublic: false)

        #expect(saved)
        #expect(spotify.requests("PUT", "playlists/pl1").isEmpty)
    }

    @Test func aFailedDetailsChangeIsReported() async throws {
        spotify.stub("GET", "playlists/pl1", fixture: "playlist_owned")
        spotify.stub("PUT", "playlists/pl1", .error(403, message: "Not yours"))
        let model = spotify.playlistPage()
        await model.loadIfNeeded()

        let saved = await model.updateDetails(name: "Other", description: "", isPublic: false)

        #expect(!saved)
        #expect(model.playlist?.name == "Road Trip")
        #expect(model.editError?.contains("Not yours") == true)
    }

    @Test func songsAddedElsewhereReloadThePage() async throws {
        let service = spotify.playlistService()
        spotify.stub("POST", "playlists/pl1/items", .json(#"{"snapshot_id": "snap2"}"#, status: 201))

        try await service.add(uris: ["spotify:track:x"], to: "pl1")

        #expect(service.changes["pl1"] == 1)
        #expect(spotify.requests("POST", "playlists/pl1/items").first?.json?["uris"] as? [String] == ["spotify:track:x"])
    }

    @Test func interruptedFallbackItemsDoesNotMarkOwnPlaylistHidden() async throws {
        spotify.stub("GET", "playlists/pl1", json: PlaylistJSON.playlist(items: nil))
        spotify.stub("GET", "playlists/pl1/items", .failure(.cancelled), .json(PlaylistJSON.page(["a", "b"])))
        let model = spotify.playlistPage()

        await model.loadIfNeeded()
        #expect(model.state == .idle)
        #expect(model.playlist == nil)

        await model.loadIfNeeded()
        #expect(model.state == .loaded(.visible))
        #expect(model.entries.compactMap(\.item.track?.id) == ["a", "b"])
    }

    @Test func failedFallbackItemsShowsErrorInsteadOfHidden() async throws {
        spotify.stub("GET", "playlists/pl1", json: PlaylistJSON.playlist(items: nil))
        spotify.stub("GET", "playlists/pl1/items", .error(500, message: "Down"))
        let model = spotify.playlistPage()

        await model.loadIfNeeded()

        guard case .failed(let message) = model.state else {
            Issue.record("Expected a failure, got \(model.state)")
            return
        }
        #expect(message.contains("Down"))
        #expect(model.playlist == nil)
    }

    @Test func queuedEditAfterFailedEditIsDropped() async throws {
        spotify.stub("GET", "playlists/pl1", json: PlaylistJSON.playlist(items: PlaylistJSON.page(["a", "b", "c", "d"])))
        spotify.stub("PUT", "playlists/pl1/items", .error(500, message: "Nope"))
        let model = spotify.playlistPage()
        await model.loadIfNeeded()

        model.move(from: [0], to: 3)
        model.move(from: [3], to: 0)
        await model.finishEdits()

        #expect(spotify.requests("PUT", "playlists/pl1/items").count == 1)
        #expect(model.entries.compactMap(\.item.track?.id) == ["a", "b", "c", "d"])
    }

    @Test func nilVisibilityIsNotSentWhenLeavingPublicOff() async throws {
        let playlist = PlaylistJSON.playlist(items: PlaylistJSON.page(["a"]))
            .replacingOccurrences(of: #""public": false"#, with: #""public": null"#)
        spotify.stub("GET", "playlists/pl1", json: playlist)
        spotify.stub("PUT", "playlists/pl1", .noContent)
        let model = spotify.playlistPage()
        await model.loadIfNeeded()
        #expect(model.playlist?.isPublic == nil)

        let saved = await model.updateDetails(name: "Renamed", description: "Songs", isPublic: false)

        #expect(saved)
        let json = try #require(spotify.requests("PUT", "playlists/pl1").first?.json)
        #expect(json as NSDictionary == ["name": "Renamed"] as NSDictionary)
    }

    @Test func editMadeWhileARefreshWaitsStillGoesOut() async throws {
        spotify.stub("GET", "playlists/pl1", json: PlaylistJSON.playlist(items: PlaylistJSON.page(["a", "b", "c"])))
        spotify.stub("DELETE", "playlists/pl1/items", .json(#"{"snapshot_id": "snap2"}"#), .json(#"{"snapshot_id": "snap3"}"#))
        let model = spotify.playlistPage()
        await model.loadIfNeeded()

        await spotify.tokens.hold()
        model.remove(at: [0])
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })

        // A pull to refresh waits for that removal; another removal comes in meanwhile.
        let refresh = Task { await model.reload() }
        for _ in 0..<5 {
            await Task.yield()
        }
        model.remove(at: [0])

        await spotify.tokens.releaseAll()
        await refresh.value
        await model.finishEdits()

        let removed = spotify.requests("DELETE", "playlists/pl1/items").compactMap { $0.json?["items"] as? [[String: String]] }
        #expect(removed == [[["uri": "spotify:track:a"]], [["uri": "spotify:track:b"]]])
        #expect(model.editError == nil)
    }
}
