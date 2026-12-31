import SwiftUI

/// The playing song's color, behind Now Playing.
struct PlayerBackdrop: View {
    let artwork: NowPlayingArtwork
    let isShowing: Bool

    var body: some View {
        ZStack {
            if let wash = artwork.wash {
                WashView(wash: wash)
                    .id(wash)
                    .transition(.opacity)
            } else {
                ZStack {
                    MeshBackdrop(isShowing: isShowing)
                    LinearGradient(
                        colors: [.black.opacity(BackdropShade.usual.top), .black.opacity(BackdropShade.usual.bottom)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }
                .ignoresSafeArea()
                .transition(.opacity)
            }
        }
        .ignoresSafeArea()
        .animation(.easeInOut(duration: 0.8), value: artwork.wash)
    }
}

struct NowPlayingView: View {
    @ObservedObject var coordinator: PlaybackCoordinator
    @ObservedObject var auth: SpotifyAuthService
    @ObservedObject private var playService = PlayService.shared
    /// Set on iPhone, where this is a player that slides down to the mini player.
    var dismissal: NowPlayingDismissal? = nil

    @Environment(NowPlayingArtwork.self) private var artwork
    @State private var translated = TranslatedLyrics()
    /// Models that can translate this song; `nil` when it needs no translation.
    @State private var translationModels: [LyricsTranslation.Model]?
    /// Shows "Couldn't translate these lyrics" for a few seconds after a failure, since the
    /// song's other languages may still translate.
    @State private var showsTranslationFailure = false
    @AppStorage("showRomanization") private var showRomanization = true
    @AppStorage("showTranslation") private var showTranslation = false
    @AppStorage("translationModel") private var translationModel = LyricsTranslation.Model.fast
    /// The album art was tapped, so it's shown large beside or above the lyrics.
    @State private var artworkEnlarged = false
    /// In landscape, the art, title, and controls were swiped off to the left, leaving the lyrics.
    @State private var playerHidden = false
    /// The queue slid up from the controls and shows where the lyrics were.
    @State private var showsQueue = false
    /// A drag to put the player away is under way. Gesture state, so it also clears when the
    /// system takes the touch away mid-drag, and the player goes back up. Only whether, not
    /// how far: the distance goes straight to the player, so Now Playing isn't laid out
    /// again on every frame of the drag.
    @GestureState private var isPullingDown = false
    #if os(macOS)
    /// The window is big enough for the iPad's arrangements; smaller windows get the iPhone's.
    @State private var isLarge = true
    #else
    @Environment(\.isLargeLayout) private var isLarge
    #endif
    @Environment(AppNavigation.self) private var navigation: AppNavigation?
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Set while iPhone Duo is open with its crease running down the screen, lying flat or not.
    @Environment(\.verticalCreaseX) private var creaseX
    /// iPhone Duo's hinge is part way open, standing on a table or held like a book, so the
    /// layout keeps its pieces off the crease.
    @State private var isHalfOpen = false
    /// The system puts bars down the side of the screen here, as on iPhone Duo's closed
    /// screen, so the buttons, and Close, go in the toolbar there instead of the header.
    @State private var barsAreVertical = false
    /// The device picker is up. Held here, not by the buttons that open it, which come
    /// and go as iPhone Duo turns, so the picker stays up as they do.
    @State private var showsDevices = false
    /// The controls under the lyrics have gone for now, as nobody has touched them for a while.
    @State private var hasControlsAway = false
    /// A lyric is pulled aside to be kept, and they've made way for the ones after it.
    @State private var isPullingLine = false
    /// The tip about keeping lines is up.
    @State private var showsTip = false
    /// A finger is on the player.
    @State private var isTouched = false
    /// How much of the screen the controls have, up from its foot.
    @State private var controlsRoom: CGFloat = 0
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @Environment(\.accessibilitySwitchControlEnabled) private var switchControlEnabled

    private static let space = "player"

    var body: some View {
        GeometryReader { geo in
            let isLandscape = NowPlayingLayout.isLandscape(geo.size, isLarge: isLarge)
            // The safe area's insets: the top one is zero in landscape on iPhone, where the
            // status bar goes away, and with all four the whole screen, and so iPhone Duo's
            // crease, can be found. Read here, so they're never a pass behind the size.
            let safeArea = geo.safeAreaInsets
            let bounds = CGRect(origin: .zero, size: geo.size)
            let fold = isLarge ? NowPlayingFold.resolve(isHalfOpen: isHalfOpen, bounds: bounds, safeArea: safeArea) : nil
            let lyricsOnly = NowPlayingFold.offersLyricsOnly(isLandscape: isLandscape, fold: fold)
            let fitsQueue = fold != nil || creaseX != nil || EnlargedArtwork.fitsQueue(
                in: geo.size, isLarge: isLarge, isLandscape: isLandscape, hasLargestType: typeSize.isAccessibilitySize
            )
            layout(
                isLandscape: isLandscape, lyricsOnly: lyricsOnly, fitsQueue: fitsQueue, fold: fold, safeArea: safeArea,
                windowControlsBottom: windowControlsBottom(in: geo), chrome: chrome
            )
                .overlay(alignment: .leading) {
                    if lyricsOnly && playerHidden {
                        showPlayerEdge
                            .transition(.opacity)
                    }
                }
                .onChange(of: lyricsOnly) {
                    // Portrait always shows the player, so it comes back on rotation too, and
                    // so it does when iPhone Duo folds like a book, giving it a page of its own.
                    if !lyricsOnly { playerHidden = false }
                }
        }
        .coordinateSpace(.named(Self.space))
        #if os(iOS)
        .gesture(TouchWatcher { isTouched = $0 })
        .persistentSystemOverlays(showsLyricsOnly ? .hidden : .automatic)
        #endif
        .task(id: Rest(isOffered: offersRest, isTouched: isTouched, isThere: hasControlsAway)) {
            guard offersRest else { return bringControls() }
            guard !hasControlsAway, !isTouched else { return }
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled else { return }
            withAnimation(.smooth(duration: 0.6)) { hasControlsAway = true }
        }
        .modifier(HalfOpenHingeReader(isHalfOpen: $isHalfOpen))
        .modifier(VerticalBarsReader(isVertical: $barsAreVertical))
        .sheet(isPresented: $showsDevices) {
            DevicePicker(store: .shared, onClose: { showsDevices = false })
                .presentationDetents([.medium, .large])
        }
        #if os(iOS)
        .toolbar { sideToolbar }
        // Only bars the system puts down the side: elsewhere the header has the buttons.
        .toolbar(chrome.usesToolbar ? .automatic : .hidden, for: .navigationBar)
        #endif
        .onChange(of: isPullingDown) { _, pulling in
            if !pulling {
                // Let go, or interrupted: back up, unless letting go just put it away.
                withAnimation(.playerSlide) { dismissal?.dragChanged(0) }
            }
        }
        #if os(macOS)
        // The window grows to keep this beside an open sidebar; see `MinimumWindowContent`.
        .frame(minWidth: PhonePortraitMetrics.minimumWidth)
        .onGeometryChange(for: Bool.self) { $0.size.width >= 720 && $0.size.height >= 540 } action: { isLarge = $0 }
        .environment(\.isLargeLayout, isLarge)
        #endif
        .background {
            PlayerBackdrop(artwork: artwork, isShowing: isShowing)
        }
        #if os(iOS)
        .background {
            // The PiP button in the toolbar can't carry the view PiP floats the lyrics from. It shows them, so
            // over the backdrop it would be a dot, white wherever a letter comes there. Under it there's still
            // the cover, black on black, as the backdrop lets some through while it goes to another song's.
            if chrome.usesToolbar {
                LyricsPiPLayerHost()
                    .overlay { Color.black.frame(width: 6, height: 6).allowsHitTesting(false) }
            }
        }
        #endif
        .task(id: coordinator.lineLanguages) {
            let models = await LyricsTranslation.models(from: Set(coordinator.lineLanguages.values))
            // The check for the previous song's languages can finish after this one's.
            guard !Task.isCancelled else { return }
            translationModels = models
        }
        .modifier(LyricsTranslationModifier(
            lines: coordinator.lines,
            trackID: coordinator.track?.id,
            languages: coordinator.lineLanguages,
            model: showTranslation ? activeTranslationModel : nil,
            preferred: translationModel,
            currentIndex: { coordinator.current.lowerBound },
            // Publish directly from the binding setter so rapid updates aren't dropped across nested AppKit runs.
            translated: Binding(
                get: { translated },
                set: {
                    translated = $0
                    LyricsPiPTranslations.shared.publish($0)
                }
            )
        ))
        .task(id: translated.failed) {
            guard translated.failed else {
                withAnimation(.easeInOut(duration: 0.25)) { showsTranslationFailure = false }
                return
            }
            withAnimation(.easeInOut(duration: 0.25)) { showsTranslationFailure = true }
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.25)) { showsTranslationFailure = false }
        }
        .onAppear {
            coordinator.start()
            LyricsPiPTranslations.shared.publish(translated)
            LyricsPiPTranslations.shared.setNowPlayingVisible(true)
        }
        .onDisappear {
            LyricsPiPTranslations.shared.setNowPlayingVisible(false)
        }
    }

    /// On screen: the section showing, or the iPhone's player up.
    private var isShowing: Bool {
        navigation?.isNowPlayingShowing ?? true
    }

    // MARK: Lyrics to the foot of the screen

    private struct Rest: Equatable {
        let isOffered: Bool
        let isTouched: Bool
        let isThere: Bool
    }

    /// While a song with synced lyrics plays and there's nothing else to see to. Not for those who couldn't
    /// find the controls again, and only where the lyrics are over them.
    private var offersRest: Bool {
        controlsRoom > 0 && isShowing && coordinator.isPlaying && coordinator.lines.first?.isSynced == true
            && !showsQueue && !artworkEnlarged && !showsDevices && !coordinator.isScrubbing && auth.canControlPlayback
            && coordinator.playbackError == nil && LikedTracks.shared.errorMessage == nil && !hasMessage && !showsTip && !voiceOverEnabled && !switchControlEnabled && !typeSize.isAccessibilitySize
    }

    /// With Undo to tap, or a way to what was kept.
    private var hasMessage: Bool { playService.confirmation != nil || playService.errorMessage != nil }

    private func bringControls() {
        guard hasControlsAway else { return }
        withAnimation(.smooth(duration: 0.35)) { hasControlsAway = false }
    }

    private var showsLyricsOnly: Bool { hasControlsAway || isPullingLine && controlsRoom > 0 }

    /// How far below the safe area's top the buttons of a small iPad window reach, in the corner where the art is.
    private func windowControlsBottom(in geo: GeometryProxy) -> CGFloat {
        #if os(iOS)
        dismissal == nil && !isLarge ? max(0, geo.containerCornerInsets.topLeading.height - geo.safeAreaInsets.top) : 0
        #else
        0
        #endif
    }

