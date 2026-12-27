import SwiftUI
#if os(iOS)
import UIKit
#endif

/// Library and Search, with Now Playing and Account: a tab bar on iPhone, and a sidebar on iPad
/// and Mac. On iPad and Mac Now Playing and Account are sections like the others. On iPhone it's a player
/// over the sections instead: it slides up from the mini player, and back down from its
/// handle or a pull on the song's art or title.
struct AppShell: View {
    @ObservedObject var coordinator: PlaybackCoordinator
    @ObservedObject var auth: SpotifyAuthService
    @State private var navigation = AppNavigation()
    // One image, with its colors and retry cycle, across both ends of the transition.
    @State private var artwork = NowPlayingArtwork()
    /// The song just tapped and the one playing, which every list of songs highlights.
    @State private var songSelection = SongSelection()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #if os(iOS)
    @Environment(\.ink) private var ink
    /// iPad has the sections in a sidebar, rather than in a bar.
    @State private var hasSidebar = false
    #endif
    /// How far the iPhone's player has been pulled down.
    @State private var pull = NowPlayingPull()
    /// The song's cover and title, between the mini player and the player.
    @State private var flight = CoverFlight()
    /// The covers in lists, and the pages they grow into.
    @State private var zoom = CoverZoom()
    /// Whether iPhone Duo is open, part way or flat, and the whole screen (global), for where
    /// its crease runs.
    @State private var isUnfolded = false
    @State private var screen: CGRect = .zero

