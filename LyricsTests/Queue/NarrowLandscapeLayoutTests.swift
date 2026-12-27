import CoreGraphics
import Testing
@testable import Lyrics

/// iPhone Duo's closed screen turned on its side, as in "tabletop" use: 678 by 466 points,
/// less about 84 on the camera's side and the home indicator. The 34% player column is only
/// about 200 points wide there, narrower than the transport capsule, which used to spill
/// over the lyrics.
private let duoClosedLandscape = CGRect(x: 84, y: 0, width: 594, height: 432)
/// An iPhone 17 Pro's landscape safe area. Its 34% share, 257 points, is narrower than the
/// capsule too, as on every iPhone, so the column widens a little here as well.
private let phoneLandscape = CGRect(x: 0, y: 0, width: 756, height: 381)
/// A landscape screen wide enough that the column's share, 306 points, holds the capsule.
private let wideLandscape = CGRect(x: 0, y: 0, width: 900, height: 420)
/// The transport capsule's width: three 52 pt transport buttons, two 44 pt mode buttons,
/// 6 pt between them, and 10 pt of padding on each end.
private let capsuleWidth: CGFloat = 3 * 52 + 2 * 44 + 4 * 6 + 2 * 10

@Suite("Now Playing landscape: controls and lyrics keep apart")
struct NarrowLandscapeLayoutTests {
    private let margin = PhoneLandscapeMetrics.margin

    // MARK: The player column

    @Test func columnWidensToHoldTheControlsOnANarrowScreen() {
        let column = PhoneLandscapeMetrics.playerColumn(
            in: duoClosedLandscape, titleHeight: 48, controlsHeight: 170, controlsWidth: capsuleWidth
        )
        #expect(duoClosedLandscape.width * 0.34 < capsuleWidth)
        #expect(column.controls.width >= capsuleWidth)
        // The art, title, and controls still share the column's left edge and width.
        #expect(column.title.width == column.controls.width)
        #expect(column.title.minX == column.controls.minX)
        #expect(column.artwork.width <= column.controls.width)
    }

    /// iPhone Duo closed, iPhone SE, iPhone 17 Pro, and iPhone 17 Pro Max in landscape: the
    /// share is narrower than the capsule on all of them, so the column is the capsule's width.
    @Test(arguments: [594.0, 667.0, 756.0, 832.0])
    func columnIsTheControlsWidthOnEveryIPhone(boundsWidth: Double) {
        #expect(boundsWidth * 0.34 < capsuleWidth)
        #expect(PhoneLandscapeMetrics.columnWidth(boundsWidth: boundsWidth, controlsWidth: capsuleWidth) == capsuleWidth)
    }

    @Test func columnKeepsItsShareWhenTheControlsFit() {
        let width = PhoneLandscapeMetrics.columnWidth(boundsWidth: wideLandscape.width, controlsWidth: capsuleWidth)
        #expect(abs(width - wideLandscape.width * 0.34) < 0.001)
        // With no track, there are no controls to make room for, and it's the share.
        #expect(abs(PhoneLandscapeMetrics.columnWidth(boundsWidth: 594, controlsWidth: 0) - 594 * 0.34) < 0.001)
    }

    @Test func columnNeverReachesPastTheMargins() {
        let width = PhoneLandscapeMetrics.columnWidth(boundsWidth: 300, controlsWidth: capsuleWidth)
        #expect(width == 300 - margin * 2)
        #expect(PhoneLandscapeMetrics.columnWidth(boundsWidth: 10, controlsWidth: capsuleWidth) == 0)
    }

    @Test func artIsNoWiderThanTheColumnTheControlsWidened() {
        let side = PhoneLandscapeMetrics.artworkSide(
            in: duoClosedLandscape, titleHeight: 48, controlsHeight: 170, controlsWidth: capsuleWidth
        )
        let width = PhoneLandscapeMetrics.columnWidth(boundsWidth: duoClosedLandscape.width, controlsWidth: capsuleWidth)
        #expect(side > 0)
        #expect(side <= width)
    }

    // MARK: The lyrics beside it

