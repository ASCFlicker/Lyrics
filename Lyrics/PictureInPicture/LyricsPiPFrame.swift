import Foundation

/// What the floating lyrics window shows at one moment: the song, and the line being sung with
/// the ones either side of it. Kept free of UIKit and AVKit so the iPhone's Picture in Picture
/// window and a later Mac mini-window can draw the same thing.
struct LyricsPiPFrame: Equatable {
    struct Line: Equatable {
        var text: String
        /// Shown under the line when romanization is on.
        var romanized: String?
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
    /// four-second break (the shortest that shows dots) redraws three times a second at most.
    static let breakSteps = 12
    static let dotCount = 3

    var title: String
    var artist: String
    var content: Content
    var isPlaying: Bool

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
        lyricsStatus: String? = nil,
        playerStatus: String? = nil
    ) -> LyricsPiPFrame {
        guard let track else {
            return LyricsPiPFrame(title: "", artist: "", content: .message(playerStatus ?? "Nothing playing"), isPlaying: false)
        }
        let artist = track.artists.map(\.name).joined(separator: ", ")
        func frame(_ content: Content) -> LyricsPiPFrame {
            LyricsPiPFrame(title: track.name, artist: artist, content: content, isPlaying: isPlaying)
        }

        guard !lines.isEmpty else {
            return frame(.message(lyricsStatus ?? "No lyrics"))
        }
        guard lines[0].isSynced else {
            // Plain lyrics have no timing, so there's no line to follow.
            return frame(.message("These lyrics aren't synced"))
        }

        func line(_ index: Int) -> Line {
            Line(text: lines[index].text, romanized: romanizedLines[lines[index].id])
        }
        func text(_ index: Int) -> String? {
            lines.indices.contains(index) ? lines[index].text : nil
        }

        if !current.isEmpty {
            let sung = current.clamped(to: lines.indices)
            return frame(.lyrics(previous: text(sung.lowerBound - 1), current: sung.map(line), next: text(sung.upperBound)))
        }

        let next = current.lowerBound
        if let pause = instrumentalBreak, pause.nextIndex == next, lines.indices.contains(next) {
            let step = breakStep(progressMs: progressMs, start: pause.start, end: pause.end)
            return frame(.instrumental(previous: text(next - 1), next: lines[next].text, step: step))
        }
        if next >= lines.count {
            // The outro: the last line has ended.
            return frame(.lyrics(previous: lines.last?.text, current: [], next: nil))
        }
        if next == 0 {
            // A short intro, too short for dots.
            return frame(.lyrics(previous: nil, current: [], next: lines[0].text))
        }
        // A breath between lines, too short for dots: the line just sung stays up rather than
        // the window flashing empty, along with any lines sung at the same time as it.
        let time = lines[next - 1].time
        let start = lines[..<next].lastIndex { $0.time != time }.map { $0 + 1 } ?? 0
        return frame(.lyrics(previous: text(start - 1), current: (start..<next).map(line), next: lines[next].text))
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

/// Decides when the floating window needs a new frame. Picture in Picture keeps showing the last
/// frame it was given, so one is only drawn when what it shows changes, plus a slow heartbeat in
/// case the system dropped the last one (it can after the window is resized or the app is
/// interrupted).
struct LyricsPiPFrameSchedule {
    static let heartbeat: TimeInterval = 2

    private(set) var lastFrame: LyricsPiPFrame?
    private(set) var lastPushAt: Date?

    /// True when `frame` should be drawn at `now`; `force` is for a resized window, which needs
    /// a frame at its new size.
    func needsPush(_ frame: LyricsPiPFrame, at now: Date, force: Bool = false) -> Bool {
        guard !force, let lastFrame, let lastPushAt else { return true }
        return frame != lastFrame || now.timeIntervalSince(lastPushAt) >= Self.heartbeat
    }

    mutating func didPush(_ frame: LyricsPiPFrame, at now: Date) {
        lastFrame = frame
        lastPushAt = now
    }

    mutating func reset() {
        lastFrame = nil
        lastPushAt = nil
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