    var body: some View {
        // Read once, here. A view that reads it for itself hears of a change on its own, in some
        // launches before the animation below does, and then the player jumps instead of sliding.
        let isPlayerUp = navigation.isNowPlayingExpanded
        sections
            // VoiceOver shouldn't read the sections through the player.
            .accessibilityHidden(isPlayerUp)
            .overlay {
                if !navigation.nowPlayingIsTab {
                    ZStack {
                        player(isUp: isPlayerUp)
                        FlyingSong(
                            flight: flight, pull: pull, image: artwork.image,
                            title: coordinator.track?.name, artist: coordinator.track?.artistNames, isUp: isPlayerUp,
                            screenHeight: screen.height
                        ) {
                            MiniPlayer(coordinator: coordinator, auth: auth, flyingWidth: $0)
                        }
                    }
                    .animation(reduceMotion ? .easeInOut(duration: PulledOffset.fadeTime) : .playerSlide, value: isPlayerUp)
                }
            }
            // Before the environment, so its sheet gets it too, the playing song's cover included.
            .addToPlaylistSheetHost()
            .sheet(isPresented: $navigation.showsAccount) {
                NavigationStack {
                    AccountView(coordinator: coordinator, auth: auth) { navigation.showsAccount = false }
                }
            }
            .environment(navigation)
            .environment(artwork)
            // Only the iPhone's player has anything flying to it.
            .environment(navigation.nowPlayingIsTab ? nil : flight)
            .environment(zoom)
            .onChange(of: navigation.libraryPath + navigation.searchPath) {
                Task {
                    // The one just closed is still on its way back.
                    try? await Task.sleep(for: .seconds(1))
                    zoom.keepOnly(navigation.libraryPath + navigation.searchPath)
                }
            }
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
            .environment(\.collectionHeaderRoom, .onScreen(height: screen.height))
            .environment(\.browseInset, PlayerStyle.browseInset(screenWidth: screen.width))
            .onGeometryChange(for: CGRect.self, of: {
                ScreenCrease.screen(safeAreaFrame: $0.frame(in: .global), insets: $0.safeAreaInsets)
            }) { screen = $0 }
            .onGeometryChange(for: CoverZoom.Screen.self) { [isUnfolded] in
                let screen = ScreenCrease.screen(safeAreaFrame: $0.frame(in: .global), insets: $0.safeAreaInsets)
                return CoverZoom.Screen(
                    size: screen.size, top: $0.safeAreaInsets.top,
                    creaseX: ScreenCrease.verticalCreaseX(isUnfolded: isUnfolded, screen: screen)
                )
            } action: { zoom.screen = $0 }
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
                        .modifier(InkTint())
                        #if os(iOS)
                        .modifier(SidebarReader(hasSidebar: $hasSidebar))
                        #endif
                }
            }
            Tab("Library", systemImage: "square.stack", value: AppTab.library) {
                // Starts over with a new sign-in: the lists, and the error a session without
                // access to them left, were the old one's.
                LibrarySection(path: $navigation.libraryPath, coordinator: coordinator, auth: auth)
                    .id(auth.signInGeneration)
                    #if os(iOS)
                    .modifier(SidebarReader(hasSidebar: $hasSidebar))
                    #endif
            }
            // The iPhone's is behind the profile button in Library.
            if navigation.nowPlayingIsTab {
                Tab("Account", systemImage: "person.crop.circle", value: AppTab.account) {
                    BrowseStack(path: .constant([]), coordinator: coordinator, auth: auth) {
                        AccountView(coordinator: coordinator, auth: auth)
                    }
                    #if os(iOS)
                    .modifier(SidebarReader(hasSidebar: $hasSidebar))
                    #endif
                }
            }
            Tab("Search", systemImage: "magnifyingglass", value: AppTab.search, role: .search) {
                BrowseStack(path: $navigation.searchPath, coordinator: coordinator, auth: auth) {
                    SearchView()
                        // The artists it offers are the account's.
                        .id(auth.signInGeneration)
                }
                #if os(iOS)
                .modifier(SidebarReader(hasSidebar: $hasSidebar))
                #endif
            }
        }
        .tabViewStyle(.sidebarAdaptable)
        .tint(sectionsTint)
    }

    /// The color of the selected section's name in a bar. A sidebar fills its row with it instead, under
    /// white text, and draws the others' symbols in it: on iPad it's dark enough for the one and light enough
    /// for the other, and on the Mac the system's.
    private var sectionsTint: Color? {
        #if os(macOS)
        nil
        #else
        hasSidebar ? Color(white: 0.46) : ink
        #endif
    }

    /// The iPhone's player. It stays in place below the screen while it's down, so it comes
    /// back up as it was left, with the lyrics already on the current line.
    private func player(isUp: Bool) -> some View {
        GeometryReader { geo in
            let below = geo.size.height + geo.safeAreaInsets.top + geo.safeAreaInsets.bottom + 40
            // A navigation stack for its toolbar, which the system lays down the side of iPhone
            // Duo's screen. Elsewhere Now Playing hides its bar and keeps its own header.
            NavigationStack {
                NowPlayingView(coordinator: coordinator, auth: auth, dismissal: dismissal)
                    .accessibilityHidden(!isUp)
                    // The stack goes by where it's drawn, so on its way up it would come under the status
                    // bar only at the end, and move the lyrics down by its height. It has it all along.
                    .safeAreaPadding(.top, geo.safeAreaInsets.top)
                    .ignoresSafeArea(.container, edges: .top)
            }
                .modifier(PlayerVeil(
                    artwork: !reduceMotion && flight.origin != nil ? artwork : nil, rowBottom: flight.rowBottom,
                    isUp: isUp, progress: isUp ? 1 : 0
                ))
                .modifier(PulledOffset(
                    pull: pull, isUp: isUp, below: below, bar: flight.origin, rowBottom: flight.rowBottom,
                    rowDrop: flight.rowDrop, insets: geo.safeAreaInsets
                ))
                #if os(iOS)
                .defersSystemGestures(on: NowPlayingHandlePlacement.defersTopSystemGestures(
                    isPlayerUp: isUp,
                    safeAreaTop: geo.safeAreaInsets.top
                ) ? .top : [])
                #endif
                .allowsHitTesting(isUp)
                .accessibilityHidden(!isUp)
        }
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

/// Raises the iPhone's player out of the mini player, and moves it with the pull. Only this reads
/// the pull, so a drag moves the player without laying out what's in it again. With Reduce Motion
/// it follows the finger too, but it fades in and out instead of sliding.
private struct PulledOffset: ViewModifier {
    static let fadeTime = 0.18

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let pull: NowPlayingPull
    let isUp: Bool
    let below: CGFloat
    /// The mini player, which the player grows out of; without one, it comes from below the screen.
    let bar: CGRect?
    /// See `CoverFlight.rowBottom`.
    let rowBottom: CGFloat?
    /// See `CoverFlight.rowDrop`.
    let rowDrop: CGFloat
    let insets: EdgeInsets

    func body(content: Content) -> some View {
        let drop = reduceMotion || bar == nil ? 0 : rowDrop
        let y = NowPlayingPull.position(isUp: isUp, offset: pull.offset, below: bar?.minY ?? below, fades: reduceMotion)
        content
            .clipShape(PlayerShape(
                bar: reduceMotion ? nil : bar, rowBottom: rowBottom, rowDrop: drop, insets: insets, progress: isUp ? 1 : 0, y: y
            ))
            // Only as it's drawn. In the layout, the player would leave the status bar's safe area
            // on its way down, and jump by its height.
            .modifier(Lowered(y: isUp ? y : y - drop).ignoredByLayout())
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
            // Out of the mini player and back into it.
            .modifier(PlayerFade(isUp: isUp, progress: isUp || bar == nil || reduceMotion ? 1 : 0))
    }

    /// The player's outline: the mini player's when it's down there, the whole screen's when it's
    /// up, and a card with round corners in between, or while it's pulled.
    private struct PlayerShape: Shape {
        /// `nil` for a player that only slides.
        let bar: CGRect?
        let rowBottom: CGFloat?
        let rowDrop: CGFloat
        let insets: EdgeInsets
        var progress: CGFloat
        /// How far the player is from the top of the screen.
        var y: CGFloat

        var animatableData: AnimatablePair<CGFloat, CGFloat> {
            get { AnimatablePair(progress, y) }
            set { (progress, y) = (newValue.first, newValue.second) }
        }

        func path(in rect: CGRect) -> Path {
            // The player reaches past its safe area to the screen's edges.
            var outline = CGRect(
                x: rect.minX - insets.leading, y: rect.minY - insets.top + rowDrop * (1 - progress),
                width: rect.width + insets.leading + insets.trailing, height: rect.height + insets.top + insets.bottom
            )
            var radius: CGFloat = 38
            if let bar {
                func between(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * min(max(progress, 0), 1) }
                radius = between(MiniPlayer.cornerRadius, radius)
                let left = outline.minX + bar.minX * (1 - min(max(progress * 3, 0), 1))
                // Where there are buttons beside the mini player it covers them from the start, while
                // it fades in: an edge moving across would cut them in two.
                let right = outline.maxX - bar.maxX > 40 ? outline.maxX : between(bar.maxX, outline.maxX)
                let height = CoverFlight.playerHeight(
                    from: bar, rowBottom: rowBottom, to: outline.height, progress: progress, playerY: y
                )
                outline = CGRect(x: left, y: outline.minY, width: right - left, height: height)
            }
            // Square at the very top, where the screen has its own corners.
            return Path(roundedRect: outline, cornerRadius: min(radius, max(y, 0)), style: .continuous)
        }
    }

    private struct Lowered: GeometryEffect {
        var y: CGFloat

        var animatableData: CGFloat {
            get { y }
            set { y = newValue }
        }

        func effectValue(size: CGSize) -> ProjectionTransform {
            ProjectionTransform(CGAffineTransform(translationX: 0, y: y))
        }
    }
}

/// Fades the player in over the mini player it grows out of, and out again into it.
private struct PlayerFade: ViewModifier, Animatable {
    let isUp: Bool
    /// How far up the player is.
    var progress: CGFloat

    nonisolated var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        content.animation(nil) { $0.opacity(min(max(progress / CoverFlight.fadeEnd(isUp: isUp), 0), 1)) }
    }
}

