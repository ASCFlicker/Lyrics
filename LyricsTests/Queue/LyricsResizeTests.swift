import CoreGraphics
import SwiftUI
import Testing
@testable import Lyrics

@Suite("Lyrics keep the reader's line through a fold")
struct LyricsResizeTests {
    @Test func aNewWidthWhileReadingPutsTheLineBack() {
        // iPhone Duo unfolding: the closed screen's lyrics to the open screen's.
        let closed = CGSize(width: 466, height: 520)
        let open = CGSize(width: 669, height: 700)
        #expect(LyricsResize.keepsReadingLine(isBrowsing: true, old: closed, new: open))
        #expect(LyricsResize.keepsReadingLine(isBrowsing: true, old: open, new: closed))
    }

    @Test func followingTheSongOrAHeightChangeKeepsTheOffsetShift() {
        let before = CGSize(width: 669, height: 700)
        // Not reading: the view goes back to the sung line on its own.
        #expect(!LyricsResize.keepsReadingLine(isBrowsing: false, old: before, new: CGSize(width: 951, height: 500)))
        // The album art growing changes only the height, and the lines don't rewrap.
        #expect(!LyricsResize.keepsReadingLine(isBrowsing: true, old: before, new: CGSize(width: 669, height: 400)))
    }

    @Test func settledResizePutsTheLineBackAgainWhileStillReading() {
        #expect(LyricsResize.repeatsScroll(sameResize: true, isBrowsing: true, scrollPhase: .idle))
    }

    @Test(arguments: [
        // Another resize came since, and puts back its own line.
        (false, true, ScrollPhase.idle),
        // Reading ended during the resize, and the view went back to the sung line.
        (true, false, ScrollPhase.idle),
        // The user started dragging the lyrics, which stay under their finger.
        (true, true, ScrollPhase.interacting),
        (true, true, ScrollPhase.decelerating),
    ])
    func settledResizeLeavesTheLyricsAloneOtherwise(sameResize: Bool, isBrowsing: Bool, phase: ScrollPhase) {
        #expect(!LyricsResize.repeatsScroll(sameResize: sameResize, isBrowsing: isBrowsing, scrollPhase: phase))
    }

    @Test func theLineBeingReadComesBackBelowTheTopFade() {
        // At the very top the line would sit where the list fades out, all but invisible.
        #expect(LyricsResize.readingAnchor.y == LyricsScrollView.topFadeEnd)
        #expect(LyricsResize.readingAnchor.y > UnitPoint.top.y)
        #expect(LyricsResize.readingAnchor.x == UnitPoint.top.x)
    }

    @Test(arguments: [ScrollPhase.interacting])
    func aFingerOnTheLyricsEndsAPendingResize(phase: ScrollPhase) {
        #expect(LyricsResize.endsPendingResize(phase))
    }

    @Test(arguments: [ScrollPhase.idle, .animating, .decelerating, .tracking])
    func otherScrollPhasesLeaveAPendingResizeAlone(phase: ScrollPhase) {
        // Putting the line back animates the scroll itself, which mustn't cancel it.
        #expect(!LyricsResize.endsPendingResize(phase))
    }

    @Test func topmostIsTheHighestLineOnScreen() {
        let lines = VisibleLyricLines()
        #expect(lines.topmost == nil)
        lines.update(7, isVisible: true)
        lines.update(5, isVisible: true)
        lines.update(6, isVisible: true)
        #expect(lines.topmost == 5)
        lines.update(5, isVisible: false)
        #expect(lines.topmost == 6)
        // A line leaving twice, or one never seen, changes nothing.
        lines.update(5, isVisible: false)
        lines.update(40, isVisible: false)
        #expect(lines.ids == [6, 7])
        lines.clear()
        #expect(lines.topmost == nil)
    }

    /// Dragging a window's edge resizes the lyrics many times over. The line put back at each
    /// step has the one before it above it, which would be the topmost at the next.
    @Test func furtherResizesPutBackTheSameLine() {
        let lines = VisibleLyricLines()
        #expect(lines.holdReadingLine() == nil)
        lines.update(40, isVisible: true)
        lines.update(41, isVisible: true)
        let first = lines.holdReadingLine()
        #expect(first == 40)
        lines.update(39, isVisible: true)
        let second = lines.holdReadingLine()
        #expect(second == 40)

        // Once the user scrolls, it's whatever they scrolled to.
        lines.releaseReadingLine()
        lines.update(39, isVisible: false)
        lines.update(40, isVisible: false)
        let afterScrolling = lines.holdReadingLine()
        #expect(afterScrolling == 41)
    }

    @Test func aNewSongForgetsTheLineBeingRead() {
        let lines = VisibleLyricLines()
        lines.update(40, isVisible: true)
        _ = lines.holdReadingLine()
        lines.clear()
        #expect(lines.readingLine == nil)
        lines.update(0, isVisible: true)
        let line = lines.holdReadingLine()
        #expect(line == 0)
    }

    /// The app's spring takes about a second to come to rest, so the last scroll back to the sung
    /// line has to come after that.
    @Test func theLastScrollComesAfterTheSpringSettles() {
        let last = LyricsResize.settleDelay * LyricsResize.followRepeats
        #expect(last > .seconds(1))
        #expect(LyricsResize.settleDelay < .seconds(1))
    }
}
