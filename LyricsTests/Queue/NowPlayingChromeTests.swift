import CoreGraphics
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

    @Test func aFailedTranslationShowsOverTheLyricsAndNotTheQueue() {
        #expect(NowPlayingNotices.showsTranslationFailure(translating: true, failed: true, showsQueue: false))
        #expect(!NowPlayingNotices.showsTranslationFailure(translating: true, failed: true, showsQueue: true))
        #expect(!NowPlayingNotices.showsTranslationFailure(translating: false, failed: true, showsQueue: false))
        // Where there's room over the lyrics it's up there, clear of the line just sung.
        #expect(NowPlayingNotices.top(hasRoomAbove: true) < NowPlayingNotices.top(hasRoomAbove: false))
    }
}
