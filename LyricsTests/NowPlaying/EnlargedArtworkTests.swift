import CoreGraphics
import Testing
@testable import Lyrics

/// The enlarged album art steps back while the queue is open on an iPhone in landscape.
@Suite("Now Playing's enlarged art and the queue")
struct EnlargedArtworkTests {
    /// Sizes inside the safe area, or a Mac window's without its title bar and sidebar.
    @Test(arguments: [
        (CGSize(width: 402, height: 778), false, true),   // iPhone 17 Pro
        (CGSize(width: 375, height: 647), false, true),   // iPhone SE
        (CGSize(width: 320, height: 548), false, true),   // iPhone SE, zoomed
        (CGSize(width: 594, height: 432), false, false),  // iPhones in landscape
        (CGSize(width: 756, height: 381), false, false),
        (CGSize(width: 1024, height: 1322), true, true),  // iPad, either way
        (CGSize(width: 1133, height: 700), true, true),
        (CGSize(width: 1000, height: 648), true, true),   // The Mac's usual window
        (CGSize(width: 856, height: 648), true, true),    // and with the sidebar open
        (CGSize(width: 360, height: 440), false, false),  // The smallest Mac windows
        (CGSize(width: 360, height: 500), false, false),
        (CGSize(width: 720, height: 540), true, false),
        (CGSize(width: 720, height: 740), true, false)
    ])
    func smallScreensHaveNoRoom(size: CGSize, isLarge: Bool, fits: Bool) {
        let isLandscape = NowPlayingLayout.isLandscape(size, isLarge: isLarge)
        #expect(EnlargedArtwork.fitsQueue(in: size, isLarge: isLarge, isLandscape: isLandscape) == fits)
    }

    @Test func theLargestTextLeavesAnIPhoneNoRoom() {
        let size = CGSize(width: 402, height: 778)
        #expect(!EnlargedArtwork.fitsQueue(in: size, isLarge: false, isLandscape: false, hasLargestType: true))
    }

    // MARK: Portrait or landscape

    @Test(arguments: [
        (CGSize(width: 594, height: 432), true),  // iPhone Duo, closed
        (CGSize(width: 667, height: 375), true),
        (CGSize(width: 832, height: 419), true),
        (CGSize(width: 600, height: 440), true),
        // Mac windows too narrow for the lyrics beside the player.
        (CGSize(width: 450, height: 440), false),
        (CGSize(width: 520, height: 440), false),
        (CGSize(width: 561, height: 560), false),
        (CGSize(width: 402, height: 778), false)
    ])
    func nearlySquareWindowsGetThePortraitArrangement(size: CGSize, isLandscape: Bool) {
        #expect(NowPlayingLayout.isLandscape(size, isLarge: false) == isLandscape)
    }

    @Test func largeWindowsGoByTheirShape() {
        #expect(NowPlayingLayout.isLandscape(CGSize(width: 741, height: 740), isLarge: true))
        #expect(!NowPlayingLayout.isLandscape(CGSize(width: 740, height: 740), isLarge: true))
    }

    /// A tap on the art to enlarge it never makes it smaller.
    @Test(arguments: [440.0, 480.0, 520.0, 560.0, 599.0])
    func enlargedArtIsNeverSmallerInALandscapeWindow(height: Double) {
        for width in stride(from: max(600, height + 1), through: 719, by: 7) {
            let bounds = CGRect(x: 0, y: 0, width: width, height: height)
            #expect(NowPlayingLayout.isLandscape(bounds.size, isLarge: false))
            let usual = PhoneLandscapeMetrics.artworkSide(in: bounds, titleHeight: 40, controlsHeight: 140, controlsWidth: 288)
            #expect(PhoneLandscapeMetrics.enlargedArtwork(in: bounds, controlsWidth: 288).width >= usual)
        }
    }

    @Test func theArtStepsBackWhileTheQueueIsOpen() {
        #expect(!EnlargedArtwork.isShown(true, showsQueue: true, fitsQueue: false))
        // And grows again when it closes.
        #expect(EnlargedArtwork.isShown(true, showsQueue: false, fitsQueue: false))
        // Elsewhere the queue shares the screen with it.
        #expect(EnlargedArtwork.isShown(true, showsQueue: true, fitsQueue: true))
        #expect(!EnlargedArtwork.isShown(false, showsQueue: false, fitsQueue: true))
    }

    /// The art is small because of the queue, though it was enlarged before: a tap enlarges it,
    /// as it looks like it would, and closes the queue it has no room for.
    @Test func aTapWhileTheQueueIsOpenEnlargesTheArt() {
        let shown = EnlargedArtwork.isShown(true, showsQueue: true, fitsQueue: false)
        let after = EnlargedArtwork.tapped(isShown: shown, showsQueue: true, fitsQueue: false)
        #expect(after.enlarged)
        #expect(!after.showsQueue)
        #expect(EnlargedArtwork.isShown(after.enlarged, showsQueue: after.showsQueue, fitsQueue: false))
    }

    @Test func aTapElsewhereLeavesTheQueueOpen() {
        let grown = EnlargedArtwork.tapped(isShown: false, showsQueue: true, fitsQueue: true)
        #expect(grown == (true, true))
        let shrunk = EnlargedArtwork.tapped(isShown: true, showsQueue: true, fitsQueue: true)
        #expect(shrunk == (false, true))
        #expect(EnlargedArtwork.tapped(isShown: true, showsQueue: false, fitsQueue: false) == (false, false))
    }
}
