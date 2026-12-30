import SwiftUI

/// Progress bar and transport controls for the current track, with playback errors. Sessions
/// signed in before playback control existed get a button to grant it instead.
struct PlaybackPanel<Tools: View>: View {
    @ObservedObject var coordinator: PlaybackCoordinator
    @ObservedObject var auth: SpotifyAuthService
    /// The queue is showing in place of the lyrics.
    @Binding var showsQueue: Bool
    /// Opens the device picker, from the name of the device playing; nil where that's shown elsewhere.
    var onShowDevices: (() -> Void)?
    /// The progress bar was reached for while it's out of sight (`isResting`).
    var onReach: () -> Void = {}
    /// The lyrics' own buttons, where there's no other place for them.
    @ViewBuilder var tools: Tools
    @ObservedObject private var player = SpotifyPlayerService.shared
    @ObservedObject private var devices = DeviceStore.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var liked = LikedTracks.shared

    var body: some View {
        if let track = coordinator.track {
            VStack(spacing: 14) {
                PlaybackProgressView(
                    clock: coordinator.clock,
                    trackID: track.id,
                    durationMs: track.durationMs,
                    isPlaying: coordinator.isPlaying,
                    onSeek: auth.canControlPlayback ? { coordinator.seek(to: $0) } : nil,
                    onScrub: { coordinator.scrub(to: $0) },
                    onReach: onReach,
                    marks: KeptLines.shared.starts(in: track),
                    showsPaused: onShowDevices == nil
                )
                // Between the times, but not a part of the position, which VoiceOver reads as one.
                .overlay(alignment: .bottom) {
                    if let onShowDevices, auth.canControlPlayback {
                        PlayingDeviceButton(device: devices.remoteActiveDevice, action: onShowDevices)
                            .modifier(RestsWithControls())
                    }
                }
                controls
                    .modifier(RestsWithControls())
            }
            // A tick for each line that goes by under the finger.
            .sensoryFeedback(.selection, trigger: coordinator.current.lowerBound) { _, _ in coordinator.isScrubbing }
        }
    }

    private var controls: some View {
        let error = coordinator.playbackError ?? liked.errorMessage
        return VStack(spacing: 10) {
            if let error {
                Text(error)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .glassEffect(.regular.tint(.red.opacity(0.35)), in: .capsule)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .bottom)))
            }

            if auth.canControlPlayback {
                PlaybackControls(
                    isPlaying: coordinator.isPlaying,
                    shuffle: player.options?.shuffle,
                    repeatMode: player.options?.repeatMode,
                    onShuffle: { player.setShuffle(!(player.options?.shuffle ?? false)) },
                    onPrevious: { coordinator.skipToPrevious() },
                    onPlayPause: { coordinator.togglePlayPause() },
                    onNext: { coordinator.skipToNext() },
                    onRepeat: { player.cycleRepeat() }
                )
                HStack(spacing: 0) {
                    VolumeSlider(player: player)
                        .padding(.trailing, 8)
                    tools
                    queueButton
                }
            } else {
                // Sessions from before playback control lack the scope; signing in again adds it,
                // along with the browsing ones.
                SignInAgainPrompt(auth: auth)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: error)
    }

    private var queueButton: some View {
        Button {
            withAnimation(.queueSlide) { showsQueue.toggle() }
        } label: {
            PlayerIcon(symbol: "list.bullet", isOn: showsQueue)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white.opacity(showsQueue ? 1 : 0.75))
        .disabled(player.options == nil)
        .accessibilityLabel("Queue")
        .accessibilityValue(showsQueue ? "Showing" : "Hidden")
        #if os(macOS)
        .help("Queue")
        #endif
        // Its symbol ends where the rows above do, not the room around it.
        .padding(.trailing, -PlayerIcon.margin)
    }
}

