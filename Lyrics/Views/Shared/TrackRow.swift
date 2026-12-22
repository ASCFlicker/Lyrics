import SwiftUI

/// A song in a list: artwork (or its number on an album), title, artists and length. Tapping it
/// runs `onPlay`, which the screen sets to play it in the right context through `PlayService`.
/// Its context menu adds Add to Queue and links to the album and artists, Add to Liked Songs
/// where the screen offers it (Search), and moving and removing a song the queue holds.
struct TrackRow: View {
    let track: Track
    /// Shown in place of the artwork, as on an album page.
    var number: Int? = nil
    /// Marks the row of the song that's playing.
    var isPlaying = false
    let onPlay: () -> Void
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

    var body: some View {
        HStack(spacing: 12) {
            leading
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(track.name)
                        .font(.body)
                        .foregroundStyle(isPlaying ? Color.accentColor : .primary)
                        .lineLimit(1)
                    if track.explicit {
                        Image(systemName: "e.square.fill")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("Explicit")
                    }
                }
                Text(track.artistNames)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Text(Self.formatDuration(ms: track.durationMs))
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .contentShape(.rect)
        // A tap rather than a Button: a Button also fires when a sideways swipe lets go inside
        // the row, so swiping a song in Liked Songs or on an album (as one does in Search to
        // queue it) would play it instead.
        .onTapGesture(perform: onPlay)
        .contextMenu { menu }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(.default, onPlay)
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
    }

    @ViewBuilder
    private var leading: some View {
        if let number {
            Text("\(number)")
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(minWidth: 28)
        } else {
            ArtworkView(url: track.artworkURL(fitting: 44), cornerRadius: 4)
                .frame(width: 44, height: 44)
        }
    }

    @ViewBuilder
    private var menu: some View {
        Button("Play", systemImage: "play.fill", action: onPlay)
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
        // Feature 4 (Playlists) fills this in; it shows nothing until then.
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
        var parts = [track.name, track.artistNames, Self.spokenDuration(ms: track.durationMs)].filter { !$0.isEmpty }
        if let number { parts.insert("Track \(number)", at: 0) }
        if isPlaying { parts.append("Playing") }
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