    @Test(arguments: [duoClosedLandscape, phoneLandscape, wideLandscape])
    func lyricsLinesStartClearOfTheControls(bounds: CGRect) {
        let column = PhoneLandscapeMetrics.playerColumn(
            in: bounds, titleHeight: 48, controlsHeight: 170, controlsWidth: capsuleWidth
        )
        let lineInset: CGFloat = 24
        let top = PhoneLandscapeMetrics.lyricsTop(in: bounds, buttonsHeight: 54)
        let lyrics = PhoneLandscapeMetrics.lyrics(in: bounds, beside: column.controls, top: top, lineInset: lineInset)
        // The capsule is placed from the column's left edge, at its full width.
        let capsuleEnd = column.controls.minX + capsuleWidth
        let firstLetter = lyrics.minX + lineInset
        #expect(firstLetter - capsuleEnd >= PhoneLandscapeMetrics.lyricsGap - 0.5)
        #expect(abs(firstLetter - column.controls.maxX - PhoneLandscapeMetrics.lyricsGap) < 0.001)
        // Their lines end at the right margin, level with the buttons.
        let buttons = PhoneLandscapeMetrics.buttons(in: bounds, size: CGSize(width: 182, height: 54))
        #expect(abs(lyrics.maxX - lineInset - buttons.maxX) < 0.001)
        #expect(abs(lyrics.maxY - bounds.maxY) < 0.001)
    }

    @Test func narrowScreenStillLeavesTheLyricsRoomToRead() {
        let column = PhoneLandscapeMetrics.playerColumn(
            in: duoClosedLandscape, titleHeight: 48, controlsHeight: 170, controlsWidth: capsuleWidth
        )
        let lyrics = PhoneLandscapeMetrics.lyrics(in: duoClosedLandscape, beside: column.controls, top: 88, lineInset: 24)
        #expect(lyrics.width - 48 >= 200)
    }

    @Test(arguments: [duoClosedLandscape, phoneLandscape, wideLandscape])
    func lyricsStartAGapBelowTheButtons(bounds: CGRect) {
        let buttons = PhoneLandscapeMetrics.buttons(in: bounds, size: CGSize(width: 182, height: 54))
        let top = PhoneLandscapeMetrics.lyricsTop(in: bounds, buttonsHeight: buttons.height)
        #expect(top - buttons.maxY == PhoneLandscapeMetrics.gap)
    }

    @Test func lyricsBesideTheEnlargedArtStartRightUnderTheButtons() {
        // Beside the enlarged art they only get a line or two, so they skip the gap.
        let bottom = PhoneLandscapeMetrics.buttonsBottom(in: phoneLandscape, buttonsHeight: 54)
        #expect(bottom == phoneLandscape.minY + margin + 54)
        #expect(PhoneLandscapeMetrics.lyricsTop(in: phoneLandscape, buttonsHeight: 54) - bottom == PhoneLandscapeMetrics.gap)
    }

    @Test func lyricsLeaveRoomForButtonsNotYetSized() {
        let top = PhoneLandscapeMetrics.lyricsTop(in: phoneLandscape, buttonsHeight: 0)
        #expect(top == phoneLandscape.minY + margin + PhoneLandscapeMetrics.minimumButtonsHeight + PhoneLandscapeMetrics.gap)
    }

    @Test func withoutAButtonsRowTheLyricsKeepNoRoomForIt() {
        // On iPhone Duo the buttons go in the toolbar down the side of the screen, so there's
        // no row in the corner: the lyrics start a gap below the margin, not 44 points lower.
        let top = PhoneLandscapeMetrics.lyricsTop(in: duoClosedLandscape, buttonsHeight: nil)
        #expect(top == duoClosedLandscape.minY + margin + PhoneLandscapeMetrics.gap)
        #expect(PhoneLandscapeMetrics.buttonsBottom(in: duoClosedLandscape, buttonsHeight: nil) == duoClosedLandscape.minY + margin)
        #expect(top < PhoneLandscapeMetrics.lyricsTop(in: duoClosedLandscape, buttonsHeight: 0))
    }

    @Test func withoutAButtonsRowTheLyricsStillClearTheHandle() {
        // The handle's touch area, along the top in the middle, without a status bar above it.
        // A tap there puts the player away, and a drag pulls it down, so the lyrics, which
        // take taps and drags of their own, start below it.
        let handle = NowPlayingHandlePlacement.touchHeight(safeAreaTop: 0)
        let reach = NowPlayingHandlePlacement.touchBottom(handleBottom: NowPlayingHandlePlacement.bottom(safeAreaTop: 0))
        #expect(reach == handle)
        #expect(PhoneLandscapeMetrics.lyricsTop(in: duoClosedLandscape, buttonsHeight: nil, handleReach: reach) >= duoClosedLandscape.minY + handle)
        #expect(PadLandscapeMetrics.lyricsTop(in: bigPad, buttonsHeight: nil) >= bigPad.minY + handle)
    }

