import SwiftUI
#if os(iOS)
import UIKit
#endif

/// The app's top-level sections: tabs on iPhone, the sidebar on iPad and Mac. Now Playing is
/// a section only on iPad and Mac; see `AppNavigation.nowPlayingIsTab`.
enum AppTab: Hashable {
    case nowPlaying, search, library, account

    /// Search and Library, the sections that open albums, artists and playlists.
    var isBrowseSection: Bool {
        self == .search || self == .library
    }
}

/// Pages a browse screen can open. Every one goes through the single switch in
/// `AppRouteDestination`, so a feature only fills in its own view.
enum AppRoute: Hashable {
    case album(id: String)
    case artist(id: String)
    case playlist(id: String)
    /// Liked Songs, in the Library.
    case likedSongs
    /// Search's See All, for one type of result.
    case searchCategory(SearchCategoryLoader)
}

/// Which section is showing and each browse section's stack of pages. In the environment
/// inside the app shell; read it as `@Environment(AppNavigation.self) var navigation:
/// AppNavigation?`, which is `nil` in previews.
///
/// Now Playing is a section of its own on iPad and Mac (`nowPlayingIsTab`). On iPhone it has
/// no tab: it's a player that slides up over the sections from the mini player, and back down.
@MainActor
@Observable
final class AppNavigation {
    /// iPad and Mac, where Now Playing sits in the sidebar with the other sections.
    let nowPlayingIsTab: Bool

    var selection: AppTab {
        didSet {
            if selection.isBrowseSection { lastBrowseTab = selection }
        }
    }
    var searchPath: [AppRoute] = []
    var libraryPath: [AppRoute] = []
    /// iPhone: the player is up, covering the sections and the tab bar.
    private(set) var isNowPlayingExpanded: Bool
    /// Where `open` pushes a page while Now Playing or Account is showing.
    private(set) var lastBrowseTab: AppTab = .library
    /// iPhone: the app just opened with the player up and nobody has moved it yet, so
    /// `settleLaunch` may still put it away if nothing turns out to be playing.
    private var isSettlingLaunch: Bool

    /// The app opens on Now Playing either way: the section on iPad and Mac, and on iPhone
    /// the player, up over Library.
    init(nowPlayingIsTab: Bool? = nil) {
        let nowPlayingIsTab = nowPlayingIsTab ?? Self.platformHasNowPlayingTab
        self.nowPlayingIsTab = nowPlayingIsTab
        selection = nowPlayingIsTab ? .nowPlaying : .library
        isNowPlayingExpanded = !nowPlayingIsTab
        isSettlingLaunch = !nowPlayingIsTab
    }

    /// False on iPhone, whose tab bar would only repeat the mini player above it. That holds
    /// on iPhone Duo's big inner screen too: it folds and unfolds while the app runs, and the
    /// player, which lays itself out like iPad's section there, keeps its place and state
    /// through both, where switching to a sidebar section would rebuild it each time.
    static var platformHasNowPlayingTab: Bool {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom != .phone
        #else
        true
        #endif
    }

    /// Now Playing is on screen, as a section or as the player.
    var isNowPlayingShowing: Bool {
        nowPlayingIsTab ? selection == .nowPlaying : isNowPlayingExpanded
    }

    /// Pushes `route` onto the section showing, or onto the last browse section when Now
    /// Playing or Account is showing (from Now Playing's title or artist, say), switching to it. The
    /// iPhone's player goes down, so the page can be seen.
    func open(_ route: AppRoute) {
        hideNowPlaying()
        if !selection.isBrowseSection {
            selection = lastBrowseTab
        }
        switch selection {
        case .search: Self.push(route, onto: &searchPath)
        case .library, .nowPlaying, .account: Self.push(route, onto: &libraryPath)
        }
    }

    /// Adds `route`, unless it's the page already on top: opening the playing song's album
    /// twice shouldn't take two Backs to leave.
    private static func push(_ route: AppRoute, onto path: inout [AppRoute]) {
        if path.last != route { path.append(route) }
    }

    func showNowPlaying() {
        isSettlingLaunch = false
        if nowPlayingIsTab {
            selection = .nowPlaying
        } else {
            isNowPlayingExpanded = true
        }
    }

    /// iPhone: slides the player back down to the mini player.
    func hideNowPlaying() {
        isSettlingLaunch = false
        isNowPlayingExpanded = false
    }

    /// iPhone, once after launch: the app opens with the player up, which suits a song that's
    /// already playing. When Spotify says nothing is, the player goes down to Library instead
    /// of sitting on "Nothing playing". Until Spotify has answered, the status is only why it
    /// couldn't be asked (offline for a moment, say), so the player waits. After a song shows up,
    /// or the player is moved by hand, this does nothing.
    func settleLaunch(hasSong: Bool, playerStatus: String?, hasAnswered: Bool = true) {
        guard isSettlingLaunch else { return }
        if hasSong {
            isSettlingLaunch = false
        } else if hasAnswered, playerStatus != nil {
            hideNowPlaying()
        }
    }
}

