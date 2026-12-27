import CoreGraphics
import SwiftUI
import Testing
@testable import Lyrics

/// iPhone Duo's inner screen rotated upright, 669 by 951 points, as when it stands half open on
/// a table: the status bar sits across the top and the home indicator along the bottom.
private let tabletopSafeArea = EdgeInsets(top: 80, leading: 0, bottom: 20, trailing: 0)
private let tabletopBounds = CGRect(x: 0, y: 80, width: 669, height: 851)
/// The inner screen held open like a book, 951 by 669 points. Its status bar runs down the
/// right side, so the safe area is off center and its middle isn't the crease.
private let bookSafeArea = EdgeInsets(top: 0, leading: 0, bottom: 20, trailing: 82)
private let bookBounds = CGRect(x: 0, y: 0, width: 869, height: 649)
/// The middle of the inner screen's long side, 951 points.
private let crease: CGFloat = 475.5
/// The transport capsule's width: three 52 pt transport buttons, two 44 pt mode buttons,
/// 6 pt between them, and 10 pt of padding on each end.
private let capsuleWidth: CGFloat = 3 * 52 + 2 * 44 + 4 * 6 + 2 * 10
/// The picture-in-picture button and the device picker, side by side.
private let buttonsSize = CGSize(width: 200, height: 54)

@Suite("Now Playing on iPhone Duo half open: nothing on the crease")
struct FoldLayoutTests {
    // MARK: Finding the crease

    @Test func closedFlatOrWithoutAHingeKeepsTheUsualLayout() {
        #expect(NowPlayingFold.resolve(isHalfOpen: false, bounds: tabletopBounds, safeArea: tabletopSafeArea) == nil)
        #expect(NowPlayingFold.resolve(isHalfOpen: false, bounds: bookBounds, safeArea: bookSafeArea) == nil)
    }

    @Test func uprightScreenStandsOnATableWithTheCreaseAcrossIt() {
        let fold = NowPlayingFold.resolve(isHalfOpen: true, bounds: tabletopBounds, safeArea: tabletopSafeArea)
        #expect(fold == .tabletop(creaseY: crease))
    }

    @Test func wideScreenIsABookWithTheCreaseDownTheMiddleOfTheScreenNotTheSafeArea() {
        let fold = NowPlayingFold.resolve(isHalfOpen: true, bounds: bookBounds, safeArea: bookSafeArea)
        #expect(fold == .book(creaseX: crease))
        #expect(bookBounds.midX != crease)
    }

    @Test func creaseFollowsTheBoundsOrigin() {
        let moved = tabletopBounds.offsetBy(dx: 10, dy: 30)
        let fold = NowPlayingFold.resolve(isHalfOpen: true, bounds: moved, safeArea: tabletopSafeArea)
        #expect(fold == .tabletop(creaseY: crease + 30))
    }

    @Test func screenTooSmallToSplitKeepsTheUsualLayout() {
        let bounds = CGRect(x: 0, y: 0, width: 560, height: 500)
        #expect(NowPlayingFold.resolve(isHalfOpen: true, bounds: bounds, safeArea: EdgeInsets()) == nil)
        // A status bar can leave too little above the crease even on a tall enough screen.
        let tall = CGRect(x: 0, y: 200, width: 500, height: 500)
        #expect(NowPlayingFold.resolve(isHalfOpen: true, bounds: tall, safeArea: EdgeInsets(top: 200, leading: 0, bottom: 0, trailing: 0)) == nil)
    }

    // MARK: Gestures and the handle

    @Test func lyricsOnlyIsOfferedInLandscapeButNotWhenHeldLikeABook() {
        #expect(NowPlayingFold.offersLyricsOnly(isLandscape: true, fold: nil))
        #expect(!NowPlayingFold.offersLyricsOnly(isLandscape: true, fold: .book(creaseX: crease)))
        #expect(!NowPlayingFold.offersLyricsOnly(isLandscape: false, fold: nil))
        #expect(!NowPlayingFold.offersLyricsOnly(isLandscape: false, fold: .tabletop(creaseY: crease)))
    }

