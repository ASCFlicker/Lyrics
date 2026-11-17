import Foundation
import Testing
@testable import Lyrics

@Suite("Floating lyrics frames")
struct LyricsPiPFrameTests {
    let track = Track(id: "t1", name: "Song", durationMs: 200_000, artists: [Artist(name: "A"), Artist(name: "B")], album: Album(name: "Al", images: []))

    let lines = [
        LyricLine(id: 0, time: 10, text: "one"),
        LyricLine(id: 1, time: 12, text: "two"),
        LyricLine(id: 2, time: 12, text: "two translated"),
        LyricLine(id: 3, time: 14, text: "three", endTime: 16),
        LyricLine(id: 4, time: 30, text: "four", endTime: 33)
    ]

    func frame(current: Range<Int>, pause: InstrumentalBreak? = nil, progressMs: Int = 0, lines: [LyricLine]? = nil,
               romanized: [Int: String] = [:]) -> LyricsPiPFrame {
        LyricsPiPFrame.make(track: track, lines: lines ?? self.lines, current: current, instrumentalBreak: pause,
                            progressMs: progressMs, isPlaying: true, romanizedLines: romanized)
    }

    @Test func showsTheSungLineWithItsNeighbours() {
        let shown = frame(current: 0..<1)
        #expect(shown.title == "Song")
        #expect(shown.artist == "A, B")
        #expect(shown.content == .lyrics(previous: nil, current: [.init(text: "one")], next: "two"))
    }

    @Test func linesSungTogetherShowTogether() {
        #expect(frame(current: 1..<3).content == .lyrics(
            previous: "one",
            current: [.init(text: "two"), .init(text: "two translated")],
            next: "three"
        ))
    }

    @Test func romanizationGoesUnderItsLine() {
        let shown = frame(current: 0..<1, romanized: [0: "wan"])
        #expect(shown.content == .lyrics(previous: nil, current: [.init(text: "one", romanized: "wan")], next: "two"))
    }

    @Test func aShortGapKeepsTheLastLineUp() {
        // Between "two" (and its translation) and "three", with no break long enough for dots.
        #expect(frame(current: 3..<3).content == .lyrics(
            previous: "one",
            current: [.init(text: "two"), .init(text: "two translated")],
            next: "three"
        ))
    }

    @Test func aLongBreakCountsDownWithDots() {
        let pause = InstrumentalBreak(nextIndex: 4, start: 16, end: 30)
        #expect(frame(current: 4..<4, pause: pause, progressMs: 16_000).content == .instrumental(previous: "three", next: "four", step: 0))
        #expect(frame(current: 4..<4, pause: pause, progressMs: 23_000).content == .instrumental(previous: "three", next: "four", step: 6))
        #expect(frame(current: 4..<4, pause: pause, progressMs: 30_000).content == .instrumental(previous: "three", next: "four", step: 12))
    }

    @Test func theIntroCountsDownToTheFirstLine() {
        let pause = InstrumentalBreak(nextIndex: 0, start: 0, end: 10)
        #expect(frame(current: 0..<0, pause: pause, progressMs: 5_000).content == .instrumental(previous: nil, next: "one", step: 6))
    }

    @Test func aShortIntroShowsTheFirstLineComing() {
        #expect(frame(current: 0..<0).content == .lyrics(previous: nil, current: [], next: "one"))
    }

    @Test func theOutroShowsTheLastLineGone() {
        #expect(frame(current: 5..<5).content == .lyrics(previous: "four", current: [], next: nil))
    }

    @Test func messagesWhenThereAreNoLinesToFollow() {
        let nothing = LyricsPiPFrame.make(track: nil, lines: [], current: 0..<0, instrumentalBreak: nil, progressMs: 0,
                                          isPlaying: false, playerStatus: "Nothing playing on Spotify")
        #expect(nothing.content == .message("Nothing playing on Spotify"))
        #expect(nothing.title.isEmpty)

        let loading = LyricsPiPFrame.make(track: track, lines: [], current: 0..<0, instrumentalBreak: nil, progressMs: 0,
                                          isPlaying: true, lyricsStatus: "Loading lyrics…")
        #expect(loading.content == .message("Loading lyrics…"))

        let plain = [LyricLine(id: 0, time: 0, text: "x", isSynced: false)]
        #expect(frame(current: 0..<0, lines: plain).content == .message("These lyrics aren't synced"))
    }

    @Test func breakStepsAreClampedAndQuantized() {
        #expect(LyricsPiPFrame.breakStep(progressMs: 0, start: 4, end: 8) == 0)
        #expect(LyricsPiPFrame.breakStep(progressMs: 4_300, start: 4, end: 8) == 0)
        #expect(LyricsPiPFrame.breakStep(progressMs: 4_340, start: 4, end: 8) == 1)
        #expect(LyricsPiPFrame.breakStep(progressMs: 9_000, start: 4, end: 8) == 12)
        #expect(LyricsPiPFrame.breakStep(progressMs: 5_000, start: 8, end: 8) == 12)
    }

    @Test func dotsFillOneAfterAnother() {
        #expect(LyricsPiPFrame.dotLevels(step: 0) == [0, 0, 0])
        #expect(LyricsPiPFrame.dotLevels(step: 2) == [0.5, 0, 0])
        #expect(LyricsPiPFrame.dotLevels(step: 6) == [1, 0.5, 0])
        #expect(LyricsPiPFrame.dotLevels(step: 12) == [1, 1, 1])
    }

    @Test func aFourSecondBreakRedrawsAtMostThreeTimesASecond() {
        let pause = InstrumentalBreak(nextIndex: 4, start: 26, end: 30)
        // The coordinator ticks every 200 ms.
        let frames = stride(from: 26_000, through: 30_000, by: 200).map { frame(current: 4..<4, pause: pause, progressMs: $0) }
        let changes = zip(frames, frames.dropFirst()).filter { $0 != $1 }.count
        #expect(changes == LyricsPiPFrame.breakSteps)
        #expect(Double(changes) / 4 <= 3)
    }
}