/// How far the iPhone's player has been pulled down. Its own object, read only where the
/// player is moved, so following the finger moves the player without laying out the app's
/// sections or Now Playing again on every frame, which left the player trailing the finger.
@Observable
final class NowPlayingPull {
    var offset: CGFloat = 0

    /// Where the player sits: following the pull while it's up, and out of sight below the
    /// screen, `below` it, while it's down.
    static func position(isUp: Bool, offset: CGFloat, below: CGFloat) -> CGFloat {
        isUp ? offset : below
    }
}

/// The drag that pulls the iPhone's player down to the mini player.
enum NowPlayingDismissDrag {
    /// How far the player follows a drag: down with the finger, and not up at all.
    static func offset(translation: CGFloat) -> CGFloat {
        max(0, translation)
    }

    /// Letting go puts the player away after a long enough pull or a quick flick down.
    static func dismisses(translation: CGFloat, predictedTranslation: CGFloat) -> Bool {
        translation > 120 || (translation > 20 && predictedTranslation > 320)
    }

    /// How far the player comes down before the side toolbar steps aside, so a sideways drag
    /// that wobbles down a point or two leaves it be.
    static let toolbarThreshold: CGFloat = 10

    /// Whether the side toolbar is aside during a drag: from when the player is pulled
    /// `toolbarThreshold` down until the drag ends, so it doesn't blink as the finger goes up
    /// and down.
    static func toolbarStepsAside(translation: CGFloat, alreadyAside: Bool) -> Bool {
        alreadyAside || offset(translation: translation) > toolbarThreshold
    }
}

/// Where the iPhone player's handle sits. Under a status bar it sits just below it, and the
/// status bar takes the pull too. In landscape there's no status bar and no top safe area, and
/// neither is there on iPhone Duo's screens, which keep the status bar at the side or in a
/// corner, so a handle at the top would sit on the screen's edge, where a swipe down opens
/// Notification Center instead; there it moves down, clear of the edge.
enum NowPlayingHandlePlacement {
    /// Below this, the top safe area has no status bar over it.
    static let statusBarThreshold: CGFloat = 20
    /// How far the handle sits from the screen's edge when nothing is above it.
    static let edgeClearance: CGFloat = 14
    /// The handle's height.
    static let height: CGFloat = 5

    /// The space above the handle, inside the safe area.
    static func topPadding(safeAreaTop: CGFloat) -> CGFloat {
        safeAreaTop < statusBarThreshold ? edgeClearance : 1
    }

    /// How far the handle reaches below the top of the safe area. The player's pieces start
    /// below this, so the handle doesn't sit on them.
    static func bottom(safeAreaTop: CGFloat) -> CGFloat {
        topPadding(safeAreaTop: safeAreaTop) + height
    }

    /// How far the handle's touch area reaches below the top of the handle.
    static let touchReach: CGFloat = 21

    /// How tall the handle's touch area is, from the top of the safe area, so it reaches a
    /// little below the handle wherever it sits.
    static func touchHeight(safeAreaTop: CGFloat) -> CGFloat {
        topPadding(safeAreaTop: safeAreaTop) + touchReach
    }

    /// The bottom of the handle's touch area, from the handle's `bottom`, or 0 without a
    /// handle (`bottom` 0). Pieces that would take a tap or a drag start below it.
    static func touchBottom(handleBottom: CGFloat) -> CGFloat {
        handleBottom > 0 ? handleBottom - height + touchReach : 0
    }

    /// While the player is up with no status bar above its handle, the first swipe down from
    /// the top edge goes to the app, so it can put the player away; Notification Center then
    /// needs a second swipe. That's landscape on iPhone, and upright too on iPhone Duo, whose
    /// status bar isn't across the top.
    static func defersTopSystemGestures(isPlayerUp: Bool, safeAreaTop: CGFloat) -> Bool {
        isPlayerUp && safeAreaTop < statusBarThreshold
    }
}

/// The page for each `AppRoute`.
struct AppRouteDestination: View {
    let route: AppRoute

    @Environment(\.libraryModel) private var library

    var body: some View {
        switch route {
        case .album(let id): AlbumView(id: id)
        case .artist(let id): ArtistView(id: id)
        case .playlist(let id): PlaylistView(id: id)
        case .likedSongs:
            if let library {
                LibraryLikedSongsView(model: library, pager: library.likedSongs)
            }
        case .searchCategory(let loader): SearchCategoryView(loader: loader)
        }
    }
}

extension View {
    /// Registers the app's routes on a navigation stack. `BrowseStack` does this already. Open
    /// pages start over with a new sign-in (`SpotifyAuthService.signInGeneration`), which may be
    /// another account's.
    func appRouteDestinations(signIn: Int = 0) -> some View {
        navigationDestination(for: AppRoute.self) { AppRouteDestination(route: $0).id(signIn) }
    }
}
