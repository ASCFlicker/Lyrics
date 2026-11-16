import SwiftUI

/// Progress bar and transport controls for the current track, with playback errors. Sessions
/// signed in before playback control existed get a button to grant it instead.
struct PlaybackPanel: View {
    @ObservedObject var coordinator: PlaybackCoordinator
    @ObservedObject var auth: SpotifyAuthService
    /// The queue is showing in place of the lyrics.
    @Binding var showsQueue: Bool
    @ObservedObject private var player = SpotifyPlayerService.shared

    var body: some View {
        if let track = coordinator.track {
            VStack(spacing: 14) {
                PlaybackProgressView(
                    clock: coordinator.clock,
                    durationMs: track.durationMs,
                    isPlaying: coordinator.isPlaying,
                    onSeek: auth.canControlPlayback ? { coordinator.seek(to: $0) } : nil
                )
                controls
            }
        }
    }

    private var controls: some View {
        VStack(spacing: 10) {
            if let error = coordinator.playbackError {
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
                    onPrevious: { coordinator.skipToPrevious() },
                    onPlayPause: { coordinator.togglePlayPause() },
                    onNext: { coordinator.skipToNext() }
                )
                if let track = coordinator.track {
                    PlayerOptionsBar(player: player, track: track, showsQueue: showsQueue) {
                        withAnimation(.queueSlide) { showsQueue.toggle() }
                    }
                }
                // Slot for feature 6 (Devices); shows nothing until then.
                DeviceButton()
            } else {
                // Sessions from before playback control lack the scope; signing in again adds it,
                // along with the browsing ones.
                SignInAgainPrompt(auth: auth)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: coordinator.playbackError)
    }
}

/// The row under the transport controls: like, shuffle, repeat, volume, the queue, and a menu
/// with Add to Playlist, Go to Album and Go to Artist, and Open in Spotify. Spread across the
/// width it's given, so it fits the narrow landscape column too.
struct PlayerOptionsBar: View {
    @ObservedObject var player: SpotifyPlayerService
    let track: Track
    /// The queue is showing in place of the lyrics, which lights up its button.
    let showsQueue: Bool
    let onToggleQueue: () -> Void

    private var liked = LikedTracks.shared
    @Environment(AppNavigation.self) private var navigation: AppNavigation?
    @Environment(\.openURL) private var openURL

    init(player: SpotifyPlayerService, track: Track, showsQueue: Bool, onToggleQueue: @escaping () -> Void) {
        self.player = player
        self.track = track
        self.showsQueue = showsQueue
        self.onToggleQueue = onToggleQueue
    }

    private var options: PlayerOptions? { player.options }

    var body: some View {
        HStack(spacing: 0) {
            likeButton
            Spacer(minLength: 0)
            toggle(
                "shuffle",
                label: "Shuffle",
                isOn: options?.shuffle == true,
                value: options?.shuffle == true ? "On" : "Off"
            ) {
                player.setShuffle(!(options?.shuffle ?? false))
            }
            Spacer(minLength: 0)
            toggle(
                options?.repeatMode.symbol ?? "repeat",
                label: "Repeat",
                isOn: (options?.repeatMode ?? .off) != .off,
                value: (options?.repeatMode ?? .off).accessibilityValue
            ) {
                player.cycleRepeat()
            }
            Spacer(minLength: 0)
            VolumeButton(player: player)
            Spacer(minLength: 0)
            toggle("list.bullet", label: "Queue", isOn: showsQueue, value: showsQueue ? "Showing" : "Hidden", action: onToggleQueue)
            Spacer(minLength: 0)
            moreMenu
        }
        .disabled(options == nil)
        .task(id: track.playURI) { await liked.check(track.playURI) }
    }

    // MARK: Buttons

    @ViewBuilder
    private var likeButton: some View {
        let uri = track.playURI
        let isSaved = liked.isSaved(uri)
        Button {
            Task { await liked.toggle(uri) }
        } label: {
            icon(isSaved == true ? "heart.fill" : "heart")
                .symbolEffect(.bounce, value: isSaved == true)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white.opacity(isSaved == true ? 1 : 0.75))
        // Until the answer comes, or for local files, which can't be saved.
        .disabled(isSaved == nil || liked.pending.contains(uri))
        .opacity(isSaved == nil ? 0.35 : 1)
        .accessibilityLabel(isSaved == true ? "Remove from Liked Songs" : "Save to Liked Songs")
        #if os(macOS)
        .help(isSaved == true ? "Remove from Liked Songs" : "Save to Liked Songs")
        #endif
    }