/// The device that's playing, between the song's times: tap it to play somewhere else.
private struct PlayingDeviceButton: View {
    /// `nil` when it's this one, or none.
    let device: ConnectDevice?
    let action: () -> Void
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.ink) private var ink
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: device?.kind.symbolName ?? "hifispeaker.2")
                // The largest times leave no room for a name.
                if !type.isAccessibilitySize {
                    Text(device?.name ?? "Devices").lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8, weight: .bold))
                        .opacity(0.8)
                }
            }
            .font(.caption.weight(.semibold))
            .dynamicTypeSize(...DynamicTypeSize.accessibility2)
            .foregroundStyle(device == nil ? PlayerStyle.secondaryText(contrast) : ink)
            .padding(.horizontal, 10)
            .frame(minHeight: 24)
            .background(.white.opacity(0.1), in: .capsule)
            .frame(minHeight: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.pressable)
        .accessibilityLabel("Devices")
        .accessibilityValue(device.map { "Playing on \($0.name)" } ?? "")
        .accessibilityHint("Chooses where Spotify plays")
        #if os(macOS)
        .help(device.map { "Playing on \($0.name)" } ?? "Devices")
        #endif
        .animation(.easeInOut(duration: 0.2), value: device?.id)
        // Clear of the times.
        .padding(.horizontal, 44)
        // Level with them, with room to tap above and below.
        .padding(.bottom, type.isAccessibilitySize ? 0 : -14)
        .refreshesDevices()
    }
}

/// What can be done with the playing song, beside its title: like it, and the rest in a menu.
struct SongActions: View {
    let track: Track

    // Where the heart's answers come in.
    @ObservedObject private var store = LibraryStore.shared
    private var liked = LikedTracks.shared

    init(track: Track) { self.track = track }

    var body: some View {
        HStack(spacing: 0) {
            likeButton
            menu
        }
        // The circles end where the rows below do, not the room around them.
        .padding(.trailing, -5)
        // Any larger, and they'd leave the title beside them a letter or two.
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        // Asks again if the answer goes missing mid-song, which would otherwise grey out the heart.
        .task(id: LikeCheck(uri: track.playURI, isNeeded: liked.needsCheck(track.playURI))) {
            await liked.checkUntilKnown(track.playURI)
        }
    }

    private struct LikeCheck: Equatable {
        let uri: String
        let isNeeded: Bool
    }

    private var menu: some View {
        Menu {
            AddToPlaylistMenuItem(uri: track.playURI)
            Divider()
            SongLinks(track: track)
            if let url = track.webURL {
                Divider()
                ShareLink(item: url)
            }
        } label: {
            SongActionIcon(symbol: "ellipsis")
        }
        .menuStyle(.button)
        .buttonStyle(.pressable)
        .menuIndicator(.hidden)
        .foregroundStyle(.white)
        .accessibilityLabel("More")
        #if os(macOS)
        .fixedSize()
        .help("More")
        #endif
    }

    @ViewBuilder
    private var likeButton: some View {
        let uri = track.playURI
        let isSaved = liked.isSaved(uri)
        Button {
            Task { await liked.toggle(uri) }
        } label: {
            SongActionIcon(symbol: Self.likeSymbol(isSaved: isSaved == true))
                .symbolEffect(.bounce, value: isSaved == true)
        }
        .buttonStyle(.pressable)
        .foregroundStyle(.white)
        // Until the answer comes, or for local files, which can't be saved.
        .disabled(isSaved == nil || liked.pending.contains(uri))
        .opacity(isSaved == nil ? 0.35 : 1)
        .accessibilityLabel(isSaved == true ? "Remove from Liked Songs" : "Save to Liked Songs")
        #if os(macOS)
        .help(isSaved == true ? "Remove from Liked Songs" : "Save to Liked Songs")
        #endif
    }

    /// A liked song gets a filled heart, as in lists of songs; otherwise it's an outline.
    static func likeSymbol(isSaved: Bool) -> String { isSaved ? "heart.fill" : "heart" }
}

/// A symbol in a soft circle, for the buttons beside the song's title.
private struct SongActionIcon: View {
    let symbol: String

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 16, weight: .semibold))
            .contentTransition(.symbolEffect(.replace))
            .frame(width: 34, height: 34)
            .background(.white.opacity(0.14), in: .circle)
            .frame(width: 44, height: 44)
            .contentShape(.rect)
    }
}

/// A player button's symbol, with a soft circle behind it while its setting is on.
struct PlayerIcon: View {
    let symbol: String
    var isOn = false

