import CoreGraphics
import Testing
@testable import Lyrics

/// The queue takes the lyrics' frame, which Now Playing makes wider than the column it lines up
/// with by the lyric lines' inset. The queue's rows sit as far in, so they end where the rest
/// of the screen does rather than past its margin.
@Suite("Queue rows line up with the lyrics")
struct QueueInsetTests {
    /// Where the queue's rows end inside a lyrics frame.
    private func rowsMaxX(in lyrics: CGRect, isLarge: Bool) -> CGFloat {
        lyrics.maxX - LyricsScrollView.lineInset(isLarge: isLarge)
    }

    @Test func standingOnATableTheRowsEndAtTheMargin() {
        // iPhone Duo's inner screen, upright and half open.
        let bounds = CGRect(x: 0, y: 80, width: 669, height: 851)
        let upper = TabletopMetrics.upperHalf(in: bounds, creaseY: 475.5)
        let inset = LyricsScrollView.lineInset(isLarge: true)
        // The lyrics beside the enlarged art, as NowPlayingLayout frames them.
        let lyrics = CGRect(x: 300, y: 120, width: upper.maxX - TabletopMetrics.margin + inset - 300, height: 300)
        #expect(rowsMaxX(in: lyrics, isLarge: true) == bounds.maxX - TabletopMetrics.margin)
    }

    @Test func heldLikeABookTheRowsStayOnTheRightPage() {
        let bounds = CGRect(x: 0, y: 0, width: 869, height: 649)
        let page = BookMetrics.rightPage(in: bounds, creaseX: 475.5)
        let inset = LyricsScrollView.lineInset(isLarge: true)
        let lyrics = CGRect(x: page.minX - inset, y: 84, width: page.width + inset * 2, height: 500)
        #expect(rowsMaxX(in: lyrics, isLarge: true) == page.maxX)
        #expect(lyrics.minX + inset == page.minX)
    }

    @Test func iPhoneLandscapeRowsEndAtTheMargin() {
        let bounds = CGRect(x: 62, y: 0, width: 750, height: 381)
        let column = CGRect(x: 82, y: 40, width: 288, height: 120)
        let lyrics = PhoneLandscapeMetrics.lyrics(
            in: bounds,
            beside: column,
            top: 78,
            lineInset: LyricsScrollView.lineInset(isLarge: false)
        )
        #expect(rowsMaxX(in: lyrics, isLarge: false) == bounds.maxX - PhoneLandscapeMetrics.margin)
    }

    @Test func largeLayoutsInsetFurtherThanPhoneOnes() {
        #expect(LyricsScrollView.lineInset(isLarge: true) == 32)
        #expect(LyricsScrollView.lineInset(isLarge: false) == 24)
    }
}
