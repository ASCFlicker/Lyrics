import CoreGraphics
import SwiftUI
import Testing
@testable import Lyrics

/// iPhone Duo's closed screen upright is 466 by 678 points. Its status bar and camera run down
/// the right side, so the safe area loses 84 points there for the whole height, and 34 at the
/// bottom for the home indicator, as measured on the simulator.
private let duoSafeArea = EdgeInsets(top: 0, leading: 0, bottom: 34, trailing: 84)
private let duoBounds = CGRect(x: 0, y: 0, width: 382, height: 644)
/// The same screen turned the other way up, with the column down the left side.
private let duoFlippedSafeArea = EdgeInsets(top: 0, leading: 84, bottom: 34, trailing: 0)
/// An iPhone 17 Pro's portrait safe area, below its status bar, with no side insets.
private let phoneSafeArea = EdgeInsets(top: 59, leading: 0, bottom: 34, trailing: 0)
private let phoneBounds = CGRect(x: 0, y: 59, width: 402, height: 815)

@Suite("Now Playing portrait: across the screen beside a status bar down the side")
struct PhonePortraitWidthTests {
    @Test func phoneWithoutSideInsetsKeepsItsMargins() {
        let header = PhonePortraitMetrics.headerEdges(in: phoneBounds, safeArea: phoneSafeArea)
        #expect(header.minX == 20)
        #expect(header.maxX == 382)
        let player = PhonePortraitMetrics.playerColumn(in: phoneBounds, safeArea: phoneSafeArea)
        #expect(player.x == 24)
        #expect(player.width == 354)
    }

    @Test func duoHeaderGoesUpToTheStatusBarColumn() {
        let header = PhonePortraitMetrics.headerEdges(in: duoBounds, safeArea: duoSafeArea)
        // The safe area's edge, so the title doesn't reach into the column with the clock and
        // camera. (The buttons are in the side toolbar there, so the title takes the row.)
        #expect(header.maxX == duoBounds.maxX)
        // The art's side has no inset, so it keeps its margin from the screen's edge.
        #expect(header.minX == PhonePortraitMetrics.headerMargin)
    }

    @Test func duoPlayerTakesTheWholeScreenWidth() {
        let player = PhonePortraitMetrics.playerColumn(in: duoBounds, safeArea: duoSafeArea)
        let screenWidth: CGFloat = 466
        #expect(player.x == PhonePortraitMetrics.playerMargin)
        #expect(player.x + player.width == screenWidth - PhonePortraitMetrics.playerMargin)
        // Wider than the safe area, past the status bar's column.
        #expect(player.x + player.width > duoBounds.maxX)
    }

    @Test func columnOnTheLeftMirrorsIt() {
        // Bounds start after the inset, as SwiftUI gives them inside the safe area.
        let bounds = CGRect(x: 0, y: 0, width: 382, height: 644)
        let header = PhonePortraitMetrics.headerEdges(in: bounds, safeArea: duoFlippedSafeArea)
        #expect(header.minX == bounds.minX)
        #expect(header.maxX == bounds.maxX - PhonePortraitMetrics.headerMargin)
        let player = PhonePortraitMetrics.playerColumn(in: bounds, safeArea: duoFlippedSafeArea)
        #expect(player.x == -84 + PhonePortraitMetrics.playerMargin)
        #expect(player.width == 466 - PhonePortraitMetrics.playerMargin * 2)
    }

    @Test func smallSideInsetLeavesTheMargin() {
        // An inset narrower than the margin, as a rounded corner might ask for, changes nothing
        // in the header: the margin from the screen's edge already clears it.
        let inset = EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 8)
        let bounds = CGRect(x: 0, y: 0, width: 392, height: 800)
        let header = PhonePortraitMetrics.headerEdges(in: bounds, safeArea: inset)
        #expect(header.maxX == bounds.maxX + 8 - PhonePortraitMetrics.headerMargin)
    }

    @Test func narrowScreenNeverGivesANegativeWidth() {
        let player = PhonePortraitMetrics.playerColumn(in: CGRect(x: 0, y: 0, width: 30, height: 200), safeArea: EdgeInsets())
        #expect(player.width == 0)
    }
}
