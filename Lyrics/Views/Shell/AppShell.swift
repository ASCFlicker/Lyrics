import SwiftUI
#if os(iOS)
import UIKit
#endif

/// Library, Account and Search, with Now Playing: a tab bar on iPhone, and a sidebar on iPad
/// and Mac. On iPad and Mac Now Playing is a section like the others. On iPhone it's a player
/// over the sections instead: it slides up from the mini player, and back down from its
/// handle or a pull on the song's art or title.
struct AppShell: View {
    @ObservedObject var coordinator: PlaybackCoordinator
    @ObservedObject var auth: SpotifyAuthService
    @State private var navigation = AppNavigation()
    /// How far the iPhone's player has been pulled down.
    @State private var dragOffset: CGFloat = 0

    var body: some View {
        sections
            // VoiceOver shouldn't read the sections through the player.
            .accessibilityHidden(navigation.isNowPlayingExpanded)
            .overlay {
                if !navigation.nowPlayingIsTab {
                    player
                }
            }
            .environment(navigation)
            .addToPlaylistSheetHost()
            .onAppear {
                // Now Playing starts it too, but the app may open on another section one day.
                coordinator.start()
            }
            .onChange(of: [coordinator.track?.id, coordinator.playerStatus], initial: true) {
                navigation.settleLaunch(hasSong: coordinator.track != nil, playerStatus: coordinator.playerStatus)
            }
            #if os(iOS)
            .onChange(of: navigation.isNowPlayingExpanded) { _, expanded in
                // Search's keyboard would otherwise stay up over the player.
                if expanded {
                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                }
            }
            #endif
    }

    private var sections: some View {
        @Bindable var navigation = navigation
        return TabView(selection: $navigation.selection) {
            if navigation.nowPlayingIsTab {
                Tab("Now Playing", systemImage: "quote.bubble", value: AppTab.nowPlaying) {
                    NowPlayingView(coordinator: coordinator, auth: auth)
                }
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
    }

    /// The iPhone's player. It stays in place below the screen while it's down, so it comes
    /// back up as it was left, with the lyrics already on the current line.
    private var player: some View {
        GeometryReader { geo in
            let isUp = navigation.isNowPlayingExpanded
            let below = geo.size.height + geo.safeAreaInsets.top + geo.safeAreaInsets.bottom + 40
            NowPlayingView(coordinator: coordinator, auth: auth, dismissal: dismissal)
                .offset(y: isUp ? dragOffset : below)
                #if os(iOS)
                .defersSystemGestures(on: NowPlayingHandlePlacement.defersTopSystemGestures(
                    isPlayerUp: isUp,
                    safeAreaTop: geo.safeAreaInsets.top
                ) ? .top : [])
                #endif
                .allowsHitTesting(isUp)
                .accessibilityHidden(!isUp)
        }
        .animation(.playerSlide, value: navigation.isNowPlayingExpanded)
    }

    private var dismissal: NowPlayingDismissal {
        NowPlayingDismissal(
            dismiss: { navigation.hideNowPlaying() },
            dragChanged: { dragOffset = NowPlayingDismissDrag.offset(translation: $0) },
            dragEnded: { translation, predicted in
                if NowPlayingDismissDrag.dismisses(translation: translation, predictedTranslation: predicted) {
                    withAnimation(.playerSlide) {
                        navigation.hideNowPlaying()
                        dragOffset = 0
                    }
                }
            }
        )
    }
}

/// How the iPhone's player is put away: by its handle, or by a drag that it follows down.
struct NowPlayingDismissal {
    var dismiss: () -> Void
    /// The drag's distance down so far; zero once it's over.
    var dragChanged: (CGFloat) -> Void
    /// The drag's distance down when it was let go, and where it was headed.
    var dragEnded: (_ translation: CGFloat, _ predictedTranslation: CGFloat) -> Void
}

extension Animation {
    /// The iPhone's player sliding up from the mini player, or back down.
    static let playerSlide = Animation.spring(response: 0.42, dampingFraction: 0.92)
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
    /// What the screen asks the toast to stay below (Search's open field), and where the
    /// section's safe area starts, both global.
    @State private var toastClearance: CGFloat?
    @State private var safeTop: CGFloat = 0

    var body: some View {
        NavigationStack(path: $path) {
            root
                .appRouteDestinations()
        }
        .onPreferenceChange(ToastClearanceKey.self) { toastClearance = $0 }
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
                    .padding(.top, 8 + ToastClearanceKey.inset(clearBelow: toastClearance, top: safeTop))
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .overlay(alignment: .top) {
            // Where the toast starts without an inset: the top of this view's safe area.
            Color.clear
                .frame(height: 0)
                .onGeometryChange(for: CGFloat.self, of: { $0.frame(in: .global).minY }) { safeTop = $0 }
        }
        .animation(.easeInOut(duration: 0.25), value: playService.errorMessage ?? playService.confirmation)
    }
}

/// Where, in global coordinates, a browse section's toast should start below, so it doesn't
/// cover what the screen has at the top. Search sets it to the bottom of its open field, which
/// on iPhone and iPad moves up to where the toast would be (how far depends on the device: the
/// closed iPhone Duo has no status bar on top, and its field starts lower). Nil leaves the
/// toast at the top.
struct ToastClearanceKey: PreferenceKey {
    static let defaultValue: CGFloat? = nil
    static func reduce(value: inout CGFloat?, nextValue: () -> CGFloat?) {
        if let next = nextValue() { value = max(value ?? next, next) }
    }

    /// How far below the top of the section's safe area (`top`, global) the toast moves to
    /// start below `clearBelow` (global).
    static func inset(clearBelow: CGFloat?, top: CGFloat) -> CGFloat {
        guard let clearBelow else { return 0 }
        return max(0, clearBelow - top)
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
