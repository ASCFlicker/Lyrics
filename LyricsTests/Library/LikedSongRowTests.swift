import Foundation
import SwiftUI
import Testing
@testable import Lyrics

/// Liked Songs tells its rows apart by song, so a highlight or an open swipe stays with the song
/// it's on when the list changes.
@MainActor
@Suite("Liked Songs rows")
struct LikedSongRowTests {
    private static func ids(_ songs: [String]) throws -> [LikedSongRow.ID] {
        try rows(songs).map(\.id)
    }

    private static func rows(_ songs: [String]) throws -> [LikedSongRow] {
        try LikedSongRow.rows(of: self.songs(songs))
    }

    private static func songs(_ ids: [String]) throws -> [SavedTrack] {
        try ids.map { id in
            try JSONDecoder().decode(SavedTrack.self, from: Data(#"{"track": \#(PlaylistJSON.track(id))}"#.utf8))
        }
    }

    @Test func rowsKnowTheirSongAndPlaceAndNoTwoAreTheSame() throws {
        let rows = try Self.rows(["a", "b", "a", "c"])
        #expect(rows.map(\.track.id) == ["a", "b", "a", "c"])
        #expect(rows.map(\.index) == [0, 1, 2, 3])
        #expect(Set(rows.map(\.id)).count == 4)
        #expect(try Self.rows([]).isEmpty)
    }

    @Test func aRowStaysTheSameAsSongsComeAndGoAroundIt() throws {
        let rows = try Self.ids(["a", "b", "a", "c"])
        // Liked since, another copy of one here included.
        #expect(try Array(Self.ids(["d", "a", "b", "a", "c"]).dropFirst()) == rows)
        #expect(try Array(Self.ids(["a", "a", "b", "a", "c"]).dropFirst()) == rows)
        // The next page.
        #expect(try Array(Self.ids(["a", "b", "a", "c", "d", "e"]).prefix(4)) == rows)
        // Unliked.
        #expect(try Self.ids(["a", "a", "c"]) == [rows[0], rows[2], rows[3]])
    }

    /// The list updates for other things too, such as a like, and can hold thousands of songs.
    @Test func rowsAreMadeAgainOnlyWhenTheSongsChange() throws {
        func storage(_ rows: [LikedSongRow]) -> UnsafePointer<LikedSongRow>? {
            rows.withUnsafeBufferPointer { $0.baseAddress }
        }
        let kept = LikedSongRows()
        let songs = try Self.songs(["a", "b", "a"])
        let first = kept.rows(of: songs)
        #expect(first.map(\.id) == LikedSongRow.rows(of: songs).map(\.id))
        #expect(storage(kept.rows(of: songs)) == storage(first))
        // Loaded again, with nothing new.
        #expect(try storage(kept.rows(of: Self.songs(["a", "b", "a"]))) == storage(first))
        #expect(kept.rows(of: Array(songs.dropFirst())).map(\.track.id) == ["b", "a"])
        #expect(kept.rows(of: []).isEmpty)
    }

    #if os(macOS)
    private let spotify = StubSpotify()
    private let selection = SongSelection()

    private func liked(_ songs: Range<Int>, of total: Int, hasNext: Bool = false) -> StubResponse {
        .json(LibraryTestData.savedTracksPage(songs, total: total, hasNext: hasNext))
    }

    private let size = CGSize(width: 420, height: 800)

    /// With the songs of the first page in the list, after its header.
    private func openLikedSongs() async throws -> (LibraryModel, HostedWindow, NSTableView) {
        spotify.stub("PUT", "me/player/play", .noContent)
        let model = LibraryModel(
            api: spotify.api,
            playService: PlayService(api: spotify.api, onPlaybackChanged: {}),
            store: LibraryStore(api: spotify.api, isDemo: false),
            playlistService: spotify.playlistService(),
            isDemo: false
        )
        let window = await HostedWindow(size: size) {
            LibraryLikedSongsView(model: model, pager: model.likedSongs)
                .environment(selection)
        }
        #expect(await waitUntil { window.views(NSTableView.self).contains { $0.numberOfRows > 10 } })
        await window.settle()
        return (model, window, try #require(window.views(NSTableView.self).first))
    }

    /// Clicks the song wherever it is in the list by now.
    private func click(_ song: String, of model: LibraryModel, in list: NSTableView, _ window: HostedWindow) async throws {
        let index = try #require(model.likedSongs.items.firstIndex { $0.track.name == song })
        let row = list.convert(list.rect(ofRow: index + 1), to: nil)
        await window.click(CGPoint(x: row.midX, y: size.height - row.midY))
    }

    /// Where in Liked Songs the last play started.
    private var playedFrom: Int? {
        let offset = spotify.requests("PUT", "me/player/play").last?.json?["offset"] as? [String: Any]
        return offset?["position"] as? Int
    }

    @Test func aPickStaysOnItsSongWhenAnotherIsLiked() async throws {
        spotify.stub("GET", "me/tracks", liked(10..<20, of: 10), liked(9..<20, of: 11))
        let (model, window, list) = try await openLikedSongs()
        defer { window.close() }

        try await click("Song 11", of: model, in: list, window)
        #expect(await waitUntil { playedFrom == 1 })
        let picked = try #require(selection.selected)
        #expect(picked.item.name == "Song 11")

        let rows = list.numberOfRows
        model.likedSongs.markStale()
        await model.likedSongs.loadIfNeeded()
        #expect(await waitUntil { list.numberOfRows == rows + 1 })
        await window.settle()
        // The same row, still showing the song.
        #expect(selection.selected == picked)
        #expect(selection.selected?.isRowShowing == true)
        // And it plays from the song's new place.
        try await click("Song 11", of: model, in: list, window)
        #expect(await waitUntil { playedFrom == 2 })
        #expect(selection.selected?.row == picked.row)
    }

    @Test func theNextPageLoadsNearTheEnd() async throws {
        spotify.stub("GET", "me/tracks", liked(0..<50, of: 60, hasNext: true), liked(50..<60, of: 60))
        let (model, window, list) = try await openLikedSongs()
        defer { window.close() }
        #expect(model.likedSongs.items.count == 50)

        list.scrollRowToVisible(list.numberOfRows - 1)
        #expect(await waitUntil { model.likedSongs.items.count == 60 })
        #expect(spotify.requests("GET", "me/tracks").map { $0.query["offset"] ?? "0" } == ["0", "50"])
    }
    #endif
}