    // MARK: Layout

    /// The same five pieces in every arrangement, placed by `NowPlayingLayout`, so tapping the
    /// art slides and resizes them into place.
    ///
    /// `lyricsOnly` says the player can be swiped away for the lyrics alone, as in landscape,
    /// except when iPhone Duo is folded like a book. `fitsQueue` says the enlarged art leaves the
    /// queue room. `fold` is where it's folded, if it is.
    private func layout(
        isLandscape: Bool,
        lyricsOnly: Bool,
        fitsQueue: Bool,
        fold: NowPlayingFold?,
        safeArea: EdgeInsets,
        windowControlsBottom: CGFloat,
        chrome: NowPlayingChrome
    ) -> some View {
        let style = trackInfoStyle(isLandscape: isLandscape)
        let typeLimit = isLandscape && !isLarge ? PhoneLandscapeMetrics.largestType : .accessibility5
        let enlarged = EnlargedArtwork.isShown(artworkEnlarged, showsQueue: showsQueue, fitsQueue: fitsQueue)
        let hidesPlayer = lyricsOnly && playerHidden
        // A phone's header has the song and what's done with it; the lyrics' buttons join the queue's.
        let toolsAreBelow = !isLandscape && !isLarge && chrome.showsHeaderButtons
        let handleBottom = chrome.showsHandle ? NowPlayingHandlePlacement.bottom(safeAreaTop: safeArea.top) : windowControlsBottom
        let pullsDown = NowPlayingFold.pullsDown(hasDismissal: dismissal != nil, isLandscape: isLandscape, fold: fold)
        let swipeTakesDrags = NowPlayingFold.swipeTakesDrags(isLandscape: isLandscape, fold: fold)
        // Not in a section of its own, where the tab bar or the window's edge would be over what's left of them.
        let hasLyricsAbove = dismissal != nil && !isLandscape && !isLarge && !enlarged
        return NowPlayingLayout(
            isLarge: isLarge,
            artworkEnlarged: enlarged,
            playerHidden: hidesPlayer,
            handleBottom: handleBottom,
            windowControlsBottom: windowControlsBottom,
            isHalfOpen: isHalfOpen,
            hasTwoPages: creaseX != nil,
            safeArea: safeArea,
            coversScreen: dismissal != nil
        ) {
            if lyricsOnly {
                // Behind the player, so a swipe on the space around its pieces hides it too.
                Color.clear
                    .contentShape(.rect)
                    .gesture(hidePlayerSwipe(offered: lyricsOnly))
                    .nowPlayingPiece(.playerArea)
            }
            artworkButton(
                cornerRadius: isLandscape || enlarged || fold != nil
                    ? PlayerStyle.largeCoverRadius : (isLarge ? PlayerStyle.coverRadius : PlayerStyle.thumbnailRadius),
                isEnlarged: enlarged,
                fitsQueue: fitsQueue,
                canHidePlayer: lyricsOnly,
                safeArea: safeArea
            )
                .playerDrags(
                    hide: hidePlayerSwipe(offered: lyricsOnly), takesHide: swipeTakesDrags,
                    pull: dismissDrag, takesPull: pullsDown
                )
                .playerPiece(hidden: hidesPlayer)
                .nowPlayingPiece(.artwork)
            if let dismissal, chrome.showsHandle {
                NowPlayingHandle(safeAreaTop: safeArea.top) { dismissal.dismiss() }
                    .gesture(dismissDrag)
                    .nowPlayingPiece(.handle)
            }
            trackInfo(titleFont: style.title, artistFont: style.artist, titleLines: style.lines, safeArea: safeArea)
                .dynamicTypeSize(...typeLimit)
                .contentShape(.rect)
                .playerDrags(
                    hide: hidePlayerSwipe(offered: lyricsOnly), takesHide: swipeTakesDrags,
                    pull: dismissDrag, takesPull: pullsDown
                )
                .playerPiece(hidden: hidesPlayer)
                .nowPlayingPiece(.title)
            if chrome.showsHeaderButtons, !toolsAreBelow {
                headerButtons
                    .nowPlayingPiece(.buttons)
            }
            lyricsOrQueue(safeArea: safeArea)
                .nowPlayingPiece(.lyrics)
            PlaybackPanel(
                coordinator: coordinator, auth: auth, showsQueue: $showsQueue,
                // The header's button names the device where it has the room.
                onShowDevices: isLarge && !chrome.usesToolbar ? nil : { showsDevices = true },
                onReach: bringControls
            ) {
                if toolsAreBelow { lyricsTools(.plain) }
            }
                .dynamicTypeSize(...typeLimit)
                .environment(\.isResting, showsLyricsOnly)
                // The lyrics go on behind them, and would take what misses a button. With them away, a
                // touch where they were is for them, whatever has come down there.
                .background {
                    if hasLyricsAbove {
                        Color.clear
                            .contentShape(.rect)
                            .gesture(DragGesture(minimumDistance: 0).onChanged { _ in bringControls() })
                            .padding(.horizontal, -PlayerStyle.playerInset)
                            // All of `controlsRoom`.
                            .padding(.top, -8)
                            .padding(.bottom, -safeArea.bottom)
                    }
                }
                .playerPiece(hidden: hidesPlayer)
                .overlay(alignment: .bottom) {
                    if showsLyricsOnly, let track = coordinator.track {
                        RestingControls(
                            coordinator: coordinator, isPlaying: coordinator.isPlaying, durationMs: track.durationMs,
                            bringControls: hasControlsAway ? bringControls : nil
                        )
                            .transition(.opacity)
                    }
                }
                .onGeometryChange(for: CGFloat.self) { hasLyricsAbove ? $0.size.height + 8 + safeArea.bottom : 0 } action: { controlsRoom = $0 }
                .nowPlayingPiece(.controls)
        }
    }

    // MARK: Queue