/// Leaves only the player's color while it's low, where the mini player's text and buttons are on it.
/// Over what's on the player, not a fade of it, which would start on a clock of its own.
private struct PlayerVeil: ViewModifier, Animatable {
    /// `nil` for a player that comes from below the screen.
    let artwork: NowPlayingArtwork?
    /// See `CoverFlight.rowBottom`.
    let rowBottom: CGFloat?
    let isUp: Bool
    /// How far up the player is.
    var progress: CGFloat

    nonisolated var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        // Sooner on the way down, where the spring is at its fastest.
        let veil = artwork == nil ? 0 : min(max(((isUp ? 0.5 : 0.6) - progress) / 0.3, 0), 1)
        // The row alone is veiled, until there's no more than that left.
        let row = progress > CoverFlight.fadeEnd(isUp: isUp) ? rowBottom : nil
        content
            // It would show through as the two fade out together.
            .animation(nil) { $0.opacity(veil == 1 && row == nil ? 0 : 1) }
            .overlay {
                if let artwork {
                    PlayerBackdrop(artwork: artwork, isShowing: false)
                        .mask {
                            VStack(spacing: 0) {
                                Color.black.frame(height: row)
                                if row != nil {
                                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 30)
                                    Color.clear
                                }
                            }
                            .ignoresSafeArea()
                        }
                        .animation(nil) { $0.opacity(veil) }
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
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
    @Namespace private var coverZoom
    @State private var known = KnownPages()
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
    /// The tab bar is down the side, as on iPhone Duo, not under the mini player.
    @State private var barsAreVertical = false
    #endif

    var body: some View {
        NavigationStack(path: $path) {
            page(root)
                .navigationDestination(for: AppRoute.self) { route in
                    page(AppRouteDestination(route: route)
                        .environment(\.libraryModel, library)
                        .environment(\.appRoute, route)
                        .id(auth.signInGeneration))
                        .zoomsFromCover(route)
                }
        }
        // The bar's color is for the bar.
        .tint(.white)
        .environment(\.coverZoom, coverZoom)
        .environment(\.knownPages, known)
        #if os(iOS)
        .modifier(VerticalBarsReader(isVertical: $barsAreVertical))
        .onPreferenceChange(ToastClearanceKey.self) { toastClearance = $0 }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                if MiniPlayerRoom.shows(isKeyboardUp: isKeyboardUp, height: height) {
                    MiniPlayer(coordinator: coordinator, auth: auth)
                        // Level with the end of the tab bar beside it.
                        .padding(.bottom, barsAreVertical ? -19 : 0)
                }
            }
            .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { miniPlayerHeight = $0 }
        }
        .overlay(alignment: .top) {
            if let message {
                let page = ToastPlacement.leftPageWidth(creaseX: creaseX, span: span)
                Toast(text: message.text, isError: message.isError, onUndo: message.isError ? nil : playService.undoConfirmed)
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
                    Toast(text: message.text, isError: message.isError, onUndo: message.isError ? nil : playService.undoConfirmed)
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

#if os(iOS)
/// Only what's in a section knows where the bar is.
private struct SidebarReader: ViewModifier {
    @Binding var hasSidebar: Bool
    @Environment(\.tabBarPlacement) private var placement

    func body(content: Content) -> some View {
        content.onChange(of: placement, initial: true) {
            if let placement { hasSidebar = placement == .sidebar }
        }
    }
}
#endif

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
/// up on a phone it would cover much of what's left, such as Search's first results, so it
/// steps aside until the keyboard goes.
enum MiniPlayerRoom {
    /// The least height above the keyboard that keeps the player: iPad's, with room for a page
    /// of search results besides it. An upright iPhone has about 480.
    static let minimumHeight: CGFloat = 560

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
    /// As the other notes at the foot of the lyrics.
    var isLarge = false
    var onUndo: (() -> Void)? = nil
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        // The largest type needs the button's room, and a capsule would cut its corners.
        let isStacked = type.isAccessibilitySize
        let layout = isStacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : AnyLayout(HStackLayout(spacing: 10))
        layout {
            Text(text)
                .foregroundStyle(.white)
                .multilineTextAlignment(isLarge ? .leading : .center)
                .padding(.vertical, isLarge ? 10 : 8)
                .accessibilityAddTraits(.isStaticText)
            if let onUndo {
                Button(action: onUndo) {
                    Text("Undo")
                        .foregroundStyle(.white)
                        .padding(.horizontal, 11)
                        .padding(.vertical, isLarge ? 6 : 5)
                        .background(.white.opacity(0.18), in: .capsule)
                        .contentShape(.rect.inset(by: -10))
                }
                .buttonStyle(.pressable)
                .padding(.bottom, isStacked ? 10 : 0)
            }
        }
        .font((isLarge ? Font.subheadline : .footnote).weight(.semibold))
        .padding(.leading, 14)
        .padding(.trailing, onUndo == nil || isStacked ? 14 : 5)
        .glassEffect(
            .regular.tint(isError ? .red.opacity(0.35) : .clear),
            in: isStacked ? AnyShape(.rect(cornerRadius: MiniPlayer.cornerRadius)) : AnyShape(.capsule)
        )
        .padding(.horizontal, isLarge ? 0 : nil)
    }
}
