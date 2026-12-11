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

    @Test func duoButtonsGoUpToTheStatusBarColumn() {
        let header = PhonePortraitMetrics.headerEdges(in: duoBounds, safeArea: duoSafeArea)
        // The safe area's edge, so they don't reach into the column with the clock and camera.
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

    @Test func duoSideColumnHoldsAButtonBelowTheStatusBar() throws {
        let column = try #require(PhonePortraitMetrics.sideColumn(in: duoBounds, safeArea: duoSafeArea))
        // Centered in the 84-point column between the safe area's edge and the screen's.
        #expect(column.midX == duoBounds.maxX + 42)
        #expect(column.top == PhonePortraitMetrics.sideButtonTop)
        // Below the camera, clock, Wi-Fi, and a Live Activity, which reach about 235 points.
        #expect(column.top > 235)
    }

    @Test func sideColumnOnTheLeftWhenFlipped() throws {
        let column = try #require(PhonePortraitMetrics.sideColumn(in: duoBounds, safeArea: duoFlippedSafeArea))
        #expect(column.midX == -42)
    }

    @Test func noSideColumnWithoutAWideSideInset() {
        #expect(PhonePortraitMetrics.sideColumn(in: phoneBounds, safeArea: phoneSafeArea) == nil)
        let narrow = EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: PhonePortraitMetrics.sideColumnMinimum - 1)
        #expect(PhonePortraitMetrics.sideColumn(in: duoBounds, safeArea: narrow) == nil)
    }

    @Test func sideButtonCountsFromTheScreensTop() throws {
        // A status bar along the top as well would push the safe area's top down; the button
        // still sits the same distance from the screen's top.
        let insets = EdgeInsets(top: 20, leading: 0, bottom: 0, trailing: 84)
        let bounds = CGRect(x: 0, y: 20, width: 382, height: 624)
        let column = try #require(PhonePortraitMetrics.sideColumn(in: bounds, safeArea: insets))
        #expect(column.top == PhonePortraitMetrics.sideButtonTop)
    }

    @Test func lyricsStopShortOfASideColumnWithAButton() {
        // Reaching the safe area's edge, their scroll view would grow over the button.
        let span = PhonePortraitMetrics.lyricsSpan(in: duoBounds, safeArea: duoSafeArea, buttonsAtSide: true)
        #expect(span.minX == 0)
        #expect(span.minX + span.width < duoBounds.maxX)
        let flipped = PhonePortraitMetrics.lyricsSpan(in: duoBounds, safeArea: duoFlippedSafeArea, buttonsAtSide: true)
        #expect(flipped.minX > duoBounds.minX)
        #expect(flipped.minX + flipped.width == duoBounds.maxX)
    }

    @Test func lyricsKeepTheFullWidthWithoutASideButton() {
        // Buttons in the header, or no side column, as on other iPhones.
        let empty = PhonePortraitMetrics.lyricsSpan(in: duoBounds, safeArea: duoSafeArea, buttonsAtSide: false)
        #expect(empty.minX == 0 && empty.width == duoBounds.width)
        let phone = PhonePortraitMetrics.lyricsSpan(in: phoneBounds, safeArea: phoneSafeArea, buttonsAtSide: true)
        #expect(phone.minX == 0 && phone.width == phoneBounds.width)
    }
}
