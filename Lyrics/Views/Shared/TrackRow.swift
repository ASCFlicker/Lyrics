import SwiftUI

/// A song in a list: artwork (or its number on an album), title, artists and length. Tapping it
/// highlights it at once (`SongSelection`) and runs `onPlay`, which the screen sets to play it in
/// the right context through `PlayService`.
/// Its context menu adds Add to Queue and links to the album and artists, Add to Liked Songs
/// where the screen offers it (Search), and moving and removing a song the queue holds.
struct TrackRow: View {
    let track: Track
    /// Shown in place of the artwork, as on an album page.
    var number: Int? = nil
    /// Marks the row of the song that's playing where the screen knows it. Rows find out by
    /// themselves inside the app shell (`SongSelection`).
    var isPlaying = false
    /// False for songs still to come (the queue's), which aren't marked as playing even when
    /// they're the same song as the one that is.
    var showsCurrentTrack = true
    /// `nil` for a row that only shows its song (the one playing, in the queue): a tap on it
    /// leaves the highlight on a song picked elsewhere.
    let onPlay: (() -> Void)?
    /// Replaces the plain Add to Queue, for a screen that does more around it (Search's haptic).
    var onQueue: (() -> Void)? = nil
    /// Adds Add to Liked Songs to the menu and to VoiceOver's actions when set.
    var onLike: (() -> Void)? = nil
    /// For a song the app holds in its Up Next list: moving and removing it from the menu and
    /// VoiceOver's actions, beside dragging and swiping it.
    var queueEditing: QueueEditing? = nil

    /// What can be done to a song held in the Up Next list. A move is `nil` where the song
    /// can't go that way (it's first or last).
    struct QueueEditing {
        var moveUp: (() -> Void)?
        var moveDown: (() -> Void)?
        let remove: () -> Void
    }

