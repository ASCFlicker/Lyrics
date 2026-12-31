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
               romanized: [Int: String] = [:], translated: [Int: String] = [:]) -> LyricsPiPFrame {
        LyricsPiPFrame.make(track: track, lines: lines ?? self.lines, current: current, instrumentalBreak: pause,
                            progressMs: progressMs, isPlaying: true, romanizedLines: romanized, translatedLines: translated)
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

    @Test func translationGoesUnderItsLine() {
        let shown = frame(current: 0..<1, romanized: [0: "wan"], translated: [0: "uno", 1: "dos"])
        #expect(shown.content == .lyrics(previous: nil, current: [.init(text: "one", romanized: "wan", translated: "uno")], next: "two"))
    }

    @Test func translationStaysUpBetweenLines() {
        // A breath after "one", too short for dots: "one" stays up with its translation.
        let shown = frame(current: 1..<1, progressMs: 11_500, translated: [0: "uno"])
        guard case let .lyrics(_, current, _) = shown.content else {
            Issue.record("Expected lyrics, got \(shown.content)")
            return
        }
        #expect(current.map(\.translated) == ["uno"])
    }

    @Test func linesSungTogetherEachKeepTheirTranslation() {
        let shown = frame(current: 1..<3, translated: [1: "dos"])
        guard case let .lyrics(_, current, _) = shown.content else {
            Issue.record("Expected lyrics, got \(shown.content)")
            return
        }
        #expect(current.map(\.translated) == ["dos", nil])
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
        #expect(frame(current: 4..<4, pause: pause, progressMs: 23_000).content == .instrumental(previous: "three", next: "four", step: LyricsPiPFrame.breakSteps / 2))
        #expect(frame(current: 4..<4, pause: pause, progressMs: 30_000).content == .instrumental(previous: "three", next: "four", step: LyricsPiPFrame.breakSteps))
    }

    @Test func theIntroCountsDownToTheFirstLine() {
        let pause = InstrumentalBreak(nextIndex: 0, start: 0, end: 10)
        #expect(frame(current: 0..<0, pause: pause, progressMs: 5_000).content == .instrumental(previous: nil, next: "one", step: LyricsPiPFrame.breakSteps / 2))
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
        // A four-second break: one step every 1/6 s.
        #expect(LyricsPiPFrame.breakStep(progressMs: 0, start: 4, end: 8) == 0)
        #expect(LyricsPiPFrame.breakStep(progressMs: 4_150, start: 4, end: 8) == 0)
        #expect(LyricsPiPFrame.breakStep(progressMs: 4_170, start: 4, end: 8) == 1)
        #expect(LyricsPiPFrame.breakStep(progressMs: 9_000, start: 4, end: 8) == LyricsPiPFrame.breakSteps)
        #expect(LyricsPiPFrame.breakStep(progressMs: 5_000, start: 8, end: 8) == LyricsPiPFrame.breakSteps)
    }

    @Test func dotsFillOneAfterAnother() {
        let perDot = LyricsPiPFrame.breakSteps / LyricsPiPFrame.dotCount
        #expect(LyricsPiPFrame.dotLevels(step: 0) == [0, 0, 0])
        #expect(LyricsPiPFrame.dotLevels(step: perDot / 2) == [0.5, 0, 0])
        #expect(LyricsPiPFrame.dotLevels(step: perDot + perDot / 2) == [1, 0.5, 0])
        #expect(LyricsPiPFrame.dotLevels(step: LyricsPiPFrame.breakSteps) == [1, 1, 1])
    }

    @Test func aFourSecondBreakChangesAtMostSixTimesASecond() {
        let pause = InstrumentalBreak(nextIndex: 4, start: 26, end: 30)
        // Every 50 ms, finer than the coordinator's 200 ms ticks.
        let frames = stride(from: 26_000, through: 30_000, by: 50).map { frame(current: 4..<4, pause: pause, progressMs: $0) }
        let changes = zip(frames, frames.dropFirst()).filter { $0 != $1 }.count
        #expect(changes == LyricsPiPFrame.breakSteps)
        #expect(Double(changes) / 4 <= 6)
    }

    @Test func laterLinesAreLeftOutUnlessAskedFor() {
        #expect(frame(current: 0..<1).later.isEmpty)
    }

    @Test func aTallWindowGetsTheLinesAfterTheNext() {
        func later(_ current: Range<Int>, pause: InstrumentalBreak? = nil, progressMs: Int = 0, count: Int = 2) -> [String] {
            LyricsPiPFrame.make(track: track, lines: lines, current: current, instrumentalBreak: pause, progressMs: progressMs,
                                isPlaying: true, laterLines: count).later
        }
        // Singing "one", next "two": then "two translated" and "three".
        #expect(later(0..<1) == ["two translated", "three"])
        // As many as there are, up to the count.
        #expect(later(0..<1, count: 10) == ["two translated", "three", "four"])
        // Singing "two" and its translation together, next "three".
        #expect(later(1..<3) == ["four"])
        // The intro, next "one".
        #expect(later(0..<0) == ["two", "two translated"])
        // A break before "four", the last line.
        #expect(later(4..<4, pause: InstrumentalBreak(nextIndex: 4, start: 16, end: 30), progressMs: 20_000).isEmpty)
        // The outro.
        #expect(later(5..<5).isEmpty)
    }

    @Test func framesCarryTheAlbumArt() {
        let art = Track(id: "t2", name: "S", durationMs: 1, artists: [], album: Album(name: "A", images: [SpotifyImage(url: "https://i.scdn.co/a", width: 640, height: 640)]))
        let shown = LyricsPiPFrame.make(track: art, lines: lines, current: 0..<1, instrumentalBreak: nil, progressMs: 0, isPlaying: true)
        #expect(shown.artworkURL == URL(string: "https://i.scdn.co/a"))
    }
}

