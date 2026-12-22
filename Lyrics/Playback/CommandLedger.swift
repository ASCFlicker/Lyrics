import Foundation

/// How a playback command ended.
enum CommandOutcome {
    case accepted
    /// Spotify refused it, or it never got there.
    case refused
    /// No answer: Spotify may have done it or not.
    case unknown
    /// It was never sent, as something newer made it pointless.
    case dropped
}

/// Commands show as done before Spotify has answered. This keeps what's known without them
/// (`known`), and the ones on their way with what each changes, so when Spotify refuses one, what
/// to show is what's known plus the rest, whichever order they were tapped and answered in.
struct CommandLedger<State> {
    typealias Lane = CommandLanes.Lane

    private struct Entry {
        let id: Int
        let lane: Lane?
        let change: (inout State) -> Void
    }

    private var known: State?
    private var entries: [Entry] = []
    /// Kinds whose last command got no answer, so what Spotify has isn't known.
    private var unsure: Set<Lane> = []

    /// A command is on its way. `shown` is what was up before it. One without a lane, such as a
    /// skip, starts something else, so once it's done nothing from before counts.
    mutating func send(_ id: Int, in lane: Lane?, shown: State, change: @escaping (inout State) -> Void = { _ in }) {
        if entries.isEmpty {
            known = shown
            unsure = []
        }
        entries.append(Entry(id: id, lane: lane, change: change))
    }

    /// The command ended. Returns what to show instead if that has to change: when it was refused
    /// and what Spotify has is known.
    mutating func end(_ id: Int, _ outcome: CommandOutcome) -> State? {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return nil }
        let entry = entries.remove(at: index)
        switch outcome {
        case .accepted, .unknown:
            guard let lane = entry.lane else {
                known = nil
                return nil
            }
            // Without an answer it has most likely been done, but don't count on it: another of
            // its kind that's refused leaves things as they are, for the next poll to tell.
            if var state = known {
                entry.change(&state)
                known = state
            }
            if outcome == .accepted {
                unsure.remove(lane)
            } else {
                unsure.insert(lane)
            }
            return nil
        case .refused:
            if let lane = entry.lane, unsure.contains(lane) { return nil }
            guard var state = known else { return nil }
            for entry in entries { entry.change(&state) }
            return state
        case .dropped:
            return nil
        }
    }

    /// Something else plays now, or nobody's signed in: commands from before no longer matter.
    mutating func forget() {
        known = nil
        entries = []
        unsure = []
    }
}

/// Where the song is: a position and when it was true, to count on from while it plays.
struct SongPosition: Equatable {
    var isPlaying: Bool
    var positionMs: Int
    var date: Date
    /// When the app went off screen, if the position hasn't been confirmed since. The song may
    /// have been paused, skipped or sought meanwhile, and counting on across that gap raced the
    /// lyrics to the song's end and back. So it stops at the last moment it was known.
    var backgroundedAt: Date?

    func position(at now: Date, durationMs: Int?) -> Int {
        guard isPlaying else { return positionMs }
        let end = backgroundedAt.map { min(now, max($0, date)) } ?? now
        let value = max(0, positionMs + Int(end.timeIntervalSince(date) * 1000))
        return durationMs.map { min(value, $0) } ?? value
    }

    /// The position is known as of `now` from here on.
    mutating func set(isPlaying: Bool? = nil, positionMs: Int, at now: Date) {
        self.positionMs = positionMs
        self.isPlaying = isPlaying ?? self.isPlaying
        date = now
        backgroundedAt = nil
    }
}
