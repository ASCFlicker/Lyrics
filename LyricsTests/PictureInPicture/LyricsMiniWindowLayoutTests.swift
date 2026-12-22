import CoreGraphics
import SwiftUI
import Testing
@testable import Lyrics

@Suite("Mac floating lyrics window layout")
struct LyricsMiniWindowLayoutTests {
    /// A 1440×900 screen less a 25-point menu bar.
    let screen = CGRect(x: 0, y: 0, width: 1440, height: 875)

    @Test func opensAsTheStrip() {
        let size = LyricsMiniWindowLayout.size(width: 630)
        #expect(size == LyricsPiPCard.size)
        #expect(LyricsMiniWindowLayout.size(width: 420).height == 180)
        // The smallest window is still the strip's shape, so the sung and next lines fit.
        #expect(LyricsMiniWindowLayout.minimumSize == CGSize(width: 280, height: 120))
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
        #expect(frame.width == LyricsMiniWindowLayout.minimumSize.width)
    }

    @Test func aFrameOnScreenStaysWhereItIs() {
        let strip = CGRect(x: 100, y: 200, width: 500, height: 214)
        #expect(LyricsMiniWindowLayout.fitted(strip, in: screen) == strip)
        // Any shape is fine, tall ones included.
        let tall = CGRect(x: 100, y: 100, width: 420, height: 600)
        #expect(LyricsMiniWindowLayout.fitted(tall, in: screen) == tall)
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
        let tooSmall = LyricsMiniWindowLayout.fitted(CGRect(x: 100, y: 100, width: 100, height: 50), in: screen)
        #expect(tooSmall.size == LyricsMiniWindowLayout.minimumSize)
        // The top-left corner stays put as it shrinks or grows.
        #expect(tooSmall.maxY == 150)

        let tooTall = LyricsMiniWindowLayout.fitted(CGRect(x: 0, y: 0, width: 400, height: 3000), in: screen)
        #expect(tooTall.width == 400)
        #expect(tooTall.height == screen.height)
        #expect(screen.contains(tooTall))
    }

    @Test func theLyricsScaleWithTheWindow() {
        #expect(LyricsMiniWindowLayout.scale(for: LyricsPiPCard.size) == 1)
        #expect(LyricsMiniWindowLayout.scale(for: CGSize(width: 315, height: 135)) == 0.5)
        // A short, wide window scales by its height, so the two lines still fit.
        #expect(LyricsMiniWindowLayout.scale(for: CGSize(width: 630, height: 135)) == 0.5)
        // A tall one scales by its width.
        #expect(LyricsMiniWindowLayout.scale(for: CGSize(width: 315, height: 600)) == 0.5)
    }

    @Test func aTallerWindowLaysOutLongerToShowMoreLines() {
        #expect(LyricsMiniWindowLayout.layoutSize(for: CGSize(width: 420, height: 180)) == LyricsPiPCard.size)
        #expect(LyricsMiniWindowLayout.layoutSize(for: CGSize(width: 315, height: 600)) == CGSize(width: 630, height: 1200))
        #expect(LyricsMiniWindowLayout.layoutSize(for: CGSize(width: 630, height: 135)) == CGSize(width: 1260, height: 270))
    }

    @Test func aTallNarrowWindowAsksForMoreLines() {
        // The strip, and windows a little taller, fit in the usual count.
        #expect(LyricsMiniWindowLayout.laterLines(for: CGSize(width: 420, height: 180)) == LyricsMiniWindowLayout.fewestLaterLines)
        #expect(LyricsMiniWindowLayout.laterLines(for: CGSize(width: 1400, height: 1400)) == LyricsMiniWindowLayout.fewestLaterLines)
        #expect(LyricsMiniWindowLayout.laterLines(for: CGSize(width: 420, height: 1001)) > LyricsMiniWindowLayout.fewestLaterLines)
        // The most any window can ask for.
        #expect(LyricsMiniWindowLayout.laterLines(for: CGSize(width: 280, height: 1400)) == 76)
        // No window yet.
        #expect(LyricsMiniWindowLayout.laterLines(for: .zero) == LyricsMiniWindowLayout.fewestLaterLines)
    }

    /// Draws the window's lyrics with as many short lines as it asks for, and looks for one just
    /// above where they fade out at the bottom.
    @MainActor
    @Test(arguments: [CGSize(width: 280, height: 1400), CGSize(width: 280, height: 1001), CGSize(width: 420, height: 800), CGSize(width: 1400, height: 1400)])
    func theLinesReachTheBottomOfTheWindow(size: CGSize) throws {
        let layout = LyricsMiniWindowLayout.layoutSize(for: size)
        /// The pixels from 130 to 50 points above the bottom, which is more than a line's height.
        func bottom(later: [String]) throws -> [UInt8] {
            let frame = LyricsPiPFrame(title: "S", artist: "A", content: .lyrics(previous: nil, current: [.init(text: "one")], next: "two"), isPlaying: true, later: later)
            let image = try #require(ImageRenderer(content: LyricsPiPScene(frame: frame, backdrop: nil, size: layout)).cgImage)
            let band = try #require(image.cropping(to: CGRect(x: 0, y: layout.height - 130, width: layout.width, height: 80)))
            var pixels = [UInt8](repeating: 0, count: band.width * band.height)
            pixels.withUnsafeMutableBytes { buffer in
                let context = CGContext(data: buffer.baseAddress, width: band.width, height: band.height, bitsPerComponent: 8,
                                        bytesPerRow: band.width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
                context?.draw(band, in: CGRect(x: 0, y: 0, width: band.width, height: band.height))
            }
            return pixels
        }
        let lines = (0..<LyricsMiniWindowLayout.laterLines(for: size)).map { "line \($0)" }
        #expect(try bottom(later: lines) != bottom(later: []))
    }
}