    @Environment(AppNavigation.self) private var navigation: AppNavigation?
    @Environment(SongSelection.self) private var selection: SongSelection?
    @Environment(\.appRoute) private var page
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.colorSchemeContrast) private var contrast
    /// Tells this row from another of the same song.
    @State private var row = UUID()

    private var state: SongRowState {
        selection?.state(of: .track(track), row: row, on: page, showsCurrent: showsCurrentTrack, isKnownCurrent: isPlaying)
            ?? (isPlaying ? .playing : .idle)
    }

    var body: some View {
        let state = self.state
        let isStacked = type.isAccessibilitySize
        let layout = isStacked
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: PlayerStyle.artworkGap))
        // Secondary text gets the brighter shade on the highlight, which is lighter than the page.
        let secondary = PlayerStyle.secondaryText(state.isHighlighted ? .increased : contrast)
        layout {
            leading(state, secondary: secondary)
            VStack(alignment: .leading, spacing: PlayerStyle.metadataGap) {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(track.name)
                        .font(.headline)
                        .foregroundStyle(.white)
                        .lineLimit(isStacked ? nil : 2)
                    if track.explicit {
                        Image(systemName: "e.square.fill")
                            .font(.caption)
                            .foregroundStyle(secondary)
                    }
                }
                if !track.artistNames.isEmpty {
                    Text(track.artistNames)
                        .font(PlayerStyle.subtitle)
                        .foregroundStyle(secondary)
                        .lineLimit(isStacked ? nil : 1)
                }
            }
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(Self.formatDuration(ms: track.durationMs))
                .font(PlayerStyle.subtitle.monospacedDigit())
                .foregroundStyle(secondary)
                .lineLimit(1)
                .fixedSize()
        }
        .frame(minHeight: PlayerStyle.rowArtworkSide)
        .contentShape(.rect)
        // A tap rather than a Button: a Button also fires when a sideways swipe lets go inside
        // the row, so swiping a song in Liked Songs or on an album (as one does in Search to
        // queue it) would play it instead.
        .onTapGesture(perform: play)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
        .modifier(SpokenPlayAction(play: onPlay == nil ? nil : play))
        .accessibilityActions {
            if Self.offersQueue(track) {
                Button("Add to Queue", action: addToQueue)
            }
            if let onLike {
                Button("Add to Liked Songs", action: onLike)
            }
            if let queueEditing {
                if let moveUp = queueEditing.moveUp {
                    Button("Move Up", action: moveUp)
                }
                if let moveDown = queueEditing.moveDown {
                    Button("Move Down", action: moveDown)
                }
                Button("Remove from Queue", action: queueEditing.remove)
            }
        }
        // After the row's element, which would drop it.
        .contextMenu { menu }
        .songHighlight(state, outset: CGSize(width: 8, height: 4))
        .songRow(row, shows: .track(track), in: selection)
    }

    /// The number or cover, with the symbol for a song that's starting or playing in its place.
    @ViewBuilder
    private func leading(_ state: SongRowState, secondary: Color) -> some View {
        if let number {
            Text("\(number)")
                .font(PlayerStyle.subtitle.monospacedDigit())
                .foregroundStyle(secondary)
                .opacity(state.isHighlighted ? 0 : 1)
                .frame(minWidth: 28)
                .overlay {
                    SongCue(state: state)
                        .font(.subheadline.weight(.semibold))
                }
        } else {
            ArtworkView(
                url: track.artworkURL(fitting: PlayerStyle.rowArtworkSide),
                cornerRadius: PlayerStyle.thumbnailRadius,
                cache: .rowThumbnails
            ) {
                LibraryArtwork(id: track.id, symbol: "music.note")
            }
            .overlay { SongCoverCue(state: state) }
            .frame(width: PlayerStyle.rowArtworkSide, height: PlayerStyle.rowArtworkSide)
        }
    }

    /// Highlights the row before Spotify hears of it, however the song was picked.
    private func play() {
        guard let onPlay else { return }
        selection?.select(.track(track), row: row, on: page)
        onPlay()
    }

    @ViewBuilder
    private var menu: some View {
        if onPlay != nil {
            Button("Play", systemImage: "play.fill", action: play)
        }
        if let moveUp = queueEditing?.moveUp {
            Button("Move Up", systemImage: "arrow.up", action: moveUp)
        }
        if let moveDown = queueEditing?.moveDown {
            Button("Move Down", systemImage: "arrow.down", action: moveDown)
        }
        if Self.offersQueue(track) {
            Button("Add to Queue", systemImage: "text.line.last.and.arrowtriangle.forward", action: addToQueue)
        }
        if let onLike {
            Button("Add to Liked Songs", systemImage: "heart", action: onLike)
        }
        AddToPlaylistMenuItem(uri: track.playURI)
        Divider()
        if let albumID = track.album.id {
            Button("Go to Album", systemImage: "square.stack") { openRoute(.album(id: albumID)) }
        }
        let artists = track.artists.filter { $0.id?.isEmpty == false }
        if artists.count == 1, let id = artists[0].id {
            Button("Go to Artist", systemImage: "music.microphone") { openRoute(.artist(id: id)) }
        } else if artists.count > 1 {
            Menu("Go to Artist", systemImage: "music.microphone") {
                ForEach(artists, id: \.id) { artist in
                    Button(artist.name) { openRoute(.artist(id: artist.id!)) }
                }
            }
        }
        if let remove = queueEditing?.remove {
            // Destructive items go last.
            Divider()
            Button("Remove from Queue", systemImage: "minus.circle", role: .destructive, action: remove)
        }
    }

    private func openRoute(_ route: AppRoute) {
        navigation?.open(route)
    }

    /// Whether the menu and VoiceOver offer Add to Queue. Not for local files, which Spotify's
    /// queue doesn't take.
    static func offersQueue(_ track: Track) -> Bool {
        SongQuickActions.canLike(track)
    }

    private func addToQueue() {
        if let onQueue {
            onQueue()
            return
        }
        Task { await PlayService.shared.addToQueue(track) }
    }

    private var accessibilityLabel: String {
        // A local file may come without an artist.
        var parts = [track.name, track.explicit ? "Explicit" : "", track.artistNames, Self.spokenDuration(ms: track.durationMs)].filter { !$0.isEmpty }
        if let number { parts.insert("Track \(number)", at: 0) }
        return parts.joined(separator: ", ")
    }

    /// `3:07`, or `1:02:45` past an hour.
    static func formatDuration(ms: Int) -> String {
        let total = max(0, ms / 1000)
        if total >= 3600 {
            return String(format: "%d:%02d:%02d", total / 3600, total / 60 % 60, total % 60)
        }
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    static func spokenDuration(ms: Int) -> String {
        Duration.milliseconds(ms).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .wide))
    }
}

/// Makes a row a button for VoiceOver where it plays its song. Otherwise it's text: with neither,
/// the Mac leaves out its value ("Now playing").
private struct SpokenPlayAction: ViewModifier {
    let play: (() -> Void)?

    func body(content: Content) -> some View {
        if let play {
            content
                .accessibilityAddTraits(.isButton)
                .accessibilityAction(.default, play)
        } else {
            content.accessibilityAddTraits(.isStaticText)
        }
    }
}
