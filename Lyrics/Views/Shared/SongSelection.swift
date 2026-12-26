import SwiftUI

/// How a song's row or card shows its place in playback.
enum SongRowState: Equatable {
    case idle
    /// Just tapped, and not playing yet.
    case selected
    /// The song Spotify has loaded.
    case playing, paused

    var isHighlighted: Bool { self != .idle }

    /// Shown with the highlight, so it isn't told by shade alone.
    var symbol: String? {
        switch self {
        case .idle: nil
        case .selected: "play.fill"
        case .playing: "speaker.wave.2.fill"
        case .paused: "speaker.fill"
        }
    }

    /// What VoiceOver adds to the song, besides that it's selected.
    var accessibilityValue: String {
        switch self {
        case .idle: ""
        case .selected: "Starting"
        case .playing: "Now playing"
        case .paused: "Paused"
        }
    }
}

/// The song or podcast episode just picked and the song playing, for every list of them. A tap
/// highlights its row at once, as Spotify can take seconds to start a song and more to report it;
/// the highlight goes when the song starts, fails to, or never turns up. `AppShell` feeds it
/// (`SongSelectionUpdates`).
///
/// An episode only ever shows as picked: Spotify says that one is playing, but not which.
@MainActor
@Observable
final class SongSelection {
    struct Selection: Equatable {
        /// As its list has it: Spotify may play a song under another ID, when that copy isn't
        /// available where the user is.
        let item: PlayableItem
        /// The row tapped, and its page (nil for a section's first page, and the queue).
        let row: UUID
        let page: AppRoute?
        /// False once that row is off screen or shows something else.
        var isRowShowing = true

        /// Whether another row of the song shows the pick too: one on another page does, but not
        /// another copy on the same page, unless the row tapped is gone.
        func isShown(by row: UUID, on page: AppRoute?) -> Bool {
            row == self.row || page != self.page || !isRowShowing
        }
    }

    private(set) var selected: Selection?
    private(set) var current: Track?
    private(set) var isPlaying = false
    /// The pick that started `current`, which tells the copy playing from others in its playlist:
    /// Spotify doesn't. `nil` when it started some other way, and all of them show it.
    private var started: Selection?

    @ObservationIgnored private var expiry: Task<Void, Never>?
    private let hold: Duration
    private let overtakenHold: Duration
    private let repeatHold: Duration

    /// - Parameters:
    ///   - hold: How long a song has to start.
    ///   - overtakenHold: The same once another song has started instead, which may be an earlier
    ///     tap's, with this one still to come, or may have replaced it.
    ///   - repeatHold: How long picking the song already playing shows, or an episode during
    ///     another, as nothing reports that it started.
    init(hold: Duration = .seconds(30), overtakenHold: Duration = .seconds(10), repeatHold: Duration = .seconds(2)) {
        self.hold = hold
        self.overtakenHold = overtakenHold
        self.repeatHold = repeatHold
    }

    /// `row` was tapped to play `item`. Call it before playing.
    func select(_ item: PlayableItem, row: UUID, on page: AppRoute? = nil) {
        let isWaiting = selected != nil
        selected = Selection(item: item, row: row, page: page)
        let time = switch item {
        case .track where isPlaying && isCurrent(item): isWaiting ? overtakenHold : repeatHold
        // An episode is on already, and nothing tells one from the next.
        case .episode where isPlaying && current == nil: repeatHold
        default: hold
        }
        expire(after: time)
    }

    /// The song didn't start, or the lists belong to another account now.
    func clearSelection() {
        expiry?.cancel()
        expiry = nil
        selected = nil
    }

    /// `row` shows `item` now, or nothing once it's off screen. A list that tells its rows apart
    /// by position gives them other songs when it changes.
    func row(_ row: UUID, shows item: PlayableItem?) {
        func isShowing(_ pick: Selection) -> Bool { item.map { Self.isSame($0, pick.item) } ?? false }
        if let selected, selected.row == row { self.selected?.isRowShowing = isShowing(selected) }
        if let started, started.row == row { self.started?.isRowShowing = isShowing(started) }
    }

    /// What Spotify has loaded, whenever it changes. For an episode that's no song, playing.
    func update(current track: Track?, isPlaying: Bool) {
        let resumed = isPlaying && !self.isPlaying
        if self.isPlaying != isPlaying { self.isPlaying = isPlaying }
        let changed = switch (current, track) {
        case (nil, nil): false
        case (let old?, let new?): !Self.isSame(old, new)
        default: true
        }
        if changed {
            current = track
            started = nil
        }
        guard changed || resumed, let selected else { return }
        switch (selected.item, track) {
        case (.track(let picked), let track?) where Self.isSame(picked, track) || Self.isSameRecording(picked, track):
            started = selected
            clearSelection()
        case (.episode, nil) where isPlaying:
            clearSelection()
        case (_, .some) where changed:
            expire(after: overtakenHold)
        default:
            break
        }
    }

    private func isCurrent(_ item: PlayableItem) -> Bool {
        [current.map(PlayableItem.track), started?.item].contains { $0.map { Self.isSame($0, item) } ?? false }
    }

    /// - Parameters:
    ///   - showsCurrent: False for songs still to come, which aren't the one playing even when
    ///     they're the same song.
    ///   - isKnownCurrent: The screen knows this is the song playing.
    func state(of item: PlayableItem, row: UUID, on page: AppRoute? = nil, showsCurrent: Bool = true, isKnownCurrent: Bool = false) -> SongRowState {
        let isLoaded = isKnownCurrent
            || (showsCurrent && isCurrent(item) && started?.isShown(by: row, on: page) != false)
        // Until the shell has said what's loaded, a screen that knows better is believed.
        if isLoaded, isPlaying || current == nil { return .playing }
        // Before paused, as picking the paused song starts it again.
        if let selected, Self.isSame(selected.item, item),
           showsCurrent ? selected.isShown(by: row, on: page) : selected.row == row {
            return .selected
        }
        return isLoaded ? .paused : .idle
    }