    @Test func artAndTitlePullThePlayerDownOnlyInPortraitAndNotOnATable() {
        #expect(NowPlayingFold.pullsDown(hasDismissal: true, isLandscape: false, fold: nil))
        #expect(!NowPlayingFold.pullsDown(hasDismissal: true, isLandscape: false, fold: .tabletop(creaseY: crease)))
        #expect(!NowPlayingFold.pullsDown(hasDismissal: true, isLandscape: true, fold: nil))
        #expect(!NowPlayingFold.pullsDown(hasDismissal: true, isLandscape: true, fold: .book(creaseX: crease)))
        // iPad and Mac show Now Playing as a section, with nothing to pull down.
        #expect(!NowPlayingFold.pullsDown(hasDismissal: false, isLandscape: false, fold: nil))
    }

    @Test(arguments: [
        (false, nil, false),
        (true, nil, true),
        (false, NowPlayingFold.tabletop(creaseY: crease), true),
        (true, NowPlayingFold.book(creaseX: crease), true),
    ] as [(Bool, NowPlayingFold?, Bool)])
    func dragOnTheArtNeverEndsAsATapWhereItDoesntPullDown(isLandscape: Bool, fold: NowPlayingFold?, takes: Bool) {
        #expect(NowPlayingFold.swipeTakesDrags(isLandscape: isLandscape, fold: fold) == takes)
        // Every drag on the art goes to one of the two, wherever the iPhone's player can be put away.
        #expect(takes || NowPlayingFold.pullsDown(hasDismissal: true, isLandscape: isLandscape, fold: fold))
    }

    @Test func handleMovesOverTheLeftPageWhenHeldLikeABook() {
        let bounds = CGRect(origin: .zero, size: bookBounds.size)
        let offset = NowPlayingFold.handleOffset(in: bounds, fold: .book(creaseX: crease))
        let left = BookMetrics.leftPage(in: bounds, creaseX: crease)
        #expect(bounds.midX + offset == left.midX)
        // Its 120 pt touch area stays clear of the crease's margin.
        #expect(bounds.midX + offset + 60 < crease - BookMetrics.margin + 0.001)
        #expect(NowPlayingFold.handleOffset(in: bounds, fold: nil) == 0)
        #expect(NowPlayingFold.handleOffset(in: tabletopBounds, fold: .tabletop(creaseY: crease)) == 0)
    }

    // MARK: Standing on a table

    @Test func halvesKeepClearOfTheCrease() {
        let upper = TabletopMetrics.upperHalf(in: tabletopBounds, creaseY: crease)
        let lower = TabletopMetrics.lowerHalf(in: tabletopBounds, creaseY: crease)
        #expect(upper.minY == tabletopBounds.minY)
        #expect(upper.maxY == crease - TabletopMetrics.creaseClearance)
        #expect(lower.minY == crease + TabletopMetrics.creaseClearance)
        #expect(lower.maxY == tabletopBounds.maxY - TabletopMetrics.bottomMargin)
        #expect(lower.minX == tabletopBounds.minX + TabletopMetrics.margin)
        #expect(lower.maxX == tabletopBounds.maxX - TabletopMetrics.margin)
    }

    @Test func lyricsStartBelowTheHandle() {
        let handleBottom = NowPlayingHandlePlacement.bottom(safeAreaTop: tabletopSafeArea.top)
        let top = TabletopMetrics.lyricsTop(in: tabletopBounds, handleBottom: handleBottom)
        #expect(top > tabletopBounds.minY + handleBottom)
        #expect(top < TabletopMetrics.upperHalf(in: tabletopBounds, creaseY: crease).maxY)
    }

