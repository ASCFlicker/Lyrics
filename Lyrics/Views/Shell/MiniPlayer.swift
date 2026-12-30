import SwiftUI

/// The playing song along the bottom of the browse sections: art, title, the line being sung,
/// play/pause and the song after. Where it's wide, the line sits in the middle, with a button for
/// the song before too. Tapping it opens Now Playing and the lyrics.
struct MiniPlayer: View {
    static let cornerRadius: CGFloat = 18

    @ObservedObject var coordinator: PlaybackCoordinator
    @ObservedObject var auth: SpotifyAuthService
    @ObservedObject private var devices = DeviceStore.shared
    @Environment(AppNavigation.self) private var navigation: AppNavigation?
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.ink) private var ink
    @Environment(\.compactBrowseHeight) private var compactHeight
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(CoverFlight.self) private var flight: CoverFlight?
    @Environment(NowPlayingArtwork.self) private var artwork: NowPlayingArtwork?
    @State private var room = Room(width: 360)

    /// How wide it is as the copy that goes along on the iPhone's player: only what's in it, without
    /// the glass or the room around it.
    private var flyingWidth: CGFloat?

    init(coordinator: PlaybackCoordinator, auth: SpotifyAuthService, flyingWidth: CGFloat? = nil) {
        self.coordinator = coordinator
        self.auth = auth
        self.flyingWidth = flyingWidth
        if let flyingWidth { _room = State(initialValue: Room(width: flyingWidth + Self.margin * 2)) }
    }

    private static let margin: CGFloat = 12

    /// What fits beside the song's title.
    struct Room: Equatable {
        /// The button for where it plays. On most phones the title and the line need its room; Now
        /// Playing always has one.
        let forDevices: Bool
        /// The name of the device that's playing, which would leave the title little in any small
        /// window.
        let forDeviceName: Bool
        /// The button for the song after.
        let forNext: Bool
        let isTight: Bool
        /// The line being sung, and the button for the song before.
        let forLine: Bool

        init(width: CGFloat) {
            forDevices = width >= 430
            forDeviceName = width >= 500
            forNext = width >= 340
            isTight = width < 390
            forLine = width >= 700
        }
    }

    /// There's a line to follow, under the title where it has no room of its own.
    private var hasLine: Bool {
        coordinator.lines.first?.isSynced == true && (!type.isAccessibilitySize || compactHeight)
    }

    private var isUnderTitle: Bool { hasLine && !room.forLine }

    /// The line being sung, as Now Playing highlights it, or between two, the one to come. Empty
    /// without synced lyrics.
    private var line: (text: String, isSung: Bool, isKept: Bool) {
        let lines = coordinator.lines
        guard hasLine, !lines.isEmpty else { return ("", false, false) }
        let index = min(max(coordinator.current.lowerBound, 0), lines.count - 1)
        let isKept = coordinator.track.map { KeptLines.shared.isKept(lines[index].text, of: $0) } ?? false
        return (lines[index].text.typeset, !coordinator.current.isEmpty, isKept)
    }

    /// After the title over a line: the artists, and what it plays on if that's a speaker, or another phone or
    /// computer. All that there's whole room for, and the speaker rather than the artists. Views of their own, as
    /// one text in both styles sometimes drew them twice.
    private func details(_ track: Track) -> some View {
        ViewThatFits(in: .horizontal) {
            let artists = Text("· \(track.artistNames)")
            if let device = devices.remoteActiveDevice {
                let symbol = Image(systemName: device.kind.symbolName).font(.caption2.weight(.semibold))
                let name = Text(device.name).fontWeight(.semibold)
                HStack(alignment: .firstTextBaseline, spacing: 4) { artists; symbol.padding(.leading, 3); name }
                HStack(alignment: .firstTextBaseline, spacing: 4) { Text("·"); symbol; name }
                HStack(alignment: .firstTextBaseline, spacing: 4) { artists; symbol }
                symbol
            } else {
                artists
            }
            Color.clear.frame(width: 0, height: 0)
        }
        .lineLimit(1)
        .font(.footnote.weight(.medium))
        // Said with the button.
        .accessibilityHidden(true)
    }

    /// What the 44 pt cover uses for `track`: the matching Now Playing image (or its cached
    /// full-size copy while colors are being measured), otherwise the fitting URL from
    /// `rowThumbnails` when it's a distinct URL, or `shared` to coalesce when it's the same URL.
    enum CoverSource {
        case image(PlatformImage)
        case url(URL?, cache: ArtworkCache)
    }

    static func coverSource(
        for track: Track,
        artwork: NowPlayingArtwork?,
        sharedCache: ArtworkCache? = nil,
        rowCache: ArtworkCache? = nil
    ) -> CoverSource {
        if let artwork, artwork.isOf(track), let image = artwork.image {
            return .image(image)
        }
        let shared = sharedCache ?? .shared
        let fullURL = track.artworkURL
        if let fullURL, let cached = shared.cachedImage(for: fullURL) {
            return .image(cached)
        }
        let thumbURL = track.artworkURL(fitting: PlayerStyle.rowArtworkSide)
        let cache = (thumbURL != nil && thumbURL != fullURL) ? (rowCache ?? .rowThumbnails) : shared
        return .url(thumbURL, cache: cache)
    }

    @ViewBuilder
    private func cover(_ track: Track) -> some View {
        switch Self.coverSource(for: track, artwork: artwork) {
        case .image(let image):
            // Drawn directly rather than ArtworkView(image:) to avoid its default drop shadow.
            Color.clear
                .overlay {
                    Image(platformImage: image)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFill()
                }
                .clipShape(.rect(cornerRadius: PlayerStyle.thumbnailRadius))
                .accessibilityHidden(true)
        case .url(let url, let cache):
            ArtworkView(url: url, cornerRadius: PlayerStyle.thumbnailRadius, cache: cache, tries: .max) {
                ArtworkPlaceholder(symbol: "music.note")
            }
        }
    }

    var body: some View {
        if let track = coordinator.track {
            if flyingWidth != nil {
                content(track)
            } else {
                content(track)
                    .background {
                        MiniPlayerGround(wash: artwork?.wash)
                            .opacity(flight?.isAway == true && flight?.origin != nil && !reduceMotion ? 0 : 1)
                    }
                    .animation(.easeOut(duration: flight?.isAway == true ? 0.04 : 0.12), value: flight?.isAway)
                    // Its edges are around the buttons.
                    .contentShape(.rect(cornerRadius: Self.cornerRadius))
                    .onTapGesture { navigation?.showNowPlaying() }
                    .playerOrigin()
                    .refreshesDevices()
                    .padding(.horizontal, Self.margin)
                    .padding(.bottom, 8)
                    .onGeometryChange(for: Room.self) { Room(width: $0.size.width) } action: { room = $0 }
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
    }

    private func content(_ track: Track) -> some View {
            // The line has the room that the buttons beside it don't show they have.
            HStack(spacing: isUnderTitle ? 0 : 4) {
                Button {
                    navigation?.showNowPlaying()
                } label: {
                    HStack(spacing: 12) {
                        cover(track)
                            .frame(width: 44, height: 44)
                            .coverFlightEnd(.miniPlayer, cornerRadius: PlayerStyle.thumbnailRadius)
                        VStack(alignment: .leading, spacing: 1) {
                            // The words come first, and what they're from over them, small.
                            let title = Text(track.name).font(isUnderTitle ? .footnote.weight(.semibold) : .subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                                .lineLimit(type.isAccessibilitySize && !compactHeight ? 2 : 1)
                                .titleFlightEnd(.miniPlayer)
                            if isUnderTitle {
                                HStack(alignment: .firstTextBaseline, spacing: 4) {
                                    title.layoutPriority(1)
                                    // The title grows into its place.
                                    details(track).ridesOnPlayer(until: 0.06)
                                }
                                SungLine(line: line.text, isSung: line.isSung, isKept: line.isKept, song: track.id, size: 16, style: .callout)
                                    .ridesOnPlayer()
                            } else {
                                title
                                Text(track.artistNames)
                                    .font(.footnote)
                                    .lineLimit(1)
                                    .artistFlightEnd(.miniPlayer)
                            }
                        }
                        .staysBesideCover()
                        // The brighter shade, as the glass is lighter than the page: the usual one is
                        // only 3.5:1 over a white cover.
                        .foregroundStyle(PlayerStyle.secondaryText(.increased))
                        .contentTransition(.opacity)
                        .animation(.easeInOut(duration: 0.25), value: track.id)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(SongTitleButtonStyle(
                    cornerRadius: 12,
                    outset: EdgeInsets(top: 3, leading: 4, bottom: 3, trailing: 4)
                ))
                // On the button itself: an element of its own would lose the button's press on
                // the Mac.
                .accessibilityLabel("Now playing: \(track.name), \(track.artistNames)")
                .accessibilityValue(devices.remoteActiveDevice.map { "On \($0.name)" } ?? "")
                .accessibilityHint("Opens Now Playing")
                // The line being sung gets the rest.
                .frame(maxWidth: room.forLine ? 230 : .infinity)

                if room.forLine {
                    lyrics {
                        SungLine(line: line.text, isSung: line.isSung, isKept: line.isKept, song: track.id, size: 19, style: .headline)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    }
                    .padding(.leading, 8)
                    .padding(.trailing, 14)
                    .ridesOnPlayer()
                }

                if room.forDevices {
                    DeviceButton(hasRoomForName: room.forDeviceName)
                        .padding(.trailing, room.forDeviceName ? 8 : 0)
                        // The lyric crosses its place.
                        .ridesOnPlayer(until: 0.08)
                }

                if auth.canControlPlayback {
                    Group {
                        if room.forLine {
                            MiniPlayerControl(title: "Previous", symbol: "backward.fill") { coordinator.skipToPrevious() }
                        }
                        MiniPlayerControl(
                            title: coordinator.isPlaying ? "Pause" : "Play",
                            symbol: coordinator.isPlaying ? "pause.fill" : "play.fill",
                            isTight: room.isTight || isUnderTitle
                        ) { coordinator.togglePlayPause() }
                        if room.forNext {
                            MiniPlayerControl(title: "Next", symbol: "forward.fill", isTight: room.isTight || isUnderTitle) { coordinator.skipToNext() }
                        }
                    }
                    .ridesOnPlayer()
                }
            }
            .padding(.leading, 8)
            // The pause button brings room of its own.
            .padding(.trailing, auth.canControlPlayback ? 4 : 8)
            .padding(.top, 6)
            .padding(.bottom, 8)
            .overlay(alignment: .bottom) {
                MiniPlayerProgress(clock: coordinator.clock, durationMs: track.durationMs)
                    // Under the text, clear of the round corners.
                    .padding(.leading, 64)
                    .padding(.trailing, Self.cornerRadius)
                    .padding(.bottom, 3)
                    .ridesOnPlayer(until: 0.1)
            }
            // Any larger, and it would cover half the page on an iPhone on its side.
            .dynamicTypeSize(...(compactHeight ? .xxxLarge : .accessibility5))
    }

    private func lyrics(@ViewBuilder label: () -> some View) -> some View {
        Button {
            navigation?.showNowPlaying()
        } label: {
            label().contentShape(.rect)
        }
        .buttonStyle(.pressable)
        .accessibilityLabel("Lyrics")
        .help("Lyrics")
    }
}

/// The bar is of the song's color wherever it is, and its player comes out of it in the same.
private struct MiniPlayerGround: View {
    let wash: CoverWash?
    private static let shape = RoundedRectangle(cornerRadius: MiniPlayer.cornerRadius, style: .continuous)

    var body: some View {
        ZStack {
            let wash = wash ?? CoverWash(CoverInk.paper.card)
            WashView(wash: wash)
                .id(wash)
                .transition(.opacity)
        }
        .clipShape(Self.shape)
        // An edge that catches the light, on a page of the same color too.
        .overlay {
            Self.shape.strokeBorder(
                LinearGradient(colors: [.white.opacity(0.26), .white.opacity(0.08)], startPoint: .top, endPoint: .bottom),
                lineWidth: 0.75
            )
        }
        .shadow(color: .black.opacity(0.35), radius: 14, y: 5)
        .animation(.easeInOut(duration: 0.5), value: wash)
    }
}

/// The line being sung.
private struct SungLine: View {
    let line: String
    /// Or about to be.
    let isSung: Bool
    /// In the color of its song, as wherever it's written.
    let isKept: Bool
    let song: Track.ID
    let size: CGFloat
    let style: Font.TextStyle
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(CoverFlight.self) private var flight: CoverFlight?
    @Environment(NowPlayingArtwork.self) private var artwork: NowPlayingArtwork?
    /// What was being sung as the player set off. That's the line on its way here, however far the song
    /// goes on meanwhile.
    @State private var held: (line: String, isSung: Bool, isKept: Bool)?
    @ScaledMetric private var scaledSize: CGFloat
    /// How wide it can be.
    @State private var room: CGFloat = 0

    init(line: String, isSung: Bool, isKept: Bool, song: Track.ID, size: CGFloat, style: Font.TextStyle) {
        (self.line, self.isSung, self.isKept, self.song, self.size, self.style) = (line, isSung, isKept, song, size, style)
        _scaledSize = ScaledMetric(wrappedValue: size, relativeTo: style)
    }

    var body: some View {
        let line = held?.line ?? line, isSung = held?.isSung ?? isSung, isKept = held?.isKept ?? isKept
        let color = isKept ? (artwork?.ink ?? .paper).color : .white
        let share = share(of: line)
        Group {
            // It leaves upward before the next one comes in from below, never one over another.
            ZStack(alignment: .leading) {
                Text(line.isEmpty ? "Lyrics" : line)
                    .font(line.isEmpty ? .system(size: scaledSize, weight: .semibold) : PlayerStyle.sung(size: scaledSize * share))
                    .foregroundStyle(color.opacity(isSung ? 1 : 0.6))
                    .lineLimit(1)
                    .id(line)
                    .transition(reduceMotion ? .opacity : .asymmetric(
                        insertion: .offset(y: 9).combined(with: .opacity).animation(.smooth(duration: 0.26).delay(0.09)),
                        removal: .offset(y: -9).combined(with: .opacity).animation(.easeIn(duration: 0.1))
                    ))
            }
            .lineFlightEnd(.miniPlayer, isSung ? .init(text: line, size: size * share, style: style, weight: .semibold, color: color) : nil)
            // Not as wide as the one coming in, which would cut the one going.
            .frame(maxWidth: .infinity, alignment: .leading)
            .clipped()
            .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { room = $0 }
        }
        .animation(.smooth(duration: 0.28), value: line)
        .animation(.easeOut(duration: 0.2), value: isSung)
        // The title beside it is the next one's already.
        .onChange(of: song) { held = nil }
        .onChange(of: flight?.isMoving == true, initial: true) { _, isMoving in
            if isMoving {
                if held == nil { held = (self.line, self.isSung, self.isKept) }
            } else if held != nil {
                Task {
                    // Until the one that came is gone.
                    try? await Task.sleep(for: .seconds(0.2))
                    if flight?.isMoving != true { held = nil }
                }
            }
        }
    }

    /// A little smaller, if it's all there then.
    private func share(of line: String) -> CGFloat {
        guard room > 0, !line.isEmpty else { return 1 }
        // Each measured, as the smaller the type is, the wider it's drawn for its size.
        return [1, 0.96, 0.92, 0.88, 0.84].first {
            let font = PlayerStyle.sungPlatformFont(size: scaledSize * $0)
            return (line as NSString).size(withAttributes: [.font: font]).width + 1 <= room
        } ?? 0.8
    }
}

/// How far along the song is, as a thin line. Watches the clock alone, so the rest of the mini
/// player doesn't redraw as it ticks.
struct MiniPlayerProgress: View {
    @ObservedObject var clock: PlaybackClock
    let durationMs: Int

    var body: some View {
        let fraction = durationMs > 0 ? min(max(Double(clock.progressMs) / Double(durationMs), 0), 1) : 0
        Capsule()
            .fill(.white.opacity(0.28))
            .overlay(alignment: .leading) {
                GeometryReader { geo in
                    Capsule()
                        .fill(.white.opacity(0.8))
                        .frame(width: geo.size.width * fraction)
                        .modifier(ProgressAnimation(fraction: fraction, width: geo.size.width))
                }
            }
            .frame(height: 2)
            .accessibilityHidden(true)
    }
}

/// A playback button, which bounces and taps back when pressed.
private struct MiniPlayerControl: View {
    let title: String
    let symbol: String
    /// Beside a lyric that needs the room.
    var isTight = false
    let action: () -> Void
    @State private var presses = 0

    var body: some View {
        Button {
            presses += 1
            action()
        } label: {
            Image(systemName: symbol)
                .font(.title3.weight(.semibold))
                .contentTransition(.symbolEffect(.replace))
                .symbolEffect(.bounce, value: presses)
                // The two don't grow into each other.
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .frame(width: isTight ? 40 : 44, height: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.pressable)
        .sensoryFeedback(.impact(weight: .light), trigger: presses)
        .accessibilityLabel(title)
        .help(title)
    }
}