    /// The room to tap at each side of the symbol.
    static let margin: CGFloat = 12

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 17, weight: .semibold))
            .contentTransition(.symbolEffect(.replace))
            .background {
                if isOn {
                    Circle().fill(.white.opacity(0.18))
                        .frame(width: 34, height: 34)
                }
            }
            .frame(width: 44, height: 44)
            .contentShape(.rect)
    }
}

/// Where the Now Playing title and artist name lead: the song's album, and its artists' pages.
/// Songs from local files or podcasts have no ids, so those lines stay plain text.
enum NowPlayingLinks {
    static func albumRoute(for track: Track) -> AppRoute? {
        guard let id = track.album.id, !id.isEmpty else { return nil }
        return .album(id: id)
    }

    /// One entry per artist with a page, in the song's credit order.
    static func artistRoutes(for track: Track) -> [(name: String, route: AppRoute)] {
        track.artists.compactMap { artist in
            guard let id = artist.id, !id.isEmpty else { return nil }
            return (artist.name, .artist(id: id))
        }
    }
}

#if !os(macOS)
/// The volume: a thin bar that thickens under the finger, as the song's position does.
private struct PlayerBar: View {
    let fraction: Double
    let isDragging: Bool

    var body: some View {
        GeometryReader { geo in
            Capsule()
                .fill(.white.opacity(0.22))
                .overlay(alignment: .leading) {
                    // Square at its end, so that it shows how far it is.
                    Rectangle()
                        .fill(.white.opacity(isDragging ? 1 : 0.85))
                        .frame(width: max(0, geo.size.width * fraction))
                }
                .clipShape(.capsule)
                .frame(height: isDragging ? 11 : 6)
                .frame(maxHeight: .infinity)
                .animation(.easeOut(duration: 0.15), value: isDragging)
        }
    }
}
#endif

/// A volume bar that spans the row, shown dimmed for devices that don't let apps set the
/// volume. A drag sends a few requests a second rather than one per frame.
struct VolumeSlider: View {
    @ObservedObject var player: SpotifyPlayerService
    /// The bar's value while dragging, so polls don't pull it back under the finger.
    @State private var dragValue: Double?
    /// Where the volume was when the drag began.
    @State private var dragStart = 0.0
    /// As in `PlaybackProgressView`.
    @GestureState private var isDragging = false
    @State private var throttled = Throttle<Int>(interval: .milliseconds(300)) { SpotifyPlayerService.shared.setVolume($0) }

    private var volume: Int { player.options?.device?.volumePercent ?? 0 }
    private var canSet: Bool { player.options?.canSetVolume == true }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "speaker.fill")
                .font(.caption)
                .accessibilityHidden(true)
            bar
                .accessibilityLabel("Volume")
                .accessibilityValue(canSet ? "\(volume)%" : "Can't be set on this device")
                .accessibilityAdjustableAction { direction in
                    player.setVolume(Self.stepped(volume, up: direction == .increment))
                }
            Image(systemName: "speaker.wave.3.fill")
                .font(.caption)
                .accessibilityHidden(true)
        }
        .foregroundStyle(.white.opacity(0.75))
        .disabled(!canSet)
        .opacity(canSet ? 1 : 0.35)
        #if os(macOS)
        .help(canSet ? "Volume" : "This device doesn't let apps set the volume")
        #endif
    }

    #if os(macOS)
    private var bar: some View {
        Slider(value: Binding(get: { dragValue ?? Double(volume) }, set: set), in: 0...100) { editing in
            if !editing { endDrag() }
        }
        .tint(.white)
    }
    #else
    /// A drag moves the volume by as much as the finger moves, wherever it starts, so touching
    /// the loud end doesn't jump there.
    private var bar: some View {
        GeometryReader { geo in
            PlayerBar(fraction: (dragValue ?? Double(volume)) / 100, isDragging: dragValue != nil)
                .contentShape(.rect)
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .updating($isDragging) { _, isDragging, _ in isDragging = true }
                        .onChanged { value in
                            if dragValue == nil {
                                dragStart = Double(volume)
                                dragValue = dragStart
                            }
                            guard value.translation.width != 0 else { return }
                            set(min(100, max(0, dragStart + value.translation.width / max(geo.size.width, 1) * 100)))
                        }
                )
        }
        .frame(height: 44)
        .onChange(of: isDragging) { _, isDragging in
            if !isDragging { endDrag() }
        }
        .accessibilityElement()
    }
    #endif

    private func set(_ value: Double) {
        dragValue = value
        throttled.send(Int(value.rounded()))
    }

    private func endDrag() {
        throttled.flush()
        dragValue = nil
    }

    /// The volume a VoiceOver swipe moves to: ten points up or down, kept within 0 to 100.
    static func stepped(_ volume: Int, up: Bool) -> Int {
        min(100, max(0, volume + (up ? 10 : -10)))
    }
}