@Suite("Floating lyrics frame timing")
struct LyricsPiPFrameScheduleTests {
    let a = LyricsPiPFrame(title: "S", artist: "A", content: .message("a"), isPlaying: true)
    let b = LyricsPiPFrame(title: "S", artist: "A", content: .message("b"), isPlaying: true)
    let start = Date(timeIntervalSinceReferenceDate: 1000)

    @Test func theFirstFrameIsAlwaysDrawn() {
        #expect(LyricsPiPFrameSchedule().needsPush(a, at: start))
    }

    @Test func anUnchangedFrameWaitsForTheHeartbeat() {
        var schedule = LyricsPiPFrameSchedule()
        schedule.didPush(a, at: start)
        #expect(!schedule.needsPush(a, at: start.addingTimeInterval(0.2)))
        #expect(!schedule.needsPush(a, at: start.addingTimeInterval(1.9)))
        #expect(schedule.needsPush(a, at: start.addingTimeInterval(LyricsPiPFrameSchedule.heartbeat)))
    }

    @Test func aChangedFrameIsDrawnAtOnce() {
        var schedule = LyricsPiPFrameSchedule()
        schedule.didPush(a, at: start)
        #expect(schedule.needsPush(b, at: start.addingTimeInterval(0.2)))
    }

    @Test func aResizeForcesAFrame() {
        var schedule = LyricsPiPFrameSchedule()
        schedule.didPush(a, at: start)
        #expect(schedule.needsPush(a, at: start, force: true))
    }

    @Test func resetDrawsAgain() {
        var schedule = LyricsPiPFrameSchedule()
        schedule.didPush(a, at: start)
        schedule.reset()
        #expect(schedule.needsPush(a, at: start))
    }

    @Test func aPlayingSongRedrawsOnlyWhenTheLineChanges() {
        // Ticks every 200 ms through 10 s where the line changes at 2 s and 6 s.
        var schedule = LyricsPiPFrameSchedule()
        var pushes = 0
        for tick in 0..<50 {
            let now = start.addingTimeInterval(Double(tick) * 0.2)
            let line = tick < 10 ? "one" : tick < 30 ? "two" : "three"
            let frame = LyricsPiPFrame(title: "S", artist: "A", content: .lyrics(previous: nil, current: [.init(text: line)], next: nil), isPlaying: true)
            if schedule.needsPush(frame, at: now) {
                schedule.didPush(frame, at: now)
                pushes += 1
            }
        }
        // Three line changes plus a heartbeat in each 4 s stretch the line held.
        #expect(pushes == 5)
    }
}

@Suite("Floating lyrics progress bar")
struct LyricsPiPTimelineTests {
    @Test func staysWhileInStep() {
        #expect(!LyricsPiPTimeline.needsResync(clockSeconds: 10.2, clockRate: 1, progressMs: 10_500, isPlaying: true))
    }

    @Test func resyncsAfterASeekOrDrift() {
        #expect(LyricsPiPTimeline.needsResync(clockSeconds: 10, clockRate: 1, progressMs: 40_000, isPlaying: true))
        #expect(LyricsPiPTimeline.needsResync(clockSeconds: 10, clockRate: 1, progressMs: 9_000, isPlaying: true))
    }

    @Test func resyncsWhenPlaybackStartsOrStops() {
        #expect(LyricsPiPTimeline.needsResync(clockSeconds: 10, clockRate: 1, progressMs: 10_000, isPlaying: false))
        #expect(LyricsPiPTimeline.needsResync(clockSeconds: 10, clockRate: 0, progressMs: 10_000, isPlaying: true))
    }
}
