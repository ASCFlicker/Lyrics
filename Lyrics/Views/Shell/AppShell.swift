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
    // One image, brightness measurement and retry cycle across both ends of the transition.
    @State private var artwork = NowPlayingArtwork()
    /// The song just tapped and the one playing, which every list of songs highlights.
    @State private var songSelection = SongSelection()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// How far the iPhone's player has been pulled down.
    @State private var pull = NowPlayingPull()
    /// Whether iPhone Duo is open, part way or flat, and the whole screen (global), for where
    /// its crease runs.
    @State private var isUnfolded = false
    @State private var screen: CGRect = .zero

    var body: some View {
        sections
            // VoiceOver shouldn't read the sections through the player.
            .accessibilityHidden(navigation.isNowPlayingExpanded)
            .overlay {
                if !navigation.nowPlayingIsTab {
                    player
                }
            }
            // Before the environment, so its sheet gets it too, the playing song's cover included.
            .addToPlaylistSheetHost()
            .environment(navigation)
            .environment(artwork)
            .modifier(SongSelectionUpdates(
                selection: songSelection,
                track: coordinator.track,
                isPlaying: coordinator.isPlaying,
                signIn: auth.signInGeneration
            ))
            .task(id: coordinator.track?.artworkURL) {
                await artwork.load(coordinator.track?.artworkURL)
            }
            .environment(\.verticalCreaseX, ScreenCrease.verticalCreaseX(isUnfolded: isUnfolded, screen: screen))
            .onGeometryChange(for: CGRect.self, of: {
                ScreenCrease.screen(safeAreaFrame: $0.frame(in: .global), insets: $0.safeAreaInsets)
            }) { screen = $0 }
            .modifier(UnfoldedHingeReader(isUnfolded: $isUnfolded))
            .onAppear {
                // Now Playing starts it too, but the app may open on another section one day.
                coordinator.start()
                #if os(iOS)
                // The floating lyrics' return button goes back to the lyrics.
                LyricsPiPController.shared.onRestore = { [navigation] in navigation.showNowPlaying() }
                #endif
            }
            .onChange(of: [coordinator.track?.id, coordinator.playerStatus, coordinator.playerHasAnswered.description], initial: true) {
                navigation.settleLaunch(
                    hasSong: coordinator.track != nil,
                    playerStatus: coordinator.playerStatus,
                    hasAnswered: coordinator.playerHasAnswered
                )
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
                // Starts over with a new sign-in: the lists, and the error a session without
                // access to them left, were the old one's.
                LibrarySection(path: $navigation.libraryPath, coordinator: coordinator, auth: auth)
                    .id(auth.signInGeneration)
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
            // A navigation stack for its toolbar, which the system lays down the side of iPhone
            // Duo's screen. Elsewhere Now Playing hides its bar and keeps its own header.
            NavigationStack {
                NowPlayingView(coordinator: coordinator, auth: auth, dismissal: dismissal)
                    .accessibilityHidden(!isUp)
            }
                .modifier(PulledOffset(pull: pull, isUp: isUp, below: below))
                #if os(iOS)
                .defersSystemGestures(on: NowPlayingHandlePlacement.defersTopSystemGestures(
                    isPlayerUp: isUp,
                    safeAreaTop: geo.safeAreaInsets.top
                ) ? .top : [])
                #endif
                .allowsHitTesting(isUp)
                .accessibilityHidden(!isUp)
        }
        .animation(reduceMotion ? .easeInOut(duration: PulledOffset.fadeTime) : .playerSlide, value: navigation.isNowPlayingExpanded)
    }

    private var dismissal: NowPlayingDismissal {
        NowPlayingDismissal(
            dismiss: { navigation.hideNowPlaying() },
            dragChanged: { [pull] in pull.offset = NowPlayingDismissDrag.offset(translation: $0) },
            dragEnded: { [pull] translation, predicted in
                withAnimation(.playerSlide) {
                    if NowPlayingDismissDrag.dismisses(translation: translation, predictedTranslation: predicted) {
                        navigation.hideNowPlaying()
                    }
                    // Down out of sight, or back up.
                    pull.offset = 0
                }
            }
        )
    }
}