/// Shuffle, previous, play or pause, next, and repeat, together in one glass capsule.
struct PlaybackControls: View {
    let isPlaying: Bool
    /// `nil` until the player's settings are known, which disables shuffle and repeat.
    let shuffle: Bool?
    let repeatMode: RepeatMode?
    let onShuffle: @MainActor () -> Void
    let onPrevious: @MainActor () -> Void
    let onPlayPause: @MainActor () -> Void
    let onNext: @MainActor () -> Void
    let onRepeat: @MainActor () -> Void

    /// A button in the row, in the order they're shown.
    enum Control: CaseIterable {
        case shuffle, previous, playPause, next, `repeat`

        func symbol(isPlaying: Bool, repeatMode: RepeatMode?) -> String {
            switch self {
            case .shuffle: "shuffle"
            case .previous: "backward.fill"
            case .playPause: isPlaying ? "pause.fill" : "play.fill"
            case .next: "forward.fill"
            case .repeat: (repeatMode ?? .off).symbol
            }
        }

        func label(isPlaying: Bool) -> String {
            switch self {
            case .shuffle: "Shuffle"
            case .previous: "Previous"
            case .playPause: isPlaying ? "Pause" : "Play"
            case .next: "Next"
            case .repeat: "Repeat"
            }
        }

        /// Shuffle and repeat are smaller, so the transport buttons stand out.
        var symbolSize: CGFloat {
            switch self {
            case .shuffle, .repeat: 17
            case .previous, .next: 27
            case .playPause: 40
            }
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Control.allCases, id: \.self) { control in
                if control != Control.allCases.first { Spacer(minLength: 6) }
                button(control)
            }
        }
        // The outer two end where the bars above and below do, not the room around them.
        .padding(.horizontal, -PlayerIcon.margin)
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func button(_ control: Control) -> some View {
        let symbol = control.symbol(isPlaying: isPlaying, repeatMode: repeatMode)
        let label = control.label(isPlaying: isPlaying)
        switch control {
        case .shuffle:
            modeButton(symbol, label: label, isOn: shuffle == true, value: shuffle == true ? "On" : "Off", known: shuffle != nil, action: onShuffle)
        case .repeat:
            modeButton(symbol, label: label, isOn: (repeatMode ?? .off) != .off, value: (repeatMode ?? .off).accessibilityValue, known: repeatMode != nil, action: onRepeat)
        case .previous:
            transportButton(symbol, size: control.symbolSize, label: label, action: onPrevious)
        case .playPause:
            transportButton(symbol, size: control.symbolSize, label: label, action: onPlayPause)
        case .next:
            transportButton(symbol, size: control.symbolSize, label: label, action: onNext)
        }
    }

    private func transportButton(
        _ symbol: String,
        size: CGFloat,
        label: String,
        action: @escaping @MainActor () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 56, height: 56)
                .contentShape(.rect)
        }
        .buttonStyle(.pressable)
        .foregroundStyle(.white)
        .accessibilityLabel(label)
    }

    private func modeButton(
        _ symbol: String,
        label: String,
        isOn: Bool,
        value: String,
        known: Bool,
        action: @escaping @MainActor () -> Void
    ) -> some View {
        Button(action: action) {
            PlayerIcon(symbol: symbol, isOn: isOn)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white.opacity(isOn ? 1 : 0.75))
        .disabled(!known)
        .accessibilityLabel(label)
        .accessibilityValue(value)
        #if os(macOS)
        .help(label)
        #endif
    }
}