    @Test func lyricsBesideTheEnlargedArtClearTheHandleWithoutAButtonsRow() {
        // Beside the enlarged art the lyrics start right under the buttons; with no buttons
        // row they'd start at the margin, inside the handle's touch area.
        let reach = NowPlayingHandlePlacement.touchBottom(handleBottom: NowPlayingHandlePlacement.bottom(safeAreaTop: 0))
        let top = PhoneLandscapeMetrics.buttonsBottom(in: duoClosedLandscape, buttonsHeight: nil, handleReach: reach)

        #expect(top == duoClosedLandscape.minY + reach)
        #expect(top > duoClosedLandscape.minY + margin)
        // A buttons row already keeps them lower than that.
        #expect(PhoneLandscapeMetrics.buttonsBottom(in: duoClosedLandscape, buttonsHeight: 44, handleReach: reach) == duoClosedLandscape.minY + margin + 44)
        // Without a handle (no way to put the player away) nothing changes.
        #expect(NowPlayingHandlePlacement.touchBottom(handleBottom: 0) == 0)
        #expect(PhoneLandscapeMetrics.buttonsBottom(in: duoClosedLandscape, buttonsHeight: nil, handleReach: 0) == duoClosedLandscape.minY + margin)
    }

    @Test func buttonsKeepTheTopRightCornerInsideTheMargins() {
        let buttons = PhoneLandscapeMetrics.buttons(in: duoClosedLandscape, size: CGSize(width: 182, height: 54))
        #expect(buttons.maxX == duoClosedLandscape.maxX - margin)
        #expect(buttons.minY == duoClosedLandscape.minY + margin)
    }

    // MARK: Enlarged art

    @Test func enlargedArtLeavesTheControlsRoomBesideIt() {
        let artwork = PhoneLandscapeMetrics.enlargedArtwork(in: duoClosedLandscape, controlsWidth: capsuleWidth)
        let columnX = artwork.maxX + PhoneLandscapeMetrics.enlargedGap
        let column = duoClosedLandscape.maxX - margin - columnX
        #expect(column >= capsuleWidth - 0.5)
        // Shrunk, it sits on the bottom margin, where the controls end level with it.
        #expect(abs(artwork.maxY - (duoClosedLandscape.maxY - margin)) < 0.5)
        #expect(artwork.minY >= duoClosedLandscape.minY + margin)
    }

    @Test func enlargedArtKeepsItsSizeWhereTheControlsFit() {
        let artwork = PhoneLandscapeMetrics.enlargedArtwork(in: phoneLandscape, controlsWidth: capsuleWidth)
        let side = min(phoneLandscape.height - margin * 2, phoneLandscape.width * 0.45)
        #expect(artwork.width == side)
        #expect(artwork.minX == phoneLandscape.minX + margin)
        // It fills the height inside the margins, so it sits on the bottom margin and
        // within a point of where it was centered before.
        #expect(abs(artwork.maxY - (phoneLandscape.maxY - margin)) < 0.001)
        #expect(abs(artwork.midY - phoneLandscape.midY) < 0.5)
    }

    @Test func enlargedArtDoesntJumpAsAWindowNarrows() {
        // A Mac window under 720 points wide gets the iPhone's arrangements. Around 655
        // points the art starts giving up size for the controls; it mustn't move far.
        let wider = PhoneLandscapeMetrics.enlargedArtwork(in: CGRect(x: 0, y: 0, width: 655, height: 500), controlsWidth: capsuleWidth)
        let narrower = PhoneLandscapeMetrics.enlargedArtwork(in: CGRect(x: 0, y: 0, width: 654.5, height: 500), controlsWidth: capsuleWidth)
        #expect(narrower.width < wider.width)
        #expect(abs(narrower.minY - wider.minY) < 1)
        #expect(abs(narrower.maxY - wider.maxY) < 0.001)
    }

    @Test func enlargedArtNeverGoesNegative() {
        let tiny = CGRect(x: 0, y: 0, width: 200, height: 120)
        #expect(PhoneLandscapeMetrics.enlargedArtwork(in: tiny, controlsWidth: capsuleWidth).width == 0)
    }

    // MARK: iPad, Mac, and iPhone Duo's open screen

    /// The smallest Mac window that gets the iPad's arrangements.
    private let smallMacWindow = CGRect(x: 0, y: 0, width: 720, height: 540)
    /// A 13-inch iPad Pro in landscape, below the status bar.
    private let bigPad = CGRect(x: 0, y: 0, width: 1376, height: 1008)

