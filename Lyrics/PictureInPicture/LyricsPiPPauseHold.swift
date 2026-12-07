import Foundation

/// Holds back a pause asked for by the floating lyrics window, so closing the window doesn't
/// pause the song.
///
/// Picture in Picture treats its content as a video: the window's close button pauses it on the
/// way out, through the same request as the window's pause button. The window controls Spotify,
/// so that would pause the music. A pause from the window is therefore held for a moment, and
/// dropped if the window starts closing meanwhile; one asked for while it's already closing is
/// never taken. The window shows itself paused at once, so its own pause button still answers.
struct LyricsPiPPauseHold: Equatable {
    /// How long a pause from the window waits to see whether the window is closing.
    static let grace: Duration = .milliseconds(600)

    /// The pause waiting out the grace period, by request; `nil` when none is.
    private(set) var pending: Int?
    /// The window has started closing.
    private(set) var isClosing = false
    private var requests = 0

    /// A pause is waiting, so the window should show itself paused.
    var isPausePending: Bool {
        pending != nil
    }

    /// The window asked to pause. Returns the request to commit once the grace period is over,
    /// or `nil` when the window is closing and the pause is to be ignored.
    mutating func pauseRequested() -> Int? {
        guard !isClosing else { return nil }
        requests += 1
        pending = requests
        return requests
    }

    /// The window asked to play, so any pause still waiting is dropped.
    mutating func playRequested() {
        pending = nil
    }

    /// The window is going away: a pause still waiting was the close button's, not the person's.
    mutating func windowClosing() {
        isClosing = true
        pending = nil
    }

    /// The window came up (again), so its pauses count.
    mutating func windowOpened() {
        isClosing = false
        pending = nil
    }

    /// Whether `request` should pause the song now that its grace period is over: only if it's
    /// still the latest, nothing dropped it, and the window isn't closing.
    mutating func commit(_ request: Int) -> Bool {
        guard pending == request, !isClosing else { return false }
        pending = nil
        return true
    }
}
