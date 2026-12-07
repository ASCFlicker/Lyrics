import CoreGraphics
import Testing
@testable import Lyrics

@Suite("iPhone landscape Now Playing layout")
struct PhoneLandscapeLayoutTests {
    /// An iPhone 17 Pro's landscape safe area: no top inset, the Dynamic Island and home
    /// indicator taken off the sides and bottom.
    private let bounds = CGRect(x: 0, y: 0, width: 756, height: 381)
    private let margin = PhoneLandscapeMetrics.margin
    /// The transport capsule's width, which the column is never narrower than.
    private let controlsWidth: CGFloat = 288

    @Test func artSitsBelowTheTopMarginNotOnTheEdge() {
        let column = PhoneLandscapeMetrics.playerColumn(in: bounds, titleHeight: 48, controlsHeight: 150, controlsWidth: controlsWidth)
        #expect(column.artwork.minY >= bounds.minY + margin)
        #expect(column.controls.maxY <= bounds.maxY - margin)
    }

    @Test func blockIsCenteredVertically() {
        let column = PhoneLandscapeMetrics.playerColumn(in: bounds, titleHeight: 48, controlsHeight: 120, controlsWidth: controlsWidth)
        let above = column.artwork.minY - bounds.minY
        let below = bounds.maxY - column.controls.maxY
        #expect(abs(above - below) < 0.5)
    }

    @Test func artTitleAndControlsShareTheLeftMargin() {
        let column = PhoneLandscapeMetrics.playerColumn(in: bounds, titleHeight: 48, controlsHeight: 150, controlsWidth: controlsWidth)
        #expect(column.artwork.minX == bounds.minX + margin)
        #expect(column.title.minX == column.artwork.minX)
        #expect(column.controls.minX == column.artwork.minX)
    }

    @Test func piecesAreEvenlySpaced() {
        let column = PhoneLandscapeMetrics.playerColumn(in: bounds, titleHeight: 48, controlsHeight: 150, controlsWidth: controlsWidth)
        #expect(column.title.minY - column.artwork.maxY == PhoneLandscapeMetrics.gap)
        #expect(column.controls.minY - column.title.maxY == PhoneLandscapeMetrics.gap)
    }

    @Test func largeTextShrinksTheArtToKeepTheMargins() {
        let regular = PhoneLandscapeMetrics.artworkSide(in: bounds, titleHeight: 48, controlsHeight: 150, controlsWidth: controlsWidth)
        let large = PhoneLandscapeMetrics.artworkSide(in: bounds, titleHeight: 90, controlsHeight: 190, controlsWidth: controlsWidth)
        #expect(large < regular)
        let column = PhoneLandscapeMetrics.playerColumn(in: bounds, titleHeight: 90, controlsHeight: 190, controlsWidth: controlsWidth)
        #expect(column.controls.maxY <= bounds.maxY - margin + 0.5)
    }

    @Test func artIsCappedOnTallScreens() {
        let tall = CGRect(x: 0, y: 0, width: 1000, height: 600)
        let side = PhoneLandscapeMetrics.artworkSide(in: tall, titleHeight: 48, controlsHeight: 150, controlsWidth: controlsWidth)
        #expect(side <= tall.height * 0.4)
        #expect(side <= PhoneLandscapeMetrics.columnWidth(boundsWidth: tall.width, controlsWidth: controlsWidth))
    }

    @Test func textTooTallForTheScreenStartsAtTheTopMarginWithNoArt() {
        let column = PhoneLandscapeMetrics.playerColumn(in: bounds, titleHeight: 200, controlsHeight: 250, controlsWidth: controlsWidth)
        #expect(column.artwork.height == 0)
        #expect(column.artwork.minY == bounds.minY + margin)
    }
}
