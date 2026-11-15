import Foundation
import Testing
@testable import Lyrics

@Suite("Player state and controls API")
struct PlayerStateTests {
    let spotify = StubSpotify()

    @Test func playbackStateDecodesSongAndSettings() async throws {
        spotify.stub("GET", "me/player", fixture: "player_state")

        let state = try #require(try await spotify.api.playbackState())

        #expect(state.nowPlaying.item?.id == "tr1")
        #expect(state.nowPlaying.isPlaying)
        #expect(state.nowPlaying.progressMs == 61000)
        #expect(state.nowPlaying.type == "track")
        #expect(state.shuffle)
        #expect(state.repeatMode == .context)
        #expect(state.context == PlaybackContext(type: "playlist", uri: "spotify:playlist:pl1"))
        #expect(state.device?.id == "dev-kitchen")
        #expect(state.device?.volumePercent == 42)
        #expect(state.options.canSetVolume)
    }

    @Test func nothingPlayingIsNil() async throws {
        spotify.stub("GET", "me/player", .noContent)
        #expect(try await spotify.api.playbackState() == nil)
    }

    @Test func missingSettingsDecodeToDefaults() throws {
        let json = #"{"is_playing": false, "item": null, "device": {"name": "Phone", "type": "Smartphone", "volume_percent": null}}"#
        let state = try JSONDecoder().decode(PlaybackState.self, from: Data(json.utf8))

        #expect(state.shuffle == false)
        #expect(state.repeatMode == .off)
        #expect(state.context == nil)
        #expect(state.nowPlaying.item == nil)
        // No volume reported means no slider.
        #expect(state.device?.supportsVolume == false)
        #expect(state.options.canSetVolume == false)
    }

    @Test func unknownRepeatStateDoesNotSinkThePoll() throws {
        let json = #"{"is_playing": true, "repeat_state": "sometimes", "shuffle_state": true}"#
        let state = try JSONDecoder().decode(PlaybackState.self, from: Data(json.utf8))
        #expect(state.repeatMode == .off)
        #expect(state.shuffle)
    }

    @Test func deviceThatRefusesVolumeHidesTheSlider() throws {
        let json = #"{"id": "d", "name": "TV", "type": "TV", "is_active": true, "volume_percent": 30, "supports_volume": false}"#
        let device = try JSONDecoder().decode(PlayerDevice.self, from: Data(json.utf8))
        #expect(PlayerOptions(device: device).canSetVolume == false)
    }

    @Test func repeatCyclesOffAllOne() {
        #expect(RepeatMode.off.next == .context)
        #expect(RepeatMode.context.next == .track)
        #expect(RepeatMode.track.next == .off)
        #expect(RepeatMode.track.symbol == "repeat.1")
        #expect(RepeatMode.context.symbol == "repeat")
    }

    @Test func setRepeatSendsTheState() async throws {
        spotify.stub("PUT", "me/player/repeat", .noContent)

        try await spotify.api.setRepeat(.track)
        try await spotify.api.setRepeat(.off, deviceID: "dev1")

        let requests = spotify.requests("PUT", "me/player/repeat")
        #expect(requests.map { $0.query["state"] } == ["track", "off"])
        #expect(requests[0].query["device_id"] == nil)
        #expect(requests[1].query["device_id"] == "dev1")
    }

    @Test func setVolumeIsClampedToAPercentage() async throws {
        spotify.stub("PUT", "me/player/volume", .noContent)

        try await spotify.api.setVolume(55)
        try await spotify.api.setVolume(140)
        try await spotify.api.setVolume(-3)

        #expect(spotify.requests("PUT", "me/player/volume").map { $0.query["volume_percent"] } == ["55", "100", "0"])
    }

    @Test func setVolumeOnADeviceWithoutVolumeControlFails() async throws {
        spotify.stub("PUT", "me/player/volume", .error(403, message: "Cannot control device volume", reason: "VOLUME_CONTROL_DISALLOW"))

        await #expect(throws: SpotifyAPIError.server(403, "Cannot control device volume")) {
            try await spotify.api.setVolume(20)
        }
    }

    @MainActor
    @Test func optionsKeepWhileAPausedSongIsHeld() {
        let shown = PlayerOptions(shuffle: true, repeatMode: .track)
        let polled = PlaybackState(nowPlaying: CurrentlyPlaying(isPlaying: true, progressMs: 0, item: nil, timestamp: nil), shuffle: false)

        // A fresh answer wins.
        #expect(SpotifyPlayerService.options(from: polled, keeping: shown, showingSong: true) == PlayerOptions())
        // Spotify stopped reporting the paused song, which stays up, and so do its settings.
        #expect(SpotifyPlayerService.options(from: nil, keeping: shown, showingSong: true) == shown)
        // Once the song is gone, so are they.
        #expect(SpotifyPlayerService.options(from: nil, keeping: shown, showingSong: false) == nil)
    }
}
