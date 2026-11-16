import SwiftUI

/// Now Playing, Library, Account and Search: a tab bar on iPhone, and a sidebar on iPad and Mac.
/// Now Playing is the existing screen, unchanged; the browse sections share a mini player.
struct AppShell: View {
    @ObservedObject var coordinator: PlaybackCoordinator
    @ObservedObject var auth: SpotifyAuthService
    @State private var navigation = AppNavigation()

    var body: some View {
        @Bindable var navigation = navigation
        TabView(selection: $navigation.selection) {
            Tab("Now Playing", systemImage: "quote.bubble", value: AppTab.nowPlaying) {
                NowPlayingView(coordinator: coordinator, auth: auth)
            }
            Tab("Library", systemImage: "square.stack", value: AppTab.library) {
                BrowseStack(path: $navigation.libraryPath, coordinator: coordinator, auth: auth) {
                    LibraryView()
                }
            }
            Tab("Account", systemImage: "person.crop.circle", value: AppTab.account) {
                BrowseStack(path: .constant([]), coordinator: coordinator, auth: auth) {
                    AccountView(coordinator: coordinator, auth: auth)
                }
            }
            Tab("Search", systemImage: "magnifyingglass", value: AppTab.search, role: .search) {
                BrowseStack(path: $navigation.searchPath, coordinator: coordinator, auth: auth) {
                    SearchView()
                }
            }
        }
        .tabViewStyle(.sidebarAdaptable)
        .environment(navigation)
        .addToPlaylistSheetHost()
        .onAppear {
            // Now Playing starts it too, but the app may open on another section one day.
            coordinator.start()
        }
    }
}

/// A browse section's navigation stack, with the app's routes, the mini player along the
/// bottom, the "sign in again" prompt along the top when scopes are missing, and messages
/// from `PlayService`.
struct BrowseStack<Root: View>: View {
    @Binding var path: [AppRoute]
    @ObservedObject var coordinator: PlaybackCoordinator
    @ObservedObject var auth: SpotifyAuthService
    @ViewBuilder var root: Root

    @ObservedObject private var playService = PlayService.shared

    var body: some View {
        NavigationStack(path: $path) {
            root
                .appRouteDestinations()
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if auth.needsReauthorization {
                SignInAgainPrompt(auth: auth, style: .banner)
                    .padding(.horizontal)
                    .padding(.vertical, 8)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            MiniPlayer(coordinator: coordinator, auth: auth)
        }
        .overlay(alignment: .top) {
            if let message = playService.errorMessage ?? playService.confirmation {
                Toast(text: message, isError: playService.errorMessage != nil)
                    .padding(.top, 8)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .animation(.easeInOut(duration: 0.25), value: playService.errorMessage ?? playService.confirmation)
    }
}

/// A short message in a glass capsule.
struct Toast: View {
    let text: String
    var isError = false

    var body: some View {
        Text(text)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.white)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .glassEffect(.regular.tint(isError ? .red.opacity(0.35) : .clear), in: .capsule)
            .padding(.horizontal)
            .accessibilityAddTraits(.isStaticText)
    }
}
