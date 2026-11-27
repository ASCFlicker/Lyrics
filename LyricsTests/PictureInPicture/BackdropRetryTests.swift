import Foundation
import Testing
@testable import Lyrics

/// The floating windows ask for their background several times a second; art that fails to
/// load waits a while before it's asked for again.
@Suite("Floating lyrics artwork retry")
struct BackdropRetryTests {
    let art = URL(string: "https://i.scdn.co/image/abc")!
    let otherArt = URL(string: "https://i.scdn.co/image/def")!
    let start = Date(timeIntervalSinceReferenceDate: 800_000_000)

    @Test func newArtLoadsStraightAway() {
        let retry = BackdropRetry()
        #expect(retry.mayLoad(art, at: start))
    }

    @Test func failedArtWaitsBeforeTryingAgain() {
        var retry = BackdropRetry()
        retry.failed(art, at: start)

        // The next tick, and the ones after it, leave it alone.
        #expect(!retry.mayLoad(art, at: start.addingTimeInterval(0.2)))
        #expect(!retry.mayLoad(art, at: start.addingTimeInterval(BackdropRetry.delay - 1)))
        #expect(retry.mayLoad(art, at: start.addingTimeInterval(BackdropRetry.delay)))
        // Other songs' art isn't held up.
        #expect(retry.mayLoad(otherArt, at: start.addingTimeInterval(0.2)))
    }

    @Test func failingAgainStartsTheWaitAgain() {
        var retry = BackdropRetry()
        retry.failed(art, at: start)
        let retried = start.addingTimeInterval(BackdropRetry.delay)

        retry.failed(art, at: retried)

        #expect(!retry.mayLoad(art, at: retried.addingTimeInterval(1)))
    }

    @Test func artThatLoadsIsNoLongerHeldBack() {
        var retry = BackdropRetry()
        retry.failed(art, at: start)

        retry.loaded(art)

        #expect(retry.mayLoad(art, at: start.addingTimeInterval(1)))
    }
}
