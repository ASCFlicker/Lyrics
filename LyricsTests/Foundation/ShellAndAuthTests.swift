import Foundation
import Testing
#if os(iOS)
import UIKit
#endif
@testable import Lyrics

@MainActor
@Suite("App navigation")
struct AppNavigationTests {
    @Test func opensOnTheBrowseSectionShowing() {
        let navigation = AppNavigation(nowPlayingIsTab: true)
        navigation.selection = .search
        navigation.open(.album(id: "al1"))
        #expect(navigation.searchPath == [.album(id: "al1")])
        #expect(navigation.libraryPath.isEmpty)
    }

    @Test func openingFromNowPlayingGoesToTheLastBrowseSection() {
        let navigation = AppNavigation(nowPlayingIsTab: true)
        #expect(navigation.selection == .nowPlaying)
        navigation.open(.artist(id: "ar1"))
        #expect(navigation.selection == .library)
        #expect(navigation.libraryPath == [.artist(id: "ar1")])

        navigation.selection = .search
        navigation.showNowPlaying()
        #expect(navigation.selection == .nowPlaying)
        #expect(navigation.isNowPlayingShowing)
        navigation.open(.playlist(id: "pl1"))
        #expect(navigation.selection == .search)
        #expect(navigation.searchPath == [.playlist(id: "pl1")])
    }

    @Test func openingThePageOnTopAgainDoesntStackACopy() {
        let navigation = AppNavigation(nowPlayingIsTab: true)
        navigation.open(.album(id: "al1"))
        navigation.showNowPlaying()
        navigation.open(.album(id: "al1"))
        #expect(navigation.selection == .library)
        #expect(navigation.libraryPath == [.album(id: "al1")])

        // Another page in between makes it a new visit.
        navigation.open(.artist(id: "ar1"))
        navigation.open(.album(id: "al1"))
        #expect(navigation.libraryPath == [.album(id: "al1"), .artist(id: "ar1"), .album(id: "al1")])
    }

    /// Liked Songs and See All are pages like the others, so opening an album from them goes on
    /// top, and Back returns to them.
    @Test func pagesOpenOnTopOfLikedSongsAndSeeAll() {
        let navigation = AppNavigation(nowPlayingIsTab: false)
        navigation.selection = .library
        navigation.libraryPath = [.likedSongs]
        navigation.open(.album(id: "al1"))
        #expect(navigation.libraryPath == [.likedSongs, .album(id: "al1")])

        let songs = AppRoute.searchCategory(SearchCategoryLoader(query: "night", type: .track))
        navigation.selection = .search
        navigation.searchPath = [songs]
        navigation.open(.artist(id: "ar1"))
        #expect(navigation.searchPath == [songs, .artist(id: "ar1")])
    }

    @Test func sidebarNowPlayingNeverUsesThePlayer() {
        let navigation = AppNavigation(nowPlayingIsTab: true)
        #expect(!navigation.isNowPlayingExpanded)
        navigation.showNowPlaying()
        #expect(!navigation.isNowPlayingExpanded)
        // Nothing playing leaves the section where it is.
        navigation.settleLaunch(hasSong: false, playerStatus: "Nothing playing on Spotify")
        #expect(navigation.selection == .nowPlaying)
    }

    #if os(iOS)
    @Test func onlyIPhoneDropsTheNowPlayingTab() {
        #expect(AppNavigation.platformHasNowPlayingTab == (UIDevice.current.userInterfaceIdiom != .phone))
    }
    #else
    @Test func macKeepsTheNowPlayingSection() {
        #expect(AppNavigation.platformHasNowPlayingTab)
        #expect(AppNavigation().selection == .nowPlaying)
    }
    #endif
}

@MainActor
@Suite("iPhone player")
struct PhonePlayerNavigationTests {
    private func phone() -> AppNavigation { AppNavigation(nowPlayingIsTab: false) }

    @Test func opensWithThePlayerUpOverLibrary() {
        let navigation = phone()
        #expect(navigation.selection == .library)
        #expect(navigation.isNowPlayingExpanded)
        #expect(navigation.isNowPlayingShowing)
    }