@Suite("Floating lyrics transitions")
struct LyricsPiPTransitionTests {
    func lyric(_ current: String?, next: String?, title: String = "S", playing: Bool = true) -> LyricsPiPFrame {
        LyricsPiPFrame(title: title, artist: "A", content: .lyrics(previous: nil, current: current.map { [.init(text: $0)] } ?? [], next: next), isPlaying: playing)
    }

    @Test func theNextLineMovingUpAdvances() {
        #expect(LyricsPiPTransition.kind(from: lyric("one", next: "two"), to: lyric("two", next: "three")) == .advance)
    }

    @Test func theFirstLineAfterTheIntroOrABreakAdvances() {
        #expect(LyricsPiPTransition.kind(from: lyric(nil, next: "one"), to: lyric("one", next: "two")) == .advance)
        let dots = LyricsPiPFrame(title: "S", artist: "A", content: .instrumental(previous: nil, next: "one", step: 24), isPlaying: true)
        #expect(LyricsPiPTransition.kind(from: dots, to: lyric("one", next: "two")) == .advance)
    }

    @Test func dotsFillingDrawAtOnce() {
        let a = LyricsPiPFrame(title: "S", artist: "A", content: .instrumental(previous: nil, next: "one", step: 3), isPlaying: true)
        let b = LyricsPiPFrame(title: "S", artist: "A", content: .instrumental(previous: nil, next: "one", step: 4), isPlaying: true)
        #expect(LyricsPiPTransition.kind(from: a, to: b) == .instant)
    }

    @Test func otherChangesFade() {
        // A seek elsewhere in the song.
        #expect(LyricsPiPTransition.kind(from: lyric("one", next: "two"), to: lyric("five", next: "six")) == .crossfade)
        // Another song whose first line happens to match.
        #expect(LyricsPiPTransition.kind(from: lyric("one", next: "two"), to: lyric("two", next: "x", title: "T")) == .crossfade)
        // Pausing.
        #expect(LyricsPiPTransition.kind(from: lyric("one", next: "two"), to: lyric("one", next: "two", playing: false)) == .crossfade)
        // Into the dots.
        let dots = LyricsPiPFrame(title: "S", artist: "A", content: .instrumental(previous: "one", next: "two", step: 0), isPlaying: true)
        #expect(LyricsPiPTransition.kind(from: lyric("one", next: "two"), to: dots) == .crossfade)
    }