    /// The lyrics, or the queue slid up over their place. The lyrics stay underneath, hidden,
    /// so they're still scrolled to the current line when the queue goes away.
    private func lyricsOrQueue(safeArea: EdgeInsets) -> some View {
        ZStack {
            lyrics(safeArea: safeArea)
                .opacity(showsQueue ? 0 : 1)
                .allowsHitTesting(!showsQueue)
                .accessibilityHidden(showsQueue)
            // Clipped on its own, so the queue rises from the controls' edge without the
            // lyrics losing anything that reaches past their frame.
            ZStack {
                if showsQueue {
                    QueueView(player: .shared) {
                        withAnimation(.queueSlide) { showsQueue = false }
                    }
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
        }
        .overlay(alignment: .top) {
            if NowPlayingNotices.showsTranslationFailure(
                translating: showsTranslation,
                failed: showsTranslationFailure,
                showsQueue: showsQueue
            ) {
                translationFailureNotice
                    .padding(.top, NowPlayingNotices.top(hasRoomAbove: creaseX != nil))
            }
        }
        // At the foot of the lyrics, clear of the line being sung, where sliding one said what it would do.
        .overlay(alignment: showsQueue ? .bottom : .bottomLeading) {
            if isShowing {
                PlayServiceToast()
                    .padding(.horizontal, showsQueue ? 0 : LyricsScrollView.lineInset(isLarge: isLarge) - 6)
                    .padding(.bottom, 14)
            }
        }
        // Nothing to queue without a song, and the controls that close it go with it.
        .onChange(of: coordinator.track == nil) { _, gone in
            if gone { showsQueue = false }
        }
        // Swiping to lyrics only is asking for the lyrics.
        .onChange(of: playerHidden) { _, hidden in
            if hidden { showsQueue = false }
        }
    }

    // MARK: Putting the player away

    /// Pulls the player down with the finger. Measured against the screen, as the player
    /// itself moves under the drag.
    private var dismissDrag: some Gesture {
        DragGesture(minimumDistance: 12, coordinateSpace: .global)
            .updating($isPullingDown) { _, pulling, _ in pulling = true }
            .onChanged { dismissal?.dragChanged($0.translation.height) }
            .onEnded { dismissal?.dragEnded($0.translation.height, $0.predictedEndTranslation.height) }
    }

    // MARK: Lyrics only

    /// A swipe left on the art, title, or the space around the controls slides them off, so
    /// the lyrics take the whole screen. Not on the controls themselves, where a sideways drag
    /// scrubs. A drag on the art cancels its tap once it starts moving. On iPhone Duo half open,
    /// the swipe isn't `offered` but still takes the drag, so it doesn't end as a tap on the art.
    private func hidePlayerSwipe(offered: Bool) -> some Gesture {
        DragGesture(minimumDistance: 20)
            .onEnded { value in
                guard offered, isSwipe(value, left: true, distance: 60) else { return }
                withAnimation(.artworkResize) { playerHidden = true }
            }
    }

    /// A strip along the left edge, where the player was, with a small handle; swiping right
    /// from it brings the player back.
    private var showPlayerEdge: some View {
        Capsule()
            .fill(.white.opacity(0.3))
            .frame(width: 5, height: 44)
            .frame(width: 28)
            .frame(maxHeight: .infinity)
            // Reaches past the safe area, so a swipe can start at the very edge of the screen.
            .background { Color.clear.contentShape(.rect).ignoresSafeArea(edges: .horizontal) }
            .gesture(
                DragGesture(minimumDistance: 10)
                    .onEnded { value in
                        guard isSwipe(value, left: false, distance: 40) else { return }
                        withAnimation(.artworkResize) { playerHidden = false }
                    }
            )
            .accessibilityElement()
            .accessibilityLabel("Show player")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { withAnimation(.artworkResize) { playerHidden = false } }
    }

    /// The drag went mostly sideways, at least `distance` to the left or right, counting a
    /// quick flick by where it was headed.
    private func isSwipe(_ value: DragGesture.Value, left: Bool, distance: CGFloat) -> Bool {
        let direction: CGFloat = left ? -1 : 1
        let moved = max(direction * value.translation.width, direction * value.predictedEndTranslation.width)
        return moved >= distance && abs(value.translation.width) > abs(value.translation.height)
    }

    /// Type for the title and artist. It stays the same when the art is enlarged, so the text
    /// slides with its frame; a font change would redraw it on its own timing, apart from the move.
    private func trackInfoStyle(isLandscape: Bool) -> (title: Font, artist: Font, lines: Int) {
        if isLarge {
            return isLandscape ? (.title.bold(), .title3, 2) : (.title2.bold(), .title3, 1)
        }
        return isLandscape ? (PlayerStyle.title, .body, 2) : (PlayerStyle.title, PlayerStyle.subtitle, 1)
    }

    // MARK: Pieces

    /// Tapping the album art enlarges it in place, making room by trimming the lyrics; tapping
    /// it again brings the full lyrics back. `isEnlarged` is how it's shown now, which an open
    /// queue can change; see `EnlargedArtwork`.
    private func artworkButton(cornerRadius: CGFloat, isEnlarged: Bool, fitsQueue: Bool, canHidePlayer: Bool, safeArea: EdgeInsets) -> some View {
        Button {
            withAnimation(.artworkResize) {
                (artworkEnlarged, showsQueue) = EnlargedArtwork.tapped(
                    isShown: isEnlarged, showsQueue: showsQueue, fitsQueue: fitsQueue
                )
            }
        } label: {
            ArtworkView(image: artwork.image, cornerRadius: cornerRadius)
                .coverFlightEnd(
                    .player, cornerRadius: cornerRadius, in: .named(Self.space),
                    offset: CGSize(width: safeArea.leading, height: safeArea.top)
                )
        }
        .buttonStyle(.plain)
        // Large artwork stays tappable when playback stops, so it can always shrink back.
        .disabled(coordinator.track == nil && !isEnlarged)
        .accessibilityLabel(isEnlarged ? "Show all lyrics" : "Enlarge artwork")
        .accessibilityActions {
            if canHidePlayer {
                Button("Show only lyrics") {
                    withAnimation(.artworkResize) { playerHidden = true }
                }
            }
        }
    }

    private func trackInfo(titleFont: Font, artistFont: Font, titleLines: Int, safeArea: EdgeInsets) -> some View {
        HStack(spacing: 12) {
            trackNames(titleFont: titleFont, artistFont: artistFont, titleLines: titleLines, safeArea: safeArea)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let track = coordinator.track, auth.canControlPlayback {
                SongActions(track: track)
                    .waitsForTitle()
            }
        }
    }

    private func trackNames(titleFont: Font, artistFont: Font, titleLines: Int, safeArea: EdgeInsets) -> some View {
        VStack(alignment: .leading, spacing: PlayerStyle.metadataGap) {
            titleLink(font: titleFont, lines: titleLines)
                .titleFlightEnd(
                    .player, font: titleFont, in: .named(Self.space),
                    offset: CGSize(width: safeArea.leading, height: safeArea.top)
                )
            if let track = coordinator.track {
                artistLink(for: track, font: artistFont)
                    .artistFlightEnd(
                        .player, font: artistFont, in: .named(Self.space),
                        offset: CGSize(width: safeArea.leading, height: safeArea.top)
                    )
            }
        }
        .animation(.easeInOut, value: coordinator.track?.id)
    }

    /// The song's name, which opens its album.
    @ViewBuilder
    private func titleLink(font: Font, lines: Int) -> some View {
        let title = Text(coordinator.track?.name ?? "Nothing playing")
            .font(font)
            .foregroundStyle(.white)
            .lineLimit(lines)
            .minimumScaleFactor(typeSize.isAccessibilitySize ? 0.6 : 1)
        if let track = coordinator.track, let route = NowPlayingLinks.albumRoute(for: track) {
            Button { navigation?.open(route) } label: { title }
                .buttonStyle(SongTitleButtonStyle())
                .accessibilityHint("Opens the album")
                #if os(macOS)
                .help("Go to Album")
                #endif
        } else {
            title
        }
    }

    /// The artists' names, which open the artist's page, or offer a choice when there are several.
    @ViewBuilder
    private func artistLink(for track: Track, font: Font) -> some View {
        let names = Text(track.artistNames)
            .font(font)
            .foregroundStyle(PlayerStyle.secondaryText(contrast))
            .lineLimit(1)
            .minimumScaleFactor(typeSize.isAccessibilitySize ? 0.6 : 1)
        let routes = NowPlayingLinks.artistRoutes(for: track)
        if routes.count == 1 {
            Button { navigation?.open(routes[0].route) } label: { names }
                .buttonStyle(.plain)
                .accessibilityHint("Opens the artist")
                #if os(macOS)
                .help("Go to Artist")
                #endif
        } else if routes.count > 1 {
            Menu {
                ForEach(routes, id: \.route) { artist in
                    Button(artist.name, systemImage: "music.microphone") { navigation?.open(artist.route) }
                }
            } label: {
                names
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityHint("Choose an artist to open")
        } else {
            names
        }
    }

    @ViewBuilder
    private func lyrics(safeArea: EdgeInsets) -> some View {
        if coordinator.track == nil {
            LyricsStatusView(
                symbol: "music.note",
                text: coordinator.playerStatus ?? "Play a song in Spotify"
            )
        } else if coordinator.lines.isEmpty {
            if let status = coordinator.lyricsStatus, status != PlaybackCoordinator.loadingStatus {
                LyricsStatusView(symbol: "text.quote", text: status, action: retryAction)
            } else {
                // Also while Try Again runs, so its button doesn't stay up.
                LyricsStatusView(symbol: nil, text: PlaybackCoordinator.loadingStatus)
            }
        } else {
            BuiltApart {
                LyricsScrollView(
                    lines: coordinator.lines,
                    current: coordinator.current,
                    clock: coordinator.clock,
                    instrumentalBreak: coordinator.instrumentalBreak,
                    romanized: shownRomanization,
                    translated: shownTranslation,
                    translating: showsTranslation ? translated.pending : [],
                    onSelect: auth.canControlPlayback ? { line in
                        // Round up so the tapped line, not the one before it, becomes current.
                        coordinator.seek(to: Int((line.time * 1000).rounded(.up)) + 1)
                    } : nil,
                    footer: sourcesFooter,
                    isPlaying: InstrumentalDotsPause.lyricsPlay(
                        isPlaying: coordinator.isPlaying,
                        isShowing: isShowing,
                        isInBreak: coordinator.instrumentalBreak != nil
                    ),
                    isScrubbing: coordinator.isScrubbing,
                    track: coordinator.track,
                    hasControlsAway: showsLyricsOnly,
                    bringControls: bringControls,
                    onPull: { isSet in withAnimation(.smooth(duration: 0.35)) { isPullingLine = isSet } },
                    onTip: { showsTip = $0 },
                    offersTips: isShowing && !showsQueue,
                    flight: showsQueue ? nil : .init(space: .named(Self.space), offset: CGSize(width: safeArea.leading, height: safeArea.top))
                )
            }
            // On behind the controls, to the foot of the screen.
            .safeAreaPadding(.bottom, controlsRoom)
            .padding(.bottom, -controlsRoom)
        }
    }

    private var translationFailureNotice: some View {
        Text("Couldn't translate these lyrics")
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .glassEffect(.regular, in: .capsule)
            .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
    }

    /// Try Again, after lyrics failed to load for network or server reasons.
    private var retryAction: LyricsStatusView.Action? {
        guard coordinator.canRetryLyrics else { return nil }
        return LyricsStatusView.Action(title: "Try Again") { coordinator.retryLyrics() }
    }

    /// Romanization to show under each line, if it's switched on.
    private var shownRomanization: [Int: String] {
        showRomanization ? coordinator.romanizedLines : [:]
    }

    /// Translation to show under each line, if it's switched on and ready for this track.
    private var shownTranslation: [Int: String] {
        showsTranslation ? translated.lines : [:]
    }

    /// Where everything on screen came from, shown under the last line.
    private var sourcesFooter: String {
        var parts = ["Lyrics from LRCLIB"]
        if showRomanization && !coordinator.romanizedLines.isEmpty {
            parts.append(coordinator.romanizationSource == .onDevice ? "Romanized on device" : "Romanization from NetEase")
        }
        if showsTranslation && !translated.lines.isEmpty {
            parts.append(activeTranslationModel == .appleIntelligence ? "Translated on device with Apple Intelligence" : "Translated on device")
        }
        return parts.joined(separator: " · ")
    }

    /// Translation is on, available, and the results belong to the current track.
    private var showsTranslation: Bool {
        showTranslation
            && activeTranslationModel != nil
            && translated.trackID == coordinator.track?.id
    }

    /// The chosen model, or the one that works when this song's language only has one.
    private var activeTranslationModel: LyricsTranslation.Model? {
        guard let models = translationModels, !models.isEmpty else { return nil }
        return models.contains(translationModel) ? translationModel : models[0]
    }

    /// Where the buttons and the way back to the mini player go.
    private var chrome: NowPlayingChrome {
        NowPlayingChrome(hasDismissal: dismissal != nil, barsAreVertical: barsAreVertical)
    }

    #if os(iOS)
    /// The header's buttons as toolbar items, which the system lays down the side of the
    /// screen where it puts bars there: Close at the top, then the song's actions. Each has a
    /// symbol and a title, as the system needs to show it there or in its overflow menu.
    @ToolbarContentBuilder
    private var sideToolbar: some ToolbarContent {
        if chrome.usesToolbar {
            if chrome.closesFromToolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close Now Playing", systemImage: "chevron.down") { dismissal?.dismiss() }
                }
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                lyricsTools(.toolbar)
            }
        }
    }
    #endif

    /// Romanization and translation, and the lyrics over other apps.
    @ViewBuilder
    private func lyricsTools(_ style: LyricsToolStyle) -> some View {
        LyricsOptionsMenu(
            coordinator: coordinator,
            translationModels: translationModels,
            showRomanization: $showRomanization,
            showTranslation: $showTranslation,
            translationModel: $translationModel,
            style: style
        )
        #if os(iOS)
        // Floats the lyrics over other apps in Picture in Picture.
        LyricsPiPButton(style: style)
        #else
        // Floats the lyrics in a small window over other apps.
        LyricsMiniWindowButton()
        #endif
    }

    private var headerButtons: some View {
        GlassEffectContainer(spacing: 10) {
            HStack(spacing: 10) {
                lyricsTools(.glass)
                // Elsewhere its name is between the song's times.
                if isLarge, auth.canControlPlayback {
                    DeviceButton(style: .glass, picker: $showsDevices)
                }
            }
        }
        // Any larger, and they'd leave the title beside them a letter or two.
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }
}

/// How the lyrics' own buttons are drawn.
enum LyricsToolStyle {
    /// A glass circle in Now Playing's header.
    case glass
    /// A bare symbol in a phone's row of volume and queue.
    case plain
    /// An item in a system toolbar, a symbol and a title, so the system can show it down the side of
    /// iPhone Duo's screen or in its overflow menu.
    case toolbar
}

/// A small handle at the top of the iPhone's player, like a sheet's: tap it or pull it down to
/// go back to the mini player. The status bar above it takes the pull too. Without a status
/// bar, in landscape, it sits a little lower, clear of the edge that opens Notification Center.
///
/// Its touch area reaches down over the top of the header, whose title and buttons are in
/// front of it, so each keeps its own taps; see `NowPlayingLayout.Piece`.
struct NowPlayingHandle: View {
    let safeAreaTop: CGFloat
    let dismiss: () -> Void