    @Test func miniPlayerRaisesThePlayerWithoutChangingSection() {
        let navigation = phone()
        navigation.hideNowPlaying()
        navigation.selection = .search
        #expect(!navigation.isNowPlayingShowing)

        navigation.showNowPlaying()
        #expect(navigation.isNowPlayingExpanded)
        #expect(navigation.selection == .search)

        navigation.hideNowPlaying()
        #expect(!navigation.isNowPlayingExpanded)
        #expect(navigation.selection == .search)
    }

    @Test func openingAPageFromThePlayerPutsItAway() {
        let navigation = phone()
        navigation.open(.album(id: "al1"))
        #expect(!navigation.isNowPlayingExpanded)
        #expect(navigation.selection == .library)
        #expect(navigation.libraryPath == [.album(id: "al1")])

        navigation.selection = .search
        navigation.showNowPlaying()
        navigation.open(.artist(id: "ar1"))
        #expect(!navigation.isNowPlayingExpanded)
        #expect(navigation.searchPath == [.artist(id: "ar1")])

        // From Account, which opens no pages, it lands on the last browse section.
        navigation.selection = .account
        navigation.showNowPlaying()
        navigation.open(.playlist(id: "pl1"))
        #expect(navigation.selection == .search)
        #expect(navigation.searchPath == [.artist(id: "ar1"), .playlist(id: "pl1")])
    }

    @Test func launchWithNothingPlayingSettlesOnLibrary() {
        let navigation = phone()
        // Still waiting to hear from Spotify.
        navigation.settleLaunch(hasSong: false, playerStatus: nil)
        #expect(navigation.isNowPlayingExpanded)

        navigation.settleLaunch(hasSong: false, playerStatus: "Nothing playing on Spotify")
        #expect(!navigation.isNowPlayingExpanded)
        #expect(navigation.selection == .library)
    }

    @Test func aFailedFirstPollLeavesThePlayerUp() {
        let navigation = phone()
        navigation.settleLaunch(hasSong: false, playerStatus: "The Internet connection appears to be offline.", hasAnswered: false)
        #expect(navigation.isNowPlayingExpanded)

        // The next poll finds the song.
        navigation.settleLaunch(hasSong: true, playerStatus: nil, hasAnswered: true)
        #expect(navigation.isNowPlayingExpanded)

        let idle = phone()
        idle.settleLaunch(hasSong: false, playerStatus: "Offline", hasAnswered: false)
        idle.settleLaunch(hasSong: false, playerStatus: "Nothing playing on Spotify", hasAnswered: true)
        #expect(!idle.isNowPlayingExpanded)
    }

    @Test func launchWithASongKeepsThePlayerUp() {
        let navigation = phone()
        navigation.settleLaunch(hasSong: true, playerStatus: nil)
        #expect(navigation.isNowPlayingExpanded)
        // The song stopping later doesn't close a player that's being looked at.
        navigation.settleLaunch(hasSong: false, playerStatus: "Nothing playing on Spotify")
        #expect(navigation.isNowPlayingExpanded)
    }

    @Test func settlingOnlyHappensBeforeThePlayerIsMoved() {
        let navigation = phone()
        navigation.hideNowPlaying()
        navigation.showNowPlaying()
        navigation.settleLaunch(hasSong: false, playerStatus: "Nothing playing on Spotify")
        #expect(navigation.isNowPlayingExpanded)
    }

    @Test func playerFollowsADragDownOnly() {
        #expect(NowPlayingDismissDrag.offset(translation: 80) == 80)
        #expect(NowPlayingDismissDrag.offset(translation: -40) == 0)
    }

    @Test(arguments: [
        (200.0, 200.0, true),     // a long pull
        (40.0, 600.0, true),      // a quick flick
        (60.0, 90.0, false),      // a short, slow pull springs back
        (5.0, 900.0, false),      // barely moved
        (-80.0, -400.0, false)    // upward
    ])
    func dragPutsThePlayerAway(translation: Double, predicted: Double, dismisses: Bool) {
        #expect(NowPlayingDismissDrag.dismisses(translation: translation, predictedTranslation: predicted) == dismisses)
    }

    @Test func handleSitsJustBelowTheStatusBarInPortrait() {
        // A Dynamic Island iPhone's portrait safe area.
        #expect(NowPlayingHandlePlacement.topPadding(safeAreaTop: 59) == 1)
        #expect(NowPlayingHandlePlacement.touchHeight(safeAreaTop: 59) == 22)
    }