    @Test func reduceMotionFadesInsteadOfMoving() {
        #expect(LyricsPiPTransition.kind(from: lyric("one", next: "two"), to: lyric("two", next: "three"), reduceMotion: true) == .crossfade)
    }

    @Test func resizingTheWindowAddsAndDropsLinesAtOnce() {
        var short = lyric("one", next: "two")
        short.later = ["three", "four"]
        var tall = short
        tall.later = ["three", "four", "five", "six"]
        #expect(LyricsPiPTransition.kind(from: short, to: tall) == .instant)
        #expect(LyricsPiPTransition.kind(from: tall, to: short) == .instant)
        #expect(LyricsPiPTransition.kind(from: short, to: tall, reduceMotion: true) == .instant)
        // A new line that comes with a resize still moves up.
        var advanced = lyric("two", next: "three")
        advanced.later = ["four", "five", "six"]
        #expect(LyricsPiPTransition.kind(from: short, to: advanced) == .advance)
    }

    /// The song's last lines are all the same, so there are fewer later ones each time, as there
    /// are in a window made smaller. On the iPhone, which lists none, nothing else tells them apart.
    @Test(arguments: [0, 2, 16]) func theLastOfARepeatedLineMoveUpToo(laterLines: Int) {
        let lines = ["one", "la", "la", "la", "la"].enumerated().map { LyricLine(id: $0.offset, time: Double($0.offset), text: $0.element) }
        func frame(_ current: Range<Int>) -> LyricsPiPFrame {
            .make(track: LyricsPiPFrameTests().track, lines: lines, current: current, instrumentalBreak: nil, progressMs: 0, isPlaying: true, laterLines: laterLines)
        }
        for index in 1..<4 {
            #expect(LyricsPiPTransition.kind(from: frame(index..<index + 1), to: frame(index + 1..<index + 2)) == .advance)
            // The pause after a line isn't a new one.
            #expect(frame(index..<index + 1) == frame(index + 1..<index + 1))
        }
    }

    @Test func aRepeatedLineStillMovesUp() {
        // The same line again and again: only the lines further down tell the frames apart.
        var first = lyric("la", next: "la")
        first.later = ["la", "five", "six"]
        var second = lyric("la", next: "la")
        second.later = ["five", "six", "seven"]
        #expect(LyricsPiPTransition.kind(from: first, to: second) == .advance)
    }

    @Test func progressEasesFromZeroToOne() {
        let start = Date(timeIntervalSinceReferenceDate: 0)
        let move = LyricsPiPTransition(from: lyric("one", next: "two"), to: lyric("two", next: "three"), kind: .advance, start: start)
        #expect(move.progress(at: start) == 0)
        #expect(abs(move.progress(at: start.addingTimeInterval(move.duration / 2)) - 0.5) < 0.0001)
        #expect(move.progress(at: start.addingTimeInterval(move.duration * 0.1)) < 0.1)
        #expect(move.progress(at: start.addingTimeInterval(10)) == 1)
        #expect(move.isFinished(at: start.addingTimeInterval(move.duration)))
        #expect(!move.isFinished(at: start.addingTimeInterval(move.duration - 0.01)))
    }
}

@Suite("Floating lyrics frame timing")
struct LyricsPiPAnimatorTests {
    typealias Shown = LyricsPiPAnimator.Shown
    let start = Date(timeIntervalSinceReferenceDate: 1000)