    var body: some View {
        Capsule()
            .fill(.white.opacity(0.35))
            .frame(width: 36, height: NowPlayingHandlePlacement.height)
            .padding(.top, NowPlayingHandlePlacement.topPadding(safeAreaTop: safeAreaTop))
            .frame(width: 120, height: NowPlayingHandlePlacement.touchHeight(safeAreaTop: safeAreaTop), alignment: .top)
            .background { Color.clear.contentShape(.rect).ignoresSafeArea(edges: .top) }
            .onTapGesture(perform: dismiss)
            .accessibilityElement()
            .accessibilityLabel("Close Now Playing")
            .accessibilityHint("Goes back to the mini player")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { dismiss() }
            // First, as the way out of the player, though the header's pieces are over it.
            .accessibilitySortPriority(1)
    }
}

/// What's left of the controls while the lyrics have the screen: how far the song is, and Pause.
private struct RestingControls: View {
    let coordinator: PlaybackCoordinator
    /// Not while a line is slid aside in a paused song.
    let isPlaying: Bool
    let durationMs: Int
    /// They come back by themselves when that line is let go of.
    let bringControls: (() -> Void)?

    var body: some View {
        HStack(spacing: 0) {
            MiniPlayerProgress(clock: coordinator.clock, durationMs: durationMs)
                .padding(.trailing, 10)
            if let bringControls { button("Show controls", symbol: "chevron.up", action: bringControls) }
            button(isPlaying ? "Pause" : "Play", symbol: isPlaying ? "pause.fill" : "play.fill") { coordinator.togglePlayPause() }
                .padding(.trailing, -14)
        }
        .padding(.bottom, -28)
    }

    private func button(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white.opacity(0.85))
                .frame(width: 44, height: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.pressable)
        .accessibilityLabel(title)
    }
}

/// While the lyrics have the screen, a part of the controls is out of sight.
struct RestsWithControls: ViewModifier {
    @Environment(\.isResting) private var isResting
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            // Or what has an animation of its own, like the knob, would go at another speed.
            .geometryGroup()
            .opacity(isResting ? 0 : 1)
            .offset(y: isResting && !reduceMotion ? 24 : 0)
            // Gone before the lyrics come down to where they were, and back once those have left.
            .animation(isResting ? .easeIn(duration: 0.22) : .easeOut(duration: 0.3).delay(0.12), value: isResting)
            .allowsHitTesting(!isResting)
            .accessibilityHidden(isResting)
    }
}

extension EnvironmentValues {
    /// The player's controls have made way for the lyrics.
    @Entry var isResting = false
}

private extension View {
    /// Fades a piece of the player as it slides off, and keeps it from taking touches or
    /// VoiceOver focus while it's away.
    func playerPiece(hidden: Bool) -> some View {
        opacity(hidden ? 0 : 1)
            .allowsHitTesting(!hidden)
            .accessibilityHidden(hidden)
    }
}

extension View {
    /// The drags the art and the title take: a swipe that hides the player, and a pull that puts
    /// it away. They come before the buttons inside, which would otherwise open the album, or
    /// enlarge the art, when the finger lets go while still on them.
    func playerDrags(
        hide: some Gesture, takesHide: Bool,
        pull: some Gesture, takesPull: Bool
    ) -> some View {
        highPriorityGesture(hide, including: takesHide ? .all : .subviews)
            .highPriorityGesture(pull, including: takesPull ? .all : .subviews)
    }

    /// Names a piece of the screen for `NowPlayingLayout`, which places it, and stacks it in
    /// front of or behind the other pieces.
    func nowPlayingPiece(_ piece: NowPlayingLayout.Piece) -> some View {
        zIndex(Double(piece.rawValue))
            .layoutValue(key: NowPlayingLayout.PieceKey.self, value: piece)
    }
}

/// Whether the tapped album art is shown large while the queue is open.
///
/// An iPhone in landscape gives the lyrics beside the large art only a line or two, not enough
/// for one of the queue's rows under its header, and so do small Mac windows. The art goes back
/// to its usual size there while the queue is open, and grows again when it closes.
enum EnlargedArtwork {
    /// The height the queue needs: its header and two rows. On most iPhones in portrait the large
    /// art leaves it about this.
    static let queueHeight: CGFloat = 160

    /// Whether the large art leaves the queue that much, on a screen or in a window of this size.
    /// `hasLargestType` when the text is one of the accessibility sizes, which make the rows, the
    /// title and the controls far taller.
    static func fitsQueue(in size: CGSize, isLarge: Bool, isLandscape: Bool, hasLargestType: Bool = false) -> Bool {
        guard isLarge || !(isLandscape || hasLargestType) else { return false }
        return room(in: size, isLarge: isLarge, isLandscape: isLandscape) >= queueHeight
    }

    /// The height left for the lyrics or the queue, going by the title's and controls' usual
    /// height, as this is needed before they're measured.
    private static func room(in size: CGSize, isLarge: Bool, isLandscape: Bool) -> CGFloat {
        let bounds = CGRect(origin: .zero, size: size)
        if !isLarge {
            // All but the art and the lyrics.
            let room = size.height - 240
            return room - PhonePortraitMetrics.enlargedArtworkSide(in: bounds, room: room)
        }
        let titleAndControls: CGFloat = 240
        guard isLandscape else {
            // The header above the art, and the gaps.
            return size.height - PadPortraitMetrics.enlargedArtworkSide(in: bounds) - 124 - titleAndControls
        }
        let top = PadLandscapeMetrics.lyricsTop(in: bounds, buttonsHeight: nil) + PhoneLandscapeMetrics.minimumButtonsHeight
        let side = PadLandscapeMetrics.enlargedArtworkSide(in: bounds, top: top, controlsWidth: 288)
        // The art is centered below the buttons, and the controls end level with it.
        return (size.height - top + side) / 2 - titleAndControls - 32
    }

    static func isShown(_ enlarged: Bool, showsQueue: Bool, fitsQueue: Bool) -> Bool {
        enlarged && (fitsQueue || !showsQueue)
    }

    /// What a tap on the art leaves, going by how it's shown: large art shrinks, and small art
    /// grows, closing a queue it leaves no room for.
    static func tapped(isShown: Bool, showsQueue: Bool, fitsQueue: Bool) -> (enlarged: Bool, showsQueue: Bool) {
        isShown ? (false, showsQueue) : (true, showsQueue && fitsQueue)
    }
}

/// Goes through `content` again by itself as something it reads changes, such as the line being sung, and
/// not the view around it as well.
struct BuiltApart<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View { content() }
}

/// Holds the dots of an instrumental break still while the iPhone's player is down, where
/// nobody sees them, by having the lyrics take the song for paused.
enum InstrumentalDotsPause {
    /// Only during a break: the lyrics also wait for playback before going back to the sung
    /// line, which they should do while the player is down.
    static func lyricsPlay(isPlaying: Bool, isShowing: Bool, isInBreak: Bool) -> Bool {
        isPlaying && (isShowing || !isInBreak)
    }
}

extension Animation {
    /// The queue sliding up over the lyrics, or back down.
    static let queueSlide = Animation.spring(response: 0.45, dampingFraction: 0.9)

    /// The album art growing or shrinking, which the lyrics' scroll follows.
    static let artworkResize = Animation.spring(response: 0.55, dampingFraction: 0.88)
}

/// Where Now Playing's buttons, and the way back to the mini player, go. Where the system
/// lays bars down the side of the screen, as on iPhone Duo's closed screen and its open one
/// held sideways, they go in the toolbar there, as Apple's guidelines for iPhone Duo ask:
/// Close at the top, lined up with the camera, then the song's actions. Elsewhere, the
/// header holds the buttons. The iPhone's player keeps its handle at the top everywhere, to
/// tap or pull down, as Apple's guidelines for sheets ask.
struct NowPlayingChrome: Equatable {
    /// Now Playing is the iPhone's player over the other sections, which can be put away.
    var hasDismissal: Bool
    /// The system puts bars down the side of the screen here.
    var barsAreVertical: Bool

    var usesToolbar: Bool { barsAreVertical }
    var showsHeaderButtons: Bool { !usesToolbar }
    /// Close leads the side toolbar.
    var closesFromToolbar: Bool { usesToolbar && hasDismissal }
    /// The handle stays with Close: people expect to swipe a player like this down, as they
    /// do a sheet, as well as tap a button.
    var showsHandle: Bool { hasDismissal }
}

/// Reads whether the system puts bars down the side of the screen, as on iPhone Duo. Before
/// iOS 27.1, which first runs on iPhone Duo, they never are.
struct VerticalBarsReader: ViewModifier {
    @Binding var isVertical: Bool

    func body(content: Content) -> some View {
        if #available(iOS 27.1, macOS 27.1, *) {
            content.modifier(Reader(isVertical: $isVertical))
        } else {
            content
        }
    }

    @available(iOS 27.1, macOS 27.1, *)
    private struct Reader: ViewModifier {
        @Binding var isVertical: Bool
        @Environment(\.toolbarVerticalEdge) private var edge

        func body(content: Content) -> some View {
            #if os(iOS)
            content
                .onAppear { if edge != nil { isVertical = true } }
                .background { Watcher { isVertical = $0 }.accessibilityHidden(true) }
            #else
            content.onChange(of: edge != nil, initial: true) { _, vertical in isVertical = vertical }
            #endif
        }
    }

    #if os(iOS)
    /// SwiftUI's own answer goes missing as iPhone Duo is opened, with the bars there all the same.
    @available(iOS 27.1, *)
    private struct Watcher: UIViewRepresentable {
        let changed: (Bool) -> Void

        func makeUIView(context: Context) -> WatchingView { WatchingView() }
        func updateUIView(_ view: WatchingView, context: Context) { view.changed = changed }

        final class WatchingView: UIView {
            var changed: (Bool) -> Void = { _ in }

            init() {
                super.init(frame: .zero)
                isUserInteractionEnabled = false
                registerForTraitChanges(UITraitCollection.systemTraitsAffectingVerticalBarEdge) { (view: Self, _) in view.tell() }
            }

            required init?(coder: NSCoder) { nil }

            override func didMoveToWindow() {
                super.didMoveToWindow()
                tell()
            }

            private func tell() {
                guard window != nil else { return }
                let isVertical = traitCollection.verticalBarEdge != .unspecified
                // Not while SwiftUI is laying out.
                Task { changed(isVertical) }
            }
        }
    }
    #endif
}

/// Where portrait Now Playing starts on iPhone and iPad: the header of small art, title, and
/// buttons, or the enlarged art.
enum PortraitHeaderMetrics {
    /// The space the header keeps below the handle that puts the player away, or from the top of the
    /// safe area without one.
    static let handleGap: CGFloat = 10

    /// The header's top. Without a status bar above it, as on iPhone Duo's closed screen,
    /// which keeps its status bar at the side, the handle moves down clear of the screen's
    /// edge, and the header moves down below it, so the handle doesn't sit on the title or art.
    static func top(in bounds: CGRect, handleBottom: CGFloat) -> CGFloat {
        bounds.minY + handleBottom + handleGap
    }
}