/// Moves the iPhone's player with the pull. Only this reads the pull, so a drag moves the
/// player without laying out what's in it again. With Reduce Motion it follows the finger too,
/// but it fades in and out instead of sliding.
private struct PulledOffset: ViewModifier {
    static let fadeTime = 0.18

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let pull: NowPlayingPull
    let isUp: Bool
    let below: CGFloat

    func body(content: Content) -> some View {
        content
            .offset(y: NowPlayingPull.position(isUp: isUp, offset: pull.offset, below: below, fades: reduceMotion))
            .transaction(value: pull.offset) { change in
                // Letting go is animated, and the drag itself isn't.
                guard reduceMotion, change.animation != nil else { return }
                // Back up without a spring; or it fades out where it was let go, and goes back
                // to its place once it can't be seen.
                change.animation = isUp
                    ? .easeInOut(duration: Self.fadeTime)
                    : .linear(duration: 0.01).delay(Self.fadeTime)
            }
            .opacity(reduceMotion && !isUp ? 0 : 1)
    }
}

/// How the iPhone's player is put away: by its handle, or by a drag that it follows down.
struct NowPlayingDismissal {
    var dismiss: () -> Void
    /// The drag's distance down so far; zero once it's over.
    var dragChanged: (CGFloat) -> Void
    /// The drag's distance down when it was let go, and where it was headed. The player goes
    /// away or back up from there.
    var dragEnded: (_ translation: CGFloat, _ predictedTranslation: CGFloat) -> Void
}

extension Animation {
    /// The iPhone's player sliding up from the mini player, or back down.
    static let playerSlide = Animation.spring(response: 0.42, dampingFraction: 0.92)
}

/// A browse section's navigation stack, with the app's routes, the mini player along the
/// bottom, the "sign in again" prompt at the top of its pages when scopes are missing, and messages
/// from `PlayService`.
struct BrowseStack<Root: View>: View {
    @Binding var path: [AppRoute]
    @ObservedObject var coordinator: PlaybackCoordinator
    @ObservedObject var auth: SpotifyAuthService
    @ViewBuilder var root: Root

    @ObservedObject private var playService = PlayService.shared
    @Environment(\.libraryModel) private var library
    #if os(iOS)
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// What the screen asks the toast to stay below (Search's open field), and where the
    /// section's safe area starts, both global.
    @State private var toastClearance: CGFloat?
    @State private var safeTop: CGFloat = 0
    /// Where iPhone Duo's crease runs down the screen, and this section's left and right
    /// edges, all global.
    @Environment(\.verticalCreaseX) private var creaseX
    @State private var span: ClosedRange<CGFloat> = 0...0
    /// Whether the keyboard is up, and how tall the section is above it.
    @State private var isKeyboardUp = false
    @State private var height: CGFloat = 0
    @State private var miniPlayerHeight: CGFloat = 0
    #endif