    func lyric(_ current: String, next: String, art: URL? = nil) -> Shown {
        Shown(frame: LyricsPiPFrame(title: "S", artist: "A", content: .lyrics(previous: nil, current: [.init(text: current)], next: next), isPlaying: true), backdrop: art)
    }

    @Test func theFirstFrameIsDrawnAtOnce() {
        var animator = LyricsPiPAnimator()
        #expect(animator.step(to: lyric("one", next: "two"), at: start) == .draw(lyric("one", next: "two")))
    }

    @Test func anUnchangedFrameWaitsForTheHeartbeat() {
        var animator = LyricsPiPAnimator()
        let shown = lyric("one", next: "two")
        _ = animator.step(to: shown, at: start)
        #expect(animator.step(to: shown, at: start.addingTimeInterval(0.2)) == .wait)
        #expect(animator.step(to: shown, at: start.addingTimeInterval(1.9)) == .wait)
        #expect(animator.step(to: shown, at: start.addingTimeInterval(LyricsPiPAnimator.heartbeat)) == .resend)
        #expect(animator.step(to: shown, at: start.addingTimeInterval(LyricsPiPAnimator.heartbeat + 0.2)) == .wait)
    }

    @Test func aResizeDrawsAgain() {
        var animator = LyricsPiPAnimator()
        let shown = lyric("one", next: "two")
        _ = animator.step(to: shown, at: start)
        #expect(animator.step(to: shown, at: start, force: true) == .draw(shown))
    }

    @Test func aNewLineAnimatesUntilItSettles() {
        var animator = LyricsPiPAnimator()
        let one = lyric("one", next: "two")
        let two = lyric("two", next: "three")
        _ = animator.step(to: one, at: start)

        var frames = 0
        var settled: LyricsPiPAnimator.Step?
        // Ticks every 33 ms while animating, as the window does.
        for tick in 1...40 {
            let step = animator.step(to: two, at: start.addingTimeInterval(Double(tick) / 30))
            if case let .animate(transition, _, to, progress) = step {
                #expect(transition.kind == .advance)
                #expect(to == two)
                #expect(progress >= 0 && progress < 1)
                frames += 1
            } else {
                settled = step
                break
            }
        }
        #expect(settled == .draw(two))
        #expect(!animator.isAnimating)
        #expect(animator.shown == two)
        // About 30 frames a second for the length of the move.
        #expect(abs(Double(frames) - LyricsPiPTransition.advanceDuration * 30) <= 2)
    }

    @Test func artArrivingFadesTheBackgroundIn() {
        var animator = LyricsPiPAnimator()
        let art = URL(string: "https://i.scdn.co/a")!
        _ = animator.step(to: lyric("one", next: "two"), at: start)
        let step = animator.step(to: lyric("one", next: "two", art: art), at: start.addingTimeInterval(0.2))
        guard case let .animate(transition, from, to, _) = step else {
            Issue.record("Expected a transition, got \(step)")
            return
        }
        #expect(transition.kind == .crossfade)
        #expect(from == nil)
        #expect(to.backdrop == art)
    }

    @Test func aChangeDuringATransitionPlaysAfterIt() {
        var animator = LyricsPiPAnimator()
        _ = animator.step(to: lyric("one", next: "two"), at: start)
        _ = animator.step(to: lyric("two", next: "three"), at: start.addingTimeInterval(0.1))
        // "three" arrives mid-move; the move to "two" carries on.
        let mid = animator.step(to: lyric("three", next: "four"), at: start.addingTimeInterval(0.3))
        guard case let .animate(_, _, to, _) = mid else {
            Issue.record("Expected a transition, got \(mid)")
            return
        }
        #expect(to == lyric("two", next: "three"))
        let end = start.addingTimeInterval(0.1 + LyricsPiPTransition.advanceDuration + 0.05)
        #expect(animator.step(to: lyric("three", next: "four"), at: end) == .draw(lyric("two", next: "three")))
        // Then the next tick starts the move to "three".
        let next = animator.step(to: lyric("three", next: "four"), at: end.addingTimeInterval(0.033))
        guard case let .animate(transition, _, _, _) = next else {
            Issue.record("Expected a transition, got \(next)")
            return
        }
        #expect(transition.kind == .advance)
    }

