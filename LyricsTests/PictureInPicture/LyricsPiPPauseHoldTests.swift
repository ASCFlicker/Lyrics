import Testing
@testable import Lyrics

@Suite("Floating lyrics window's pause")
struct LyricsPiPPauseHoldTests {
    @Test func aPauseFromTheWindowIsTakenOnceItsWaitIsOver() {
        var hold = LyricsPiPPauseHold()
        hold.windowOpened()
        let request = hold.pauseRequested()
        #expect(request != nil)
        #expect(hold.isPausePending)
        let pauses = hold.commit(request!)
        #expect(pauses)
        #expect(!hold.isPausePending)
    }

    @Test func closingTheWindowDropsThePauseItsCloseButtonAskedFor() {
        var hold = LyricsPiPPauseHold()
        hold.windowOpened()
        let request = hold.pauseRequested()!
        hold.windowClosing()
        let pauses = hold.commit(request)
        #expect(!pauses)
        #expect(!hold.isPausePending)
    }

    @Test func aPauseAskedForWhileTheWindowClosesIsIgnored() {
        var hold = LyricsPiPPauseHold()
        hold.windowOpened()
        hold.windowClosing()
        #expect(hold.pauseRequested() == nil)
        #expect(!hold.isPausePending)
    }

    @Test func playingAgainDropsAWaitingPause() {
        var hold = LyricsPiPPauseHold()
        hold.windowOpened()
        let request = hold.pauseRequested()!
        hold.playRequested()
        let pauses = hold.commit(request)
        #expect(!pauses)
    }

    @Test func onlyTheLatestPauseIsTaken() {
        var hold = LyricsPiPPauseHold()
        hold.windowOpened()
        let first = hold.pauseRequested()!
        hold.playRequested()
        let second = hold.pauseRequested()!
        let firstPauses = hold.commit(first)
        let secondPauses = hold.commit(second)
        #expect(!firstPauses)
        #expect(secondPauses)
    }

    @Test func reopeningTheWindowLetsItsPausesCountAgain() {
        var hold = LyricsPiPPauseHold()
        hold.windowOpened()
        hold.windowClosing()
        hold.windowOpened()
        let request = hold.pauseRequested()
        #expect(request != nil)
        let pauses = hold.commit(request!)
        #expect(pauses)
    }
}
