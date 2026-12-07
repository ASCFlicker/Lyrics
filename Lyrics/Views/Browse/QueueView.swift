import SwiftUI

/// The queue, shown in Now Playing in place of the lyrics: it slides up from the controls
/// when the queue button is tapped, and back down when it's tapped again or closed here.
/// The song playing comes first, then what Spotify plays next. Tapping a queued song plays it
/// (see `QueuePlayback` for how). Rows keep `TrackRow`'s menu, so songs can be queued again or
/// opened as their album or artist.
struct QueueView: View {
    @ObservedObject var player: SpotifyPlayerService
    var queue = PlayerQueue.shared
    /// Slides the queue away, back to the lyrics.
    let onClose: () -> Void

    @ObservedObject private var playService = PlayService.shared
    @Environment(AppNavigation.self) private var navigation: AppNavigation?
    @Environment(\.isLargeLayout) private var isLarge
    @State private var errorMessage: String?

    /// How far the rows sit inside the queue's sides: as far as the lyrics' lines, since the
    /// queue takes their frame, which Now Playing makes that much wider than the column it
    /// lines up with. Rows any further out would reach past the screen's margin.
    private var inset: CGFloat {
        LyricsScrollView.lineInset(isLarge: isLarge)
    }

    private var content: QueueContent {
        QueueContent.make(
            track: player.track,
            hasLoaded: queue.hasLoaded,
            loadedFor: queue.loadedFor,
            isLoading: queue.isLoading,
            upNext: queue.upNext,
            error: errorMessage
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            section(for: content)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        // Over the artwork backdrop, like the lyrics, whatever the system appearance.
        .environment(\.colorScheme, .dark)
        .overlay(alignment: .top) {
            if let message = playService.errorMessage ?? playService.confirmation {
                Toast(text: message, isError: playService.errorMessage != nil)
                    .padding(.top, 44)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .animation(.easeInOut(duration: 0.25), value: playService.errorMessage ?? playService.confirmation)
        // Loads when it opens, and again whenever the song changes while it's open, or the queue
        // was forgotten (signing in again does that).
        .task(id: LoadKey(trackID: player.track?.id, resetCount: queue.resetCount)) { await load(maxAge: 3) }
        // "Go to Album" from a row switches sections; the lyrics should be back on return.
        .onChange(of: navigation?.selection) { onClose() }
        // The same on iPhone, where it puts the player away instead.
        .onChange(of: navigation?.isNowPlayingExpanded) { onClose() }
    }

    private struct LoadKey: Equatable {
        let trackID: String?
        let resetCount: Int
    }

    private var header: some View {
        HStack {
            Text("Queue")
                .font(.headline)
                .foregroundStyle(.white)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            Button(action: onClose) {
                Image(systemName: "chevron.down")
                    .font(.body.weight(.semibold))
                    .frame(width: 44, height: 44)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.white.opacity(0.75))
            .accessibilityLabel("Show lyrics")
            #if os(macOS)
            .help("Show lyrics")
            .keyboardShortcut(.cancelAction)
            #endif
        }
        .padding(.leading, inset)
        // The close button's touch area reaches past its chevron.
        .padding(.trailing, max(0, inset - 12))
    }

    @ViewBuilder
    private func section(for content: QueueContent) -> some View {
        switch content {
        case .nothingPlaying:
            message("Play something in Spotify to see what's next.")
        case .loading:
            ProgressView()
                .tint(.white)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityLabel("Loading the queue")
        case .failed(let message):
            ErrorStateView(message: message) { Task { await load(maxAge: 0) } }
        case .tracks(let current, let upNext, let error):
            list(current: current, upNext: upNext, error: error)
        }
    }

    private func list(current: Track, upNext: [Track], error: String?) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                sectionTitle("Now Playing")
                TrackRow(track: current, isPlaying: true) {}
                    .padding(.vertical, 6)
                sectionTitle("Next Up")
                    .padding(.top, 12)
                if upNext.isEmpty {
                    Text("Nothing queued. Spotify plays more once this ends, depending on your Autoplay setting.")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.6))
                        .padding(.vertical, 6)
                } else {
                    // The same song can be queued twice, so rows are told apart by position.
                    ForEach(Array(upNext.enumerated()), id: \.offset) { _, track in
                        TrackRow(track: track) { play(track) }
                            .padding(.vertical, 6)
                    }
                }
                if let error {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(.white.opacity(0.6))
                        .padding(.top, 12)
                }
            }
            .padding(.horizontal, inset)
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .scrollIndicators(.hidden)
        .refreshable { await load(maxAge: 0) }
        .mask(edgeFade)
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.white.opacity(0.6))
            .padding(.vertical, 4)
            .accessibilityAddTraits(.isHeader)
    }

    private func message(_ text: String) -> some View {
        Text(text)
            .font(.body.weight(.semibold))
            .foregroundStyle(.white.opacity(0.6))
            .multilineTextAlignment(.center)
            .padding(.horizontal, inset)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// Rows fade out at the bottom edge, toward the controls, as the lyrics do.
    private var edgeFade: some View {
        LinearGradient(
            stops: [
                .init(color: .clear, location: 0),
                .init(color: .black, location: 0.03),
                .init(color: .black, location: 0.9),
                .init(color: .clear, location: 1)
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    private func load(maxAge: TimeInterval) async {
        do {
            _ = try await queue.upcoming(after: player.track?.id, maxAge: maxAge)
            errorMessage = nil
        } catch {
            // Interrupted (the queue closed or the song changed): the next load takes over.
            guard !error.isCancellation else { return }
            errorMessage = error.localizedDescription
        }
    }

    private func play(_ track: Track) {
        let playback = QueuePlayback.forQueued(track, context: player.options?.context)
        Task {
            await playback.play(with: playService)
            // Playing it changed what comes next.
            queue.invalidate()
        }
    }
}

/// What the queue shows, worked out from the song playing and the last queue fetch.
enum QueueContent: Equatable {
    case nothingPlaying
    case loading
    /// Nothing to show for this song, and fetching failed.
    case failed(String)
    /// `error` is a refresh that failed while an earlier answer for this song still shows.
    case tracks(current: Track, upNext: [Track], error: String?)

    static func make(
        track: Track?,
        hasLoaded: Bool,
        loadedFor: String?,
        isLoading: Bool,
        upNext: [Track],
        error: String?
    ) -> QueueContent {
        guard let track else { return .nothingPlaying }
        // A queue fetched for the previous song still lists this one as next, so it isn't shown.
        guard hasLoaded, loadedFor == track.id else {
            if let error, !isLoading { return .failed(error) }
            return .loading
        }
        return .tracks(current: track, upNext: upNext, error: error)
    }
}