/// The iPhone's portrait Now Playing, across the screen. iPhone Duo's closed screen keeps its
/// status bar, and its camera, in a column down one side, so its safe area loses that side
/// for the whole height, though the column only fills the top. The header beside it goes up
/// to the safe area's edge, rather than a margin short of it, since the column's own space
/// already sets it apart; the player at the bottom, well below the column, takes the screen's
/// full width. On a screen without side insets, as on other iPhones, nothing moves.
///
/// A small Mac window gets this arrangement too. Its side inset is the sidebar, which would
/// cover whatever went past the safe area's edge, so there everything keeps its margins
/// inside the safe area: see `spannedInsets`.
enum PhonePortraitMetrics {
    /// The narrowest a Mac window makes Now Playing, beside the sidebar if that's open: enough
    /// for the transport buttons between their margins, and for some of the title between the
    /// header's art and buttons.
    static let minimumWidth: CGFloat = 360

    /// Space between the screen's edges and the header's art and buttons.
    static let headerMargin = PlayerStyle.playerInset
    /// Space between the screen's edges and the controls, and the enlarged art's title row.
    static let playerMargin = PlayerStyle.playerInset

    /// The insets the player may reach into: the safe area's own when it covers the screen, as
    /// the iPhone's does, and none when it's a section beside the sidebar.
    static func spannedInsets(_ safeArea: EdgeInsets, coversScreen: Bool) -> EdgeInsets {
        coversScreen ? safeArea : EdgeInsets()
    }

    /// The left and right ends of the header: a margin in from the screen's edges, or the
    /// safe area's edges where a side inset reaches further in than that.
    static func headerEdges(in bounds: CGRect, safeArea: EdgeInsets) -> (minX: CGFloat, maxX: CGFloat) {
        (
            max(bounds.minX, bounds.minX - safeArea.leading + headerMargin),
            min(bounds.maxX, bounds.maxX + safeArea.trailing - headerMargin)
        )
    }

    /// The player's column at the bottom: the whole screen's width, side insets included,
    /// inside even margins.
    static func playerColumn(in bounds: CGRect, safeArea: EdgeInsets) -> (x: CGFloat, width: CGFloat) {
        let screenMinX = bounds.minX - safeArea.leading
        let screenWidth = bounds.width + safeArea.leading + safeArea.trailing
        return (screenMinX + playerMargin, max(0, screenWidth - playerMargin * 2))
    }

    /// The enlarged art's side. `room` is the height it shares with the lyrics, down to the
    /// title. It leaves the lyrics a few lines, but in a short Mac window, where that would make
    /// it smaller than the header's art, it keeps a fair size and they get a line or two.
    static func enlargedArtworkSide(in bounds: CGRect, room: CGFloat) -> CGFloat {
        let besideLyrics = max(room - 160, min(120, room - 72))
        return max(0, min(bounds.width - 48, bounds.height * 0.42, besideLyrics))
    }
}

/// The iPhone's landscape Now Playing player column: art, title, and controls stacked as one
/// block, kept inside even margins. The bounds are the safe area, which in landscape has no
/// top inset, so without a margin the art would sit on the screen's top edge.
///
/// `controlsWidth` is the narrowest the controls can be. Their capsule of transport buttons
/// keeps its size, so on a narrow landscape screen, like iPhone Duo's closed screen turned
/// on its side, the column widens to hold it rather than letting it spill over the lyrics.
enum PhoneLandscapeMetrics {
    /// Space between the safe area's edges and the content, top, bottom, and sides.
    static let margin = PlayerStyle.compactInset
    /// Space between the art and the title, and between the title and the controls; also
    /// between the buttons in the top right corner and the lyrics under them.
    static let gap = PlayerStyle.artworkGap
    /// Space between the player column and the lyrics' lines.
    static let lyricsGap: CGFloat = 32
    /// Space between the enlarged art and the column of lyrics, title, and controls beside it.
    static let enlargedGap: CGFloat = 32
    /// The buttons' row is at least this tall, even before the first layout pass sizes them.
    static let minimumButtonsHeight: CGFloat = 44
    /// Space between the title and the controls beside the enlarged art.
    static let enlargedTitleGap: CGFloat = 12
    /// The largest the title's and times' text gets here. Any larger, and even a one-line title
    /// wouldn't fit on the screen's height with the controls.
    static let largestType = DynamicTypeSize.accessibility2

    /// A share of the screen, or as wide as the controls need, up to the space inside the margins.
    static func columnWidth(boundsWidth: CGFloat, controlsWidth: CGFloat) -> CGFloat {
        max(0, min(max(boundsWidth * 0.34, controlsWidth), boundsWidth - margin * 2))
    }

    /// The art's side: as large as the margins leave room for, up to a share of the screen,
    /// and smaller when large text makes the title or controls taller.
    static func artworkSide(
        in bounds: CGRect,
        titleHeight: CGFloat,
        controlsHeight: CGFloat,
        controlsWidth: CGFloat
    ) -> CGFloat {
        let room = bounds.height - margin * 2 - gap * 2 - titleHeight - controlsHeight
        let width = columnWidth(boundsWidth: bounds.width, controlsWidth: controlsWidth)
        return max(0, min(room, bounds.height * 0.4, width))
    }

    /// The most height the title can take, with the controls below it and no art above it. A
    /// title that needs more gives up lines, so the controls stay on the screen.
    static func titleRoom(in bounds: CGRect, controlsHeight: CGFloat) -> CGFloat {
        max(0, bounds.height - margin * 2 - gap - controlsHeight)
    }

    /// The block centered vertically between the margins, along the left margin.
    static func playerColumn(
        in bounds: CGRect,
        titleHeight: CGFloat,
        controlsHeight: CGFloat,
        controlsWidth: CGFloat
    ) -> (artwork: CGRect, title: CGRect, controls: CGRect) {
        let width = columnWidth(boundsWidth: bounds.width, controlsWidth: controlsWidth)
        let titleHeight = min(titleHeight, titleRoom(in: bounds, controlsHeight: controlsHeight))
        let side = artworkSide(in: bounds, titleHeight: titleHeight, controlsHeight: controlsHeight, controlsWidth: controlsWidth)
        // Large text can leave no room for the art, and then none is kept for the gap below it.
        let artworkRoom = side > 0 ? side + gap : 0
        let blockHeight = artworkRoom + titleHeight + gap + controlsHeight
        // Centered; controls too tall for the screen on their own end at the bottom margin, so
        // their last row can still be reached.
        let top = min(bounds.midY - blockHeight / 2, bounds.maxY - margin - blockHeight)
        let x = bounds.minX + margin
        let artwork = CGRect(x: x, y: top, width: side, height: side)
        let title = CGRect(x: x, y: top + artworkRoom, width: width, height: titleHeight)
        let controls = CGRect(x: x, y: title.maxY + gap, width: width, height: controlsHeight)
        return (artwork, title, controls)
    }

    /// The buttons in the top right corner, at the same margin from the edges as the column.
    static func buttons(in bounds: CGRect, size: CGSize) -> CGRect {
        CGRect(x: bounds.maxX - margin - size.width, y: bounds.minY + margin, width: size.width, height: size.height)
    }

    /// The bottom of the buttons' row, even before the first layout pass has sized them.
    /// `buttonsHeight` is nil when there's no row, as when the buttons are in the toolbar
    /// down the side of iPhone Duo's screen: then nothing is kept for it, but what goes there
    /// still starts below the handle's touch area, which reaches `handleReach` below the top.
    static func buttonsBottom(in bounds: CGRect, buttonsHeight: CGFloat?, handleReach: CGFloat = 0) -> CGFloat {
        guard let buttonsHeight else { return bounds.minY + max(margin, handleReach) }
        return bounds.minY + margin + max(buttonsHeight, minimumButtonsHeight)
    }

    /// Where the lyrics beside the player column start: a gap below the buttons, so their
    /// first lines don't crowd up against them (a gap below the margin without buttons, and
    /// below the handle's touch area).
    static func lyricsTop(in bounds: CGRect, buttonsHeight: CGFloat?, handleReach: CGFloat = 0) -> CGFloat {
        guard buttonsHeight != nil else { return bounds.minY + max(margin + gap, handleReach) }
        return buttonsBottom(in: bounds, buttonsHeight: buttonsHeight) + gap
    }

    /// The lyrics beside the player column, from `top` to the bottom of the screen. The list
    /// pads its lines `lineInset` on each side, so its frame reaches that far past where they
    /// go: from `lyricsGap` after the column to the right margin, level with the buttons.
    static func lyrics(in bounds: CGRect, beside column: CGRect, top: CGFloat, lineInset: CGFloat) -> CGRect {
        let x = column.maxX + lyricsGap - lineInset
        let maxX = bounds.maxX - margin + lineInset
        return CGRect(x: x, y: top, width: max(0, maxX - x), height: max(0, bounds.maxY - top))
    }

    /// The enlarged art, on the left beside a column of lyrics, title, and controls. It takes
    /// the full height inside the margins, up to a share of the width, and gives up size when
    /// the column beside it would be too narrow for the controls. It sits on the bottom
    /// margin, where the controls end level with it, so the lyrics above them get any room
    /// it leaves, and it doesn't jump as a window is resized past the point where it shrinks.
    static func enlargedArtwork(in bounds: CGRect, controlsWidth: CGFloat) -> CGRect {
        let full = min(bounds.height - margin * 2, bounds.width * 0.45)
        let besideControls = bounds.width - margin * 2 - enlargedGap - controlsWidth
        let side = max(0, min(full, besideControls))
        return CGRect(x: bounds.minX + margin, y: bounds.maxY - margin - side, width: side, height: side)
    }

    /// The most height the title has beside the enlarged art, between `top`, where the buttons
    /// end, and the controls.
    static func enlargedTitleRoom(above controls: CGRect, top: CGFloat) -> CGFloat {
        max(0, controls.minY - enlargedTitleGap - top)
    }

    /// The title over the controls beside the enlarged art. It starts no higher than `top`, so
    /// large text doesn't run through the buttons.
    static func enlargedTitle(above controls: CGRect, top: CGFloat, height: CGFloat) -> CGRect {
        let y = max(top, controls.minY - enlargedTitleGap - height)
        return CGRect(x: controls.minX, y: y, width: controls.width, height: min(height, max(0, controls.minY - y)))
    }
}

/// The landscape Now Playing on full-screen iPad, a large Mac window, and iPhone Duo's open
/// screen: the player as a block centered in a left column, the lyrics to its right.
enum PadLandscapeMetrics {
    /// Space between the safe area's edges and the buttons, and the sides of the column and lyrics.
    static let margin = PlayerStyle.inset
    /// Space between the buttons in the top right corner and the lyrics under them.
    static let buttonsGap: CGFloat = 16
    /// Space between the column and the lyrics' frame, whose lines are inset further.
    static let columnGap: CGFloat = 32
    /// Space between the art and the title, and between the title and the controls.
    static let blockGap = PlayerStyle.artworkGap
    /// Room the enlarged art leaves around itself and the column beside it: the margins and
    /// the 48 pt between them, on each side.
    static let enlargedSpacing: CGFloat = 144