    var body: some View {
        NavigationStack(path: $path) {
            page(root)
                .navigationDestination(for: AppRoute.self) { route in
                    page(AppRouteDestination(route: route)
                        .environment(\.libraryModel, library)
                        .environment(\.appRoute, route)
                        .id(auth.signInGeneration))
                }
        }
        #if os(iOS)
        .onPreferenceChange(ToastClearanceKey.self) { toastClearance = $0 }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                if MiniPlayerRoom.shows(isKeyboardUp: isKeyboardUp, height: height) {
                    MiniPlayer(coordinator: coordinator, auth: auth)
                }
            }
            .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { miniPlayerHeight = $0 }
        }
        .overlay(alignment: .top) {
            if let message {
                let page = ToastPlacement.leftPageWidth(creaseX: creaseX, span: span)
                Toast(text: message.text, isError: message.isError)
                    .frame(maxWidth: page ?? .infinity)
                    .frame(maxWidth: .infinity, alignment: page == nil ? .center : .leading)
                    .padding(.top, 8 + ToastClearanceKey.inset(clearBelow: toastClearance, top: safeTop))
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
            }
        }
        .overlay(alignment: .top) {
            // Where the toast starts without an inset: the top of this view's safe area.
            Color.clear
                .frame(height: 0)
                .onGeometryChange(for: CGFloat.self, of: { $0.frame(in: .global).minY }) { safeTop = $0 }
        }
        .onGeometryChange(for: ClosedRange<CGFloat>.self, of: {
            let frame = $0.frame(in: .global)
            return frame.minX...max(frame.minX, frame.maxX)
        }) { span = $0 }
        // The section's height shrinks to sit above the keyboard; hiding the mini player
        // doesn't change it, as the player is inside.
        .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { height = $0 }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            isKeyboardUp = true
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            isKeyboardUp = false
        }
        #endif
        .animation(.easeInOut(duration: 0.25), value: message)
    }

    /// A Mac sidebar presents destinations outside the original stack's insets. Each page
    /// needs its own player and messages. On iOS one player stays put during navigation.
    private func page<Page: View>(_ content: Page) -> some View {
        content
            .signInAgainBanner(auth)
            #if os(macOS)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                MiniPlayer(coordinator: coordinator, auth: auth)
            }
            .overlay(alignment: .top) {
                if let message {
                    Toast(text: message.text, isError: message.isError)
                        .padding(.top, 8)
                        .transition(.opacity)
                }
            }
            #else
            .environment(\.miniPlayerHeight, miniPlayerHeight)
            #endif
    }

    private var message: ToastMessage? {
        ToastMessage.shown(
            error: playService.errorMessage,
            playbackError: coordinator.playbackError,
            confirmation: playService.confirmation
        )
    }
}

extension EnvironmentValues {
    /// Extra space iOS scroll views need above their tab bar. Mac pages already reserve
    /// the player in their safe area, so they leave this at zero.
    @Entry var miniPlayerHeight: CGFloat = 0
}

/// The Library, with the model its pages share.
private struct LibrarySection: View {
    @Binding var path: [AppRoute]
    let coordinator: PlaybackCoordinator
    let auth: SpotifyAuthService

    @StateObject private var model = LibraryModel()

    var body: some View {
        BrowseStack(path: $path, coordinator: coordinator, auth: auth) {
            LibraryView(model: model)
        }
        .environment(\.libraryModel, model)
    }
}

/// What a browse section's toast says. Playback errors come from the player's controls, such as
/// the mini player's or the Mac's Playback menu; Now Playing shows those by its own controls.
struct ToastMessage: Equatable {
    let text: String
    let isError: Bool

    static func shown(error: String?, playbackError: String?, confirmation: String?) -> ToastMessage? {
        if let error = error ?? playbackError {
            return ToastMessage(text: error, isError: true)
        }
        return confirmation.map { ToastMessage(text: $0, isError: false) }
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

/// Whether a browse section has room for the mini player along its bottom. With the keyboard
/// up on a short screen (a phone in landscape, or iPhone Duo closed and stood on its side)
/// the player would cover most of what's left, such as Search's first results, so it steps
/// aside until the keyboard goes.
enum MiniPlayerRoom {
    /// The least height above the keyboard that keeps the player: room for an open search
    /// field and a couple of rows besides it.
    static let minimumHeight: CGFloat = 320

    static func shows(isKeyboardUp: Bool, height: CGFloat) -> Bool {
        !isKeyboardUp || height >= minimumHeight
    }
}

/// Where a browse section's toast sits across the screen: centered, or on iPhone Duo's left
/// page when the crease runs down the screen through the section, so it isn't read across
/// the fold.
enum ToastPlacement {
    /// Space kept between the left page's toast area and the crease.
    static let creaseGap: CGFloat = 12

    /// The width, from the section's left edge, the toast is centered in; nil to center it in
    /// the whole section. `span` is the section's left and right edges, global like `creaseX`.
    static func leftPageWidth(creaseX: CGFloat?, span: ClosedRange<CGFloat>) -> CGFloat? {
        guard let creaseX, span.contains(creaseX) else { return nil }
        let width = creaseX - creaseGap - span.lowerBound
        return width > 0 ? width : nil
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
