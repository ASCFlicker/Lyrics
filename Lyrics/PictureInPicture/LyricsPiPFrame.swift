import Foundation

/// What the floating lyrics window shows at one moment: the song, and the line being sung with
/// the ones either side of it. Kept free of UIKit and AVKit so the iPhone's Picture in Picture
/// window and a later Mac mini-window can draw the same thing.
struct LyricsPiPFrame: Equatable {
    struct Line: Equatable {
        var text: String
        /// Shown under the line when romanization is on.
        var romanized: String?
        /// Shown under the line (and its romanization) when translation is on.
        var translated: String?
    }

    enum Content: Equatable {
        /// `current` is empty in the intro and the outro, where nothing is being sung.
        case lyrics(previous: String?, current: [Line], next: String?)
        /// A long gap before `next`, counted down with dots. `step` runs from 0 to
        /// `LyricsPiPFrame.breakSteps` as the break goes by.
        case instrumental(previous: String?, next: String, step: Int)
        case message(String)
    }

    /// How finely the break dots fill. Each dot brightens in `breakSteps / dotCount` steps, so a
    /// four-second break (the shortest that shows dots) redraws six times a second at most.
    static let breakSteps = 24
    static let dotCount = 3

    var title: String
    var artist: String
    var content: Content
    var isPlaying: Bool
    /// The album art the window's background is made from.
    var artworkURL: URL? = nil
    /// Lines after the next one, for a window tall enough to show them (the Mac's). Empty
    /// unless asked for.
    var later: [String] = []
    /// Where in the song the first line shown as sung is. In a run of the same line, only this
    /// tells one from the next.
    var lineIndex: Int?

    /// The frame for this playback state. `current` and `instrumentalBreak` are the
    /// coordinator's: the lines being sung (empty between lines, positioned at the next one) and
    /// the long break being played through, if any.
    static func make(
        track: Track?,
        lines: [LyricLine],
        current: Range<Int>,
        instrumentalBreak: InstrumentalBreak?,
        progressMs: Int,
        isPlaying: Bool,
        romanizedLines: [Int: String] = [:],
        translatedLines: [Int: String] = [:],
        lyricsStatus: String? = nil,
        playerStatus: String? = nil,
        laterLines: Int = 0
    ) -> LyricsPiPFrame {
        guard let track else {
            return LyricsPiPFrame(title: "", artist: "", content: .message(playerStatus ?? "Nothing playing"), isPlaying: false)
        }
        let artist = track.artists.map(\.name).joined(separator: ", ")
        func frame(_ content: Content, line: Int? = nil, laterFrom start: Int? = nil) -> LyricsPiPFrame {
            var later: [String] = []
            if let start, laterLines > 0, start < lines.count {
                later = lines[start..<min(lines.count, start + laterLines)].map(\.text)
            }
            return LyricsPiPFrame(title: track.name, artist: artist, content: content, isPlaying: isPlaying, artworkURL: track.artworkURL, later: later, lineIndex: line)
        }

        guard !lines.isEmpty else {
            return frame(.message(lyricsStatus ?? "No lyrics"))
        }
        guard lines[0].isSynced else {
            // Plain lyrics have no timing, so there's no line to follow.
            return frame(.message("These lyrics aren't synced"))
        }

        func line(_ index: Int) -> Line {
            Line(text: lines[index].text, romanized: romanizedLines[lines[index].id], translated: translatedLines[lines[index].id])
        }
        func text(_ index: Int) -> String? {
            lines.indices.contains(index) ? lines[index].text : nil
        }

        if !current.isEmpty {
            let sung = current.clamped(to: lines.indices)
            return frame(.lyrics(previous: text(sung.lowerBound - 1), current: sung.map(line), next: text(sung.upperBound)), line: sung.lowerBound, laterFrom: sung.upperBound + 1)
        }

        let next = current.lowerBound
        if let pause = instrumentalBreak, pause.nextIndex == next, lines.indices.contains(next) {
            let step = breakStep(progressMs: progressMs, start: pause.start, end: pause.end)
            return frame(.instrumental(previous: text(next - 1), next: lines[next].text, step: step), laterFrom: next + 1)
        }
        if next >= lines.count {
            // The outro: the last line has ended.
            return frame(.lyrics(previous: lines.last?.text, current: [], next: nil))
        }
        if next == 0 {
            // A short intro, too short for dots.
            return frame(.lyrics(previous: nil, current: [], next: lines[0].text), laterFrom: 1)
        }
        // A breath between lines, too short for dots: the line just sung stays up rather than
        // the window flashing empty, along with any lines sung at the same time as it.
        let time = lines[next - 1].time
        let start = lines[..<next].lastIndex { $0.time != time }.map { $0 + 1 } ?? 0
        return frame(.lyrics(previous: text(start - 1), current: (start..<next).map(line), next: lines[next].text), line: start, laterFrom: next + 1)
    }