    @Test func deckHoldsTheControlsBesideTheArtOnTheFlatHalf() {
        let lower = TabletopMetrics.lowerHalf(in: tabletopBounds, creaseY: crease)
        let columns = TabletopMetrics.deckColumns(in: lower, controlsWidth: capsuleWidth)
        #expect(columns.artworkSide > 0)
        #expect(columns.artworkSide <= lower.width * 0.4)
        #expect(columns.columnWidth >= capsuleWidth)
        #expect(columns.columnX == lower.minX + columns.artworkSide + TabletopMetrics.gap)
        #expect(abs(columns.columnX + columns.columnWidth - lower.maxX) < 0.001)

        let deck = TabletopMetrics.deck(
            in: lower,
            artworkSide: columns.artworkSide,
            columnX: columns.columnX,
            columnWidth: columns.columnWidth,
            buttonsSize: buttonsSize,
            titleHeight: 60,
            controlsHeight: 170
        )
        for piece in [deck.artwork, deck.buttons, deck.title, deck.controls] {
            #expect(piece.minY >= crease + TabletopMetrics.creaseClearance)
            #expect(piece.maxY <= lower.maxY)
            #expect(piece.minX >= lower.minX)
            #expect(piece.maxX <= lower.maxX + 0.001)
        }
        // The buttons at the column's right, then the title and controls under them.
        #expect(abs(deck.buttons.maxX - lower.maxX) < 0.001)
        #expect(deck.title.minY == deck.buttons.maxY + TabletopMetrics.blockGap)
        #expect(deck.controls.minY == deck.title.maxY + TabletopMetrics.blockGap)
        #expect(deck.artwork.maxX < deck.controls.minX)
        // Both centered between the crease and the bottom.
        #expect(abs((deck.buttons.minY + deck.controls.maxY) / 2 - lower.midY) < 0.001)
        #expect(abs(deck.artwork.midY - lower.midY) < 0.001)
    }

    @Test func deckArtGivesWaySoTheControlsFit() {
        let narrow = CGRect(x: 24, y: 500, width: 420, height: 400)
        let columns = TabletopMetrics.deckColumns(in: narrow, controlsWidth: capsuleWidth)
        #expect(columns.columnWidth >= capsuleWidth)
        #expect(columns.artworkSide == narrow.width - TabletopMetrics.gap - capsuleWidth)
        // Too narrow for any art: the column takes the width.
        let tiny = CGRect(x: 24, y: 500, width: 300, height: 400)
        let none = TabletopMetrics.deckColumns(in: tiny, controlsWidth: capsuleWidth)
        #expect(none.artworkSide == 0)
        #expect(none.columnX == tiny.minX)
        #expect(none.columnWidth == tiny.width)
    }

    @Test func deckTallerThanTheHalfStartsAtItsTop() {
        let lower = TabletopMetrics.lowerHalf(in: tabletopBounds, creaseY: crease)
        let deck = TabletopMetrics.deck(
            in: lower,
            artworkSide: 600,
            columnX: lower.minX,
            columnWidth: lower.width,
            buttonsSize: buttonsSize,
            titleHeight: 200,
            controlsHeight: 400
        )
        #expect(deck.buttons.minY == lower.minY)
        #expect(deck.artwork.minY == lower.minY)
    }

    @Test func enlargedArtMovesUpBesideTheLyrics() {
        let upper = TabletopMetrics.upperHalf(in: tabletopBounds, creaseY: crease)
        let top = TabletopMetrics.lyricsTop(in: tabletopBounds, handleBottom: 0)
        let art = TabletopMetrics.enlargedArtwork(in: upper, top: top)
        #expect(art.minX == upper.minX + TabletopMetrics.margin)
        #expect(art.minY >= top)
        #expect(art.maxY <= upper.maxY)
        #expect(art.width <= upper.width * 0.45 + 0.001)
        #expect(art.width > 250)

        let lower = TabletopMetrics.lowerHalf(in: tabletopBounds, creaseY: crease)
        let column = TabletopMetrics.enlargedDeckColumn(in: lower)
        #expect(column.columnWidth == TabletopMetrics.enlargedDeckWidth)
        #expect(abs(column.columnX + column.columnWidth / 2 - lower.midX) < 0.001)
        #expect(column.columnWidth >= capsuleWidth)
    }

    @Test func enlargedArtNeverHasANegativeSide() {
        let upper = CGRect(x: 0, y: 80, width: 669, height: 20)
        #expect(TabletopMetrics.enlargedArtwork(in: upper, top: 200).width == 0)
    }

    // MARK: Held like a book

