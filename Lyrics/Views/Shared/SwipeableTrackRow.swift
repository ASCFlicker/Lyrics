import SwiftUI

/// Which swipes a row offers, each edge's actions listed from the edge in. A long swipe from
/// the left runs the first one; from the right, only when it's Like
/// (`allowsFullTrailingSwipe`).
struct RowSwipes: Equatable {
    enum Action: Equatable {
        /// Add to the end of Spotify's queue, which takes songs and episodes but not local
        /// files.
        case queue
        /// Add to Liked Songs.
        case like
        /// Remove from the playlist.
        case remove
    }

    var leading: [Action] = []
    var trailing: [Action] = []

    /// A long swipe from the right runs its first action only when that's Like, as in Search.
    /// It never removes: a long swipe made to like a song mustn't take it out of the playlist.
    var allowsFullTrailingSwipe: Bool {
        trailing.first == .like
    }

    /// A song: from the left, queue it; from the right, like it (where it can be liked and the
    /// list offers it), then remove it (where the list allows). A local file offers neither
    /// Queue nor Like: Spotify's queue and Liked Songs take only songs it has.
    @MainActor static func song(_ track: Track, offersLike: Bool = true, canRemove: Bool = false) -> RowSwipes {
        let spotifyHasIt = SongQuickActions.canLike(track)
        var trailing: [Action] = []
        if offersLike, spotifyHasIt { trailing.append(.like) }
        if canRemove { trailing.append(.remove) }
        return RowSwipes(leading: spotifyHasIt ? [.queue] : [], trailing: trailing)
    }

    /// The list's edit mode, as the row sees it.
    enum EditState {
        case off
        /// SwiftUI may put a list in a temporary edit mode for as long as an ordinary swipe
        /// lasts: that's not the Edit button's mode, and the swipe keeps all its actions.
        case transient
        /// The Edit button's mode.
        case on
    }

    /// What's left while the list is in Edit mode. There, tapping a row's red (−) button opens
    /// its right edge, with the edge button where Delete sits in other lists, so Like steps
    /// aside: that button mustn't add the song to Liked Songs instead of removing it.
    func whileEditing(_ state: EditState) -> RowSwipes {
        guard state == .on else { return self }
        return RowSwipes(leading: leading, trailing: trailing.filter { $0 != .like })
    }

    /// A podcast episode: queue it, or remove it where the list allows. Episodes aren't songs,
    /// so they don't go in Liked Songs.
    @MainActor static func episode(canRemove: Bool = false) -> RowSwipes {
        RowSwipes(leading: [.queue], trailing: canRemove ? [.remove] : [])
    }

    /// An entry of a playlist page. Songs Spotify no longer has offer nothing, and neither do
    /// local files: the Web API can't queue, like or remove them.
    @MainActor static func playlistEntry(_ item: PlaylistItem, canEditSongs: Bool) -> RowSwipes {
        let canRemove = canEditSongs && item.removableURI != nil
        switch item.item {
        case .track(let track): return song(track, canRemove: canRemove)
        case .episode: return episode(canRemove: canRemove)
        case nil: return RowSwipes()
        }
    }
}

/// A `TrackRow` with Search's swipes, for any list of songs: from the left to add the song to
/// the queue, from the right to add it to Liked Songs, each with a haptic for how it went and
/// a toast from `PlayService`. Both are also in the row's context menu, for the Mac.
///
/// `moreTrailing` adds buttons after Like on the right (a playlist's Remove). They go in the
/// same swipe because a row takes one set of actions per edge.
struct SwipeableTrackRow<MoreTrailing: View>: View {
    let track: Track
    /// Shown in place of the artwork, as on an album page.
    var number: Int? = nil
    /// Marks the row of the song that's playing.
    var isPlaying = false
    /// False in Liked Songs, where every song is liked already.
    var offersLike = true
    /// Marks songs that are in Liked Songs already, as Search does.
    var showsLiked = false
    /// Runs before playing, queueing or liking (Search remembers the search).
    var onUse: () -> Void = {}
    /// See `TrackRow.showsCurrentTrack`.
    var showsCurrentTrack = true
    let onPlay: () -> Void
    /// Moving and removing a song held in the queue's Up Next list, from the menu and VoiceOver.
    var queueEditing: TrackRow.QueueEditing? = nil
    @ViewBuilder var moreTrailing: () -> MoreTrailing

    @ObservedObject private var library = LibraryStore.shared
    /// Bumped when a swipe action works or fails, for the haptic.
    @State private var successes = 0
    @State private var failures = 0
    #if os(iOS)
    @Environment(\.editMode) private var editMode
    #endif

    /// Whether the list is in Edit mode (a playlist's Edit button), where the right edge keeps
    /// only Remove (`RowSwipes.whileEditing`).
    private var editState: RowSwipes.EditState {
        #if os(iOS)
        switch editMode?.wrappedValue {
        case .active: .on
        case .transient: .transient
        default: .off
        }
        #else
        .off
        #endif
    }

    var body: some View {
        let swipes = RowSwipes.song(track, offersLike: offersLike)
        // The menu keeps Like while editing; only the edge the (−) button opens loses it.
        let edges = swipes.whileEditing(editState)
        let isLiked = library.savedState(for: track.playURI) == true
        TrackRow(
            track: track,
            number: number,
            isPlaying: isPlaying,
            showsCurrentTrack: showsCurrentTrack,
            onPlay: {
                onUse()
                onPlay()
            },
            onQueue: queue,
            onLike: swipes.trailing.contains(.like) ? like : nil,
            isLiked: showsLiked && isLiked,
            queueEditing: queueEditing
        )
        .swipeActions(edge: .leading) {
            if edges.leading.contains(.queue) {
                Button(action: queue) {
                    Label("Queue", systemImage: "text.line.last.and.arrowtriangle.forward")
                        .accessibilityLabel("Add to Queue")
                }
                .tint(.indigo)
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: edges.allowsFullTrailingSwipe) {
            if edges.trailing.contains(.like) {
                Button(action: like) {
                    Label(isLiked ? "Liked" : "Like", systemImage: isLiked ? "heart.fill" : "heart")
                        .accessibilityLabel(isLiked ? "Liked" : "Add to Liked Songs")
                }
                .tint(.pink)
            }
            moreTrailing()
        }
        .sensoryFeedback(.success, trigger: successes)
        .sensoryFeedback(.error, trigger: failures)
    }

    private func queue() {
        onUse()
        Task {
            let queued = await SongQuickActions().queue(track)
            if queued { successes += 1 } else { failures += 1 }
        }
    }

    private func like() {
        onUse()
        Task {
            switch await SongQuickActions().like(track) {
            case .added, .alreadyLiked: successes += 1
            case .failed: failures += 1
            }
        }
    }
}

extension SwipeableTrackRow where MoreTrailing == EmptyView {
    init(
        track: Track,
        number: Int? = nil,
        isPlaying: Bool = false,
        offersLike: Bool = true,
        showsLiked: Bool = false,
        onUse: @escaping () -> Void = {},
        showsCurrentTrack: Bool = true,
        onPlay: @escaping () -> Void
    ) {
        self.init(
            track: track,
            number: number,
            isPlaying: isPlaying,
            offersLike: offersLike,
            showsLiked: showsLiked,
            onUse: onUse,
            showsCurrentTrack: showsCurrentTrack,
            onPlay: onPlay,
            moreTrailing: { EmptyView() }
        )
    }
}