struct PlaybackProgressView: View {
    /// Not observed: the bar's layers follow it, and the times and VoiceOver's value its seconds.
    let clock: PlaybackClock
    let trackID: String
    let durationMs: Int
    let isPlaying: Bool
    /// `nil` disables scrubbing.
    let onSeek: ((Int) -> Void)?
    /// Told where the finger is while it's on the bar, then nil.
    var onScrub: ((Int?) -> Void)? = nil
    /// It was touched while out of sight.
    var onReach: () -> Void = {}
    /// The lines kept, in milliseconds: notches in the bar while it's being dragged, which hold a finger
    /// that's near.
    var marks: [Int] = []
    /// Says so between the times, where nothing else is there.
    var showsPaused = true

    /// A drag along the bar: where the finger is, and the song it started on.
    struct Scrub: Equatable {
        let trackID: String
        var fraction: Double

        /// Where letting go seeks; `nil` when another song has started since the drag did.
        func seekTarget(trackID: String, durationMs: Int) -> Int? {
            self.trackID == trackID ? Int(fraction * Double(durationMs)) : nil
        }
    }

    @State private var scrub: Scrub?
    /// Touched while out of sight, it only comes back, until the finger goes along it.
    @State private var isReachedFor = false
    /// The song it was touched in. The next one's isn't what the finger is on its way along.
    @State private var reachedTrackID: String?
    @Environment(\.isResting) private var isResting
    /// Goes back to false however the drag ends. The system taking the touch (locking the phone,
    /// a call) ends a gesture without telling it.
    @GestureState private var isScrubbing = false
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(NowPlayingArtwork.self) private var artwork: NowPlayingArtwork?

    private var scrubFraction: Double? {
        scrub.flatMap { $0.trackID == trackID ? $0.fraction : nil }
    }

    /// How far each VoiceOver swipe up or down seeks.
    private static let adjustmentMs = 10_000

    /// Where the finger is, if it's on the bar.
    private var scrubbedMs: Int? { scrubFraction.map { Int($0 * Double(durationMs)) } }

    var body: some View {
        // VoiceOver only calls the position adjustable when it can be changed.
        if let onSeek {
            position
                .accessibilityAdjustableAction { direction in
                    let step = direction == .increment ? Self.adjustmentMs : -Self.adjustmentMs
                    onSeek(min(max(0, clock.progressMs + step), durationMs))
                }
        } else {
            position
        }
    }

    /// The bar and times, which VoiceOver reads as one position.
    private var position: some View {
        VStack(spacing: 4) {
            GeometryReader { geo in
                ProgressLayerBar(clock: clock, durationMs: durationMs, scrubFraction: scrubFraction, hasHandle: onSeek != nil)
                    .overlay {
                        if scrubFraction != nil {
                            ForEach(marks.filter { $0 < durationMs }, id: \.self) { mark in
                                Capsule()
                                    .fill((artwork?.ink ?? .paper).color)
                                    .frame(width: 3, height: 18)
                                    .position(x: geo.size.width * Double(mark) / Double(durationMs), y: geo.size.height / 2)
                            }
                            .transition(.opacity)
                        }
                    }
                    .animation(.easeOut(duration: 0.15), value: scrubFraction != nil)
                    .modifier(RestsWithControls())
                    // Out of sight it can still be taken hold of, where a finger expects it, and comes back.
                    .contentShape(.rect)
                    .gesture(scrubGesture(width: geo.size.width), including: onSeek == nil ? .none : .all)
            }
            .frame(height: 24)

            PlaybackTimes(clock: clock, durationMs: durationMs, scrubbedMs: scrubbedMs)
            .overlay {
                if showsPaused, !isPlaying {
                    Label("Paused", systemImage: "pause.fill")
                }
            }
            .font(.caption2.weight(.semibold).monospacedDigit())
            .foregroundStyle(.white.opacity(scrubFraction != nil ? 1 : BackdropShade.textOpacity(0.6, increasedContrast: contrast == .increased)))
            .animation(.easeOut(duration: 0.15), value: scrubFraction != nil)
            .modifier(RestsWithControls())
        }
        .onChange(of: isScrubbing) { _, isScrubbing in
            if !isScrubbing { endScrub() }
        }
        .onDisappear { endScrub() }
        .modifier(SpokenPosition(clock: clock, durationMs: durationMs, scrubbedMs: scrubbedMs))
    }