    /// How far through the break `progressMs` is, from 0 to `breakSteps`.
    static func breakStep(progressMs: Int, start: TimeInterval, end: TimeInterval) -> Int {
        guard end > start else { return breakSteps }
        let fraction = (Double(progressMs) / 1000 - start) / (end - start)
        return min(breakSteps, max(0, Int(fraction * Double(breakSteps))))
    }

    /// How lit each break dot is, from 0 to 1, for `step`.
    static func dotLevels(step: Int) -> [Double] {
        let perDot = Double(breakSteps) / Double(dotCount)
        return (0..<dotCount).map { dot in
            min(1, max(0, (Double(step) - Double(dot) * perDot) / perDot))
        }
    }
}

/// Decides what the floating window draws on each tick. Picture in Picture keeps showing the
/// last frame it was given, so at rest a frame is only drawn when what it shows changes, plus a
/// slow heartbeat that sends the last one again in case the system dropped it (it can after the
/// window is resized or the app is interrupted). Changes play as short transitions, drawn on
/// every tick until they end.
struct LyricsPiPAnimator {
    /// What's on screen: the frame, and the album art its background was made from (nil while
    /// there's no background for it yet).
    struct Shown: Equatable {
        var frame: LyricsPiPFrame
        var backdrop: URL?
    }

    enum Step: Equatable {
        /// Nothing to draw.
        case wait
        /// Send the last image again.
        case resend
        case draw(Shown)
        /// A transition partway through, `progress` eased from 0 to 1.
        case animate(LyricsPiPTransition, from: URL?, to: Shown, progress: Double)
    }

    static let heartbeat: TimeInterval = 2

    var reduceMotion = false
    /// Whether changes play as transitions. Off while nobody can see the window: each change is
    /// then drawn once, as it looks when it's settled.
    var animates = true
    private(set) var shown: Shown?
    private(set) var transition: LyricsPiPTransition?
    private var transitionFrom: URL?
    private var transitionTo: Shown?
    private var lastDrawAt: Date?

    var isAnimating: Bool { transition != nil }

    /// What to draw at `now` to show `target`. `force` draws even if nothing changed, for a
    /// resized window.
    mutating func step(to target: Shown, at now: Date, force: Bool = false) -> Step {
        if !animates, transition != nil {
            // Cut short: draw the target afresh over the half-finished picture.
            reset()
        }
        if animates, transition == nil, let shown, target != shown {
            // Only the background changed when the frame didn't: the art finished loading.
            let kind = target.frame == shown.frame
                ? .crossfade
                : LyricsPiPTransition.kind(from: shown.frame, to: target.frame, reduceMotion: reduceMotion)
            if kind != .instant {
                transition = LyricsPiPTransition(from: shown.frame, to: target.frame, kind: kind, start: now)
                transitionFrom = shown.backdrop
                transitionTo = target
            }
        }
        if let transition, let transitionTo {
            // A change while it plays (a quick skip, say) waits for it to end, then plays too.
            lastDrawAt = now
            if transition.isFinished(at: now) {
                self.transition = nil
                self.transitionFrom = nil
                self.transitionTo = nil
                shown = transitionTo
                return .draw(transitionTo)
            }
            return .animate(transition, from: transitionFrom, to: transitionTo, progress: transition.progress(at: now))
        }
        if force || shown != target {
            shown = target
            lastDrawAt = now
            return .draw(target)
        }
        if let lastDrawAt, now.timeIntervalSince(lastDrawAt) >= Self.heartbeat {
            self.lastDrawAt = now
            return .resend
        }
        return .wait
    }

    mutating func reset() {
        shown = nil
        transition = nil
        transitionFrom = nil
        transitionTo = nil
        lastDrawAt = nil
    }
}

/// On iPhone the player stays mounted below Library and Search. Its layer and audio
/// session can stay in place, but only a visible host needs a primed frame. Hosts can
/// overlap as the button moves between the header, controls and toolbar.
struct LyricsPiPSources {
    private var visibility: [UUID: Bool] = [:]

    var isEmpty: Bool { visibility.isEmpty }

    mutating func appeared(_ id: UUID, visible: Bool) {
        visibility[id] = visible
    }

    mutating func setVisible(_ visible: Bool, for id: UUID) {
        // A late change after disappearance mustn't bring the host back.
        guard visibility[id] != nil else { return }
        visibility[id] = visible
    }

    mutating func disappeared(_ id: UUID) {
        visibility[id] = nil
    }

    func needsFrames(isStarting: Bool, isActive: Bool) -> Bool {
        isStarting || isActive || visibility.values.contains(true)
    }
}

/// How much the iPhone's floating window does at a time, by whether anyone can see it. Drawing
/// a frame takes the main thread and battery, and the window's loop runs without the window too,
/// to have a current frame ready for it to start from.
enum LyricsPiPPace: Equatable {
    /// The window is up: lines move into place.
    case full
    /// The window isn't up but may start at any moment: each change is drawn once.
    case still
    /// The screen is locked with the app off screen: nothing is drawn until it's unlocked. The
    /// app is still kept running meanwhile, or the window would be frozen after that.
    case locked