    /// The art's side, and the block's width where the controls fit it: a share of the screen.
    static func share(of bounds: CGRect) -> CGFloat {
        min(bounds.height * 0.36, bounds.width * 0.28)
    }

    /// The left column's width, and the width of the block centered in it. The block is the
    /// screen's share, widened when the controls need more, and the column widens to hold
    /// the block, so the controls never spill over the lyrics.
    static func column(in bounds: CGRect, controlsWidth: CGFloat) -> (width: CGFloat, block: CGFloat) {
        let inside = max(0, bounds.width - margin * 2)
        let block = min(max(share(of: bounds), controlsWidth), inside)
        return (min(max(bounds.width * 0.34, block), inside), block)
    }

    /// The art, title, and controls as one block, centered in the left column and between
    /// the top and bottom, and where the lyrics start beside it. They all take the block's
    /// width, except that the art stops short of the screen's margins, down to the screen's
    /// share. When large text makes the block too tall even so, the art shrinks to make room.
    static func playerBlock(
        in bounds: CGRect,
        columnWidth: CGFloat,
        blockWidth: CGFloat,
        titleHeight: CGFloat,
        controlsHeight: CGFloat
    ) -> (artwork: CGRect, title: CGRect, controls: CGRect, lyricsX: CGFloat) {
        let textHeight = blockGap + titleHeight + blockGap + controlsHeight
        let room = bounds.height - textHeight
        let side = max(0, min(blockWidth, room, max(share(of: bounds), room - margin * 2)))
        let x = bounds.minX + margin + (columnWidth - blockWidth) / 2
        let top = bounds.midY - (side + textHeight) / 2
        let artwork = CGRect(x: x, y: top, width: side, height: side)
        let title = CGRect(x: x, y: artwork.maxY + blockGap, width: blockWidth, height: titleHeight)
        let controls = CGRect(x: x, y: title.maxY + blockGap, width: blockWidth, height: controlsHeight)
        return (artwork, title, controls, bounds.minX + margin + columnWidth + columnGap)
    }

    /// Where the lyrics start: a gap below the buttons, so their first lines don't crowd up
    /// against them. `buttonsHeight` is nil when there's no row (the buttons are in the side
    /// toolbar): then they start that gap below the margin.
    static func lyricsTop(in bounds: CGRect, buttonsHeight: CGFloat?) -> CGFloat {
        guard let buttonsHeight else { return bounds.minY + margin + buttonsGap }
        return bounds.minY + margin + max(buttonsHeight, PhoneLandscapeMetrics.minimumButtonsHeight) + buttonsGap
    }

    /// The enlarged art's side: the height below `top`, up to a share of the width, and
    /// smaller when the column beside it would be too narrow for the controls.
    static func enlargedArtworkSide(in bounds: CGRect, top: CGFloat, controlsWidth: CGFloat) -> CGFloat {
        max(0, min(bounds.maxY - top - 48, bounds.width * 0.4, bounds.width - enlargedSpacing - controlsWidth))
    }

    /// The width of the column of lyrics, title, and controls beside the enlarged art: the
    /// rest of the width, up to a readable width.
    static func enlargedColumnWidth(in bounds: CGRect, artworkSide: CGFloat) -> CGFloat {
        max(0, min(640, bounds.width - artworkSide - enlargedSpacing))
    }
}

/// iPad's portrait Now Playing.
enum PadPortraitMetrics {
    /// The enlarged art's side: a share of the screen.
    static func enlargedArtworkSide(in bounds: CGRect) -> CGFloat {
        min(bounds.width - 96, bounds.height * 0.36)
    }
}

/// Places the Now Playing screen, normally and with the album art enlarged. A layout rather
/// than stacks, so when the art is tapped each piece keeps its identity and glides to its new
/// frame; switching between two stacks would crossfade two copies of every piece, including
/// two lyric lists scrolled to different places.
///
/// Pieces are found by their `PieceKey` rather than by position, because a piece can be absent:
/// the controls have no view until a track loads.
struct NowPlayingLayout: Layout {
    /// Full-screen iPad, which gets its own arrangements with wider margins.
    var isLarge: Bool
    var artworkEnlarged: Bool
    /// Landscape only: the art, title, and controls are off to the left and the lyrics fill
    /// the screen.
    var playerHidden: Bool
    /// How far the handle that puts the player away reaches below the top, or 0 without one.
    /// The portrait arrangements start below it; the landscape ones' top margin already clears it.
    var handleBottom: CGFloat = 0
    /// How far a small iPad window's own buttons reach below the top, in the corner where the art is.
    var windowControlsBottom: CGFloat = 0
    /// iPhone Duo's hinge is part way open. On its inner screen, which is large, the pieces
    /// then keep off the crease: see `NowPlayingFold`.
    var isHalfOpen: Bool
    /// iPhone Duo is open with its crease running down the screen. Flat, it's laid out as when held
    /// like a book, so bending it moves nothing.
    var hasTwoPages = false
    /// The safe area's insets, which with the bounds give the whole screen, and so where it folds.
    var safeArea: EdgeInsets
    /// This is the iPhone's player over the whole screen, not a section beside a sidebar.
    var coversScreen = true

    /// Whether a screen or window of this size gets the landscape arrangements: wider than it's
    /// tall, and with room for the lyrics beside the player. A small Mac window that's nearly
    /// square has room for them only below it. iPhones on their side, which are narrow too, are
    /// all lower than that window can be, and too low for the portrait arrangements.
    static func isLandscape(_ size: CGSize, isLarge: Bool) -> Bool {
        size.width > size.height && (isLarge || size.height < 440 || size.width >= 600)
    }

    /// The pieces, from the one furthest back to the one in front.
    enum Piece: Int {
        /// Landscape only: an empty area behind the art, title, and controls that takes swipes.
        case playerArea
        case artwork
        /// What puts the iPhone's player away. Its touch area reaches down over the top of the
        /// header, so the title and buttons are in front of it and keep their own taps. The
        /// enlarged art is behind it, as that would leave next to nothing of it to hit.
        case handle
        case title, buttons, lyrics, controls
    }

    struct PieceKey: LayoutValueKey {
        static let defaultValue: Piece? = nil
    }

    /// `LyricsScrollView` pads its lines this much, so lyrics that line up with a column get a
    /// frame this much wider on each side.
    private var lyricsInset: CGFloat { LyricsScrollView.lineInset(isLarge: isLarge) }

