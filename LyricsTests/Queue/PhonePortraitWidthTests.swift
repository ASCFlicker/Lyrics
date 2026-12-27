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
        #expect(header.minX == 30)
        #expect(header.maxX == 372)
        let player = PhonePortraitMetrics.playerColumn(in: phoneBounds, safeArea: phoneSafeArea)
        #expect(player.x == 30)
        #expect(player.width == 342)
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

    /// A small Mac window with the sidebar open: 144 points of the window, given as the safe
    /// area's leading inset. Nothing goes under it, and the header keeps its margin beside it.
    @Test(arguments: [216.0, 356.0, 496.0])
    func besideTheMacsSidebarEverythingKeepsItsMargins(width: Double) {
        let bounds = CGRect(x: 0, y: 0, width: width, height: 748)
        let sidebar = EdgeInsets(top: 52, leading: 144, bottom: 0, trailing: 0)
        let insets = PhonePortraitMetrics.spannedInsets(sidebar, coversScreen: false)
        let header = PhonePortraitMetrics.headerEdges(in: bounds, safeArea: insets)
        #expect(header.minX == PhonePortraitMetrics.headerMargin)
        #expect(header.maxX == bounds.maxX - PhonePortraitMetrics.headerMargin)
        let player = PhonePortraitMetrics.playerColumn(in: bounds, safeArea: insets)
        #expect(player.x == PhonePortraitMetrics.playerMargin)
        #expect(player.x + player.width == bounds.maxX - PhonePortraitMetrics.playerMargin)
    }

    @Test func theIPhonesPlayerSpansTheSideInsets() {
        #expect(PhonePortraitMetrics.spannedInsets(duoSafeArea, coversScreen: true) == duoSafeArea)
    }

    /// The narrowest Now Playing gets on the Mac holds the transport buttons' capsule, which
    /// keeps its size, and shows some of the title beside the header's art and the song's two buttons.
    @Test func theNarrowestMacWindowHoldsTheControls() {
        let bounds = CGRect(x: 0, y: 0, width: PhonePortraitMetrics.minimumWidth, height: 440)
        let player = PhonePortraitMetrics.playerColumn(in: bounds, safeArea: EdgeInsets())
        #expect(player.width >= 288)
        let header = PhonePortraitMetrics.headerEdges(in: bounds, safeArea: EdgeInsets())
        #expect(header.maxX - header.minX - 56 - 14 - 12 - 83 >= 44)
    }

    @Test func narrowScreenNeverGivesANegativeWidth() {
        let player = PhonePortraitMetrics.playerColumn(in: CGRect(x: 0, y: 0, width: 30, height: 200), safeArea: EdgeInsets())
        #expect(player.width == 0)
    }

    // MARK: Enlarged art

    /// On an iPhone the art stops where the lyrics still have a few lines under it.
    @Test func enlargedArtLeavesTheLyricsAFewLines() {
        let bounds = CGRect(x: 0, y: 0, width: 402, height: 780)
        #expect(PhonePortraitMetrics.enlargedArtworkSide(in: bounds, room: 420) == 260)
        // With room to spare, it takes its share of the height.
        #expect(PhonePortraitMetrics.enlargedArtworkSide(in: bounds, room: 600) == 780 * 0.42)
    }

    /// In the smallest Mac window that left it 41 points, less than the header's art has.
    @Test func enlargedArtKeepsAFairSizeInAShortWindow() {
        let bounds = CGRect(x: 0, y: 0, width: 360, height: 492)
        let side = PhonePortraitMetrics.enlargedArtworkSide(in: bounds, room: 201)
        #expect(side == 120)
        #expect(201 - side >= 72)
        // And never grows as the room shrinks.
        let sides = stride(from: 0, through: 500, by: 10).map { PhonePortraitMetrics.enlargedArtworkSide(in: bounds, room: $0) }
        #expect(sides == sides.sorted())
        #expect(sides.first == 0)
    }
}