    @Test func padBlockWidensToHoldTheControls() {
        let (column, block) = PadLandscapeMetrics.column(in: smallMacWindow, controlsWidth: capsuleWidth)
        #expect(PadLandscapeMetrics.share(of: smallMacWindow) < capsuleWidth)
        #expect(block >= capsuleWidth)
        #expect(column >= block)
        let player = PadLandscapeMetrics.playerBlock(
            in: smallMacWindow, columnWidth: column, blockWidth: block, titleHeight: 48, controlsHeight: 170
        )
        // The capsule, placed from the block's left edge, ends before the lyrics start.
        #expect(player.controls.width == block)
        #expect(player.lyricsX - (player.controls.minX + capsuleWidth) >= PadLandscapeMetrics.columnGap)
        #expect(player.title.minX == player.controls.minX)
    }

    @Test(arguments: [48.0, 72.0])
    func padBlockKeepsItsMarginsWhenTheControlsWidenIt(titleHeight: Double) {
        let (column, block) = PadLandscapeMetrics.column(in: smallMacWindow, controlsWidth: capsuleWidth)
        let player = PadLandscapeMetrics.playerBlock(
            in: smallMacWindow, columnWidth: column, blockWidth: block, titleHeight: titleHeight, controlsHeight: 170
        )
        // The art grows with the block as far as the margins let it.
        #expect(player.artwork.width > PadLandscapeMetrics.share(of: smallMacWindow))
        #expect(player.artwork.width <= block)
        #expect(player.artwork.minY - smallMacWindow.minY >= PadLandscapeMetrics.margin)
        #expect(smallMacWindow.maxY - player.controls.maxY >= PadLandscapeMetrics.margin)
        // Still centered between the top and bottom.
        let above = player.artwork.minY - smallMacWindow.minY
        let below = smallMacWindow.maxY - player.controls.maxY
        #expect(abs(above - below) < 0.001)
    }

    @Test func padArtShrinksForTextTooTallForTheScreen() {
        let (column, block) = PadLandscapeMetrics.column(in: smallMacWindow, controlsWidth: capsuleWidth)
        let player = PadLandscapeMetrics.playerBlock(
            in: smallMacWindow, columnWidth: column, blockWidth: block, titleHeight: 160, controlsHeight: 260
        )
        let textHeight = PadLandscapeMetrics.blockGap * 2 + 160 + 260
        #expect(player.artwork.width == smallMacWindow.height - textHeight)
        #expect(player.title.width == block)
    }

    @Test func padBlockKeepsItsShareWhereTheControlsFit() {
        let (column, block) = PadLandscapeMetrics.column(in: bigPad, controlsWidth: capsuleWidth)
        #expect(block == PadLandscapeMetrics.share(of: bigPad))
        #expect(column == bigPad.width * 0.34)
        let player = PadLandscapeMetrics.playerBlock(
            in: bigPad, columnWidth: column, blockWidth: block, titleHeight: 48, controlsHeight: 170
        )
        #expect(player.artwork.width == block)
        // The block is centered in the column.
        #expect(abs(player.artwork.midX - (bigPad.minX + PadLandscapeMetrics.margin + column / 2)) < 0.001)
    }

    @Test func padLyricsStartAGapBelowTheButtons() {
        let margin = PadLandscapeMetrics.margin
        let buttonsBottom = bigPad.minY + margin + 54
        let top = PadLandscapeMetrics.lyricsTop(in: bigPad, buttonsHeight: 54)
        #expect(top - buttonsBottom == PadLandscapeMetrics.buttonsGap)
    }

    @Test func padLyricsWithoutAButtonsRowStartAGapBelowTheMargin() {
        // iPhone Duo open in landscape, and as a book, with the buttons in the side toolbar.
        let top = PadLandscapeMetrics.lyricsTop(in: bigPad, buttonsHeight: nil)
        #expect(top == bigPad.minY + PadLandscapeMetrics.margin + PadLandscapeMetrics.buttonsGap)
        #expect(top < PadLandscapeMetrics.lyricsTop(in: bigPad, buttonsHeight: 0))
    }

    @Test(arguments: [720.0, 680.0])
    func padEnlargedColumnFitsTheControls(width: Double) {
        let bounds = CGRect(x: 0, y: 0, width: width, height: 540)
        let top = PadLandscapeMetrics.lyricsTop(in: bounds, buttonsHeight: 54)
        let side = PadLandscapeMetrics.enlargedArtworkSide(in: bounds, top: top, controlsWidth: capsuleWidth)
        let column = PadLandscapeMetrics.enlargedColumnWidth(in: bounds, artworkSide: side)
        #expect(side > 0)
        #expect(column >= capsuleWidth - 0.5)
    }
}