    private typealias Pieces = [Piece: LayoutSubview]

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var pieces = Pieces()
        for subview in subviews {
            if let piece = subview[PieceKey.self] {
                pieces[piece] = subview
            }
        }
        let isLandscape = Self.isLandscape(bounds.size, isLarge: isLarge)
        let fold = isLarge ? NowPlayingFold.resolve(isHalfOpen: isHalfOpen, bounds: bounds, safeArea: safeArea) : nil
        let pages = fold ?? (isLarge && isLandscape && hasTwoPages
            ? NowPlayingFold.resolve(isHalfOpen: true, bounds: bounds, safeArea: safeArea) : nil)
        var frames = switch (pages, isLarge, isLandscape) {
        case (.tabletop(let creaseY), _, _): tabletop(in: bounds, creaseY: creaseY, pieces)
        case (.book(let creaseX), _, _): book(in: bounds, creaseX: creaseX, pieces)
        case (nil, true, true): padLandscape(in: bounds, pieces)
        case (nil, true, false): padPortrait(in: bounds, pieces)
        case (nil, false, true): phoneLandscape(in: bounds, pieces)
        case (nil, false, false): phonePortrait(in: bounds, pieces)
        }
        frames[.handle] = handle(pieces[.handle], in: bounds, fold: fold, pages: pages)
        if isLandscape {
            frames = withPlayerArea(frames)
            if playerHidden {
                frames = hidingPlayer(frames, in: bounds)
            }
        }
        for (piece, subview) in pieces {
            if let frame = frames[piece] {
                subview.place(at: frame.origin, proposal: ProposedViewSize(frame.size))
            }
        }
    }

    /// The handle, at the top in the middle, or over the left page when held like a book.
    private func handle(_ piece: LayoutSubview?, in bounds: CGRect, fold: NowPlayingFold?, pages: NowPlayingFold?) -> CGRect {
        let size = size(of: piece)
        var x = bounds.midX + NowPlayingFold.handleOffset(in: bounds, fold: fold)
        // Flat, the middle of the whole screen, between the pages.
        if fold == nil, case .book(let creaseX) = pages { x = creaseX }
        return CGRect(origin: CGPoint(x: x - size.width / 2, y: bounds.minY), size: size)
    }

    // MARK: iPhone

    private func phonePortrait(in bounds: CGRect, _ pieces: Pieces) -> [Piece: CGRect] {
        typealias Metrics = PhonePortraitMetrics
        // Across the whole screen at the bottom, past a status bar down the side; see the metrics.
        let insets = Metrics.spannedInsets(safeArea, coversScreen: coversScreen)
        let (columnX, column) = Metrics.playerColumn(in: bounds, safeArea: insets)
        let header = Metrics.headerEdges(in: bounds, safeArea: insets)
        let buttonsSize = size(of: pieces[.buttons])
        let controlsHeight = height(of: pieces[.controls], width: column)
        let controls = CGRect(x: columnX, y: bounds.maxY - 8 - controlsHeight, width: column, height: controlsHeight)

        if artworkEnlarged {
            // Large art at the top, then lyrics, a row of the title and buttons, and the
            // controls, like a music player. On short screens the art gives up some size so
            // the lyrics keep a few lines.
            let titleWidth = max(0, column - (buttonsSize.width > 0 ? buttonsSize.width + 12 : 0))
            let titleHeight = height(of: pieces[.title], width: titleWidth)
            let rowHeight = max(titleHeight, buttonsSize.height)
            let rowY = controls.minY - 12 - rowHeight
            let title = CGRect(x: columnX, y: rowY + (rowHeight - titleHeight) / 2, width: titleWidth, height: titleHeight)
            let buttons = CGRect(
                x: columnX + column - buttonsSize.width,
                y: rowY + (rowHeight - buttonsSize.height) / 2,
                width: buttonsSize.width,
                height: buttonsSize.height
            )
            // The art stays centered in the safe area, beside a status bar down the side.
            let artworkTop = PortraitHeaderMetrics.top(in: bounds, handleBottom: handleBottom)
            let side = Metrics.enlargedArtworkSide(in: bounds, room: rowY - 12 - artworkTop)
            let artwork = CGRect(x: bounds.midX - side / 2, y: artworkTop, width: side, height: side)
            let lyricsTop = artwork.maxY + 12
            let lyrics = CGRect(x: bounds.minX, y: lyricsTop, width: bounds.width, height: max(0, rowY - lyricsTop))
            return [.artwork: artwork, .title: title, .buttons: buttons, .lyrics: lyrics, .controls: controls]
        }

        // Header of small art, title, and buttons; lyrics across the screen; controls at the bottom.
        // Large text can make the title taller than the art, so the header grows to fit it,
        // with everything centered on it.
        let headerY = PortraitHeaderMetrics.top(in: bounds, handleBottom: handleBottom)
        let side: CGFloat = 56
        let buttonsX = header.maxX - buttonsSize.width
        let titleX = header.minX + side + 14
        let titleWidth = max(0, buttonsX - (buttonsSize.width > 0 ? 8 : 0) - titleX)
        let titleHeight = height(of: pieces[.title], width: titleWidth)
        let headerHeight = max(side, titleHeight)
        let artwork = CGRect(x: header.minX, y: headerY + (headerHeight - side) / 2, width: side, height: side)
        let buttons = CGRect(
            x: buttonsX,
            y: headerY + (headerHeight - buttonsSize.height) / 2,
            width: buttonsSize.width,
            height: buttonsSize.height
        )
        let title = CGRect(x: titleX, y: headerY + (headerHeight - titleHeight) / 2, width: titleWidth, height: titleHeight)
        let lyricsTop = headerY + headerHeight
        let lyrics = CGRect(x: bounds.minX, y: lyricsTop, width: bounds.width, height: max(0, controls.minY - lyricsTop))
        return [.artwork: artwork, .title: title, .buttons: buttons, .lyrics: lyrics, .controls: controls]
    }

    private func phoneLandscape(in bounds: CGRect, _ pieces: Pieces) -> [Piece: CGRect] {
        typealias Metrics = PhoneLandscapeMetrics
        let inset = lyricsInset
        let margin = Metrics.margin
        // The buttons keep the top right corner, at the same margin from the edge as the
        // player column, in both modes.
        let buttonsSize = size(of: pieces[.buttons])
        let buttonsHeight = rowHeight(of: pieces[.buttons])
        let handleReach = NowPlayingHandlePlacement.touchBottom(handleBottom: handleBottom)
        let buttons = Metrics.buttons(in: bounds, size: buttonsSize)
        let controlsWidth = minimumWidth(of: pieces[.controls])
        // What's on the left keeps off the window's buttons.
        let below = max(0, windowControlsBottom - margin)
        let clear = CGRect(x: bounds.minX, y: bounds.minY + below, width: bounds.width, height: max(0, bounds.height - below))

        if artworkEnlarged {
            // As on iPad: large art beside a column of lyrics, title, and controls, the controls
            // ending level with the art. The art takes the full height inside the margins,
            // since the column, and so the lyrics, can only be as tall as it is. On a narrow
            // screen it gives up some size, so the controls fit beside it. The lyrics get only
            // a line or two between the buttons and the title here, so they start right under
            // the buttons, where their top edge fades.
            let top = Metrics.buttonsBottom(in: bounds, buttonsHeight: buttonsHeight, handleReach: handleReach)
            let artwork = Metrics.enlargedArtwork(in: clear, controlsWidth: controlsWidth)
            let columnX = artwork.maxX + Metrics.enlargedGap
            let column = max(0, bounds.maxX - margin - columnX)
            let controlsHeight = height(of: pieces[.controls], width: column)
            let controls = CGRect(x: columnX, y: artwork.maxY - controlsHeight, width: column, height: controlsHeight)
            let titleRoom = Metrics.enlargedTitleRoom(above: controls, top: top)
            let titleHeight = height(of: pieces[.title], width: column, room: titleRoom)
            let title = Metrics.enlargedTitle(above: controls, top: top, height: titleHeight)
            let lyrics = CGRect(
                x: columnX - inset,
                y: top,
                width: column + inset * 2,
                height: max(0, title.minY - 8 - top)
            )
            return [.artwork: artwork, .title: title, .buttons: buttons, .lyrics: lyrics, .controls: controls]
        }

        // Art, title, and controls as one block in a left column, centered between even top
        // and bottom margins; lyrics fill the right, a gap below the buttons. The column is at
        // least as wide as the controls, so they end before the lyrics start.
        let top = Metrics.lyricsTop(in: bounds, buttonsHeight: buttonsHeight, handleReach: handleReach)
        let columnWidth = Metrics.columnWidth(boundsWidth: bounds.width, controlsWidth: controlsWidth)
        let controlsHeight = height(of: pieces[.controls], width: columnWidth)
        let titleRoom = Metrics.titleRoom(in: clear, controlsHeight: controlsHeight)
        let player = Metrics.playerColumn(
            in: clear,
            titleHeight: height(of: pieces[.title], width: columnWidth, room: titleRoom),
            controlsHeight: controlsHeight,
            controlsWidth: controlsWidth
        )
        let lyrics = Metrics.lyrics(in: bounds, beside: player.controls, top: top, lineInset: inset)
        return [.artwork: player.artwork, .title: player.title, .buttons: buttons, .lyrics: lyrics, .controls: player.controls]
    }

    // MARK: Landscape, lyrics only

    private static let playerPieces: [Piece] = [.artwork, .title, .controls]

    /// Adds the swipe area: the art, title, and controls with a margin around them.
    private func withPlayerArea(_ frames: [Piece: CGRect]) -> [Piece: CGRect] {
        var frames = frames
        let player = Self.playerPieces.compactMap { frames[$0] }.reduce(CGRect.null) { $0.union($1) }
        if !player.isNull {
            frames[.playerArea] = player.insetBy(dx: -16, dy: -16)
        }
        return frames
    }

    /// Slides the art, title, and controls past the left edge, as one block so they keep their
    /// places, and spreads the lyrics across the screen under the buttons. iPad caps their
    /// width so the lines stay readable.
    private func hidingPlayer(_ frames: [Piece: CGRect], in bounds: CGRect) -> [Piece: CGRect] {
        var frames = frames
        let player = ([.playerArea] + Self.playerPieces).compactMap { frames[$0] }.reduce(CGRect.null) { $0.union($1) }
        if !player.isNull {
            // Past the safe area on the left too, which these bounds don't include.
            let shift = player.maxX - bounds.minX + 80
            for piece in [.playerArea] + Self.playerPieces {
                frames[piece] = frames[piece]?.offsetBy(dx: -shift, dy: 0)
            }
        }
        if let lyrics = frames[.lyrics] {
            let width = min(max(0, bounds.width - 48), isLarge ? 880 : .infinity)
            frames[.lyrics] = CGRect(
                x: bounds.midX - width / 2,
                y: lyrics.minY,
                width: width,
                height: max(0, bounds.maxY - lyrics.minY)
            )
        }
        return frames
    }

    // MARK: iPad

    private func padPortrait(in bounds: CGRect, _ pieces: Pieces) -> [Piece: CGRect] {
        let inset = lyricsInset
        let headerY = PortraitHeaderMetrics.top(in: bounds, handleBottom: handleBottom)
        // The small art's side, and the header's height unless large text makes the title taller.
        let smallSide: CGFloat = 76
        let buttonsSize = size(of: pieces[.buttons])
        let buttonsX = bounds.maxX - 28 - buttonsSize.width

        if artworkEnlarged {
            // Large art centered under the buttons, then lyrics, title, and controls in one column.
            // The buttons stay where the header has them at its usual height.
            let buttons = CGRect(
                x: buttonsX,
                y: headerY + (smallSide - buttonsSize.height) / 2,
                width: buttonsSize.width,
                height: buttonsSize.height
            )
            let side = PadPortraitMetrics.enlargedArtworkSide(in: bounds)
            let column = min(bounds.width - 96, 640)
            let columnX = bounds.midX - column / 2
            let artwork = CGRect(x: bounds.midX - side / 2, y: headerY + smallSide + 4, width: side, height: side)
            let controlsHeight = height(of: pieces[.controls], width: column)
            let controls = CGRect(x: columnX, y: bounds.maxY - 8 - controlsHeight, width: column, height: controlsHeight)
            let titleHeight = height(of: pieces[.title], width: column)
            let title = CGRect(x: columnX, y: controls.minY - 12 - titleHeight, width: column, height: titleHeight)
            // A gap under the art, so the faded top line doesn't look tucked beneath it.
            let lyricsTop = artwork.maxY + 16
            let lyrics = CGRect(
                x: columnX - inset,
                y: lyricsTop,
                width: column + inset * 2,
                height: max(0, title.minY - lyricsTop)
            )
            return [.artwork: artwork, .title: title, .buttons: buttons, .lyrics: lyrics, .controls: controls]
        }

        // Header of small art, title, and buttons; lyrics in a readable width; controls at the bottom.
        // Large text can make the title taller than the art, so the header grows to fit it,
        // with everything centered on it.
        let titleX = bounds.minX + 28 + smallSide + 18
        let titleWidth = max(0, buttonsX - 8 - titleX)
        let titleHeight = height(of: pieces[.title], width: titleWidth)
        let headerHeight = max(smallSide, titleHeight)
        let artwork = CGRect(x: bounds.minX + 28, y: headerY + (headerHeight - smallSide) / 2, width: smallSide, height: smallSide)
        let buttons = CGRect(
            x: buttonsX,
            y: headerY + (headerHeight - buttonsSize.height) / 2,
            width: buttonsSize.width,
            height: buttonsSize.height
        )
        let title = CGRect(x: titleX, y: headerY + (headerHeight - titleHeight) / 2, width: titleWidth, height: titleHeight)
        let controlsWidth = min(600, bounds.width - 48)
        let controlsHeight = height(of: pieces[.controls], width: controlsWidth)
        let controls = CGRect(
            x: bounds.midX - controlsWidth / 2,
            y: bounds.maxY - 8 - controlsHeight,
            width: controlsWidth,
            height: controlsHeight
        )
        let lyricsWidth = min(760, bounds.width)
        let lyricsTop = headerY + headerHeight
        let lyrics = CGRect(
            x: bounds.midX - lyricsWidth / 2,
            y: lyricsTop,
            width: lyricsWidth,
            height: max(0, controls.minY - lyricsTop)
        )
        return [.artwork: artwork, .title: title, .buttons: buttons, .lyrics: lyrics, .controls: controls]
    }

    private func padLandscape(in bounds: CGRect, _ pieces: Pieces) -> [Piece: CGRect] {
        typealias Metrics = PadLandscapeMetrics
        let inset = lyricsInset
        let margin = Metrics.margin
        // The buttons keep the top right corner, clear of the status bar, in both modes.
        let buttonsSize = size(of: pieces[.buttons])
        let buttons = CGRect(
            x: bounds.maxX - margin - buttonsSize.width,
            y: bounds.minY + margin,
            width: buttonsSize.width,
            height: buttonsSize.height
        )
        // Below the buttons, even before the first layout pass has sized them.
        let top = Metrics.lyricsTop(in: bounds, buttonsHeight: rowHeight(of: pieces[.buttons]))
        let controlsWidth = minimumWidth(of: pieces[.controls])

        if artworkEnlarged {
            // Large art beside a column of lyrics, title, and controls, the controls ending
            // level with the art. The lyrics get all the height above the title.
            let side = Metrics.enlargedArtworkSide(in: bounds, top: top, controlsWidth: controlsWidth)
            let column = Metrics.enlargedColumnWidth(in: bounds, artworkSide: side)
            let artwork = CGRect(
                x: bounds.midX - (side + 48 + column) / 2,
                y: top + (bounds.maxY - top - side) / 2,
                width: side,
                height: side
            )
            let columnX = artwork.maxX + 48
            let controlsHeight = height(of: pieces[.controls], width: column)
            let controls = CGRect(x: columnX, y: artwork.maxY - controlsHeight, width: column, height: controlsHeight)
            let titleHeight = height(of: pieces[.title], width: column)
            let title = CGRect(x: columnX, y: controls.minY - 16 - titleHeight, width: column, height: titleHeight)
            let lyrics = CGRect(
                x: columnX - inset,
                y: top,
                width: column + inset * 2,
                height: max(0, title.minY - 16 - top)
            )
            return [.artwork: artwork, .title: title, .buttons: buttons, .lyrics: lyrics, .controls: controls]
        }

        // Art, title, and controls centered in a left column as one block; lyrics fill the right.
        // The block is at least as wide as the controls, so they end before the lyrics start.
        let (columnWidth, blockWidth) = Metrics.column(in: bounds, controlsWidth: controlsWidth)
        let player = Metrics.playerBlock(
            in: bounds,
            columnWidth: columnWidth,
            blockWidth: blockWidth,
            titleHeight: height(of: pieces[.title], width: blockWidth),
            controlsHeight: height(of: pieces[.controls], width: blockWidth)
        )
        let lyricsX = player.lyricsX
        // Capped so the lines stay readable in wide Mac windows; full-screen iPads stay under it.
        let lyrics = CGRect(x: lyricsX, y: top, width: min(880, bounds.maxX - margin - lyricsX), height: bounds.maxY - top)
        return [.artwork: player.artwork, .title: player.title, .buttons: buttons, .lyrics: lyrics, .controls: player.controls]
    }

    // MARK: iPhone Duo

    /// Stood on a table: the lyrics on the half facing the person, the rest on the flat half.
    private func tabletop(in bounds: CGRect, creaseY: CGFloat, _ pieces: Pieces) -> [Piece: CGRect] {
        typealias Metrics = TabletopMetrics
        let inset = lyricsInset
        let upper = Metrics.upperHalf(in: bounds, creaseY: creaseY)
        let lower = Metrics.lowerHalf(in: bounds, creaseY: creaseY)
        let top = Metrics.lyricsTop(in: bounds, handleBottom: handleBottom)
        let buttonsSize = size(of: pieces[.buttons])

        if artworkEnlarged {
            // The art moves up beside the lyrics; the buttons, title, and controls keep the
            // flat half, centered.
            let artwork = Metrics.enlargedArtwork(in: upper, top: top)
            let column = Metrics.enlargedDeckColumn(in: lower)
            let deck = Metrics.deck(
                in: lower,
                artworkSide: 0,
                columnX: column.columnX,
                columnWidth: column.columnWidth,
                buttonsSize: buttonsSize,
                titleHeight: height(of: pieces[.title], width: column.columnWidth),
                controlsHeight: height(of: pieces[.controls], width: column.columnWidth)
            )
            let lyricsX = artwork.maxX + Metrics.gap - inset
            let lyrics = CGRect(
                x: lyricsX,
                y: top,
                width: max(0, upper.maxX - Metrics.margin + inset - lyricsX),
                height: max(0, upper.maxY - top)
            )
            return [.artwork: artwork, .title: deck.title, .buttons: deck.buttons, .lyrics: lyrics, .controls: deck.controls]
        }

        let columns = Metrics.deckColumns(in: lower, controlsWidth: minimumWidth(of: pieces[.controls]))
        let deck = Metrics.deck(
            in: lower,
            artworkSide: columns.artworkSide,
            columnX: columns.columnX,
            columnWidth: columns.columnWidth,
            buttonsSize: buttonsSize,
            titleHeight: height(of: pieces[.title], width: columns.columnWidth),
            controlsHeight: height(of: pieces[.controls], width: columns.columnWidth)
        )
        // Across the half in a readable width, as in portrait.
        let lyricsWidth = min(760, bounds.width)
        let lyrics = CGRect(x: bounds.midX - lyricsWidth / 2, y: top, width: lyricsWidth, height: max(0, upper.maxY - top))
        return [.artwork: deck.artwork, .title: deck.title, .buttons: deck.buttons, .lyrics: lyrics, .controls: deck.controls]
    }

    /// Held like a book or lying flat: the player on the left page, the lyrics on the right.
    private func book(in bounds: CGRect, creaseX: CGFloat, _ pieces: Pieces) -> [Piece: CGRect] {
        typealias Metrics = BookMetrics
        let inset = lyricsInset
        let left = Metrics.leftPage(in: bounds, creaseX: creaseX)
        let right = Metrics.rightPage(in: bounds, creaseX: creaseX)
        // The buttons keep the top right corner, as on iPad, with the lyrics a gap below them.
        let buttonsSize = size(of: pieces[.buttons])
        let buttons = CGRect(
            x: right.maxX - buttonsSize.width,
            y: bounds.minY + Metrics.margin,
            width: buttonsSize.width,
            height: buttonsSize.height
        )
        let top = PadLandscapeMetrics.lyricsTop(in: bounds, buttonsHeight: rowHeight(of: pieces[.buttons]))

        if artworkEnlarged {
            // The art fills the left page; the lyrics, title, and controls share the right,
            // the controls on the bottom margin.
            let artwork = Metrics.enlargedArtwork(in: left)
            let column = Metrics.enlargedColumn(in: right)
            let controlsHeight = height(of: pieces[.controls], width: column.width)
            let controls = CGRect(
                x: column.x,
                y: bounds.maxY - Metrics.margin - controlsHeight,
                width: column.width,
                height: controlsHeight
            )
            let titleHeight = height(of: pieces[.title], width: column.width)
            let title = CGRect(x: column.x, y: controls.minY - 16 - titleHeight, width: column.width, height: titleHeight)
            let lyrics = CGRect(
                x: column.x - inset,
                y: top,
                width: column.width + inset * 2,
                height: max(0, title.minY - 16 - top)
            )
            return [.artwork: artwork, .title: title, .buttons: buttons, .lyrics: lyrics, .controls: controls]
        }

        let controlsWidth = minimumWidth(of: pieces[.controls])
        func block(width: CGFloat) -> (artwork: CGRect, title: CGRect, controls: CGRect) {
            Metrics.playerBlock(
                in: left,
                blockWidth: width,
                titleHeight: height(of: pieces[.title], width: width),
                controlsHeight: height(of: pieces[.controls], width: width)
            )
        }
        var player = block(width: Metrics.blockWidth(in: left, controlsWidth: controlsWidth))
        // Where the page isn't tall enough for a cover that wide, the rest is as narrow as the cover.
        if player.artwork.width < player.controls.width {
            player = block(width: max(player.artwork.width, controlsWidth))
        }
        // The page's width, and the list pads its lines back inside it.
        let lyrics = CGRect(x: right.minX - inset, y: top, width: right.width + inset * 2, height: max(0, bounds.maxY - top))
        return [.artwork: player.artwork, .title: player.title, .buttons: buttons, .lyrics: lyrics, .controls: player.controls]
    }

    private func size(of subview: LayoutSubview?) -> CGSize {
        subview?.sizeThatFits(.unspecified) ?? .zero
    }

    /// The height of the buttons' row; nil when it isn't there (the buttons are in the side
    /// toolbar), so the landscape layouts keep no room for it.
    private func rowHeight(of subview: LayoutSubview?) -> CGFloat? {
        subview.map { size(of: $0).height }
    }

    /// The narrowest `subview` can be; zero for a piece that isn't there. The controls'
    /// capsule keeps its buttons' size however little room it's offered, so a column
    /// narrower than this would have it spill out the side, over whatever is next to it.
    private func minimumWidth(of subview: LayoutSubview?) -> CGFloat {
        subview?.sizeThatFits(ProposedViewSize(width: 0, height: nil)).width ?? 0
    }

    /// Height of `subview` at `width`; zero for a piece that isn't there.
    private func height(of subview: LayoutSubview?, width: CGFloat) -> CGFloat {
        subview?.sizeThatFits(ProposedViewSize(width: width, height: nil)).height ?? 0
    }

    /// Height of `subview` at `width`, with as many lines given up as it takes to fit `room`.
    private func height(of subview: LayoutSubview?, width: CGFloat, room: CGFloat) -> CGFloat {
        let height = height(of: subview, width: width)
        guard height > room else { return height }
        return subview?.sizeThatFits(ProposedViewSize(width: width, height: room)).height ?? 0
    }
}

