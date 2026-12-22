import SwiftUI

/// Progress bar and transport controls for the current track, with playback errors. Sessions
/// signed in before playback control existed get a button to grant it instead.
struct PlaybackPanel: View {
    @ObservedObject var coordinator: PlaybackCoordinator
    @ObservedObject var auth: SpotifyAuthService
    /// The queue is showing in place of the lyrics.
    @Binding var showsQueue: Bool
    @ObservedObject private var player = SpotifyPlayerService.shared
    private var liked = LikedTracks.shared

    var body: some View {
        if let track = coordinator.track {
            VStack(spacing: 14) {
                PlaybackProgressView(
                    clock: coordinator.clock,
                    trackID: track.id,
                    durationMs: track.durationMs,
                    isPlaying: coordinator.isPlaying,
                    onSeek: auth.canControlPlayback ? { coordinator.seek(to: $0) } : nil
                )
                controls
            }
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
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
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
                if let track = coordinator.track {
                    PlayerOptionsBar(player: player, track: track, showsQueue: showsQueue) {
                        withAnimation(.queueSlide) { showsQueue.toggle() }
                    }
                }
            } else {
                // Sessions from before playback control lack the scope; signing in again adds it,
                // along with the browsing ones.
                SignInAgainPrompt(auth: auth)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: error)
    }
}

/// The row under the transport controls: like on the left, the volume slider across the
/// middle, and the queue on the right.
struct PlayerOptionsBar: View {
    @ObservedObject var player: SpotifyPlayerService
    let track: Track
    /// The queue is showing in place of the lyrics, which lights up its button.
    let showsQueue: Bool
    let onToggleQueue: () -> Void

    @ObservedObject private var store = LibraryStore.shared
    private var liked = LikedTracks.shared

    init(player: SpotifyPlayerService, track: Track, showsQueue: Bool, onToggleQueue: @escaping () -> Void) {
        self.player = player
        self.track = track
        self.showsQueue = showsQueue
        self.onToggleQueue = onToggleQueue
    }

    var body: some View {
        HStack(spacing: 6) {
            likeButton
            VolumeSlider(player: player)
                .frame(maxWidth: .infinity)
            queueButton
                .disabled(player.options == nil)
        }
        // Asks again if the answer goes missing mid-song, which would otherwise grey out the heart.
        .task(id: LikeCheck(uri: track.playURI, isNeeded: liked.needsCheck(track.playURI))) {
            await liked.checkUntilKnown(track.playURI)
        }
    }

    private struct LikeCheck: Equatable {
        let uri: String
        let isNeeded: Bool
    }

    @ViewBuilder
    private var likeButton: some View {
        let uri = track.playURI
        let isSaved = liked.isSaved(uri)
        Button {
            Task { await liked.toggle(uri) }
        } label: {
            PlayerIcon(symbol: Self.likeSymbol(isSaved: isSaved == true))
                .symbolEffect(.bounce, value: isSaved == true)
        }
        .buttonStyle(.plain)
        .foregroundStyle(Self.likeColor(isSaved: isSaved == true))
        // Until the answer comes, or for local files, which can't be saved.
        .disabled(isSaved == nil || liked.pending.contains(uri))
        .opacity(isSaved == nil ? 0.35 : 1)
        .accessibilityLabel(isSaved == true ? "Remove from Liked Songs" : "Save to Liked Songs")
        #if os(macOS)
        .help(isSaved == true ? "Remove from Liked Songs" : "Save to Liked Songs")
        #endif
    }

    /// A liked song gets a filled pink heart; otherwise it's a white outline.
    static func likeSymbol(isSaved: Bool) -> String { isSaved ? "heart.fill" : "heart" }
    static func likeColor(isSaved: Bool) -> Color { isSaved ? .pink : .white }

    private var queueButton: some View {
        Button(action: onToggleQueue) {
            PlayerIcon(symbol: "list.bullet", isOn: showsQueue)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white.opacity(showsQueue ? 1 : 0.75))
        .accessibilityLabel("Queue")
        .accessibilityValue(showsQueue ? "Showing" : "Hidden")
        #if os(macOS)
        .help("Queue")
        #endif
    }
}

/// A player button's symbol, with a soft circle behind it while its setting is on.
struct PlayerIcon: View {
    let symbol: String
    var isOn = false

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

/// A volume slider that spans the row, shown dimmed for devices that don't let apps set the
/// volume. A drag sends a few requests a second rather than one per frame.
struct VolumeSlider: View {
    @ObservedObject var player: SpotifyPlayerService
    /// The slider's value while dragging, so polls don't pull it back under the finger.
    @State private var dragValue: Double?
    @State private var throttled = Throttle<Int>(interval: .milliseconds(300)) { SpotifyPlayerService.shared.setVolume($0) }

