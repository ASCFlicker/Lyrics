import Foundation
@testable import Lyrics

/// Builds playlist responses for tests, shaped like `GET /playlists/{id}` under the February
/// 2026 rules.
enum PlaylistJSON {
    static let me = #"{"id": "me", "display_name": "Test User"}"#

    static func track(_ id: String) -> String {
        #"{"type": "track", "id": "\#(id)", "name": "Song \#(id)", "duration_ms": 60000, "artists": [{"id": "ar1", "name": "Artist"}], "album": {"id": "al1", "name": "Album", "images": []}, "uri": "spotify:track:\#(id)"}"#
    }

    static func page(_ trackIDs: [String], offset: Int = 0, total: Int? = nil) -> String {
        let items = trackIDs.map { #"{"added_at": "2026-02-01T10:00:00Z", "is_local": false, "item": \#(track($0))}"# }
        return #"{"offset": \#(offset), "limit": 50, "total": \#(total ?? trackIDs.count), "next": null, "items": [\#(items.joined(separator: ","))]}"#
    }

    /// A playlist; `items` is the raw JSON for its `items` field, or `nil` to leave it out.
    static func playlist(
        id: String = "pl1",
        owner: String = "me",
        collaborative: Bool = false,
        isPublic: Bool = false,
        description: String = "Songs",
        snapshot: String = "snap1",
        items: String?
    ) -> String {
        let itemsField = items.map { #", "items": \#($0)"# } ?? ""
        return #"{"id": "\#(id)", "uri": "spotify:playlist:\#(id)", "name": "Playlist \#(id)", "description": "\#(description)", "images": [], "owner": {"id": "\#(owner)", "display_name": "Owner"}, "collaborative": \#(collaborative), "public": \#(isPublic), "snapshot_id": "\#(snapshot)"\#(itemsField)}"#
    }

    static func simplified(id: String, owner: String, collaborative: Bool = false) -> String {
        playlist(id: id, owner: owner, collaborative: collaborative, items: #"{"href": "x", "total": 3}"#)
    }

    static func playlistsPage(_ playlists: [String], offset: Int, next: Bool) -> String {
        let nextField = next ? #""https://api.spotify.com/v1/me/playlists?offset=\#(offset + playlists.count)""# : "null"
        return #"{"offset": \#(offset), "limit": 50, "total": 999, "next": \#(nextField), "items": [\#(playlists.joined(separator: ","))]}"#
    }
}

@MainActor
extension StubSpotify {
    func playlistService(generation: @escaping @MainActor () -> Int? = { 0 }) -> PlaylistService {
        PlaylistService(api: api, signInGeneration: generation, isDemo: false)
    }

    func playlistPage(
        _ id: String = "pl1",
        service: PlaylistService? = nil,
        playService: PlayService? = nil,
        lookAgainAfter: [Duration] = []
    ) -> PlaylistPageModel {
        PlaylistPageModel(
            id: id,
            service: service ?? playlistService(),
            playService: playService ?? PlayService(api: api, onPlaybackChanged: {}),
            isDemo: false,
            lookAgainAfter: lookAgainAfter
        )
    }
}

/// The user's playlist as Spotify keeps it. It answers with the songs it has when a request
/// comes in and carries out removals and moves, so a test can compare the page with it.
///
///     let playlist = StubPlaylist(spotify, songs: ["a", "b", "c"])
///     ...
///     #expect(model.songIDs == playlist.songs)
final class StubPlaylist: @unchecked Sendable {
    private let id: String
    private let firstPage: Int
    private let lock = NSLock()
    private var current: [String]
    private var version = 1
    private var frozen: [String]?
    private var lagging: (songs: [String], version: Int)?

    init(_ spotify: StubSpotify, id: String = "pl1", songs: [String], firstPage: Int = 100) {
        self.id = id
        self.firstPage = firstPage
        current = songs
        spotify.stub("GET", "playlists/\(id)") { _ in self.details() }
        spotify.stub("GET", "playlists/\(id)/items") { self.items($0) }
        spotify.stub("DELETE", "playlists/\(id)/items") { self.remove($0) }
        spotify.stub("PUT", "playlists/\(id)/items") { self.move($0) }
    }

    var songs: [String] { lock.withLock { current } }

    /// A change made in the Spotify app, say.
    func changeElsewhere(_ change: (inout [String]) -> Void) {
        lock.withLock {
            change(&current)
            version += 1
        }
    }

    /// The next question about the songs is answered with the ones there are now, as when
    /// Spotify answers it just before an edit that was sent after it.
    func freezeNextAnswer() {
        lock.withLock { frozen = current }
    }

    /// Every question from here on is answered as the playlist is now, as when Spotify's answers
    /// take a while to include an edit.
    func fallBehind() {
        lock.withLock { lagging = (current, version) }
    }

    /// Answers with the playlist as it is again.
    func catchUp() {
        lock.withLock { lagging = nil }
    }

    private func songsToAnswerWith() -> [String] {
        defer { frozen = nil }
        return frozen ?? lagging?.songs ?? current
    }

    private func details() -> StubResponse {
        lock.withLock {
            let songs = songsToAnswerWith()
            let page = PlaylistJSON.page(Array(songs.prefix(firstPage)), total: songs.count)
            return .json(PlaylistJSON.playlist(id: id, snapshot: "snap\(lagging?.version ?? version)", items: page))
        }
    }

    private func items(_ request: RecordedRequest) -> StubResponse {
        lock.withLock {
            let songs = songsToAnswerWith()
            let offset = request.query["offset"].flatMap(Int.init) ?? 0
            let limit = request.query["limit"].flatMap(Int.init) ?? 20
            return .json(PlaylistJSON.page(Array(songs.dropFirst(offset).prefix(limit)), offset: offset, total: songs.count))
        }
    }

    private func remove(_ request: RecordedRequest) -> StubResponse {
        lock.withLock {
            let uris = (request.json?["items"] as? [[String: String]])?.compactMap { $0["uri"] } ?? []
            current.removeAll { uris.contains("spotify:track:\($0)") }
            return newSnapshot()
        }
    }

    private func move(_ request: RecordedRequest) -> StubResponse {
        lock.withLock {
            guard let start = request.json?["range_start"] as? Int,
                  let length = request.json?["range_length"] as? Int,
                  let destination = request.json?["insert_before"] as? Int else { return .error(400) }
            let moved = Array(current[start..<(start + length)])
            current.removeSubrange(start..<(start + length))
            current.insert(contentsOf: moved, at: destination > start ? destination - length : destination)
            return newSnapshot()
        }
    }

    private func newSnapshot() -> StubResponse {
        version += 1
        return .json(#"{"snapshot_id": "snap\#(version)"}"#)
    }
}

/// The same numbers every time, for tests that try many edits.
struct SeededNumbers: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var mixed = state
        mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
        mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
        return mixed ^ (mixed >> 31)
    }
}

extension PlaylistPageModel {
    var songIDs: [String] { entries.compactMap(\.item.track?.id) }
}
