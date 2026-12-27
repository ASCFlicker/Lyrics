import CoreGraphics
import SwiftUI
import Testing
@testable import Lyrics

/// The browse sections on short screens and on iPhone Duo's open inner screen: the mini
/// player steps aside for the keyboard when there's little room, and toasts keep off the crease.
@Suite("Browse sections: mini player room and toasts off the crease")
struct BrowseFoldTests {
    // MARK: Mini player

    @Test func miniPlayerStaysWithoutTheKeyboard() {
        #expect(MiniPlayerRoom.shows(isKeyboardUp: false, height: 150))
        #expect(MiniPlayerRoom.shows(isKeyboardUp: false, height: 800))
    }

    @Test func miniPlayerStaysAboveTheKeyboardOnATallScreen() {
        // An iPad upright with the keyboard up has about 750 pt above it.
        #expect(MiniPlayerRoom.shows(isKeyboardUp: true, height: 750))
        #expect(MiniPlayerRoom.shows(isKeyboardUp: true, height: MiniPlayerRoom.minimumHeight))
    }

    @Test func miniPlayerStepsAsideForTheKeyboardOnAPhone() {
        // An iPhone upright has about 480 pt above it, and on its side only a strip.
        #expect(!MiniPlayerRoom.shows(isKeyboardUp: true, height: 480))
        #expect(!MiniPlayerRoom.shows(isKeyboardUp: true, height: 180))
        #expect(!MiniPlayerRoom.shows(isKeyboardUp: true, height: MiniPlayerRoom.minimumHeight - 1))
    }

    // MARK: The crease

    @Test func theWholeScreenIsTheSafeAreaGrownByItsInsets() {
        // The open Duo held wide: the status bar runs down the right side.
        let screen = ScreenCrease.screen(
            safeAreaFrame: CGRect(x: 0, y: 0, width: 1232, height: 904),
            insets: EdgeInsets(top: 0, leading: 0, bottom: 20, trailing: 82)
        )
        #expect(screen == CGRect(x: 0, y: 0, width: 1314, height: 924))
    }

    @Test func theCreaseRunsDownTheMiddleOnlyWhileUnfoldedAndWide() {
        let wide = CGRect(x: 0, y: 0, width: 1314, height: 924)
        let tall = CGRect(x: 0, y: 0, width: 924, height: 1314)
        #expect(ScreenCrease.verticalCreaseX(isUnfolded: true, screen: wide) == 657)
        // Closed, or a phone without a hinge.
        #expect(ScreenCrease.verticalCreaseX(isUnfolded: false, screen: wide) == nil)
        // Turned upright, the crease runs across, well below the toast.
        #expect(ScreenCrease.verticalCreaseX(isUnfolded: true, screen: tall) == nil)
    }

    @Test func toastIsCenteredWithoutACrease() {
        #expect(ToastPlacement.leftPageWidth(creaseX: nil, span: 0...1200) == nil)
    }

    @Test func toastMovesToTheLeftPageWhenTheCreaseCrossesTheSection() {
        // The section runs from the screen's left edge to the side tab bar.
        let width = ToastPlacement.leftPageWidth(creaseX: 657, span: 0...1197)
        #expect(width == 657 - ToastPlacement.creaseGap)
        // Centered in that width, it's a page's middle, clear of the crease.
        if let width { #expect(width / 2 < 657) }
    }

    @Test func toastStaysCenteredWhenTheCreaseIsOutsideTheSection() {
        // A section beside a sidebar that holds the crease, or one wholly on one page.
        #expect(ToastPlacement.leftPageWidth(creaseX: 657, span: 700...1314) == nil)
        #expect(ToastPlacement.leftPageWidth(creaseX: 657, span: 0...600) == nil)
    }
}