    private var volume: Int { player.options?.device?.volumePercent ?? 0 }
    private var canSet: Bool { player.options?.canSetVolume == true }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "speaker.fill")
                .font(.caption)
                .accessibilityHidden(true)
            Slider(
                value: Binding(
                    get: { dragValue ?? Double(volume) },
                    set: { value in
                        dragValue = value
                        throttled.send(Int(value.rounded()))
                    }
                ),
                in: 0...100
            ) { editing in
                if !editing {
                    throttled.flush()
                    dragValue = nil
                }
            }
            .tint(.white)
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

    /// A button in the capsule, in the order they're shown.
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
            case .previous, .next: 22
            case .playPause: 32
            }
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            ForEach(Control.allCases, id: \.self) { control in
                button(control)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .glassEffect(.regular.interactive(), in: .capsule)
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
                .frame(width: 52, height: 52)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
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
    /// Observed here alone, so the rest of the screen doesn't redraw as the position ticks.
    @ObservedObject var clock: PlaybackClock
    let trackID: String
    let durationMs: Int
    let isPlaying: Bool
    /// `nil` disables scrubbing.
    let onSeek: ((Int) -> Void)?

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
    /// Goes back to false however the drag ends. The system taking the touch (locking the phone,
    /// a call) ends a gesture without telling it.
    @GestureState private var isScrubbing = false
    @Environment(\.colorSchemeContrast) private var contrast

    private var scrubFraction: Double? {
        scrub.flatMap { $0.trackID == trackID ? $0.fraction : nil }
    }

    /// How far each VoiceOver swipe up or down seeks.
    private static let adjustmentMs = 10_000

    private var playedFraction: Double {
        guard durationMs > 0 else { return 0 }
        return min(max(Double(clock.progressMs) / Double(durationMs), 0), 1)
    }

    private var shownFraction: Double { scrubFraction ?? playedFraction }

    private var shownMs: Int {
        scrubFraction.map { Int($0 * Double(durationMs)) } ?? clock.progressMs
    }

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
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(.white.opacity(0.2))
                    Capsule()
                        .fill(.white.opacity(scrubFraction == nil ? 0.85 : 1))
                        .frame(width: geo.size.width * shownFraction)
                        .animation(scrubFraction == nil ? .linear(duration: 0.2) : nil, value: shownFraction)
                }
                .frame(height: scrubFraction == nil ? 4 : 8)
                .frame(maxHeight: .infinity)
                .contentShape(.rect)
                .gesture(scrubGesture(width: geo.size.width), including: onSeek == nil ? .none : .all)
                .animation(.easeOut(duration: 0.15), value: scrubFraction == nil)
            }
            .frame(height: 24)

            HStack {
                Text(formatTime(shownMs))
                Spacer()
                Text("-" + formatTime(durationMs - shownMs))
            }
            .overlay {
                if !isPlaying {
                    Label("Paused", systemImage: "pause.fill")
                }
            }
            .font(.caption2.weight(.semibold).monospacedDigit())
            .foregroundStyle(.white.opacity(BackdropShade.textOpacity(0.6, increasedContrast: contrast == .increased)))
        }
        .onChange(of: isScrubbing) { _, isScrubbing in
            if !isScrubbing { scrub = nil }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Playback position")
        .accessibilityValue("\(formatTime(shownMs)) of \(formatTime(durationMs))")
        .accessibilityAddTraits(.updatesFrequently)
    }

    /// Drag or tap anywhere on the bar to seek there.
    private func scrubGesture(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .updating($isScrubbing) { _, isScrubbing, _ in isScrubbing = true }
            .onChanged { value in
                let fraction = fraction(at: value.location.x, width: width)
                scrub = Scrub(trackID: scrub?.trackID ?? trackID, fraction: fraction)
            }
            .onEnded { value in
                scrub?.fraction = fraction(at: value.location.x, width: width)
                if let target = scrub?.seekTarget(trackID: trackID, durationMs: durationMs) {
                    onSeek?(target)
                }
                scrub = nil
            }
    }

    private func fraction(at x: CGFloat, width: CGFloat) -> Double {
        min(max(Double(x / max(width, 1)), 0), 1)
    }

    private func formatTime(_ ms: Int) -> String {
        let total = max(0, ms / 1000)
        if total >= 3600 {
            return String(format: "%d:%02d:%02d", total / 3600, total / 60 % 60, total % 60)
        }
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