    @Test func pagesKeepClearOfTheCrease() {
        let left = BookMetrics.leftPage(in: bookBounds, creaseX: crease)
        let right = BookMetrics.rightPage(in: bookBounds, creaseX: crease)
        #expect(left.minX == bookBounds.minX + BookMetrics.margin)
        #expect(left.maxX == crease - BookMetrics.margin)
        #expect(right.minX == crease + BookMetrics.margin)
        #expect(right.maxX == bookBounds.maxX - BookMetrics.margin)
        #expect(left.height == bookBounds.height)
        #expect(right.width >= capsuleWidth)
    }

    @Test func playerIsAsWideAsAPagesCoverOnTheLeftPage() {
        let left = BookMetrics.leftPage(in: bookBounds, creaseX: crease)
        let width = BookMetrics.blockWidth(in: left, controlsWidth: capsuleWidth)
        // So that going from an album to the player leaves the cover where it is.
        #expect(width == min(left.width, CollectionHeader.pageCover))
        #expect(width >= capsuleWidth)
        let block = BookMetrics.playerBlock(in: left, blockWidth: width, titleHeight: 60, controlsHeight: 170)
        for piece in [block.artwork, block.title, block.controls] {
            #expect(piece.minX >= left.minX)
            #expect(piece.maxX <= left.maxX)
            #expect(piece.minY >= left.minY + BookMetrics.margin - 0.001)
            #expect(piece.maxY <= left.maxY - BookMetrics.bottomMargin + 0.001)
        }
        #expect(block.artwork.minX == left.minX)
        #expect(block.title.minX == left.minX)
        #expect(block.title.minY == block.artwork.maxY + BookMetrics.blockGap)
        #expect(block.controls.minY == block.title.maxY + BookMetrics.blockGap)
        // Bigger than the iPad arrangement's art on the same screen.
        #expect(block.artwork.width > PadLandscapeMetrics.share(of: bookBounds))
    }

    @Test func blockWidensForTheControlsButStaysOnThePage() {
        let narrow = CGRect(x: 24, y: 0, width: 320, height: 600)
        #expect(BookMetrics.blockWidth(in: narrow, controlsWidth: capsuleWidth) == narrow.width)
        let left = BookMetrics.leftPage(in: bookBounds, creaseX: crease)
        #expect(BookMetrics.blockWidth(in: left, controlsWidth: 400) == 400)
        let tiny = CGRect(x: 24, y: 0, width: 200, height: 600)
        #expect(BookMetrics.blockWidth(in: tiny, controlsWidth: capsuleWidth) == tiny.width)
    }

    @Test func artShrinksForLargeTextAndNeverGoesNegative() {
        let left = BookMetrics.leftPage(in: bookBounds, creaseX: crease)
        let width = BookMetrics.blockWidth(in: left, controlsWidth: capsuleWidth)
        let tall = BookMetrics.playerBlock(in: left, blockWidth: width, titleHeight: 160, controlsHeight: 260)
        #expect(tall.artwork.width < width)
        #expect(tall.controls.maxY <= left.maxY - BookMetrics.bottomMargin + 0.001)
        let tooTall = BookMetrics.playerBlock(in: left, blockWidth: width, titleHeight: 400, controlsHeight: 400)
        #expect(tooTall.artwork.width == 0)
        #expect(tooTall.artwork.minY == left.minY + BookMetrics.margin)
    }

    @Test func enlargedArtFillsTheLeftPageAndTheRestTakesTheRight() {
        let left = BookMetrics.leftPage(in: bookBounds, creaseX: crease)
        let right = BookMetrics.rightPage(in: bookBounds, creaseX: crease)
        let art = BookMetrics.enlargedArtwork(in: left)
        #expect(art.width == min(left.width, left.height - BookMetrics.margin * 2))
        #expect(art.minX >= left.minX)
        #expect(art.maxX <= left.maxX)
        #expect(abs(art.midY - left.midY) < 0.001)
        let column = BookMetrics.enlargedColumn(in: right)
        #expect(column.x == right.minX)
        #expect(column.width == min(right.width, BookMetrics.enlargedColumnWidth))
        #expect(column.width >= capsuleWidth)
    }
}