/// `PlayService`'s message ("Added to queue", or what went wrong) over Now Playing's lyrics or
/// queue. The browse sections show theirs along their top, but the iPhone's player covers
/// those, and iPad and Mac don't show them beside Now Playing, so the messages that come while
/// Now Playing is up show here: from the queue's rows, and from Up Next handing a song to
/// Spotify near the end of the one playing, when Spotify won't take it.
struct PlayServiceToast: View {
    @ObservedObject var playService: PlayService = .shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var message: String? {
        playService.errorMessage ?? playService.confirmation
    }

    var body: some View {
        ZStack {
            if let message {
                let isError = playService.errorMessage != nil
                if !isError, let line = playService.confirmedLine {
                    KeptNote(line: line, onUndo: playService.undoConfirmed)
                        .id(line.id)
                        // Up out of the lyrics.
                        .transition(reduceMotion ? .opacity : .asymmetric(
                            insertion: .scale(scale: 0.86, anchor: .bottomLeading).combined(with: .offset(y: 18)).combined(with: .opacity)
                                .animation(.spring(duration: 0.42, bounce: 0.28)),
                            removal: .offset(y: 8).combined(with: .opacity).animation(.easeIn(duration: 0.16))
                        ))
                } else {
                    Toast(text: message, isError: isError, isLarge: true, onUndo: isError ? nil : playService.undoConfirmed)
                        .transition(.opacity)
                }
            }
        }
        .animation(.easeInOut(duration: 0.2), value: message)
        .animation(.easeInOut(duration: 0.2), value: playService.confirmedLine)
    }
}

/// The note along the top of the lyrics' place, that translating failed.
enum NowPlayingNotices {
    /// The space above it. On an open iPhone Duo there's room over the lyrics, which start lower: there
    /// it doesn't cover the line just sung.
    static func top(hasRoomAbove: Bool) -> CGFloat { hasRoomAbove ? -34 : 8 }

    /// The translation note goes with the lyrics, not over the queue.
    static func showsTranslationFailure(translating: Bool, failed: Bool, showsQueue: Bool) -> Bool {
        translating && failed && !showsQueue
    }
}
