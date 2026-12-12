import Testing
@testable import Lyrics

/// Where Now Playing's buttons and its way back to the mini player go: the system's side
/// toolbar where it lays bars down the side of the screen, as on iPhone Duo, and the header
/// with its handle everywhere else.
@Suite("Now Playing's buttons: the side toolbar on iPhone Duo, the header elsewhere")
struct NowPlayingChromeTests {
    @Test func duoPlayerClosesFromTheSideToolbar() {
        let chrome = NowPlayingChrome(hasDismissal: true, barsAreVertical: true)
        #expect(chrome.usesToolbar)
        #expect(chrome.closesFromToolbar)
        // The toolbar has the header's buttons, and the handle stays to pull the player down.
        #expect(chrome.showsHandle)
        #expect(!chrome.showsHeaderButtons)
    }

    @Test func iPhonePlayerKeepsItsHeaderAndHandle() {
        let chrome = NowPlayingChrome(hasDismissal: true, barsAreVertical: false)
        #expect(!chrome.usesToolbar)
        #expect(!chrome.closesFromToolbar)
        #expect(chrome.showsHandle)
        #expect(chrome.showsHeaderButtons)
    }

    @Test func nowPlayingTabHasNothingToClose() {
        // iPad and Mac show Now Playing as a section, which isn't put away.
        let chrome = NowPlayingChrome(hasDismissal: false, barsAreVertical: false)
        #expect(!chrome.showsHandle)
        #expect(!chrome.closesFromToolbar)
        #expect(chrome.showsHeaderButtons)
    }

    @Test func sideBarsWithoutAPlayerToPutAwayHaveNoClose() {
        let chrome = NowPlayingChrome(hasDismissal: false, barsAreVertical: true)
        #expect(chrome.usesToolbar)
        #expect(!chrome.closesFromToolbar)
        #expect(!chrome.showsHandle)
        #expect(!chrome.showsHeaderButtons)
    }


    @Test func sideToolbarStepsAsideWhileThePlayerIsPulled() {
        let duo = NowPlayingChrome(hasDismissal: true, barsAreVertical: true)
        #expect(duo.showsToolbar(isUp: true, whilePulling: false))
        #expect(!duo.showsToolbar(isUp: true, whilePulling: true))
        // Elsewhere there's no side toolbar to show, pulled or not.
        let phone = NowPlayingChrome(hasDismissal: true, barsAreVertical: false)
        #expect(!phone.showsToolbar(isUp: true, whilePulling: false))
    }

    @Test func sideToolbarGoesWithThePlayerWhenItsPutAway() {
        // Close, the handle, a pull that's let go, or a link to a page: the system keeps the
        // bar where it is, so it mustn't stay behind, or come back, as the player slides off.
        let duo = NowPlayingChrome(hasDismissal: true, barsAreVertical: true)
        #expect(!duo.showsToolbar(isUp: false, whilePulling: false))
        #expect(!duo.showsToolbar(isUp: false, whilePulling: true))
    }
}
