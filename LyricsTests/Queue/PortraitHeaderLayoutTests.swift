import CoreGraphics
import Testing
@testable import Lyrics

/// iPhone Duo's closed screen upright, 466 by 678 points, less the status bar down its side
/// and the home indicator. With no status bar at the top, the top safe area is empty and the
/// player's handle moves down clear of the edge.
private let duoClosedPortrait = CGRect(x: 0, y: 0, width: 432, height: 644)
/// An iPhone 17 Pro's portrait safe area, below its status bar.
private let phonePortrait = CGRect(x: 0, y: 59, width: 402, height: 815)

@Suite("Now Playing portrait: the header clears the handle")
struct PortraitHeaderLayoutTests {
    @Test func handleReachesItsPaddingPlusItsHeight() {
        #expect(NowPlayingHandlePlacement.bottom(safeAreaTop: 59) == 1 + NowPlayingHandlePlacement.height)
        #expect(NowPlayingHandlePlacement.bottom(safeAreaTop: 0)
            == NowPlayingHandlePlacement.edgeClearance + NowPlayingHandlePlacement.height)
    }

    @Test func headerKeepsItsPlaceUnderAStatusBar() {
        let handleBottom = NowPlayingHandlePlacement.bottom(safeAreaTop: 59)
        let top = PortraitHeaderMetrics.top(in: phonePortrait, handleBottom: handleBottom)
        #expect(top == phonePortrait.minY + PortraitHeaderMetrics.margin)
        #expect(top - phonePortrait.minY > handleBottom)
    }

    @Test func headerKeepsItsPlaceWithoutAHandle() {
        // iPad and Mac show Now Playing as a section, with nothing to put away.
        #expect(PortraitHeaderMetrics.top(in: phonePortrait, handleBottom: 0) == phonePortrait.minY + 8)
    }

    @Test(arguments: [0.0, 8.0])
    func headerMovesBelowAHandleWithNoStatusBarAbove(safeAreaTop: Double) {
        let handleBottom = NowPlayingHandlePlacement.bottom(safeAreaTop: safeAreaTop)
        let top = PortraitHeaderMetrics.top(in: duoClosedPortrait, handleBottom: handleBottom)
        #expect(top - duoClosedPortrait.minY == handleBottom + PortraitHeaderMetrics.handleGap)
        #expect(top > duoClosedPortrait.minY + PortraitHeaderMetrics.margin)
    }

    @Test func landscapeMarginsAlreadyClearTheHandle() {
        // Landscape has no status bar, so the handle is always moved down there; the top
        // margins keep everything below it without help.
        let handleBottom = NowPlayingHandlePlacement.bottom(safeAreaTop: 0)
        #expect(PhoneLandscapeMetrics.margin > handleBottom)
        #expect(PadLandscapeMetrics.margin > handleBottom)
    }
}