    /// Drag or tap anywhere on the bar to seek there.
    private func scrubGesture(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .updating($isScrubbing) { _, isScrubbing, _ in isScrubbing = true }
            .onChanged { value in
                if isResting, scrub == nil {
                    if !isReachedFor { reachedTrackID = trackID }
                    isReachedFor = true
                    onReach()
                }
                if isReachedFor {
                    guard abs(value.translation.width) > 8, reachedTrackID == trackID else { return }
                    isReachedFor = false
                }
                let fraction = fraction(at: value.location.x, width: width)
                scrub = Scrub(trackID: scrub?.trackID ?? trackID, fraction: fraction)
                if let target = scrub?.seekTarget(trackID: trackID, durationMs: durationMs) { onScrub?(target) }
            }
            .onEnded { value in
                scrub?.fraction = fraction(at: value.location.x, width: width)
                if let target = scrub?.seekTarget(trackID: trackID, durationMs: durationMs) {
                    onSeek?(target)
                }
                endScrub()
            }
    }

    private func endScrub() {
        isReachedFor = false
        guard scrub != nil else { return }
        scrub = nil
        onScrub?(nil)
    }

    private func fraction(at x: CGFloat, width: CGFloat) -> Double {
        let fraction = min(max(Double(x / max(width, 1)), 0), 1)
        guard durationMs > 0 else { return fraction }
        // Just after its start, as it's cut to whole milliseconds again.
        let kept = marks.map { (Double($0) + 0.5) / Double(durationMs) }.filter { $0 <= 1 }
        let nearest = kept.min { abs($0 - fraction) < abs($1 - fraction) }
        return nearest.flatMap { abs($0 - fraction) * width < 7 ? $0 : nil } ?? fraction
    }
}

/// How much of the song has played, and how much is left.
private struct PlaybackTimes: View {
    let clock: PlaybackClock
    let durationMs: Int
    let scrubbedMs: Int?
    @State private var playedMs: Int

    init(clock: PlaybackClock, durationMs: Int, scrubbedMs: Int?) {
        (self.clock, self.durationMs, self.scrubbedMs) = (clock, durationMs, scrubbedMs)
        _playedMs = State(initialValue: clock.progressMs)
    }

    var body: some View {
        let seconds = PlaybackSeconds(ms: scrubbedMs ?? playedMs, durationMs: durationMs)
        // In front of a line that stays as it is, or the whole player would be laid out again each second.
        Text(verbatim: "0:00")
            .frame(maxWidth: .infinity)
            .hidden()
            .overlay {
                HStack {
                    Text(formatTime(seconds.played))
                    Spacer()
                    Text("-" + formatTime(seconds.left))
                }
            }
        .followsSeconds(of: clock, durationMs: durationMs, in: $playedMs)
    }
}

/// The bar and times as VoiceOver reads them.
private struct SpokenPosition: ViewModifier {
    let clock: PlaybackClock
    let durationMs: Int
    let scrubbedMs: Int?
    @State private var playedMs: Int

    init(clock: PlaybackClock, durationMs: Int, scrubbedMs: Int?) {
        (self.clock, self.durationMs, self.scrubbedMs) = (clock, durationMs, scrubbedMs)
        _playedMs = State(initialValue: clock.progressMs)
    }

    func body(content: Content) -> some View {
        let played = PlaybackSeconds(ms: scrubbedMs ?? playedMs, durationMs: durationMs).played
        content
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Playback position")
            .accessibilityValue("\(formatTime(played)) of \(formatTime(max(0, durationMs / 1000)))")
            .accessibilityAddTraits(.updatesFrequently)
            .followsSeconds(of: clock, durationMs: durationMs, in: $playedMs)
    }
}

private func formatTime(_ seconds: Int) -> String {
    if seconds >= 3600 {
        return String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
    }
    return String(format: "%d:%02d", seconds / 60, seconds % 60)
}
