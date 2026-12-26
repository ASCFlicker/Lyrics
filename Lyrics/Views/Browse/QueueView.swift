import SwiftUI

/// The queue, shown in Now Playing in place of the lyrics: it slides up from the controls
/// when the queue button is tapped, and back down when it's tapped again or closed here.
/// The song playing comes first, then what plays next: songs queued in this app, which it holds
/// in its Up Next list until their turn (`UpNext`) and which can be dragged into a new order or
/// swiped away, among what's in Spotify's queue, which can't be moved. Tapping a queued song
/// plays it (see `QueuePlayback` for how). Rows swipe as in Search (queue again, like) from the
/// 27 releases on, which let rows outside a `List` take swipes, and keep `TrackRow`'s menu
/// everywhere, so songs can be queued again, liked, moved or removed, or opened as their album
/// or artist. The held songs stay while Spotify's part loads, or fails to.
struct QueueView: View {
    @ObservedObject var player: SpotifyPlayerService
    var queue = PlayerQueue.shared
    var upNext = UpNext.shared
    /// Slides the queue away, back to the lyrics.
    let onClose: () -> Void

    @ObservedObject private var playService = PlayService.shared
    @Environment(AppNavigation.self) private var navigation: AppNavigation?
    @Environment(\.isLargeLayout) private var isLarge
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var errorMessage: String?
    /// The queue's `orderCount` when it was last loaded.
    @State private var loadedOrderCount: Int?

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
            error: errorMessage,
            hasHeld: !upNext.songs.isEmpty || upNext.handedOff != nil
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
        // Messages from its rows show in Now Playing's toast (`PlayServiceToast`), which shows
        // over the lyrics too, as Up Next's hand-offs can fail with the queue closed.
        //
        // Loads when it opens, and again whenever the song changes while it's open, or the queue
        // was forgotten (signing in again does that).
        // And after a held song goes to Spotify, to show it in Spotify's queue.
        // And once what comes next changed (shuffle), a moment later, so Spotify has applied it.
        .task(id: LoadKey(
            trackID: player.track?.id,
            resetCount: queue.resetCount,
            handOffCount: upNext.handOffCount,
            orderCount: queue.orderCount
        )) {
            if let loadedOrderCount, queue.orderCount != loadedOrderCount, queue.loadedFor == player.track?.id, queue.hasLoaded {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
            }
            loadedOrderCount = queue.orderCount
            await load(maxAge: 3)
            // Spotify may list a song it just took only a moment later; until then it shows
            // first, as on its way.
            if let sent = upNext.handedOff?.song, !queue.upNext.contains(where: { $0.playURI == sent.uri }) {
                try? await Task.sleep(for: .seconds(UpNext.settleTime))
                guard !Task.isCancelled else { return }
                await load(maxAge: 0)
            }
        }
        // "Go to Album" from a row switches sections; the lyrics should be back on return.
        .onChange(of: navigation?.selection) { onClose() }
        // The same on iPhone, where it puts the player away instead.
        .onChange(of: navigation?.isNowPlayingExpanded) { onClose() }
    }

    private struct LoadKey: Equatable {
        let trackID: String?
        let resetCount: Int
        let handOffCount: Int
        let orderCount: Int
    }

    private var header: some View {
        HStack {
            Text("Queue")
                .font(PlayerStyle.title)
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
        // One branch for every list, so a song changing (Spotify's part loading again) keeps
        // the held rows where they are, with any drag, swipe or menu on them.
        if let shown = content.list {
            list(
                current: shown.current,
                next: QueueOrder.arrange(spotify: shown.spotify, held: upNext.songs, sent: upNext.handedOff?.song),
                error: shown.error,
                isLoadingSpotify: shown.isLoadingSpotify
            )
        } else {
            fullState(content)
        }
    }

    @ViewBuilder
    private func fullState(_ content: QueueContent) -> some View {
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
        case .tracks, .held:
            EmptyView()
        }
    }

    private func list(current: Track, next: QueueOrder.Arrangement, error: String?, isLoadingSpotify: Bool) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                sectionTitle("Now Playing")
                TrackRow(track: current, isPlaying: true, onPlay: nil)
                    .padding(.vertical, 6)
                sectionTitle("Next Up")
                    .padding(.top, 12)
                if next.isEmpty && !isLoadingSpotify {
                    Text("Nothing queued. Spotify plays more once this ends, depending on your Autoplay setting.")
                        .font(PlayerStyle.subtitle)
                        .foregroundStyle(PlayerStyle.secondaryText(contrast))
                        .padding(.vertical, 6)
                } else {
                    // The same song can be queued twice, so rows are told apart by position (in
                    // Spotify's queue) or by their copy (held here).
                    ForEach(next.before) { row in
                        fixedRow(row)
                    }
                    heldRows(next.held)
                    if !next.held.isEmpty, !next.after.isEmpty {
                        // The held songs go to Spotify next; the rest of its queue follows, in
                        // its order. (Songs queued in the Spotify app are among them, though
                        // they'd play first: the Web API lists them with the album's own. Once
                        // one held song has gone, those ahead of it show above, with it.)
                        sectionTitle("After That")
                            .padding(.top, 12)
                    }
                    ForEach(next.after) { row in
                        fixedRow(row)
                    }
                }
                if isLoadingSpotify {
                    ProgressView()
                        .tint(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .accessibilityLabel("Loading Spotify's queue")
                }
                if let error {
                    // Pull to refresh does the same on iOS; the Mac has only this.
                    VStack(alignment: .leading, spacing: 8) {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .font(.footnote)
                            .foregroundStyle(PlayerStyle.secondaryText(contrast))
                        Button("Try Again") { Task { await load(maxAge: 0) } }
                            .font(.footnote.weight(.semibold))
                            .buttonStyle(.glass)
                    }
                    .padding(.top, 12)
                }
            }
            .padding(.horizontal, inset)
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .scrollIndicators(.hidden)
        // So Like and Liked show which rows are in Liked Songs, as in Search and playlists.
        .task(id: next.likeCheckURIs) {
            try? await LibraryStore.shared.refresh(next.likeCheckURIs)
        }
        .swipeActionsContainerWhereAvailable()
        .refreshable { await load(maxAge: 0) }
        .mask(edgeFade)
    }

    /// A song in Spotify's queue, or one just handed to it: it stays where Spotify has it.
    private func fixedRow(_ row: QueueOrder.Row) -> some View {
        SwipeableTrackRow(track: row.track, showsCurrentTrack: false) { play(row) }
            .padding(.vertical, 6)
    }

    /// The songs the app holds: they can be dragged into a new order (from the 27 releases on;
    /// the menu's Move Up and Move Down work everywhere) and swiped away.
    @ViewBuilder
    private func heldRows(_ songs: [QueuedSong]) -> some View {
        if #available(iOS 27, macOS 27, *) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(songs) { song in
                    heldRow(song, in: songs)
                }
                .reorderable()
            }
            .reorderContainer(for: QueuedSong.self) { difference in
                let target: UUID? = switch difference.destination.position {
                case .before(let id): id
                case .end: nil
                }
                upNext.move(difference.sources, before: target)
            }
        } else {
            ForEach(songs) { song in
                heldRow(song, in: songs)
            }
        }
    }

    private func heldRow(_ song: QueuedSong, in songs: [QueuedSong]) -> some View {
        let index = songs.firstIndex(of: song) ?? 0
        let editing = TrackRow.QueueEditing(
            moveUp: index > 0 ? { upNext.moveUp(song.id) } : nil,
            moveDown: index < songs.count - 1 ? { upNext.moveDown(song.id) } : nil,
            remove: { remove(song) }
        )
        return SwipeableTrackRow(track: song.track, showsCurrentTrack: false, onPlay: { playHeld(song) }, queueEditing: editing) {
            Button(role: .destructive) {
                remove(song)
            } label: {
                Label("Remove", systemImage: "minus.circle")
            }
        }
        .padding(.vertical, 6)
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.headline)
            .foregroundStyle(.white)
            .padding(.vertical, 4)
            .accessibilityAddTraits(.isHeader)
    }

    private func message(_ text: String) -> some View {
        Text(text)
            .font(.body.weight(.semibold))
            .foregroundStyle(PlayerStyle.secondaryText(contrast))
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

    private func remove(_ song: QueuedSong) {
        withAnimation(.easeInOut(duration: 0.25)) {
            upNext.remove(song.id)
        }
    }

    /// Plays a held song now. It leaves the list at once, so it can't be handed to Spotify
    /// meanwhile, and goes back if it doesn't play.
    private func playHeld(_ song: QueuedSong) {
        guard let taken = upNext.take(song.id) else { return }
        let context = player.options?.context
        let session = queue.resetCount
        Task {
            await upNext.playTaken(taken, context: context, with: playService)
            if session == queue.resetCount { queue.invalidate() }
        }
    }

    private func play(_ row: QueueOrder.Row) {
        let session = queue.resetCount
        let track = player.track?.id
        let context = player.options?.context
        Task {
            guard session == queue.resetCount else { return }
            if case .sent = row { await load(maxAge: 0) }
            guard session == queue.resetCount, track == player.track?.id else { return }
            // Next consumes the queued copy. A direct play would leave it queued too.
            if player.isPlaying, queue.loadedFor == track,
               row.isNextHandOff(upNext.handedOff, first: queue.next) {
                player.skipToNext()
            } else {
                let playback = QueuePlayback.forQueued(row.track, context: context)
                await playback.play(with: playService)
            }
            if session == queue.resetCount { queue.invalidate() }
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
    /// Spotify's queue for this song isn't known yet (`error` when fetching it failed), but the
    /// app holds songs of its own, which show meanwhile, and can still be moved or removed.
    case held(current: Track, error: String?)

    /// `hasHeld`: the app holds songs, or has just handed one to Spotify.
    static func make(
        track: Track?,
        hasLoaded: Bool,
        loadedFor: String?,
        isLoading: Bool,
        upNext: [Track],
        error: String?,
        hasHeld: Bool = false
    ) -> QueueContent {
        guard let track else { return .nothingPlaying }
        // A queue fetched for the previous song still lists this one as next, so it isn't shown.
        guard hasLoaded, loadedFor == track.id else {
            let failure = isLoading ? nil : error
            if hasHeld { return .held(current: track, error: failure) }
            if let failure { return .failed(failure) }
            return .loading
        }
        return .tracks(current: track, upNext: upNext, error: error)
    }

    /// What a list shows, for the states that show one: the song playing, Spotify's queue
    /// (empty while it's loading or failed), a message, and whether Spotify's part is loading.
    var list: (current: Track, spotify: [Track], error: String?, isLoadingSpotify: Bool)? {
        switch self {
        case .tracks(let current, let upNext, let error):
            (current, upNext, error, false)
        case .held(let current, let error):
            (current, [], error, error == nil)
        case .nothingPlaying, .loading, .failed:
            nil
        }
    }
}

private extension View {
    /// Lets rows outside a `List` (the queue's stack) take swipe actions, from the 27 releases on.
    @ViewBuilder
    func swipeActionsContainerWhereAvailable() -> some View {
        if #available(iOS 27, macOS 27, *) {
            swipeActionsContainer()
        } else {
            self
        }
    }
}
