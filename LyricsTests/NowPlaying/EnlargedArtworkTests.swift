import Testing
@testable import Lyrics

/// The enlarged album art steps back while the queue is open on an iPhone in landscape.
@Suite("Now Playing's enlarged art and the queue")
struct EnlargedArtworkTests {
    @Test(arguments: [
        (false, false, true),   // iPhone in portrait
        (true, false, true),    // iPad, either way
        (true, true, true),
        (false, true, false)    // iPhone in landscape
    ])
    func onlyAnIPhoneInLandscapeHasNoRoom(isLarge: Bool, isLandscape: Bool, fits: Bool) {
        #expect(EnlargedArtwork.fitsQueue(isLarge: isLarge, isLandscape: isLandscape) == fits)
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
