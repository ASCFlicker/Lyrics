import SwiftUI

/// The queue sheet, opened from Now Playing: the song playing, then what Spotify plays next.
/// Tapping a queued song plays it (see `QueuePlayback` for how). Rows keep `TrackRow`'s menu,
/// so songs can be queued again or opened as their album or artist.
struct QueueView: View {
    @ObservedObject var player: SpotifyPlayerService
    var queue = PlayerQueue.shared

    @ObservedObject private var playService = PlayService.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(AppNavigation.self) private var navigation: AppNavigation?
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("Queue")
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                    }
                }
        }
        .overlay(alignment: .top) {
            if let message = playService.errorMessage ?? playService.confirmation {
                Toast(text: message, isError: playService.errorMessage != nil)
                    .padding(.top, 8)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .animation(.easeInOut(duration: 0.25), value: playService.errorMessage ?? playService.confirmation)
        // Loads when it opens, and again whenever the song changes while it's open.
        .task(id: player.track?.id) { await load(maxAge: 3) }
        // "Go to Album" from a row switches sections; the sheet would cover the page.
        .onChange(of: navigation?.selection) { dismiss() }
        #if os(macOS)
        .frame(minWidth: 380, idealWidth: 420, minHeight: 460, idealHeight: 560)
        #endif
    }

    @ViewBuilder
    private var content: some View {
        if player.track == nil {
            EmptyStateView(title: "Nothing Playing", systemImage: "music.note", message: "Play something in Spotify to see what's next.")
        } else if !queue.hasLoaded, let errorMessage {
            ErrorStateView(message: errorMessage) { Task { await load(maxAge: 0) } }
        } else {
            List {
                if let track = player.track {
                    Section("Now Playing") {
                        TrackRow(track: track, isPlaying: true) {}
                    }
                }
                Section {
                    upNext
                } header: {
                    Text("Next Up")
                } footer: {
                    if let errorMessage, queue.hasLoaded {
                        Label(errorMessage, systemImage: "exclamationmark.triangle")
                    }
                }
            }
            .refreshable { await load(maxAge: 0) }
        }
    }

    @ViewBuilder
    private var upNext: some View {
        if !queue.hasLoaded || (queue.loadedFor != player.track?.id && queue.isLoading) {
            HStack {
                Spacer()
                ProgressView()
                    .accessibilityLabel("Loading the queue")
                Spacer()
            }
        } else if queue.upNext.isEmpty {
            Text("Nothing queued. Spotify plays more once this ends, depending on your Autoplay setting.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        } else {
            // The same song can be queued twice, so rows are told apart by position.
            ForEach(Array(queue.upNext.enumerated()), id: \.offset) { _, track in
                TrackRow(track: track) { play(track) }
            }
        }
    }

    private func load(maxAge: TimeInterval) async {
        do {
            _ = try await queue.upcoming(after: player.track?.id, maxAge: maxAge)
            errorMessage = nil
        } catch is CancellationError {
            // The sheet closed or the song changed; the next load takes over.
        } catch {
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