    private func toggle(_ symbol: String, label: String, isOn: Bool, value: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            icon(symbol)
                .background {
                    if isOn {
                        Circle().fill(.white.opacity(0.18))
                            .frame(width: 34, height: 34)
                    }
                }
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white.opacity(isOn ? 1 : 0.75))
        .accessibilityLabel(label)
        .accessibilityValue(value)
        #if os(macOS)
        .help(label)
        #endif
    }

    private var moreMenu: some View {
        Menu {
            // Feature 4 (Playlists) fills this in; it shows nothing until then.
            AddToPlaylistMenuItem(uri: track.playURI)
            if let albumID = track.album.id {
                Button("Go to Album", systemImage: "square.stack") { navigation?.open(.album(id: albumID)) }
            }
            ForEach(track.artists.filter { $0.id != nil }, id: \.id) { artist in
                Button(track.artists.count > 1 ? "Go to \(artist.name)" : "Go to Artist", systemImage: "music.microphone") {
                    navigation?.open(.artist(id: artist.id!))
                }
            }
            if let url = Self.spotifyURL(for: track) {
                Button("Open in Spotify", systemImage: "arrow.up.forward.app") {
                    openURL(url) { opened in
                        // Spotify isn't installed; the web player shows the song instead.
                        if !opened, let web = Self.webURL(for: track) { openURL(web) }
                    }
                }
            }
        } label: {
            icon("ellipsis")
        }
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .foregroundStyle(.white.opacity(0.75))
        .accessibilityLabel("More")
    }

    private func icon(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 17, weight: .semibold))
            .contentTransition(.symbolEffect(.replace))
            .frame(minWidth: 36, idealWidth: 44, maxWidth: 44, minHeight: 44)
            .contentShape(.rect)
    }

    static func spotifyURL(for track: Track) -> URL? {
        guard let uri = track.uri ?? (track.id.isEmpty ? nil : "spotify:track:\(track.id)"),
              !uri.hasPrefix("spotify:local:") else { return nil }
        return URL(string: uri)
    }

    static func webURL(for track: Track) -> URL? {
        guard let uri = spotifyURL(for: track)?.absoluteString else { return nil }
        let parts = uri.split(separator: ":")
        guard parts.count == 3 else { return nil }
        return URL(string: "https://open.spotify.com/\(parts[1])/\(parts[2])")
    }
}

/// A speaker button that opens a volume slider, shown only for devices that let apps set the
/// volume. A drag sends a few requests a second rather than one per frame.
struct VolumeButton: View {
    @ObservedObject var player: SpotifyPlayerService
    @State private var showsSlider = false
    /// The slider's value while dragging, so polls don't pull it back under the finger.
    @State private var dragValue: Double?
    @State private var throttled = Throttle<Int>(interval: .milliseconds(300)) { SpotifyPlayerService.shared.setVolume($0) }

    private var volume: Int { player.options?.device?.volumePercent ?? 0 }

    var body: some View {
        Button {
            showsSlider = true
        } label: {
            Image(systemName: Self.symbol(for: volume))
                .font(.system(size: 17, weight: .semibold))
                .contentTransition(.symbolEffect(.replace))
                .frame(minWidth: 36, idealWidth: 44, maxWidth: 44, minHeight: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white.opacity(0.75))
        .disabled(player.options?.canSetVolume != true)
        .opacity(player.options?.canSetVolume == true ? 1 : 0.35)
        .accessibilityLabel("Volume")
        .accessibilityValue(player.options?.canSetVolume == true ? "\(volume)%" : "Can't be set on this device")
        .accessibilityAdjustableAction { direction in
            player.setVolume(volume + (direction == .increment ? 10 : -10))
        }
        #if os(macOS)
        .help("Volume")
        #endif
        .popover(isPresented: $showsSlider, arrowEdge: .bottom) {
            slider
                .presentationCompactAdaptation(.popover)
        }
    }

    private var slider: some View {
        HStack(spacing: 10) {
            Image(systemName: "speaker.fill")
                .foregroundStyle(.secondary)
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
            .accessibilityLabel("Volume")
            Image(systemName: "speaker.wave.3.fill")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
        .padding()
        .frame(width: 280)
        .disabled(player.options?.canSetVolume != true)
    }

    static func symbol(for volume: Int) -> String {
        switch volume {
        case ..<1: "speaker.slash.fill"
        case ..<34: "speaker.wave.1.fill"
        case ..<67: "speaker.wave.2.fill"
        default: "speaker.wave.3.fill"
        }
    }
}

struct PlaybackControls: View {
    let isPlaying: Bool
    let onPrevious: @MainActor () -> Void
    let onPlayPause: @MainActor () -> Void
    let onNext: @MainActor () -> Void

    var body: some View {
        HStack(spacing: 24) {
            button("backward.fill", size: 22, label: "Previous", action: onPrevious)
            button(isPlaying ? "pause.fill" : "play.fill", size: 32, label: isPlaying ? "Pause" : "Play", action: onPlayPause)
            button("forward.fill", size: 22, label: "Next", action: onNext)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 4)
        .glassEffect(.regular.interactive(), in: .capsule)
    }

    private func button(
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
}

struct PlaybackProgressView: View {
    /// Observed here alone, so the rest of the screen doesn't redraw as the position ticks.
    @ObservedObject var clock: PlaybackClock
    let durationMs: Int
    let isPlaying: Bool
    /// `nil` disables scrubbing.
    let onSeek: ((Int) -> Void)?

    @State private var scrubFraction: Double?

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
            .foregroundStyle(.white.opacity(0.6))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Playback position")
        .accessibilityValue("\(formatTime(shownMs)) of \(formatTime(durationMs))")
        .accessibilityAddTraits(.updatesFrequently)
    }

    /// Drag or tap anywhere on the bar to seek there.
    private func scrubGesture(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                scrubFraction = fraction(at: value.location.x, width: width)
            }
            .onEnded { value in
                onSeek?(Int(fraction(at: value.location.x, width: width) * Double(durationMs)))
                scrubFraction = nil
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
