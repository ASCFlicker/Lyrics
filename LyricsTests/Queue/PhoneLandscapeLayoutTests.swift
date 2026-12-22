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
        // The title gives up height, and no gap is kept for the missing art, so the controls
        // still end at the bottom margin.
        #expect(column.title.minY == bounds.minY + margin)
        #expect(column.title.height < 200)
        #expect(column.controls.minY == column.title.maxY + PhoneLandscapeMetrics.gap)
        #expect(column.controls.maxY == bounds.maxY - margin)
    }

    // MARK: Large text

    /// iPhone SE's landscape screen, the shortest there is.
    private static let small = CGRect(x: 0, y: 0, width: 667, height: 375)
    private static let regular = CGRect(x: 0, y: 0, width: 756, height: 381)

    /// Title heights up to two lines at the largest text size, over controls with their times
    /// at that size.
    @Test(arguments: [regular, small], [49.0, 85, 128, 198])
    func controlsStayOnTheScreenAtEveryTextSize(bounds: CGRect, titleHeight: Double) {
        let column = PhoneLandscapeMetrics.playerColumn(
            in: bounds, titleHeight: titleHeight, controlsHeight: 204, controlsWidth: controlsWidth
        )
        #expect(column.artwork.minY >= bounds.minY + margin - 0.001)
        #expect(column.controls.maxY <= bounds.maxY - margin + 0.001)
        #expect(column.controls.minY - column.title.maxY == PhoneLandscapeMetrics.gap)
    }

    @Test func controlsTooTallOnTheirOwnKeepTheirLastRow() {
        let column = PhoneLandscapeMetrics.playerColumn(in: Self.small, titleHeight: 85, controlsHeight: 360, controlsWidth: controlsWidth)
        #expect(column.controls.maxY == Self.small.maxY - margin)
    }

    @Test(arguments: [regular, small], [49.0, 85, 128, 198])
    func enlargedTitleStaysBelowTheButtons(bounds: CGRect, titleHeight: Double) {
        let top = PhoneLandscapeMetrics.buttonsBottom(in: bounds, buttonsHeight: 54)
        let controls = CGRect(x: 392, y: bounds.maxY - margin - 186, width: 300, height: 186)
        let title = PhoneLandscapeMetrics.enlargedTitle(above: controls, top: top, height: titleHeight)
        #expect(title.minY >= top)
        #expect(title.maxY <= controls.minY)
        let room = PhoneLandscapeMetrics.enlargedTitleRoom(above: controls, top: top)
        if titleHeight <= room {
            // With room for it, it's where it always was: over the controls, a gap apart.
            #expect(title.maxY == controls.minY - PhoneLandscapeMetrics.enlargedTitleGap)
            #expect(title.height == CGFloat(titleHeight))
        }
    }

    /// With the art enlarged, the lyrics' place is too low for the queue: its header alone is
    /// 44 points, and a row 56.
    @Test(arguments: [regular, small])
    func enlargedArtLeavesNoRoomForTheQueue(bounds: CGRect) {
        let top = PhoneLandscapeMetrics.buttonsBottom(in: bounds, buttonsHeight: 54)
        let controls = CGRect(x: 392, y: bounds.maxY - margin - 170, width: 300, height: 170)
        let title = PhoneLandscapeMetrics.enlargedTitle(above: controls, top: top, height: 49)
        #expect(title.minY - 8 - top < 44 + 56)

        #expect(!EnlargedArtwork.fitsQueue(in: bounds.size, isLarge: false, isLandscape: true))
        // The usual arrangement has the screen's height for it.
        let usual = PhoneLandscapeMetrics.lyricsTop(in: bounds, buttonsHeight: 54)
        #expect(bounds.maxY - usual > 44 + 56 * 3)
    }
}