    @Test(arguments: [0.0, 8.0])
    func handleMovesClearOfTheTopEdgeWithoutAStatusBar(safeAreaTop: Double) {
        let padding = NowPlayingHandlePlacement.topPadding(safeAreaTop: safeAreaTop)
        #expect(padding == NowPlayingHandlePlacement.edgeClearance)
        #expect(padding >= 12)
        // The touch area still reaches below the handle.
        #expect(NowPlayingHandlePlacement.touchHeight(safeAreaTop: safeAreaTop) > padding + 5)
    }

    @Test(arguments: [
        (true, 0.0, true),       // up in landscape, or upright on iPhone Duo: the app gets the first swipe from the top
        (true, 8.0, true),       // a small inset without a status bar in it
        (true, 59.0, false),     // under a status bar, Notification Center keeps the first swipe
        (false, 0.0, false),     // down in Library, nothing to put away
        (false, 59.0, false)
    ])
    func topEdgeSwipeGoesToThePlayerOnlyWithoutAStatusBar(isUp: Bool, safeAreaTop: Double, defers: Bool) {
        #expect(NowPlayingHandlePlacement.defersTopSystemGestures(isPlayerUp: isUp, safeAreaTop: safeAreaTop) == defers)
    }
}

@Suite("Sign-in scopes")
struct ScopeTests {
    @Test func everyBrowsingScopeIsRequested() {
        let scopes = Set(SpotifyAuthService.requiredScopes)
        for scope in [
            "user-read-currently-playing", "user-read-playback-state", "user-modify-playback-state",
            "user-library-read", "user-library-modify",
            "playlist-read-private", "playlist-read-collaborative",
            "playlist-modify-private", "playlist-modify-public",
            "user-follow-read", "user-follow-modify",
            "user-read-recently-played", "user-top-read"
        ] {
            #expect(scopes.contains(scope), "\(scope)")
        }
    }

    @Test func oldSessionsMissTheBrowsingScopes() {
        let granted = SpotifyAuthService.grantedScopes("user-read-currently-playing user-read-playback-state user-modify-playback-state")
        let missing = SpotifyAuthService.missingScopes(granted: granted)
        #expect(missing.contains("user-library-read"))
        #expect(!missing.contains("user-modify-playback-state"))
    }

    @Test func fullGrantMissesNothing() {
        let granted = SpotifyAuthService.grantedScopes(SpotifyAuthService.requiredScopes.joined(separator: " "))
        #expect(SpotifyAuthService.missingScopes(granted: granted).isEmpty)
    }

    @Test func noSavedScopeMissesEverything() {
        let missing = SpotifyAuthService.missingScopes(granted: SpotifyAuthService.grantedScopes(nil))
        #expect(missing == Set(SpotifyAuthService.requiredScopes))
    }
}

@Suite("Track row formatting")
struct TrackRowFormattingTests {
    @Test(arguments: [
        (0, "0:00"),
        (59_999, "0:59"),
        (187_000, "3:07"),
        (3_765_000, "1:02:45")
    ])
    func duration(ms: Int, expected: String) {
        #expect(TrackRow.formatDuration(ms: ms) == expected)
    }
}

@Suite("The iPhone player's pull")
struct NowPlayingPullTests {
    @Test func playerFollowsThePullWhileUp() {
        #expect(NowPlayingPull.position(isUp: true, offset: 0, below: 900) == 0)
        #expect(NowPlayingPull.position(isUp: true, offset: 140, below: 900) == 140)
    }

    @Test func playerStaysOutOfSightWhileDown() {
        // A pull left over from a drag doesn't bring it back into view.
        #expect(NowPlayingPull.position(isUp: false, offset: 140, below: 900) == 900)
    }

    /// It fades instead of sliding then: out where the finger let go, and back in at the top.
    @Test func withReduceMotionThePlayerFollowsThePullButNeverGoesBelow() {
        #expect(NowPlayingPull.position(isUp: true, offset: 140, below: 900, fades: true) == 140)
        #expect(NowPlayingPull.position(isUp: false, offset: 140, below: 900, fades: true) == 0)
    }

    @Test func pullStartsAtRest() {
        #expect(NowPlayingPull().offset == 0)
    }
}
