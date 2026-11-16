import Foundation
import Testing
@testable import Lyrics

@Suite("Now Playing title and artist links")
@MainActor
struct NowPlayingLinksTests {
    private func track(albumID: String? = "al1", artists: [Artist] = [Artist(name: "A", id: "ar1")]) -> Track {
        Track(id: "tr1", name: "Song", durationMs: 1000, artists: artists, album: Album(name: "Album", images: [], id: albumID))
    }

    @Test func titleOpensTheAlbum() {
        #expect(NowPlayingLinks.albumRoute(for: track()) == .album(id: "al1"))
    }

    @Test func titleWithoutAlbumIsPlainText() {
        #expect(NowPlayingLinks.albumRoute(for: track(albumID: nil)) == nil)
        #expect(NowPlayingLinks.albumRoute(for: track(albumID: "")) == nil)
    }

    @Test func artistNameOpensTheArtist() {
        let routes = NowPlayingLinks.artistRoutes(for: track())
        #expect(routes.map(\.route) == [.artist(id: "ar1")])
        #expect(routes.map(\.name) == ["A"])
    }

    @Test func severalArtistsKeepCreditOrderAndSkipThoseWithoutPages() {
        let artists = [Artist(name: "B", id: "ar2"), Artist(name: "Local", id: nil), Artist(name: "C", id: "ar3"), Artist(name: "Empty", id: "")]
        let routes = NowPlayingLinks.artistRoutes(for: track(artists: artists))
        #expect(routes.map(\.name) == ["B", "C"])
        #expect(routes.map(\.route) == [.artist(id: "ar2"), .artist(id: "ar3")])
    }

    @Test func localFileHasNoLinks() {
        let local = track(albumID: nil, artists: [Artist(name: "Me")])
        #expect(NowPlayingLinks.albumRoute(for: local) == nil)
        #expect(NowPlayingLinks.artistRoutes(for: local).isEmpty)
    }

    @Test func tappingTheTitleOnIPhonePutsThePlayerDownAndOpensTheAlbum() throws {
        let navigation = AppNavigation(nowPlayingIsTab: false)
        #expect(navigation.isNowPlayingShowing)
        navigation.open(try #require(NowPlayingLinks.albumRoute(for: track())))
        #expect(!navigation.isNowPlayingShowing)
        #expect(navigation.selection == .library)
        #expect(navigation.libraryPath == [.album(id: "al1")])
    }

    @Test func tappingTheArtistOnIPadAndMacLeavesNowPlayingForTheArtist() throws {
        let navigation = AppNavigation(nowPlayingIsTab: true)
        navigation.selection = .search
        navigation.selection = .nowPlaying
        navigation.open(try #require(NowPlayingLinks.artistRoutes(for: track()).first).route)
        #expect(navigation.selection == .search)
        #expect(navigation.searchPath == [.artist(id: "ar1")])
    }
}