    @Test func changesAreDrawnOnceWhileNobodyCanSeeTheWindow() {
        var animator = LyricsPiPAnimator()
        animator.animates = false
        let art = URL(string: "https://i.scdn.co/a")!
        _ = animator.step(to: lyric("one", next: "two"), at: start)
        for reduceMotion in [false, true] {
            animator.reduceMotion = reduceMotion
            let line = lyric("line \(reduceMotion)", next: "three")
            #expect(animator.step(to: line, at: start.addingTimeInterval(0.2)) == .draw(line))
            #expect(!animator.isAnimating)
            #expect(animator.step(to: line, at: start.addingTimeInterval(0.4)) == .wait)
        }
        // The art arriving doesn't fade in either.
        let withArt = lyric("line true", next: "three", art: art)
        #expect(animator.step(to: withArt, at: start.addingTimeInterval(0.6)) == .draw(withArt))
        #expect(!animator.isAnimating)
    }

    @Test func aTransitionIsCutShortWhenTheWindowGoes() {
        let one = lyric("one", next: "two")
        let two = lyric("two", next: "three")
        // Even back to the line it was moving from, as the last picture drawn is halfway between.
        for target in [two, one] {
            var animator = LyricsPiPAnimator()
            _ = animator.step(to: one, at: start)
            _ = animator.step(to: two, at: start.addingTimeInterval(0.1))
            #expect(animator.isAnimating)
            animator.animates = false
            #expect(animator.step(to: target, at: start.addingTimeInterval(0.2)) == .draw(target))
            #expect(!animator.isAnimating)
        }
    }

    @Test func comingBackIntoSightDrawsTheLineSungNowAtOnce() {
        var animator = LyricsPiPAnimator()
        _ = animator.step(to: lyric("one", next: "two"), at: start)
        // Closed or covered for a few minutes, then shown again.
        animator.reset()
        let now = lyric("nine", next: "ten")
        #expect(animator.step(to: now, at: start.addingTimeInterval(180), force: true) == .draw(now))
        #expect(!animator.isAnimating)
    }

    @Test func dotsFillingNeverAnimate() {
        var animator = LyricsPiPAnimator()
        func dots(_ step: Int) -> Shown {
            Shown(frame: LyricsPiPFrame(title: "S", artist: "A", content: .instrumental(previous: nil, next: "one", step: step), isPlaying: true))
        }
        _ = animator.step(to: dots(0), at: start)
        #expect(animator.step(to: dots(1), at: start.addingTimeInterval(0.2)) == .draw(dots(1)))
        #expect(!animator.isAnimating)
    }
}

@Suite("Floating lyrics pace")
struct LyricsPiPPaceTests {
    @Test func linesOnlyMoveWhileTheWindowIsUp() {
        #expect(LyricsPiPPace.current(isWindowUp: true, isScreenLocked: false, isInBackground: true) == .full)
        #expect(LyricsPiPPace.current(isWindowUp: true, isScreenLocked: false, isInBackground: false) == .full)
        // Browsing with a song playing and no window.
        #expect(LyricsPiPPace.current(isWindowUp: false, isScreenLocked: false, isInBackground: false) == .still)
    }

    @Test func nothingIsDrawnBehindTheLockScreen() {
        #expect(LyricsPiPPace.current(isWindowUp: true, isScreenLocked: true, isInBackground: true) == .locked)
        #expect(LyricsPiPPace.current(isWindowUp: false, isScreenLocked: true, isInBackground: true) == .locked)
    }

    @Test func anAppOnScreenDrawsWhateverItLastHeardAboutTheLock() {
        #expect(LyricsPiPPace.current(isWindowUp: true, isScreenLocked: true, isInBackground: false) == .full)
        #expect(LyricsPiPPace.current(isWindowUp: false, isScreenLocked: true, isInBackground: false) == .still)
    }

