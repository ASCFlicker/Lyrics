import SwiftUI

/// A podcast episode in Search or a playlist. Swipe it from the left to add it to the queue, as songs
/// do, and from the right to remove it (`onRemove`, where `swipes` offers it: playlists that
/// can be edited).
struct EpisodeRow: View {
    let episode: Episode
    /// Search uses its release date, playlists use the show's name.
    var subtitle: String? = nil
    var swipes = RowSwipes(leading: [.queue])
    let onPlay: () -> Void
    var onRemove: () -> Void = {}

    /// Bumped when queueing works or fails, for the haptic.
    @State private var successes = 0
    @State private var failures = 0
    @Environment(SongSelection.self) private var selection: SongSelection?
    @Environment(\.appRoute) private var page
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.ink) private var ink
    /// Tells this row from another of the same episode.
    @State private var row = UUID()

    private var detail: String { subtitle ?? episode.show?.name ?? "Podcast episode" }

    var body: some View {
        let state = selection?.state(of: .episode(episode), row: row, on: page) ?? .idle
        let secondary = PlayerStyle.secondary(ink, state.isHighlighted ? .increased : contrast)
        let isStacked = type.isAccessibilitySize
        // As in `TrackRow`.
        let layout = isStacked
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: PlayerStyle.artworkGap))
        layout {
            ArtworkView(
                url: (episode.images.isEmpty ? episode.show?.images ?? [] : episode.images).url(fitting: PlayerStyle.rowArtworkSide),
                cornerRadius: PlayerStyle.thumbnailRadius,
                cache: .rowThumbnails
            ) {
                LibraryArtwork(id: episode.id, symbol: "mic.fill")
            }
            .frame(width: PlayerStyle.rowArtworkSide, height: PlayerStyle.rowArtworkSide)
            VStack(alignment: .leading, spacing: PlayerStyle.metadataGap) {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    SongNameCue(state: state)
                    Text(episode.name)
                        .font(page != nil ? PlayerStyle.entryTitle : PlayerStyle.songTitle)
                        .foregroundStyle(state.isHighlighted ? ink : .white.opacity(0.94))
                        .lineLimit(isStacked ? nil : 2)
                }
                // How long an episode takes says more than a song's length does.
                Text("\(AlbumPageModel.formatTotal(ms: episode.durationMs)) · \(detail)")
                    .font(PlayerStyle.subtitle)
                    .foregroundStyle(secondary)
                    .lineLimit(isStacked ? nil : 1)
            }
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            RowMenuButton(color: secondary) { menu }
        }
        .frame(minHeight: PlayerStyle.rowArtworkSide)
        .contentShape(.rect)
        // A tap rather than a Button, as in `TrackRow`: a Button also fires when a sideways
        // swipe lets go inside the row, so swiping to queue or remove would play it.
        .onTapGesture(perform: play)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([episode.name, detail, TrackRow.spokenDuration(ms: episode.durationMs)].joined(separator: ", "))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(.default, play)
        .accessibilityActions {
            // The leading swipe exposes Add to Queue when present; keep it here otherwise.
            if !swipes.leading.contains(.queue) {
                Button("Add to Queue", action: queue)
            }
        }
        .contextMenu { menu }
        .swipeActions(edge: .leading) {
            if swipes.leading.contains(.queue) {
                Button(action: queue) {
                    Label("Queue", systemImage: "text.line.last.and.arrowtriangle.forward")
                        .accessibilityLabel("Add to Queue")
                }
                .tint(.indigo)
            }
        }
        // A long swipe never removes (`RowSwipes.allowsFullTrailingSwipe`).
        .swipeActions(edge: .trailing, allowsFullSwipe: swipes.allowsFullTrailingSwipe) {
            if swipes.trailing.contains(.remove) {
                Button("Remove", systemImage: "trash", role: .destructive, action: onRemove)
                    // Not the page's white.
                    .tint(.red)
            }
        }
        .sensoryFeedback(.success, trigger: successes)
        .sensoryFeedback(.error, trigger: failures)
        .songHighlight(state, outset: CGSize(width: 8, height: 4))
        .songRow(row, shows: .episode(episode), in: selection)
    }

    @ViewBuilder
    private var menu: some View {
        Button("Play", systemImage: "play.fill", action: play)
        Button("Add to Queue", systemImage: "text.line.last.and.arrowtriangle.forward", action: queue)
        AddToPlaylistMenuItem(uri: episode.uri)
    }

    /// Highlights the row before Spotify hears of it, as `TrackRow` does.
    private func play() {
        selection?.select(.episode(episode), row: row, on: page)
        onPlay()
    }

    private func queue() {
        Task {
            let queued = await SongQuickActions().queue(uri: episode.uri)
            if queued { successes += 1 } else { failures += 1 }
        }
    }
}
