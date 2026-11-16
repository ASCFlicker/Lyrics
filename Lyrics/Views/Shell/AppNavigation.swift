import SwiftUI

/// The app's top-level sections: tabs on iPhone, the sidebar on iPad and Mac.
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
}

/// Which section is showing and each browse section's stack of pages. In the environment
/// inside the app shell; read it as `@Environment(AppNavigation.self) var navigation:
/// AppNavigation?`, which is `nil` in previews.
@MainActor
@Observable
final class AppNavigation {
    var selection: AppTab = .nowPlaying {
        didSet {
            if selection.isBrowseSection { lastBrowseTab = selection }
        }
    }
    var searchPath: [AppRoute] = []
    var libraryPath: [AppRoute] = []
    /// Where `open` pushes a page while Now Playing or Account is showing.
    private(set) var lastBrowseTab: AppTab = .library

    /// Pushes `route` onto the section showing, or onto the last browse section when Now
    /// Playing or Account is showing (from Now Playing's menu, say), switching to it.
    func open(_ route: AppRoute) {
        if !selection.isBrowseSection {
            selection = lastBrowseTab
        }
        switch selection {
        case .search: searchPath.append(route)
        case .library, .nowPlaying, .account: libraryPath.append(route)
        }
    }

    func showNowPlaying() {
        selection = .nowPlaying
    }
}

/// The page for each `AppRoute`.
struct AppRouteDestination: View {
    let route: AppRoute

    var body: some View {
        switch route {
        case .album(let id): AlbumView(id: id)
        case .artist(let id): ArtistView(id: id)
        case .playlist(let id): PlaylistView(id: id)
        }
    }
}

extension View {
    /// Registers the app's routes on a navigation stack. `BrowseStack` does this already.
    func appRouteDestinations() -> some View {
        navigationDestination(for: AppRoute.self) { AppRouteDestination(route: $0) }
    }
}
