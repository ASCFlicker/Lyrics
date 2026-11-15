import Foundation
import Testing
@testable import Lyrics

@MainActor
@Suite("App navigation")
struct AppNavigationTests {
    @Test func opensOnTheBrowseSectionShowing() {
        let navigation = AppNavigation()
        navigation.selection = .search
        navigation.open(.album(id: "al1"))
        #expect(navigation.searchPath == [.album(id: "al1")])
        #expect(navigation.libraryPath.isEmpty)
    }

    @Test func openingFromNowPlayingGoesToTheLastBrowseSection() {
        let navigation = AppNavigation()
        navigation.open(.artist(id: "ar1"))
        #expect(navigation.selection == .library)
        #expect(navigation.libraryPath == [.artist(id: "ar1")])

        navigation.selection = .search
        navigation.showNowPlaying()
        navigation.open(.playlist(id: "pl1"))
        #expect(navigation.selection == .search)
        #expect(navigation.searchPath == [.playlist(id: "pl1")])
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
