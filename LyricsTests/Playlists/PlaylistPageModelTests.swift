import Foundation
import Testing
@testable import Lyrics
#if os(macOS)
import AppKit
#endif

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

    @Test func ordinaryPagesKeepDuplicateAndUnavailableRowsUntilAnEmptyPageEndsTheList() async throws {
        spotify.stub("GET", "playlists/pl1", json: PlaylistJSON.playlist(items: PlaylistJSON.page(["a"], total: 8)))
        let page = #"{"items":[{"item":null},{"item":\#(PlaylistJSON.track("a"))}]}"#
        spotify.stub("GET", "playlists/pl1/items", .json(page), .json(#"{"items":[]}"#))
        let model = spotify.playlistPage()
        await model.loadIfNeeded()
        let first = try #require(model.entries.first)

        await model.loadMore()

        #expect(model.entries.map(\.item.track?.id) == ["a", nil, "a"])
        #expect(model.entries.first?.id == first.id)
        #expect(Set(model.entries.map(\.id)).count == 3)
        #expect(model.total == 8)
        await model.loadMore()
        #expect(model.total == 3)
        #expect(!model.hasMore)
        #expect(!model.loadingMoreFailed)
        #expect(spotify.requests("GET", "playlists/pl1/items").compactMap { $0.query["offset"] } == ["1", "3"])
    }

    @Test func ordinaryEmptyPageWithMoreRemainingRetriesAtTheSameOffset() async {
        spotify.stub("GET", "playlists/pl1", json: PlaylistJSON.playlist(items: PlaylistJSON.page(["a"], total: 5)))
        spotify.stub("GET", "playlists/pl1/items", .json(PlaylistJSON.page([], offset: 1, total: 5)),
                     .json(PlaylistJSON.page(["b"], offset: 1, total: 2)))
        let model = spotify.playlistPage()
        await model.loadIfNeeded()

        await model.loadMore()
        #expect(model.loadingMoreFailed)
        #expect(model.songIDs == ["a"])
        #expect(model.total == 5)

        await model.loadMore()
        #expect(!model.loadingMoreFailed)
        #expect(model.songIDs == ["a", "b"])
        #expect(model.total == 2)
        #expect(spotify.requests("GET", "playlists/pl1/items").compactMap { $0.query["offset"] } == ["1", "1"])
    }

    @Test func aPageThatFailsSaysSoUntilItsTriedAgain() async throws {
        spotify.stub("GET", "playlists/pl1", json: PlaylistJSON.playlist(items: PlaylistJSON.page(["a", "b", "c"], total: 5)))
        spotify.stub("GET", "playlists/pl1/items", .error(500), .json(PlaylistJSON.page(["d", "e"], offset: 3, total: 5)))
        let model = spotify.playlistPage()
        await model.loadIfNeeded()

        await model.loadMore(after: 2)
        #expect(model.loadingMoreFailed)
        #expect(model.entries.count == 3)

        await model.loadMore()
        #expect(!model.loadingMoreFailed)
        #expect(model.entries.count == 5)
    }

    @Test func pagingAfterARemovalCountsWhatsLeft() async throws {
        spotify.stub("GET", "playlists/pl1", json: PlaylistJSON.playlist(items: PlaylistJSON.page(["a", "b", "c"], total: 5)))
        spotify.stub("DELETE", "playlists/pl1/items", .json(#"{"snapshot_id": "snap2"}"#))
        spotify.stub("GET", "playlists/pl1/items", json: PlaylistJSON.page(["b", "c", "d", "e"], offset: 0, total: 4))
        let model = spotify.playlistPage()
        await model.loadIfNeeded()

        model.remove(at: [0])
        await model.finishEdits()
        await model.loadMore()

        // Spotify's positions shifted by one, and so did the next page's offset, which right
        // after an edit starts at the last songs there are.
        #expect(spotify.requests("GET", "playlists/pl1/items").first?.query["offset"] == "0")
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
        let playlist = StubPlaylist(spotify, songs: ["a", "b", "c", "d"])
        let model = spotify.playlistPage()
        await model.loadIfNeeded()

        // Drag "a" down below "c", then "d" to the top.
        model.move(from: [0], to: 3)
        model.move(from: [3], to: 0)
        await model.finishEdits()

        #expect(model.entries.compactMap(\.item.track?.id) == ["d", "b", "c", "a"])
        #expect(playlist.songs == ["d", "b", "c", "a"])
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

    @Test func aDragWithStalePositionsDoesntChangeOtherSongs() async {
        let playlist = StubPlaylist(spotify, songs: songs(5))
        let model = spotify.playlistPage()
        await model.loadIfNeeded()
        let displayed = model.entries
        model.remove(at: [0])
        await model.finishEdits()

        model.move(from: [4], to: 0)
        model.move(from: [3, 4], to: 0)
        model.move(from: [1], to: -1)
        model.move(from: [1], to: 5)
        // The old positions still fit, but now point at other songs.
        model.move(from: [1], to: 4, in: displayed)
        await model.finishEdits()

        #expect(model.songIDs == ["s1", "s2", "s3", "s4"])
        #expect(model.songIDs == playlist.songs)
        #expect(spotify.requests("GET", "playlists/pl1/items").isEmpty)
        #expect(spotify.requests("PUT", "playlists/pl1/items").isEmpty)
    }

    @Test func aDragStillWorksWhenMoreSongsHaveLoaded() async {
        let playlist = StubPlaylist(spotify, songs: songs(6), firstPage: 3)
        let model = spotify.playlistPage()
        await model.loadIfNeeded()
        let displayed = model.entries
        await model.loadMore()
        model.move(from: [0], to: 3, in: displayed)
        await model.finishEdits()

        #expect(model.songIDs == ["s1", "s2", "s0", "s3", "s4", "s5"])
        #expect(model.songIDs == playlist.songs)
    }

    @Test func aMoveChecksTheWholeSelectionAcrossPages() async {
        let playlist = StubPlaylist(spotify, songs: songs(80))
        let model = spotify.playlistPage()
        await model.loadIfNeeded()
        playlist.changeElsewhere { $0[60] = "other" }

        model.move(from: IndexSet(0..<65), to: 80)
        await model.finishEdits()

        #expect(spotify.requests("PUT", "playlists/pl1/items").isEmpty)
        #expect(model.editError == PlaylistChangedElsewhere().errorDescription)
        #expect(model.songIDs == playlist.songs)
    }

    @Test func aFailedMoveIsUndoneAndReported() async throws {
        _ = StubPlaylist(spotify, songs: ["a", "b", "c"])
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
        _ = StubPlaylist(spotify, songs: ["a", "b", "c", "d"])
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

    // MARK: Paging, refreshing and editing at the same time

    /// `s0`, `s1` and so on.
    func songs(_ count: Int) -> [String] {
        (0..<count).map { "s\($0)" }
    }

    /// Lets tasks just started run up to where they wait.
    func settle() async {
        for _ in 0..<20 { await Task.yield() }
    }

    @Test func theNextPageWaitsForARemovalOnItsWay() async throws {
        let playlist = StubPlaylist(spotify, songs: songs(12), firstPage: 6)
        let model = spotify.playlistPage()
        await model.loadIfNeeded()
        await spotify.tokens.hold()

        model.remove(at: [0])
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })
        let paging = Task { await model.loadMore() }
        await settle()
        // Only the removal is on its way.
        #expect(await spotify.tokens.waiting == 1)
        #expect(model.isLoadingMore)
        await spotify.tokens.releaseAll()
        await paging.value

        let sent = spotify.requests.filter { $0.path == "playlists/pl1/items" }
        #expect(sent.map(\.method) == ["DELETE", "GET"])
        #expect(sent.last?.query["offset"] == "0")
        #expect(model.songIDs == playlist.songs)
        #expect(!model.isLoadingMore)
    }

    @Test(arguments: [true, false])
    func aPageAskedForBeforeARemovalIsAskedForAgain(removalArrivesFirst: Bool) async throws {
        let playlist = StubPlaylist(spotify, songs: songs(12), firstPage: 6)
        let model = spotify.playlistPage()
        await model.loadIfNeeded()
        await spotify.tokens.hold()

        let paging = Task { await model.loadMore() }
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })
        model.remove(at: [0])
        #expect(await waitUntil { await spotify.tokens.waiting == 2 })
        if removalArrivesFirst {
            await spotify.tokens.releaseNewest()
            #expect(await waitUntil { playlist.songs.count == 11 })
        } else {
            playlist.freezeNextAnswer()
        }
        await spotify.tokens.releaseAll()
        await paging.value

        // No song twice, and none missing.
        #expect(playlist.songs.count == 11)
        #expect(model.songIDs == playlist.songs)
        #expect(!model.isLoadingMore)
        #expect(!model.hasMore)
    }

    @Test func anInterruptedPageRetriesAfterAnEdit() async {
        let playlist = StubPlaylist(spotify, songs: songs(12), firstPage: 6)
        let model = spotify.playlistPage()
        await model.loadIfNeeded()
        spotify.stub("GET", "playlists/pl1/items", .failure(.cancelled), .json(PlaylistJSON.page(Array(songs(12).dropFirst()))))
        await spotify.tokens.hold()
        let paging = Task { await model.loadMore() }
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })
        model.remove(at: [0])
        await spotify.tokens.releaseAll()
        await paging.value
        await model.finishEdits()

        #expect(spotify.requests("GET", "playlists/pl1/items").map { $0.query["offset"] } == ["6", "0"])
        #expect(model.songIDs == playlist.songs)
        #expect(!model.isLoadingMore)
        #expect(!model.loadingMoreFailed)
    }

    @Test func aRemovalDuringARefreshStaysRemoved() async throws {
        let playlist = StubPlaylist(spotify, songs: songs(6))
        let model = spotify.playlistPage()
        await model.loadIfNeeded()
        await spotify.tokens.hold()

        let refresh = Task { await model.reload() }
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })
        model.remove(at: [0])
        #expect(await waitUntil { await spotify.tokens.waiting == 2 })
        // Spotify answers the refresh from before the removal.
        playlist.freezeNextAnswer()
        await spotify.tokens.releaseAll()
        await refresh.value
        await model.finishEdits()

        #expect(playlist.songs == ["s1", "s2", "s3", "s4", "s5"])
        #expect(model.songIDs == playlist.songs)
        #expect(model.total == 5)
        // The snapshot is the removal's, not an older one from the refresh.
        #expect(model.playlist?.snapshotID == "snap2")
    }

    @Test func aRemovalDuringTheReloadAfterAFailedEditStaysRemoved() async throws {
        let playlist = StubPlaylist(spotify, songs: songs(6))
        spotify.stub("PUT", "playlists/pl1/items", .error(500, message: "Nope"))
        let model = spotify.playlistPage()
        await model.loadIfNeeded()
        // The move's check and the move itself go out, then the reload is held.
        await spotify.tokens.hold(after: 2)

        model.move(from: [0], to: 3)
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })
        #expect(model.songIDs == songs(6))
        model.remove(at: [0])
        #expect(await waitUntil { await spotify.tokens.waiting == 2 })
        playlist.freezeNextAnswer()
        await spotify.tokens.releaseAll()
        await model.finishEdits()

        #expect(playlist.songs == ["s1", "s2", "s3", "s4", "s5"])
        #expect(model.songIDs == playlist.songs)
    }

    @Test func aPageAskedForDuringARefreshLeavesNoGap() async throws {
        let playlist = StubPlaylist(spotify, songs: songs(300))
        let model = spotify.playlistPage()
        await model.loadIfNeeded()
        await model.loadMore()
        #expect(model.entries.count == 150)
        // The refresh goes out; the page asked for during it is held until it's done.
        await spotify.tokens.hold(after: 1)

        let refresh = Task { await model.reload() }
        await Task.yield()
        let paging = Task { await model.loadMore() }
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })
        await refresh.value
        await spotify.tokens.releaseAll()
        await paging.value

        #expect(model.songIDs == Array(playlist.songs.prefix(100)))
        // Paging goes on from there.
        #expect(!model.isLoadingMore)
        await model.loadMore()
        #expect(model.songIDs == Array(playlist.songs.prefix(150)))
    }

    // MARK: Failures with songs on screen

    @Test func aFailedRefreshKeepsTheSongs() async throws {
        _ = StubPlaylist(spotify, songs: ["a", "b", "c"])
        let playService = PlayService(api: spotify.api, onPlaybackChanged: {})
        let model = spotify.playlistPage(playService: playService)
        await model.loadIfNeeded()
        spotify.stub("GET", "playlists/pl1", .error(500, message: "Down"))

        await model.reload()

        #expect(model.state == .loaded(.visible))
        #expect(model.songIDs == ["a", "b", "c"])
        #expect(model.canEditSongs)
        // Told in the toast: the page's alert is for changes.
        #expect(playService.errorMessage?.contains("Down") == true)
        #expect(model.editError == nil)
    }

    @Test func anEditMadeOfflineKeepsTheSongs() async throws {
        _ = StubPlaylist(spotify, songs: ["a", "b", "c"])
        let playService = PlayService(api: spotify.api, onPlaybackChanged: {})
        let model = spotify.playlistPage(playService: playService)
        await model.loadIfNeeded()
        spotify.stub("DELETE", "playlists/pl1/items", .error(500, message: "Nope"))
        spotify.stub("GET", "playlists/pl1", .error(500, message: "Down"))

        model.remove(at: [0])
        await model.finishEdits()

        #expect(model.state == .loaded(.visible))
        #expect(model.songIDs == ["a", "b", "c"])
        #expect(model.canEditSongs)
        // The alert says what went wrong; the reload after it doesn't add to that.
        #expect(model.editError?.contains("Nope") == true)
        #expect(playService.errorMessage == nil)
    }

    // MARK: Edits after the page has closed

    @Test func editsStillWaitingGoOutAfterThePageCloses() async throws {
        let playlist = StubPlaylist(spotify, songs: songs(5))
        var model: PlaylistPageModel? = spotify.playlistPage()
        weak let closed = model
        await model?.loadIfNeeded()
        await spotify.tokens.hold()

        model?.remove(at: [0])
        model?.remove(at: [0])
        model?.remove(at: [0])
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })
        model = nil
        await spotify.tokens.releaseAll()

        #expect(await waitUntil { playlist.songs == ["s3", "s4"] })
        #expect(spotify.requests("DELETE", "playlists/pl1/items").count == 3)
        // Nothing holds on to the page once they're done.
        #expect(await waitUntil { closed == nil })
    }

    @Test func anEditThatFailsOutOfSightIsToldInTheToast() async throws {
        let playlist = StubPlaylist(spotify, songs: ["a", "b", "c"])
        let playService = PlayService(api: spotify.api, onPlaybackChanged: {})
        let model = spotify.playlistPage(playService: playService)
        await model.loadIfNeeded()
        spotify.stub("DELETE", "playlists/pl1/items", .error(500, message: "Nope"))

        let view = UUID()
        model.appeared(view)
        model.remove(at: [0])
        model.disappeared(view)
        await model.finishEdits()

        #expect(playService.errorMessage?.contains("Playlist pl1") == true)
        #expect(playService.errorMessage?.contains("Nope") == true)
        #expect(model.editError == nil)
        // A page nobody sees doesn't load again, unless it's shown again.
        #expect(spotify.requests("GET", "playlists/pl1").count == 1)
        playlist.changeElsewhere { $0.append("d") }
        await model.loadIfNeeded()
        #expect(model.songIDs == ["a", "b", "c", "d"])
        await model.loadIfNeeded()
        #expect(spotify.requests("GET", "playlists/pl1").count == 2)
    }

    // MARK: Playlists changed elsewhere

    @Test func aMoveIsOnlySentWhileTheSongsAreStillThere() async throws {
        let playlist = StubPlaylist(spotify, songs: songs(8))
        let model = spotify.playlistPage()
        await model.loadIfNeeded()
        playlist.changeElsewhere { $0.removeFirst() }

        model.move(from: [5], to: 0)
        await model.finishEdits()

        #expect(spotify.requests("PUT", "playlists/pl1/items").isEmpty)
        #expect(model.editError == PlaylistChangedElsewhere().errorDescription)
        #expect(model.songIDs == playlist.songs)
    }

    @Test func aMoveChecksTheDestinationEvenOnAnotherPage() async {
        let playlist = StubPlaylist(spotify, songs: songs(100))
        let model = spotify.playlistPage()
        await model.loadIfNeeded()
        playlist.changeElsewhere { $0.insert("new", at: 75) }
        model.move(from: [0], to: 85)
        await model.finishEdits()
        #expect(spotify.requests("PUT", "playlists/pl1/items").isEmpty)
        #expect(model.editError == PlaylistChangedElsewhere().errorDescription)
    }

    @Test func aCollaboratorUndoingThePreviousMoveIsntMistakenForALaggingAnswer() async {
        let playlist = StubPlaylist(spotify, songs: songs(4))
        let model = spotify.playlistPage()
        await model.loadIfNeeded()
        model.move(from: [0], to: 4)
        await model.finishEdits()
        playlist.changeElsewhere { $0 = ["s0", "s1", "s2", "s3"] }
        model.move(from: [0], to: 3)
        await model.finishEdits()
        #expect(spotify.requests("PUT", "playlists/pl1/items").count == 1)
        #expect(model.editError == PlaylistChangedElsewhere().errorDescription)
        #expect(model.songIDs == playlist.songs)
    }

    @Test func aMoveChecksTheSongsItMoves() async throws {
        let playlist = StubPlaylist(spotify, songs: songs(8))
        let model = spotify.playlistPage()
        await model.loadIfNeeded()

        model.move(from: [2, 3], to: 7)
        await model.finishEdits()

        let check = try #require(spotify.requests("GET", "playlists/pl1/items").first)
        // And the ones around them.
        #expect(check.query["offset"] == "0")
        #expect(check.query["limit"] == "8")
        #expect(model.editError == nil)
        #expect(playlist.songs == ["s0", "s1", "s4", "s5", "s6", "s2", "s3", "s7"])
        #expect(model.songIDs == playlist.songs)
    }

    @Test func aMoveRightAfterAnotherIsntMistakenForAChangeElsewhere() async throws {
        let playlist = StubPlaylist(spotify, songs: songs(8))
        let model = spotify.playlistPage()
        await model.loadIfNeeded()
        playlist.fallBehind()

        model.move(from: [2], to: 0)
        await model.finishEdits()
        model.move(from: [5], to: 1)
        await model.finishEdits()

        #expect(model.editError == nil)
        #expect(playlist.songs == ["s2", "s5", "s0", "s1", "s3", "s4", "s6", "s7"])
        #expect(model.songIDs == playlist.songs)
    }

    /// Just before the drag, the page was edited, which doesn't say its list is up to date.
    @Test(arguments: [0, 1, 2]) func aMoveRightAfterAnEditIsStillChecked(change: Int) async throws {
        let playlist = StubPlaylist(spotify, songs: songs(8))
        let model = spotify.playlistPage()
        await model.loadIfNeeded()
        switch change {
        case 0:
            playlist.changeElsewhere { $0.removeFirst() }
            model.remove(at: [7])
        case 1:
            model.move(from: [2], to: 0)
            await model.finishEdits()
            playlist.changeElsewhere { $0.insert("x", at: 0) }
        default:
            // One gone and one new cancel out: at the dragged song's place is the one that was
            // there before the removal.
            model.remove(at: [0])
            await model.finishEdits()
            playlist.changeElsewhere { $0.insert("x", at: 0) }
        }
        await model.finishEdits()
        let moves = spotify.requests("PUT", "playlists/pl1/items").count

        model.move(from: [5], to: 0)
        await model.finishEdits()

        #expect(spotify.requests("PUT", "playlists/pl1/items").count == moves)
        #expect(model.editError == PlaylistChangedElsewhere().errorDescription)
        #expect(model.songIDs == playlist.songs)
    }

    @Test func aLongListsMoveChecksAWindowAroundIt() async throws {
        let playlist = StubPlaylist(spotify, songs: songs(300))
        let model = spotify.playlistPage()
        await model.loadIfNeeded()
        playlist.fallBehind()

        // The page after it loads from before the first move, too.
        model.move(from: [60], to: 0)
        await model.finishEdits()
        await model.loadMore()
        #expect(model.songIDs == Array(playlist.songs.prefix(model.entries.count)))
        model.move(from: [120], to: 2)
        model.move(from: [99], to: 98)
        await model.finishEdits()

        #expect(model.editError == nil)
        #expect(spotify.requests("GET", "playlists/pl1/items").suffix(2).map { $0.query["offset"] } == ["90", "75"])
        #expect(model.songIDs == Array(playlist.songs.prefix(model.entries.count)))
    }

    /// The edit's answer brings Spotify's newest snapshot ID, which covers the change too.
    @Test func comingBackFindsAChangeFromBeforeAnEditMadeHere() async throws {
        let playlist = StubPlaylist(spotify, songs: songs(8))
        let model = spotify.playlistPage()
        await model.loadIfNeeded()
        playlist.changeElsewhere { $0.removeFirst() }
        model.remove(at: [7])
        await model.finishEdits()
        #expect(model.songIDs != playlist.songs)

        await model.refreshIfChanged()

        #expect(model.songIDs == playlist.songs)
        // Which it needn't do again.
        let rows = model.entries
        await model.refreshIfChanged()
        #expect(model.entries == rows)
    }

    @Test func aPageBehindAnotherLooksForChangesWhenItShows() async throws {
        let playlist = StubPlaylist(spotify, songs: songs(4))
        let model = spotify.playlistPage()
        await model.loadIfNeeded()
        playlist.changeElsewhere { $0.append("new") }

        await model.cameBack(isVisible: false)
        #expect(spotify.requests("GET", "playlists/pl1").count == 1)
        await model.loadIfNeeded()

        #expect(model.songIDs == playlist.songs)
        await model.loadIfNeeded()
        #expect(spotify.requests("GET", "playlists/pl1").count == 2)
    }

    // MARK: Answers from before an edit

    @Test func theNextPageFromBeforeARemovalRepeatsNothing() async throws {
        let playlist = StubPlaylist(spotify, songs: songs(12), firstPage: 6)
        let model = spotify.playlistPage()
        await model.loadIfNeeded()
        playlist.fallBehind()

        model.remove(at: [0])
        await model.finishEdits()
        await model.loadMore()

        #expect(model.songIDs == playlist.songs)
        #expect(model.total == 11)
        #expect(!model.hasMore)
    }

    @Test func aPageOfRemovedCopiesGoesOnToTheNextSong() async {
        let playlist = StubPlaylist(spotify, songs: ["a"] + Array(repeating: "b", count: 60) + ["c", "c"], firstPage: 2)
        let model = spotify.playlistPage()
        await model.loadIfNeeded()
        playlist.fallBehind()
        model.remove(at: [1])
        await model.finishEdits()

        await model.loadMore()

        #expect(model.songIDs == ["a", "c", "c"])
        #expect(model.songIDs == playlist.songs)
        #expect(model.total == 3)
        #expect(!model.hasMore)
    }

    @Test func removingAllLoadedSongsCanStillPageThroughTheRest() async {
        let playlist = StubPlaylist(spotify, songs: ["a", "a", "b", "c"], firstPage: 2)
        let model = spotify.playlistPage()
        await model.loadIfNeeded()
        model.remove(at: [0])
        #expect(model.entries.isEmpty)
        #expect(model.hasMore)

        await model.loadMore()
        #expect(model.songIDs == playlist.songs)
        #expect(model.songIDs == ["b", "c"])
        #expect(!model.hasMore)
    }

    /// Removed, the last loaded song is the first new one in an answer from before that.
    @Test func theNextPageDoesntBringTheLastSongBack() async throws {
        let playlist = StubPlaylist(spotify, songs: songs(12), firstPage: 6)
        let model = spotify.playlistPage()
        await model.loadIfNeeded()
        playlist.fallBehind()

        model.remove(at: [5])
        await model.finishEdits()
        await model.loadMore()

        #expect(model.songIDs == playlist.songs)
        #expect(model.total == 11)
    }

    /// Neither the length nor the last song says where an answer from before both goes on.
    @Test func theNextPageAfterARemovalAndADragRepeatsNothing() async throws {
        let playlist = StubPlaylist(spotify, songs: songs(12), firstPage: 6)
        let model = spotify.playlistPage()
        await model.loadIfNeeded()
        playlist.fallBehind()

        model.remove(at: [0])
        model.move(from: [1], to: 5)
        await model.finishEdits()
        await model.loadMore()

        #expect(model.editError == nil)
        #expect(model.songIDs == playlist.songs)
    }

    /// The dragged song is in the playlist once more, further down.
    @Test func theNextPageAfterARepeatedSongIsDraggedLeavesNoGap() async throws {
        var list = songs(12)
        list[8] = "s2"
        let playlist = StubPlaylist(spotify, songs: list, firstPage: 6)
        let model = spotify.playlistPage()
        await model.loadIfNeeded()
        playlist.fallBehind()

        model.move(from: [2], to: 6)
        await model.finishEdits()
        await model.loadMore()

        #expect(model.songIDs == playlist.songs)
    }

    /// More than a page of songs were removed, so the next page is all songs from before that.
    @Test(arguments: [true, false]) func theNextPageAfterManyRemovalsGoesOn(isBehind: Bool) async throws {
        let playlist = StubPlaylist(spotify, songs: songs(300))
        let model = spotify.playlistPage()
        await model.loadIfNeeded()
        if isBehind { playlist.fallBehind() }

        model.remove(at: IndexSet(20..<95))
        await model.finishEdits()
        await model.loadMore()

        #expect(model.entries.count > 25)
        #expect(model.songIDs == Array(playlist.songs.prefix(model.entries.count)))
    }

    /// Removals, drags and pages in any order, with Spotify falling behind and catching up.
    @Test(arguments: 0..<60) func anyEditsAndPagesMatchThePlaylist(seed: UInt64) async throws {
        var numbers = SeededNumbers(state: seed)
        // Some songs are in it twice.
        let list = (0..<150).map { _ in "s\(Int.random(in: 0..<120, using: &numbers))" }
        let playlist = StubPlaylist(spotify, songs: list, firstPage: 20)
        let model = spotify.playlistPage()
        await model.loadIfNeeded()

        var history: [String] = []
        for _ in 0..<8 {
            let count = model.entries.count
            switch Int.random(in: 0..<6, using: &numbers) {
            case 0, 1:
                let index = Int.random(in: 0..<count, using: &numbers)
                history.append("remove \(index)")
                model.remove(at: [index])
            case 2, 3:
                let index = Int.random(in: 0..<count, using: &numbers)
                let destination = Bool.random(using: &numbers) ? count : Int.random(in: 0...count, using: &numbers)
                history.append("move \(index) to \(destination)")
                model.move(from: [index], to: destination)
            case 4:
                history.append("page")
                await model.loadMore()
            default:
                await model.finishEdits()
                let isBehind = Bool.random(using: &numbers)
                history.append(isBehind ? "fall behind" : "catch up")
                isBehind ? playlist.fallBehind() : playlist.catchUp()
            }
        }
        await model.finishEdits()
        await model.loadMore()

        #expect(model.editError == nil, "\(history)")
        #expect(model.songIDs == Array(playlist.songs.prefix(model.entries.count)), "\(history)")
        #expect(model.entries.count > 20 || !model.hasMore, "\(history)")
    }

    @Test func changedOverlapAfterAnEditReloadsBeforeAppendingSongs() async {
        let playlist = StubPlaylist(spotify, songs: songs(100), firstPage: 50)
        let model = spotify.playlistPage()
        await model.loadIfNeeded()
        model.remove(at: [0])
        await model.finishEdits()
        playlist.changeElsewhere { $0.insert(contentsOf: ["new1", "new2"], at: 10) }
        await model.loadMore()
        #expect(model.songIDs == Array(playlist.songs.prefix(model.entries.count)))
        #expect(model.entries.count > 50)
    }

    @Test func anEmptyPageWithMoreSongsReportedOffersRetryWithoutLooping() async {
        _ = StubPlaylist(spotify, songs: songs(60), firstPage: 50)
        let model = spotify.playlistPage()
        await model.loadIfNeeded()
        model.remove(at: IndexSet(0..<40))
        await model.finishEdits()
        spotify.stub("GET", "playlists/pl1/items", json: PlaylistJSON.page([], total: 60))
        await model.loadMore()
        #expect(model.loadingMoreFailed)
        #expect(model.hasMore)
        #expect(spotify.requests("GET", "playlists/pl1/items").count == 1)
    }

    @Test func aSongAddedElsewhereAfterARemovalLeavesNoGap() async throws {
        let playlist = StubPlaylist(spotify, songs: songs(12), firstPage: 6)
        let model = spotify.playlistPage()
        await model.loadIfNeeded()
        model.remove(at: [0])
        await model.finishEdits()
        playlist.changeElsewhere { $0.append("new") }

        await model.loadMore()

        #expect(model.songIDs == playlist.songs)
        #expect(model.total == 12)
    }

    @Test func aRenameOutlivesARefreshWithTheOldName() async throws {
        _ = StubPlaylist(spotify, songs: ["a"])
        spotify.stub("PUT", "playlists/pl1", .noContent)
        let model = spotify.playlistPage()
        await model.loadIfNeeded()
        for name in ["Second", "Third"] {
            _ = await model.updateDetails(name: name, description: "Songs", isPublic: false)
        }

        await model.reload()
        #expect(model.playlist?.name == "Third")

        // Renamed once more, somewhere else.
        spotify.stub("GET", "playlists/pl1", json: PlaylistJSON.playlist(items: PlaylistJSON.page(["a"])).replacingOccurrences(of: "Playlist pl1", with: "Fourth"))
        await model.reload()
        #expect(model.playlist?.name == "Fourth")
    }

    // MARK: One playlist open twice

    @Test func aPlaylistOpenedAgainWhileItsEditsGoOutShowsThem() async throws {
        let playlist = StubPlaylist(spotify, songs: songs(6))
        let service = spotify.playlistService()
        var closed: PlaylistPageModel? = service.page(for: "pl1")
        await closed?.loadIfNeeded(isOpening: true)
        await spotify.tokens.hold()
        for _ in 0..<3 { closed?.remove(at: [0]) }
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })
        closed = nil

        let reopened = service.page(for: "pl1")
        await reopened.loadIfNeeded(isOpening: true)
        #expect(reopened.songIDs == ["s3", "s4", "s5"])
        await spotify.tokens.releaseAll()
        await reopened.finishEdits()

        #expect(playlist.songs == ["s3", "s4", "s5"])
        #expect(reopened.songIDs == playlist.songs)
    }

    @Test func pagesOfOnePlaylistShareItsSongs() async throws {
        let playlist = StubPlaylist(spotify, songs: songs(6))
        let service = spotify.playlistService()
        let library = service.page(for: "pl1")
        await library.loadIfNeeded(isOpening: true)

        // Opened from Search too, a while later.
        playlist.changeElsewhere { $0.append("new") }
        let search = service.page(for: "pl1")
        await search.loadIfNeeded(isOpening: true)
        #expect(search === library)
        #expect(library.songIDs == playlist.songs)

        // A song added with the sheet loads it once, not once for each page.
        let loads = spotify.requests("GET", "playlists/pl1").count
        playlist.changeElsewhere { $0.append("added") }
        await library.reload(forChange: 1)
        await search.reload(forChange: 1)
        #expect(spotify.requests("GET", "playlists/pl1").count == loads + 1)
    }

    @Test func aLateChangeNotificationDoesntInvalidateANewerSnapshot() async {
        let playlist = StubPlaylist(spotify, songs: ["a"])
        let model = spotify.playlistPage()
        await model.loadIfNeeded()
        playlist.changeElsewhere { $0.append("b") }
        await model.reload(forChange: 2)
        await model.reload(forChange: 1)
        await model.reload(forChange: 2)

        #expect(model.songIDs == ["a", "b"])
        #expect(spotify.requests("GET", "playlists/pl1").count == 2)
    }

    /// Spotify's first answers are from before the song was added with the sheet.
    @Test func aSongJustAddedShowsOnceSpotifyHasIt() async throws {
        let playlist = StubPlaylist(spotify, songs: songs(4))
        let model = spotify.playlistPage(lookAgainAfter: [.milliseconds(20), .milliseconds(20), .seconds(30)])
        await model.loadIfNeeded()
        playlist.fallBehind()
        playlist.changeElsewhere { $0.append("new") }

        let looking = Task { await model.reload(forChange: 1) }
        #expect(await waitUntil { spotify.requests("GET", "playlists/pl1").count == 4 })
        looking.cancel()
        await looking.value
        #expect(model.songIDs == songs(4))

        // Then it's looked for when the page shows again.
        playlist.catchUp()
        await model.loadIfNeeded()
        #expect(model.songIDs == playlist.songs)
        let loads = spotify.requests("GET", "playlists/pl1").count
        await model.loadIfNeeded()
        #expect(spotify.requests("GET", "playlists/pl1").count == loads)
    }

    /// Back at once, before the load that ended with the first visit has found out.
    @Test func aPageLeftWhileItLoadsLoadsOnTheNextVisit() async throws {
        let playlist = StubPlaylist(spotify, songs: songs(3))
        let service = spotify.playlistService()
        let model = service.page(for: "pl1")
        await spotify.tokens.hold()
        let first = Task { await model.loadIfNeeded(isOpening: true) }
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })
        // Opened in Search meanwhile, it's the same page.
        #expect(service.page(for: "pl1") === model)

        first.cancel()
        let second = Task { await model.loadIfNeeded() }
        try? await Task.sleep(for: .milliseconds(50))
        await spotify.tokens.releaseAll()
        await first.value
        await second.value

        #expect(model.songIDs == playlist.songs)
    }

    @Test func aPageFromAnotherSignInOrThatDidntLoadIsntShared() async throws {
        _ = StubPlaylist(spotify, songs: songs(2))
        var signIn = 1
        let service = spotify.playlistService(generation: { signIn })
        let unloaded = service.page(for: "pl1")
        let model = service.page(for: "pl1")
        #expect(model !== unloaded)
        await model.loadIfNeeded()
        #expect(service.page(for: "pl1") === model)

        signIn = 2
        #expect(service.page(for: "pl1") !== model)
    }

    @Test func onlyWhenNoPageShowsIsAFailureToldInTheToast() async throws {
        _ = StubPlaylist(spotify, songs: songs(3))
        let playService = PlayService(api: spotify.api, onPlaybackChanged: {})
        let model = spotify.playlistPage(playService: playService)
        await model.loadIfNeeded()
        spotify.stub("DELETE", "playlists/pl1/items", .error(500, message: "Nope"))
        let library = UUID(), search = UUID()
        model.appeared(library)
        model.appeared(search)
        model.disappeared(library)

        model.remove(at: [0])
        await model.finishEdits()

        #expect(model.editError != nil)
        #expect(playService.errorMessage == nil)
    }

    #if os(macOS)
    @Test func emptyPlaylistPagingRowKeepsItsRequestWhileShowingTheSpinner() async {
        let copies = Array(repeating: "a", count: 30)
        _ = StubPlaylist(spotify, songs: copies + ["b", "c"], firstPage: copies.count)
        let service = spotify.playlistService()
        let window = await HostedWindow(size: CGSize(width: 500, height: 500)) {
            PlaylistView(id: "pl1", service: service)
        }
        defer { window.close() }
        let model = service.page(for: "pl1")
        #expect(await waitUntil { model.songIDs == copies })
        spotify.stub("GET", "playlists/pl1/items") { _ in
            Thread.sleep(forTimeInterval: 0.08)
            return .json(PlaylistJSON.page(["b", "c"]))
        }
        model.remove(at: [0])
        await model.finishEdits()
        #expect(await waitUntil { model.songIDs == ["b", "c"] })
        #expect(spotify.requests("GET", "playlists/pl1/items").count == 1)
    }

    /// Coming back from the Spotify app, which may never have covered this one.
    @Test func theMacLooksForChangesWhenItsInFrontAgain() async throws {
        let playlist = StubPlaylist(spotify, songs: songs(3))
        let service = spotify.playlistService()
        let window = await HostedWindow(size: CGSize(width: 500, height: 600)) {
            PlaylistView(id: "pl1", service: service)
        }
        defer { window.close() }
        #expect(await waitUntil { spotify.requests("GET", "playlists/pl1").count == 1 })
        await window.settle()
        // The one the view shows.
        let model = service.page(for: "pl1")
        #expect(model.songIDs == playlist.songs)
        playlist.changeElsewhere { $0.append("new") }

        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)

        #expect(await waitUntil { model.songIDs == playlist.songs })
    }
    #endif

    @Test func anAnswerFromBeforeAnEditLeavesTheListAlone() async throws {
        let playlist = StubPlaylist(spotify, songs: songs(8))
        let model = spotify.playlistPage()
        await model.loadIfNeeded()
        playlist.fallBehind()
        model.remove(at: [3])
        await model.finishEdits()

        await model.refreshIfChanged()
        #expect(model.songIDs == playlist.songs)

        await model.reload()
        #expect(model.songIDs == playlist.songs)
        #expect(model.songIDs.count == 7)
    }

    @Test func comingBackToAnUnchangedPlaylistLeavesTheListAlone() async throws {
        _ = StubPlaylist(spotify, songs: songs(120))
        let model = spotify.playlistPage()
        await model.loadIfNeeded()
        await model.loadMore()
        let before = model.entries

        await model.refreshIfChanged()

        #expect(model.entries == before)
        #expect(spotify.requests("GET", "playlists/pl1").count == 2)
        #expect(spotify.requests("GET", "playlists/pl1/items").count == 1)
    }

    @Test func comingBackToAChangedPlaylistKeepsWhatWasLoaded() async throws {
        let playlist = StubPlaylist(spotify, songs: songs(300))
        let model = spotify.playlistPage()
        await model.loadIfNeeded()
        await model.loadMore()
        let before = model.entries
        playlist.changeElsewhere { $0.removeFirst() }

        await model.refreshIfChanged()

        #expect(model.songIDs == Array(playlist.songs.prefix(150)))
        #expect(model.total == 299)
        // The songs that are still there keep their rows, so the list doesn't jump.
        #expect(model.entries.prefix(149).map(\.id) == before.dropFirst().map(\.id))
    }

    @Test func comingBackDuringAnEditLeavesTheListAlone() async throws {
        _ = StubPlaylist(spotify, songs: songs(3))
        let model = spotify.playlistPage()
        await model.loadIfNeeded()
        await spotify.tokens.hold()
        model.remove(at: [0])

        let returning = Task { await model.refreshIfChanged() }
        await settle()
        await spotify.tokens.releaseAll()
        await returning.value
        await model.finishEdits()

        #expect(spotify.requests("GET", "playlists/pl1").count == 1)
    }

    @Test func aFailedLookOnComingBackSaysNothing() async throws {
        _ = StubPlaylist(spotify, songs: songs(3))
        let playService = PlayService(api: spotify.api, onPlaybackChanged: {})
        let model = spotify.playlistPage(playService: playService)
        await model.loadIfNeeded()
        spotify.stub("GET", "playlists/pl1", .failure(.notConnectedToInternet))

        await model.refreshIfChanged()

        #expect(model.songIDs == songs(3))
        #expect(playService.errorMessage == nil)
        #expect(model.editError == nil)
    }

    @Test func rowsAreKeptForSongsThatAreStillThere() throws {
        func item(_ id: String) throws -> PlaylistItem {
            try JSONDecoder().decode(PlaylistItem.self, from: Data(#"{"item": \#(PlaylistJSON.track(id))}"#.utf8))
        }
        let old = try ["a", "b", "a", "c"].map { PlaylistEntry(item: try item($0)) }

        let new = PlaylistPageModel.entries(for: try ["x", "a", "a", "a", "c"].map(item), keeping: old)

        // Both rows of the repeated song stay, in order; the third "a" and "x" are new.
        #expect(new[1].id == old[0].id)
        #expect(new[2].id == old[2].id)
        #expect(new[4].id == old[3].id)
        #expect(Set(new.map(\.id)).count == 5)
        #expect(!old.map(\.id).contains(new[0].id))
        #expect(!old.map(\.id).contains(new[3].id))
    }

    // MARK: Playing during an edit

    @Test func aSongTappedDuringAMovePlaysByItsURI() async throws {
        _ = StubPlaylist(spotify, songs: songs(8))
        spotify.stub("PUT", "me/player/play", .noContent)
        let model = spotify.playlistPage()
        await model.loadIfNeeded()
        await spotify.tokens.hold()

        model.move(from: [0], to: 8)
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })
        // "s5" is on the fifth row now, but Spotify still has it sixth.
        let playing = Task { await model.play(at: 4) }
        #expect(await waitUntil { await spotify.tokens.waiting == 2 })
        await spotify.tokens.releaseNewest()
        await playing.value

        let offset = try #require(spotify.requests("PUT", "me/player/play").first?.json?["offset"] as? [String: String])
        #expect(offset == ["uri": "spotify:track:s5"])

        await spotify.tokens.releaseAll()
        await model.finishEdits()
        // Spotify has the move now, so positions agree again.
        await model.play(at: 4)
        #expect(spotify.requests("PUT", "me/player/play").last?.json?["offset"] as? [String: Int] == ["position": 4])
    }

    @Test func onlyASongThatsThereOncePlaysByItsURI() throws {
        let owned = try Fixtures.decode(Playlist.self, from: "playlist_owned")
        let items = try #require(owned.items?.items)
        // A song, an episode, a song Spotify no longer has, a local file, and the episode again.
        let entries = (items + [items[1]]).map { PlaylistEntry(item: $0) }

        #expect(PlaylistPageModel.playOffset(at: 0, in: entries, hasPendingEdits: true) == .uri("spotify:track:tr1"))
        #expect(PlaylistPageModel.playOffset(at: 1, in: entries, hasPendingEdits: true) == .position(1))
        #expect(PlaylistPageModel.playOffset(at: 3, in: entries, hasPendingEdits: true) == .position(3))
        #expect(PlaylistPageModel.playOffset(at: 0, in: entries, hasPendingEdits: false) == .position(0))
    }

    // MARK: Details

    /// Spotify refusing a change that empties the description.
    func stubNoEmptyDescriptions() {
        spotify.stub("PUT", "playlists/pl1") { request in
            request.json?["description"] as? String == ""
                ? .error(400, message: "Attribute description is empty")
                : .noContent
        }
    }

    @Test func aRefusedEmptyDescriptionDoesntLoseTheRename() async throws {
        spotify.stub("GET", "playlists/pl1", fixture: "playlist_owned")
        stubNoEmptyDescriptions()
        let model = spotify.playlistPage()
        await model.loadIfNeeded()

        let saved = await model.updateDetails(name: "Night Drive", description: "", isPublic: false)

        // The form stays open to say so.
        #expect(!saved)
        #expect(model.editError == PlaylistPageModel.keptDescriptionMessage(savedOthers: true))
        #expect(model.playlist?.name == "Night Drive")
        #expect(model.playlist?.plainDescription == "Songs for the drive")
        let bodies = spotify.requests("PUT", "playlists/pl1").compactMap { $0.json as NSDictionary? }
        #expect(bodies == [["name": "Night Drive", "description": ""] as NSDictionary, ["name": "Night Drive"] as NSDictionary])
    }

    @Test func aRefusedEmptyDescriptionOnItsOwnIsReported() async throws {
        spotify.stub("GET", "playlists/pl1", fixture: "playlist_owned")
        stubNoEmptyDescriptions()
        let model = spotify.playlistPage()
        await model.loadIfNeeded()

        let saved = await model.updateDetails(name: "Road Trip", description: " ", isPublic: false)

        #expect(!saved)
        #expect(model.editError == PlaylistPageModel.keptDescriptionMessage(savedOthers: false))
        #expect(spotify.requests("PUT", "playlists/pl1").count == 1)
    }

    @Test(arguments: ["Songs I <3 -> for driving", "Rock & roll", "Not a tag: &lt; or &#39;"])
    func aSavedDescriptionReadsAsTyped(description: String) async throws {
        spotify.stub("GET", "playlists/pl1", fixture: "playlist_owned")
        spotify.stub("PUT", "playlists/pl1", .noContent)
        let model = spotify.playlistPage()
        await model.loadIfNeeded()

        let saved = await model.updateDetails(name: "Road Trip", description: description, isPublic: false)

        #expect(saved)
        #expect(spotify.requests("PUT", "playlists/pl1").first?.json?["description"] as? String == description)
        #expect(model.playlist?.plainDescription == description)
    }

    @Test func aRenameDuringARefreshStays() async throws {
        _ = StubPlaylist(spotify, songs: ["a"])
        spotify.stub("PUT", "playlists/pl1", .noContent)
        let model = spotify.playlistPage()
        await model.loadIfNeeded()
        await spotify.tokens.hold()
        let refresh = Task { await model.reload() }
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })
        let renaming = Task { await model.updateDetails(name: "Renamed", description: "Songs", isPublic: false) }
        #expect(await waitUntil { await spotify.tokens.waiting == 2 })
        await spotify.tokens.releaseNewest()
        #expect(await renaming.value)
        // The refresh is answered with the old name; the one after it has the new one.
        spotify.stub(
            "GET", "playlists/pl1",
            .json(PlaylistJSON.playlist(items: PlaylistJSON.page(["a"]))),
            .json(PlaylistJSON.playlist(items: PlaylistJSON.page(["a"])).replacingOccurrences(of: "Playlist pl1", with: "Renamed"))
        )
        await spotify.tokens.releaseAll()
        await refresh.value

        #expect(model.playlist?.name == "Renamed")
    }

    @Test func aCancelledDetailsChangeShowsWhatSpotifyHas() async throws {
        _ = StubPlaylist(spotify, songs: ["a"])
        spotify.stub("PUT", "playlists/pl1", .failure(.cancelled))
        let model = spotify.playlistPage()
        await model.loadIfNeeded()

        let saved = await model.updateDetails(name: "Renamed", description: "Songs", isPublic: false)
        await model.finishEdits()

        #expect(!saved)
        #expect(model.editError == nil)
        #expect(model.playlist?.name == "Playlist pl1")
        #expect(spotify.requests("GET", "playlists/pl1").count == 2)
    }

    @Test func aCancelledDetailsChangeThatWentThroughIsAnnounced() async throws {
        _ = StubPlaylist(spotify, songs: ["a"])
        spotify.stub("PUT", "playlists/pl1", .failure(.cancelled))
        let service = spotify.playlistService()
        var updates: [PlaylistUpdate] = []
        let listening = service.updates.sink { updates.append($0) }
        defer { listening.cancel() }
        let model = spotify.playlistPage(service: service)
        await model.loadIfNeeded()
        spotify.stub("GET", "playlists/pl1", json: PlaylistJSON.playlist(items: PlaylistJSON.page(["a"])).replacingOccurrences(of: "Playlist pl1", with: "Renamed"))

        _ = await model.updateDetails(name: "Renamed", description: "Songs", isPublic: false)
        await model.finishEdits()

        let playlist = try #require(model.playlist)
        #expect(playlist.name == "Renamed")
        #expect(updates == [.changed(playlist)])
    }

    @Test func changedDetailsAreAnnouncedForTheLibrary() async throws {
        spotify.stub("GET", "playlists/pl1", fixture: "playlist_owned")
        spotify.stub("PUT", "playlists/pl1", .noContent, .error(403, message: "Not yours"))
        let service = spotify.playlistService()
        var updates: [PlaylistUpdate] = []
        let listening = service.updates.sink { updates.append($0) }
        defer { listening.cancel() }
        let model = spotify.playlistPage(service: service)
        await model.loadIfNeeded()

        _ = await model.updateDetails(name: "Night Drive", description: "Songs for the drive", isPublic: false)
        // Unchanged, then refused: neither says anything.
        _ = await model.updateDetails(name: "Night Drive", description: "Songs for the drive", isPublic: false)
        _ = await model.updateDetails(name: "Other", description: "Songs for the drive", isPublic: false)

        let playlist = try #require(model.playlist)
        #expect(playlist.name == "Night Drive")
        #expect(updates == [.changed(playlist)])
    }

    // MARK: Who's signed in

    @Test func switchingAccountsDuringAMoveDropsItAndTheQueuedEdits() async {
        let playlist = StubPlaylist(spotify, songs: songs(6))
        var signIn = 0
        let service = spotify.playlistService { signIn }
        let model = spotify.playlistPage(service: service)
        await model.loadIfNeeded()
        await spotify.tokens.hold()
        model.move(from: [0], to: 3)
        #expect(await waitUntil { await spotify.tokens.waiting == 1 })
        model.remove(at: [0])

        signIn += 1
        await spotify.tokens.releaseAll()
        await model.finishEdits()

        #expect(!model.canEditSongs)
        #expect(!model.canEditDetails)
        #expect(model.editError == nil)
        #expect(spotify.requests.allSatisfy { $0.method == "GET" })
        #expect(playlist.songs == songs(6))
    }

    @Test func theUserIsAskedForAgainOnceSpotifyAnswers() async throws {
        spotify.stub("GET", "me", .error(500), .json(PlaylistJSON.me))
        _ = StubPlaylist(spotify, songs: ["a"])
        let model = spotify.playlistPage()

        await model.loadIfNeeded()

        #expect(model.canEditSongs)
        #expect(model.canEditDetails)
    }

    @Test func learningWhoIsSignedInRestoresEditingEvenForAnUnchangedPlaylist() async {
        _ = StubPlaylist(spotify, songs: ["a"])
        spotify.stub("GET", "me", .error(500), .error(500), .json(PlaylistJSON.me))
        let model = spotify.playlistPage()
        await model.loadIfNeeded()
        #expect(!model.canEditDetails)
        await model.refreshIfChanged()
        #expect(model.canEditDetails)
        #expect(model.canEditSongs)
    }

    @Test func aRefreshWithinTheSameSignInKeepsTheEditButton() async {
        _ = StubPlaylist(spotify, songs: ["a"])
        let model = spotify.playlistPage()
        await model.loadIfNeeded()
        spotify.stub("GET", "me", .error(500))
        await model.reload()

        #expect(spotify.requests("GET", "me").count == 1)
        #expect(model.canEditSongs)
        #expect(model.canEditDetails)
    }

    @Test func aNewSignInMustEstablishPlaylistOwnershipAgain() async {
        _ = StubPlaylist(spotify, songs: ["a"])
        final class Box { var generation = 0 }
        let box = Box()
        let service = spotify.playlistService { box.generation }
        let previous = service.page(for: "pl1")
        await previous.loadIfNeeded()
        #expect(previous.canEditDetails)

        box.generation += 1
        spotify.stub("GET", "me", .error(500))
        await previous.reload()
        #expect(spotify.requests("GET", "me").count == 1)
        #expect(!previous.canEditSongs)
        #expect(!previous.canEditDetails)

        let current = service.page(for: "pl1")
        await current.loadIfNeeded()
        #expect(spotify.requests("GET", "me").count > 1)
        #expect(!current.canEditSongs)
        #expect(!current.canEditDetails)

        spotify.stub("GET", "me", json: PlaylistJSON.me)
        await current.reload()
        #expect(current.canEditSongs)
        #expect(current.canEditDetails)
    }
}
