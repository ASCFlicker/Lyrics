import Combine
import Foundation
@testable import Lyrics

/// Counts what each poll announces to every view following the player. Requests are answered
/// in-process by `StubSpotify`; an unstubbed one gets a 404, never the network.
@main
@MainActor
enum Benchmark {
    static let polls = 100

    nonisolated static func state(isPlaying: Bool, progressMs: Int) -> StubResponse {
        .json(#"""
        {"is_playing": \#(isPlaying), "progress_ms": \#(progressMs), "currently_playing_type": "track",
         "shuffle_state": false, "repeat_state": "off", "context": {"type": "playlist", "uri": "spotify:playlist:pl1"},
         "device": {"id": "d1", "name": "Phone", "type": "Smartphone", "is_active": true, "volume_percent": 40, "supports_volume": true},
         "item": {"id": "tr1", "uri": "spotify:track:tr1", "name": "Song", "duration_ms": 200000,
                  "artists": [{"name": "Artist"}], "album": {"name": "Album", "images": []}}}
        """#)
    }

    static func measure(_ name: String, respond: @escaping @Sendable (RecordedRequest) -> StubResponse) async {
        let spotify = StubSpotify()
        spotify.stub("GET", "me", json: #"{"id": "me"}"#)
        spotify.stub("GET", "me/player", respond: respond)
        let player = SpotifyPlayerService(
            api: spotify.api,
            auth: SpotifyAuthService(storage: MemoryTokenStorage.signedIn(), session: spotify.session),
            followsAppVisibility: false,
            resolveDevice: { _, _ in nil }
        )
        await player.pollOnce()
        var changes = 0
        let following = player.objectWillChange.sink { changes += 1 }
        for _ in 0..<polls { await player.pollOnce() }
        following.cancel()
        print("\(name): \(changes) objectWillChange in \(polls) polls, \(Double(changes) / Double(polls)) each")
    }

    static func main() async {
        let start = Date()
        await measure("playing on") { _ in
            state(isPlaying: true, progressMs: 10_000 + Int(Date().timeIntervalSince(start) * 1000))
        }
        await measure("paused") { _ in state(isPlaying: false, progressMs: 60_000) }
        await measure("episode") { _ in
            .json(#"{"is_playing": true, "progress_ms": 1000, "currently_playing_type": "episode", "item": null}"#)
        }
    }
}