    private func expire(after time: Duration) {
        expiry?.cancel()
        expiry = Task { [weak self] in
            try? await Task.sleep(for: time)
            guard !Task.isCancelled else { return }
            self?.selectionExpired()
        }
    }

    private func selectionExpired() {
        // The song was playing already, and nothing went wrong: it plays from this row now.
        if let selected, isPlaying, isCurrent(selected.item) { started = selected }
        clearSelection()
    }

    private static func isSame(_ a: PlayableItem, _ b: PlayableItem) -> Bool {
        if case .track(let a) = a, case .track(let b) = b { return isSame(a, b) }
        return a.uri == b.uri
    }

    private static func isSame(_ a: Track, _ b: Track) -> Bool {
        a.id == b.id || a.playURI == b.playURI
    }

    private static func isSameRecording(_ a: Track, _ b: Track) -> Bool {
        !a.name.isEmpty && a.name == b.name && a.artistNames == b.artistNames && abs(a.durationMs - b.durationMs) <= 2000
    }
}

/// Puts the selection in the environment and keeps it up to date with playback.
struct SongSelectionUpdates: ViewModifier {
    let selection: SongSelection
    let track: Track?
    let isPlaying: Bool
    /// Another sign-in may be another account.
    let signIn: Int
    var playService = PlayService.shared

    private struct NowPlaying: Equatable {
        let track: Track?
        let isPlaying: Bool
    }

    /// How `PlayService`'s messages about other things start: a failed like, playlist change or
    /// hand-off from Up Next says nothing of the song picked.
    private static let otherFailures = [
        "Couldn't add to Liked Songs",
        "Local files can't be added to Liked Songs",
        "Couldn't refresh the playlist",
        "Couldn't change ",
        "Couldn't give Spotify your next song",
        "Spotify couldn't queue "
    ]

    func body(content: Content) -> some View {
        content
            .environment(selection)
            .onChange(of: NowPlaying(track: track, isPlaying: isPlaying), initial: true) { _, now in
                selection.update(current: now.track, isPlaying: now.isPlaying)
            }
            // Closing the device picker ends here too, as there's then nothing to play on.
            .onReceive(playService.$errorMessage) { message in
                guard let message, !Self.otherFailures.contains(where: message.hasPrefix) else { return }
                // A queued song that can't start in its playlist is tried on its own straight
                // after, which takes the message back, so look once that has had its turn.
                Task { @MainActor in
                    if playService.errorMessage != nil { selection.clearSelection() }
                }
            }
            .onChange(of: signIn) { selection.clearSelection() }
    }
}

// MARK: Looks

/// The symbol for a song that's starting or playing. Give it a font.
struct SongCue: View {
    let state: SongRowState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if let symbol = state.symbol {
            Image(systemName: symbol)
                .symbolEffect(.variableColor.iterative, isActive: state == .playing && !reduceMotion)
                .foregroundStyle(.white)
                .accessibilityHidden(true)
        }
    }
}

/// The symbol over a row's cover, shaded so it shows on any.
struct SongCoverCue: View {
    let state: SongRowState

    var body: some View {
        if state.isHighlighted {
            RoundedRectangle(cornerRadius: PlayerStyle.thumbnailRadius)
                .fill(.black.opacity(0.55))
                .overlay {
                    SongCue(state: state)
                        .font(.system(size: 17, weight: .semibold))
                }
        }
    }
}

/// The fill behind a highlighted song. With Increase Contrast an outline does more of the work,
/// as a brighter fill would take contrast from the text.
struct SongHighlight: View {
    let state: SongRowState
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: PlayerStyle.coverRadius + 2, style: .continuous)
        shape
            .fill(.white.opacity(fill))
            .overlay { shape.strokeBorder(.white.opacity(outline), lineWidth: 1) }
            .animation(Self.animation(to: state, reduceMotion: reduceMotion), value: state)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    /// A tap shows at once; only a highlight that goes fades.
    static func animation(to state: SongRowState, reduceMotion: Bool) -> Animation? {
        state.isHighlighted || reduceMotion ? nil : .easeOut(duration: 0.12)
    }

    private var fill: Double {
        switch state {
        case .idle: 0
        case .selected: contrast == .increased ? 0.08 : 0.2
        case .playing, .paused: contrast == .increased ? 0.06 : 0.12
        }
    }

    private var outline: Double {
        switch state {
        case .idle: 0
        case .selected: contrast == .increased ? 0.9 : 0.3
        case .playing, .paused: contrast == .increased ? 0.7 : 0
        }
    }
}

extension View {
    /// Keeps `selection` told of the song or episode this row shows.
    func songRow(_ row: UUID, shows item: PlayableItem, in selection: SongSelection?) -> some View {
        onAppear { selection?.row(row, shows: item) }
            .onChange(of: item.uri) { selection?.row(row, shows: item) }
            .onDisappear { selection?.row(row, shows: nil) }
    }

    /// Highlights a song's row or card, reaching `outset` past it without moving it, and tells
    /// VoiceOver. Put it on the row's own accessibility element.
    func songHighlight(_ state: SongRowState, outset: CGSize) -> some View {
        // Before the background, so these go on that element and not on a view around it.
        accessibilityValue(state.accessibilityValue)
            .accessibilityAddTraits(state.isHighlighted ? .isSelected : [])
            .background {
                SongHighlight(state: state)
                    .padding(.horizontal, -outset.width)
                    .padding(.vertical, -outset.height)
            }
    }
}
