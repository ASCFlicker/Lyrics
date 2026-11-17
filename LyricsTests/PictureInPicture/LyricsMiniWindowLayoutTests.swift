import CoreGraphics
import Testing
@testable import Lyrics

@Suite("Mac floating lyrics window layout")
struct LyricsMiniWindowLayoutTests {
    /// A 1440×900 screen less a 25-point menu bar.
    let screen = CGRect(x: 0, y: 0, width: 1440, height: 875)

    @Test func keepsTheStripsShape() {
        let size = LyricsMiniWindowLayout.size(width: 630)
        #expect(size == LyricsPiPCard.size)
        let small = LyricsMiniWindowLayout.size(width: 420)
        #expect(small.height == 180)
    }

    @Test func opensAtTheTopRightOfTheScreen() {
        let frame = LyricsMiniWindowLayout.defaultFrame(in: screen)
        #expect(frame.width == LyricsMiniWindowLayout.defaultWidth)
        #expect(frame.maxX == screen.maxX - LyricsMiniWindowLayout.margin)
        #expect(frame.maxY == screen.maxY - LyricsMiniWindowLayout.margin)
    }

    @Test func opensSmallerOnATinyScreen() {
        let tiny = CGRect(x: 0, y: 0, width: 300, height: 400)
        let frame = LyricsMiniWindowLayout.defaultFrame(in: tiny)
        #expect(frame.width == LyricsMiniWindowLayout.minimumWidth)
    }

    @Test func aFrameOnScreenStaysWhereItIs() {
        let frame = CGRect(x: 100, y: 200, width: 500, height: 214)
        #expect(LyricsMiniWindowLayout.fitted(frame, in: screen) == frame)
    }

    @Test func aFrameOffScreenComesBack() {
        // Saved on a display to the right that's since been unplugged.
        let frame = CGRect(x: 2000, y: 300, width: 420, height: 180)
        let fitted = LyricsMiniWindowLayout.fitted(frame, in: screen)
        #expect(fitted.maxX == screen.maxX)
        #expect(fitted.minY == 300)
        #expect(screen.contains(fitted))

        let below = LyricsMiniWindowLayout.fitted(CGRect(x: 100, y: -500, width: 420, height: 180), in: screen)
        #expect(below.minY == screen.minY)
        #expect(below.minX == 100)
    }

    @Test func sizeIsKeptWithinLimits() {
        let tooSmall = LyricsMiniWindowLayout.fitted(CGRect(x: 100, y: 100, width: 100, height: 100), in: screen)
        #expect(tooSmall.width == LyricsMiniWindowLayout.minimumWidth)
        #expect(tooSmall.height == LyricsMiniWindowLayout.size(width: LyricsMiniWindowLayout.minimumWidth).height)
        // The top-left corner stays put as it shrinks or grows.
        #expect(tooSmall.maxY == 200)

        let tooBig = LyricsMiniWindowLayout.fitted(CGRect(x: 0, y: 0, width: 3000, height: 1286), in: screen)
        #expect(tooBig.width == LyricsMiniWindowLayout.maximumWidth)
        #expect(screen.contains(tooBig))
    }

    @Test func neverOutgrowsTheScreen() {
        let small = CGRect(x: 0, y: 0, width: 800, height: 600)
        let fitted = LyricsMiniWindowLayout.fitted(CGRect(x: 0, y: 0, width: 1000, height: 429), in: small)
        #expect(fitted.width == 800)
        #expect(small.contains(fitted))
    }

    @Test func theStripScalesWithTheWindow() {
        #expect(LyricsMiniWindowLayout.scale(for: LyricsPiPCard.size) == 1)
        #expect(LyricsMiniWindowLayout.scale(for: CGSize(width: 315, height: 135)) == 0.5)
        // An off-shape size (mid-resize) fits the strip inside rather than cropping it.
        #expect(LyricsMiniWindowLayout.scale(for: CGSize(width: 630, height: 135)) == 0.5)
    }
}