    @Test func theLoopSlowsDownWhileLocked() {
        #expect(LyricsPiPPace.full.interval(isAnimating: true) == .milliseconds(33))
        #expect(LyricsPiPPace.full.interval(isAnimating: false) == .milliseconds(200))
        // Still often enough that a window starting has a current line in it.
        #expect(LyricsPiPPace.still.interval(isAnimating: false) == .milliseconds(200))
        #expect(LyricsPiPPace.locked.interval(isAnimating: false) == .seconds(1))
    }
}

@Suite("Floating lyrics after signing out")
struct LyricsPiPSignOutTests {
    @Test func signingOutInTheAppClosesTheWindow() {
        #expect(LyricsPiPSignOut.step(isWindowUp: true, isSignedIn: false, isAppActive: true) == .closeWindow)
    }

    @Test func aSessionEndingBehindAnotherAppLetsTheAppSleep() {
        // iOS doesn't let the app close the window from there.
        #expect(LyricsPiPSignOut.step(isWindowUp: true, isSignedIn: false, isAppActive: false) == .stopKeepingAwake)
    }

    @Test func nothingHappensWhileSignedInOrWithoutAWindow() {
        #expect(LyricsPiPSignOut.step(isWindowUp: true, isSignedIn: true, isAppActive: true) == .nothing)
        #expect(LyricsPiPSignOut.step(isWindowUp: true, isSignedIn: true, isAppActive: false) == .nothing)
        #expect(LyricsPiPSignOut.step(isWindowUp: false, isSignedIn: false, isAppActive: true) == .nothing)
        #expect(LyricsPiPSignOut.step(isWindowUp: false, isSignedIn: false, isAppActive: false) == .nothing)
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

@Suite("Floating lyrics sources")
struct LyricsPiPSourcesTests {
    @Test func loweringThePlayerStopsOnlyFrameWork() {
        var sources = LyricsPiPSources()
        let player = UUID()
        sources.appeared(player, visible: true)
        #expect(sources.needsFrames(isStarting: false, isActive: false))

        sources.setVisible(false, for: player)
        #expect(!sources.isEmpty)
        #expect(!sources.needsFrames(isStarting: false, isActive: false))
        #expect(sources.needsFrames(isStarting: true, isActive: false))
        #expect(sources.needsFrames(isStarting: false, isActive: true))

        // Restoring Now Playing keeps priming after the window finishes closing.
        sources.setVisible(true, for: player)
        #expect(sources.needsFrames(isStarting: false, isActive: false))
    }

    @Test func aWindowOutlivesItsLastHostUntilStoppedOrFailed() {
        var sources = LyricsPiPSources()
        let player = UUID()
        sources.appeared(player, visible: true)
        sources.disappeared(player)
        #expect(sources.isEmpty)
        #expect(sources.needsFrames(isStarting: true, isActive: false))
        // An automatic start has no pending button tap.
        #expect(sources.needsFrames(isStarting: false, isActive: true))
        #expect(!sources.needsFrames(isStarting: false, isActive: false))
    }

    @Test func overlappingHostsKeepTheirOwnVisibility() {
        var sources = LyricsPiPSources()
        let button = UUID(), toolbar = UUID()
        sources.appeared(button, visible: false)
        #expect(!sources.needsFrames(isStarting: false, isActive: false))
        sources.appeared(toolbar, visible: true)
        sources.appeared(toolbar, visible: true)
        sources.setVisible(false, for: button)
        #expect(sources.needsFrames(isStarting: false, isActive: false))
        sources.disappeared(toolbar)
        sources.setVisible(true, for: toolbar)
        #expect(!sources.needsFrames(isStarting: false, isActive: false))
        sources.disappeared(button)
        #expect(sources.isEmpty)
    }
}
