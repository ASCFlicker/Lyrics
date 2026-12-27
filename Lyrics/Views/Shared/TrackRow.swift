import SwiftUI

/// A song in a list: artwork (or its number on an album), title and artists. Tapping it
/// highlights it at once (`SongSelection`) and runs `onPlay`, which the screen sets to play it in
/// the right context through `PlayService`.
/// Its menu, from the … at its end or a long press, adds Add to Queue and links to the album and
/// artists, Add to Liked Songs where the screen offers it (Search), and moving and removing a song
/// the queue holds.
struct TrackRow: View {
    let track: Track
    /// Shown in place of the artwork, as on an album page.
    var number: Int? = nil
    /// Who the album page around it is by. The row leaves its artists out when they're the same.
    var albumArtists: String? = nil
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
    /// Known to be in Liked Songs: a small heart says so, where that isn't true of the whole list.
    var isLiked = false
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

    @Environment(SongSelection.self) private var selection: SongSelection?
    @Environment(\.appRoute) private var page
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.ink) private var ink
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
        let secondary = PlayerStyle.secondary(ink, state.isHighlighted ? .increased : contrast)
        let name = SongName(track.name)
        // The listener's own notes on a page's songs, as in the margin of a book.
        let kept = page == nil ? [] : KeptLines.shared.lines(of: track)
        VStack(alignment: .leading, spacing: number == nil ? 6 : 0) {
            layout {
                leading(state, secondary: secondary)
                VStack(alignment: .leading, spacing: PlayerStyle.metadataGap) {
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        if number == nil { SongNameCue(state: state) }
                        Text(name.title)
                            .font(number != nil || page != nil ? PlayerStyle.entryTitle : PlayerStyle.songTitle)
                            .foregroundStyle(state.isHighlighted ? ink : .white.opacity(0.94))
                            .lineLimit(isStacked ? nil : 2)
                        if track.explicit {
                            Image(systemName: "e.square.fill")
                                .font(.caption)
                                .foregroundStyle(secondary)
                        }
                    }
                    let artists = track.artistNames == albumArtists ? "" : track.artistNames
                    let small = [name.note, artists].compactMap(\.self).filter { !$0.isEmpty }.joined(separator: " · ")
                    if !small.isEmpty {
                        Text(small)
                            .font(PlayerStyle.subtitle)
                            .foregroundStyle(secondary)
                            .lineLimit(isStacked ? nil : 1)
                    }
                }
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                // A title on two lines keeps off the lines between an album's songs.
                .padding(.vertical, number == nil ? 0 : 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
                HStack(spacing: 0) {
                    Image(systemName: "heart.fill")
                        .font(.footnote)
                        .foregroundStyle(secondary)
                        // Spotify says which songs are liked a moment after the songs come.
                        .opacity(isLiked ? 1 : 0)
                        .animation(.easeOut(duration: 0.25), value: isLiked)
                    RowMenuButton(color: secondary) { menu }
                }
            }
            .frame(minHeight: PlayerStyle.rowArtworkSide)
            if !kept.isEmpty {
                KeptLinesOfSong(lines: kept)
                    .padding(.leading, isStacked ? 0 : PlayerStyle.artworkGap + (number == nil ? PlayerStyle.rowArtworkSide : 28))
                    .padding(.bottom, 2)
            }
        }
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
            ForEach(kept) { line in
                Button("Play from “\(line.text)”", action: line.play)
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

    /// The number, with the symbol for a song that's starting or playing in its place, or the cover.
    @ViewBuilder
    private func leading(_ state: SongRowState, secondary: Color) -> some View {
        if let number {
            Text("\(number)")
                .font(PlayerStyle.subtitle.monospacedDigit())
                .foregroundStyle(secondary)
                .opacity(state.isHighlighted ? 0 : 1)
                .frame(minWidth: 28)
                .overlay {
                    SongCue(state: state, color: ink)
                        .font(.subheadline.weight(.semibold))
                }
        } else {
            ArtworkView(
                url: track.artworkURL(fitting: PlayerStyle.rowArtworkSide),
                standIn: ArtworkCache.standIn(for: track.album.images),
                cornerRadius: PlayerStyle.thumbnailRadius,
                cache: .rowThumbnails
            ) {
                LibraryArtwork(id: track.id, symbol: "music.note")
            }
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
            Section(Self.formatDuration(ms: track.durationMs)) {
                Button("Play", systemImage: "play.fill", action: play)
            }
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
        SongLinks(track: track)
        if let remove = queueEditing?.remove {
            // Destructive items go last.
            Divider()
            Button("Remove from Queue", systemImage: "minus.circle", role: .destructive, action: remove)
        }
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
        var parts = [track.name, track.explicit ? "Explicit" : "", track.artistNames, Self.spokenDuration(ms: track.durationMs), isLiked ? "Liked" : ""].filter { !$0.isEmpty }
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

/// A song's name, and what Spotify adds after it: "Neon", "Live at the Nokia Theatre".
struct SongName: Equatable {
    let title: String
    let note: String?

    private static let additions = /\b(live|remaster(ed)?|feat\.?|ft\.?|with|version|edit|mix|remix|acoustic|demo|mono|stereo|bonus|deluxe|session|instrumental|recorded|from)\b/
        .ignoresCase()

    init(_ name: String) {
        var parts: (String, String)?
        if let dash = name.range(of: " - ") {
            parts = (String(name[..<dash.lowerBound]), String(name[dash.upperBound...]))
        } else if name.hasSuffix(")"), let open = name.range(of: " (") {
            parts = (String(name[..<open.lowerBound]), String(name[open.upperBound...].dropLast()))
        }
        // Only what's surely not part of the name.
        if let parts, !parts.0.isEmpty, parts.1.contains(Self.additions) {
            (title, note) = (parts.0, parts.1)
        } else {
            (title, note) = (name, nil)
        }
    }
}

/// The menu items that open a song's album and its artists' pages.
struct SongLinks: View {
    let track: Track
    @Environment(AppNavigation.self) private var navigation: AppNavigation?

    var body: some View {
        if let album = NowPlayingLinks.albumRoute(for: track) {
            Button("Go to Album", systemImage: "square.stack") { navigation?.open(album) }
        }
        let artists = NowPlayingLinks.artistRoutes(for: track)
        if artists.count == 1 {
            Button("Go to Artist", systemImage: "music.microphone") { navigation?.open(artists[0].route) }
        } else if artists.count > 1 {
            Menu("Go to Artist", systemImage: "music.microphone") {
                ForEach(artists, id: \.route) { artist in
                    Button(artist.name) { navigation?.open(artist.route) }
                }
            }
        }
    }
}

/// The … at the end of a song's or episode's row, with the menu a long press on it opens too.
struct RowMenuButton<Items: View>: View {
    let color: Color
    @ViewBuilder let items: Items

    var body: some View {
        Menu {
            items
        } label: {
            Image(systemName: "ellipsis")
                .font(.body.weight(.semibold))
                .foregroundStyle(color)
                .frame(width: 44, height: PlayerStyle.rowArtworkSide)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        // The row speaks for itself, and has this menu as its own.
        .accessibilityHidden(true)
        // The dots line up with the edge of the page, not the room around them.
        .padding(.trailing, -12)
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

extension View {
    /// Asks which of a page's first songs are liked, and sets `isReady` once that's known, so that
    /// they come in with their hearts; or after a moment, as a slow answer shouldn't keep them.
    /// `uris` is nil until the songs have loaded.
    func loadsLikes(of uris: [String]?, isReady: Binding<Bool>) -> some View {
        task(id: uris) {
            guard let uris else { return }
            await SongQuickActions.checkLikes(uris)
            if !Task.isCancelled { isReady.wrappedValue = true }
        }
        .task(id: uris == nil) {
            guard uris != nil, !isReady.wrappedValue else { return }
            try? await Task.sleep(for: SongQuickActions.likesPatience)
            if !Task.isCancelled { isReady.wrappedValue = true }
        }
    }
}
