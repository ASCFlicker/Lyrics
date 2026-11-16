import Foundation
import SwiftUI
import Testing
@testable import Lyrics

@Suite("Now Playing control layout")
struct PlayerControlsLayoutTests {
    private func track(id: String = "tr1", uri: String? = nil) -> Track {
        Track(id: id, name: "Song", durationMs: 1000, artists: [Artist(name: "A")], album: Album(name: "Album", images: []), uri: uri)
    }

    @Test func shuffleAndRepeatFrameTheTransportButtons() {
        #expect(PlaybackControls.Control.allCases == [.shuffle, .previous, .playPause, .next, .repeat])
    }

    @Test func playPauseFollowsPlayback() {
        #expect(PlaybackControls.Control.playPause.symbol(isPlaying: true, repeatMode: nil) == "pause.fill")
        #expect(PlaybackControls.Control.playPause.label(isPlaying: true) == "Pause")
        #expect(PlaybackControls.Control.playPause.symbol(isPlaying: false, repeatMode: nil) == "play.fill")
        #expect(PlaybackControls.Control.playPause.label(isPlaying: false) == "Play")
    }

    @Test func repeatShowsOneSongMode() {
        let control = PlaybackControls.Control.repeat
        #expect(control.symbol(isPlaying: false, repeatMode: nil) == "repeat")
        #expect(control.symbol(isPlaying: false, repeatMode: .context) == "repeat")
        #expect(control.symbol(isPlaying: false, repeatMode: .track) == "repeat.1")
    }

    @Test func modeButtonsAreSmallerThanTransport() {
        let sizes = PlaybackControls.Control.allCases.map(\.symbolSize)
        #expect(sizes.first == sizes.last)
        #expect(sizes[0] < sizes[1])
        #expect(sizes[2] == sizes.max())
    }

    @Test func likedHeartIsPinkAndFilled() {
        #expect(PlayerOptionsBar.likeSymbol(isSaved: true) == "heart.fill")
        #expect(PlayerOptionsBar.likeColor(isSaved: true) == .pink)
        #expect(PlayerOptionsBar.likeSymbol(isSaved: false) == "heart")
        #expect(PlayerOptionsBar.likeColor(isSaved: false) == .white)
    }

    @Test func volumeStepsStayInRange() {
        #expect(VolumeSlider.stepped(42, up: true) == 52)
        #expect(VolumeSlider.stepped(42, up: false) == 32)
        #expect(VolumeSlider.stepped(95, up: true) == 100)
        #expect(VolumeSlider.stepped(4, up: false) == 0)
    }

    @Test func moreMenuOpensSongInSpotify() {
        #expect(TrackMoreMenu.spotifyURL(for: track())?.absoluteString == "spotify:track:tr1")
        #expect(TrackMoreMenu.webURL(for: track())?.absoluteString == "https://open.spotify.com/track/tr1")
        let episode = track(uri: "spotify:episode:ep1")
        #expect(TrackMoreMenu.webURL(for: episode)?.absoluteString == "https://open.spotify.com/episode/ep1")
    }

    @Test func localFilesCantBeOpenedInSpotify() {
        let local = track(id: "", uri: "spotify:local:Artist:Album:Song:120")
        #expect(TrackMoreMenu.spotifyURL(for: local) == nil)
        #expect(TrackMoreMenu.webURL(for: local) == nil)
        #expect(TrackMoreMenu.spotifyURL(for: track(id: "")) == nil)
    }
}