    /// The app has to be off screen too for `locked`: on screen it can be seen, whatever was
    /// last heard about the lock.
    static func current(isWindowUp: Bool, isScreenLocked: Bool, isInBackground: Bool) -> LyricsPiPPace {
        if isScreenLocked, isInBackground { return .locked }
        return isWindowUp ? .full : .still
    }

    /// How long the loop waits before it looks again: 30 frames a second while lines move,
    /// otherwise the coordinator's own pace, with a frame drawn only when something changed.
    func interval(isAnimating: Bool) -> Duration {
        switch self {
        case .locked: .seconds(1)
        case .full, .still: .milliseconds(isAnimating ? 33 : 200)
        }
    }
}

/// What becomes of the iPhone's floating window once nobody is signed in, as it has nothing left
/// to show. iOS only lets the app close it while the app is in front, and the session can also
/// end while another app is, so the app then only stops keeping itself awake, and closes the
/// window when it's next opened.
enum LyricsPiPSignOut {
    enum Step: Equatable {
        case nothing
        case closeWindow
        /// Stop the silent audio and the polling, so iOS can suspend the app.
        case stopKeepingAwake
    }

    static func step(isWindowUp: Bool, isSignedIn: Bool, isAppActive: Bool) -> Step {
        guard isWindowUp, !isSignedIn else { return .nothing }
        return isAppActive ? .closeWindow : .stopKeepingAwake
    }
}

/// Keeps Picture in Picture's progress bar and play button in step with the song. The window's
/// clock counts on by itself, so it's only set again when it's drifted from the song's position
/// (a seek, or Spotify's own position correcting it) or playback started or stopped.
enum LyricsPiPTimeline {
    static let tolerance: TimeInterval = 0.75

    static func needsResync(clockSeconds: Double, clockRate: Double, progressMs: Int, isPlaying: Bool) -> Bool {
        if (clockRate != 0) != isPlaying { return true }
        return abs(clockSeconds - Double(progressMs) / 1000) > tolerance
    }
}

/// How the window moves from one frame to the next.
struct LyricsPiPTransition: Equatable {
    enum Kind: Equatable {
        /// Drawn at once: the break dots filling, which already move in small steps, and more or
        /// fewer lines at the bottom as the Mac's window is resized.
        case instant
        /// The next line moves up into place as the sung one slides away.
        case advance
        /// Everything else (another song, a message, pausing) fades across.
        case crossfade
    }

    static let advanceDuration: TimeInterval = 0.45
    static let crossfadeDuration: TimeInterval = 0.6

    let from: LyricsPiPFrame
    let to: LyricsPiPFrame
    let kind: Kind
    let start: Date

    var duration: TimeInterval {
        switch kind {
        case .instant: 0
        case .advance: Self.advanceDuration
        case .crossfade: Self.crossfadeDuration
        }
    }

    /// How far along the transition is at `now`, eased, from 0 to 1.
    func progress(at now: Date) -> Double {
        guard duration > 0 else { return 1 }
        let linear = min(1, max(0, now.timeIntervalSince(start) / duration))
        return Self.ease(linear)
    }

    func isFinished(at now: Date) -> Bool {
        now.timeIntervalSince(start) >= duration
    }

    /// Ease in and out, so movements start and settle gently.
    static func ease(_ x: Double) -> Double {
        x < 0.5 ? 4 * x * x * x : 1 - pow(-2 * x + 2, 3) / 2
    }

    /// How to go from `from` to `to`. With Reduce Motion, lines fade rather than move.
    static func kind(from: LyricsPiPFrame, to: LyricsPiPFrame, reduceMotion: Bool = false) -> Kind {
        let sameSong = from.title == to.title && from.artist == to.artist && from.artworkURL == to.artworkURL
        guard sameSong, from.isPlaying == to.isPlaying else { return .crossfade }
        if case let .instrumental(_, fromNext, _) = from.content,
           case let .instrumental(_, toNext, _) = to.content,
           fromNext == toNext {
            return .instant
        }
        if onlyLaterLinesAddedOrDropped(from: from, to: to) {
            return .instant
        }
        if !reduceMotion, let upcoming = upcomingLine(of: from), upcoming == firstSungLine(of: to) {
            return .advance
        }
        return .crossfade
    }

    /// Whether the frames differ only in how many later lines they list, which is the window's
    /// size changing. (A repeated line has another `lineIndex`.)
    private static func onlyLaterLinesAddedOrDropped(from: LyricsPiPFrame, to: LyricsPiPFrame) -> Bool {
        var resized = from
        resized.later = to.later
        return resized == to && (to.later.starts(with: from.later) || from.later.starts(with: to.later))
    }

    private static func upcomingLine(of frame: LyricsPiPFrame) -> String? {
        switch frame.content {
        case let .lyrics(_, _, next): next
        case let .instrumental(_, next, _): next
        case .message: nil
        }
    }

    private static func firstSungLine(of frame: LyricsPiPFrame) -> String? {
        if case let .lyrics(_, current, _) = frame.content {
            return current.first?.text
        }
        return nil
    }
}
