import SwiftUI

/// Where iPhone Duo's inner screen bends while it's half open, in Now Playing's layout
/// coordinates, so the layout can keep its pieces off the crease.
///
/// The hinge reports only how far it's open, not where the crease is. The crease runs across
/// the middle of the inner screen's long side, so it's found from the whole screen: the
/// layout's bounds, which are the safe area, grown by the safe area's insets. On iPhone, the
/// only place with a hinge, Now Playing is a player that covers the whole screen.
enum NowPlayingFold: Equatable {
    /// Stood on a table like a small laptop: the crease runs across the screen, the top half
    /// faces the person and the bottom half lies flat.
    case tabletop(creaseY: CGFloat)
    /// Held open like a book: the crease runs down the middle, between two pages.
    case book(creaseX: CGFloat)

    /// Each side of the crease needs at least this much of the safe area for its own
    /// arrangement; with less, the screen is laid out as usual.
    static let minimumHalf: CGFloat = 300

    /// Whether swiping the player away for the lyrics alone is on offer: in landscape, but not
    /// when held like a book, where the player has a page of its own and the lyrics spread
    /// across the screen would be read across the crease.
    static func offersLyricsOnly(isLandscape: Bool, fold: NowPlayingFold?) -> Bool {
        isLandscape && fold == nil
    }

    /// Whether the art and title take the pull that puts the iPhone's player away, as well as
    /// the handle. In portrait they do. In landscape they sit beside the lyrics and a sideways
    /// swipe hides them. Standing on a table they lie on the flat half, where a drag toward
    /// you to scrub or reach a button shouldn't put the player away.
    static func pullsDown(hasDismissal: Bool, isLandscape: Bool, fold: NowPlayingFold?) -> Bool {
        hasDismissal && !isLandscape && fold == nil
    }

    /// Whether the swipe that hides the player takes every drag on the art and title, even one
    /// that hides nothing: wherever they don't take the pull instead, so no drag ends as a tap
    /// that enlarges the art. In portrait the pull has them.
    static func swipeTakesDrags(isLandscape: Bool, fold: NowPlayingFold?) -> Bool {
        isLandscape || fold != nil
    }

    /// How far the handle that puts the player away moves from the middle of `bounds`. Held
    /// like a book, it moves over the left page, with the player, rather than sit in the crease.
    static func handleOffset(in bounds: CGRect, fold: NowPlayingFold?) -> CGFloat {
        guard case .book(let creaseX) = fold else { return 0 }
        return BookMetrics.leftPage(in: bounds, creaseX: creaseX).midX - bounds.midX
    }

    /// The fold for a screen whose hinge is half open, or `nil` when it's closed, flat, or
    /// there's no hinge. A screen taller than it's wide is standing on a table; one wider
    /// than it's tall is held like a book.
    static func resolve(isHalfOpen: Bool, bounds: CGRect, safeArea: EdgeInsets) -> NowPlayingFold? {
        guard isHalfOpen else { return nil }
        let screen = CGRect(
            x: bounds.minX - safeArea.leading,
            y: bounds.minY - safeArea.top,
            width: bounds.width + safeArea.leading + safeArea.trailing,
            height: bounds.height + safeArea.top + safeArea.bottom
        )
        if screen.height > screen.width {
            let crease = screen.midY
            guard crease - bounds.minY >= minimumHalf, bounds.maxY - crease >= minimumHalf else { return nil }
            return .tabletop(creaseY: crease)
        }
        let crease = screen.midX
        guard crease - bounds.minX >= minimumHalf, bounds.maxX - crease >= minimumHalf else { return nil }
        return .book(creaseX: crease)
    }
}

/// Now Playing on iPhone Duo stood half open on a table, the crease across the screen. The
/// lyrics fill the half that faces the person, from the top down to the crease. Everything to
/// touch lies on the flat half as a deck: the art at the left, and the buttons, title, and
/// controls stacked beside it. With the art enlarged, the art moves up beside the lyrics and
/// the deck keeps the rest.
enum TabletopMetrics {
    /// Space between the safe area's sides and the content.
    static let margin: CGFloat = 24
    /// Space kept clear on each side of the crease, where the screen bends away from flat.
    static let creaseClearance: CGFloat = 20
    /// Space between the deck's art and the column beside it, and between the enlarged art
    /// and the lyrics.
    static let gap: CGFloat = 28
    /// Space between the buttons, the title, and the controls in the deck's column.
    static let blockGap: CGFloat = 14
    /// Space between the deck and the bottom of the safe area.
    static let bottomMargin: CGFloat = 8
    /// The widest the deck's column gets when the art has moved up and it has the half to itself.
    static let enlargedDeckWidth: CGFloat = 480
    /// Space between the handle and the lyrics' frame, whose top line fades out.
    static let lyricsTopGap: CGFloat = 12

    /// Where the lyrics start: a gap below the handle, or below the top margin without one.
    static func lyricsTop(in bounds: CGRect, handleBottom: CGFloat) -> CGFloat {
        PortraitHeaderMetrics.top(in: bounds, handleBottom: handleBottom) + lyricsTopGap
    }

    /// The half facing the person: across the safe area, from its top down to the crease's clearance.
    static func upperHalf(in bounds: CGRect, creaseY: CGFloat) -> CGRect {
        CGRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: max(0, creaseY - creaseClearance - bounds.minY))
    }

    /// The flat half, inside the margins: from the crease's clearance down to the bottom.
    static func lowerHalf(in bounds: CGRect, creaseY: CGFloat) -> CGRect {
        let top = creaseY + creaseClearance
        return CGRect(
            x: bounds.minX + margin,
            y: top,
            width: max(0, bounds.width - margin * 2),
            height: max(0, bounds.maxY - bottomMargin - top)
        )
    }

    /// The deck's art side, and the column beside it. The art takes a share of the flat half,
    /// up to its height, and gives up size so the controls fit beside it.
    static func deckColumns(in lower: CGRect, controlsWidth: CGFloat) -> (artworkSide: CGFloat, columnX: CGFloat, columnWidth: CGFloat) {
        let side = max(0, min(lower.height, lower.width * 0.4, lower.width - gap - controlsWidth))
        let columnX = side > 0 ? lower.minX + side + gap : lower.minX
        return (side, columnX, max(0, lower.maxX - columnX))
    }

    /// The deck's column for the enlarged art: the flat half to itself, centered, up to a width.
    static func enlargedDeckColumn(in lower: CGRect) -> (columnX: CGFloat, columnWidth: CGFloat) {
        let width = min(lower.width, enlargedDeckWidth)
        return (lower.midX - width / 2, width)
    }

    /// The deck: the buttons at the column's right, the title, then the controls, as one block
    /// centered between the crease and the bottom, with the art beside it centered the same
    /// way. When large text makes the block taller than the half, it starts at the half's top.
    static func deck(
        in lower: CGRect,
        artworkSide: CGFloat,
        columnX: CGFloat,
        columnWidth: CGFloat,
        buttonsSize: CGSize,
        titleHeight: CGFloat,
        controlsHeight: CGFloat
    ) -> (artwork: CGRect, buttons: CGRect, title: CGRect, controls: CGRect) {
        let blockHeight = buttonsSize.height + blockGap + titleHeight + blockGap + controlsHeight
        let top = max(lower.minY, lower.midY - blockHeight / 2)
        let buttons = CGRect(
            x: columnX + columnWidth - buttonsSize.width,
            y: top,
            width: buttonsSize.width,
            height: buttonsSize.height
        )
        let title = CGRect(x: columnX, y: buttons.maxY + blockGap, width: columnWidth, height: titleHeight)
        let controls = CGRect(x: columnX, y: title.maxY + blockGap, width: columnWidth, height: controlsHeight)
        let artwork = CGRect(
            x: lower.minX,
            y: max(lower.minY, lower.midY - artworkSide / 2),
            width: artworkSide,
            height: artworkSide
        )
        return (artwork, buttons, title, controls)
    }

    /// The enlarged art in the half facing the person, at the left of the lyrics: as tall as
    /// the half below `top`, up to a share of its width, centered between `top` and the crease.
    static func enlargedArtwork(in upper: CGRect, top: CGFloat) -> CGRect {
        let room = max(0, upper.maxY - top)
        let side = max(0, min(room, upper.width * 0.45))
        return CGRect(x: upper.minX + margin, y: top + (room - side) / 2, width: side, height: side)
    }
}

/// Now Playing on iPhone Duo held half open like a book, the crease down the middle. The player
/// takes the left page and the lyrics the right, under the buttons, so nothing is read across
/// the crease. With the art enlarged, it fills the left page, and the title and controls move
/// under the lyrics on the right.
enum BookMetrics {
    /// Space between the safe area's edges and the content, and between each page and the crease.
    static let margin: CGFloat = 24
    /// Space under the controls, whose last row has room of its own.
    static let bottomMargin: CGFloat = 8
    /// Space between the art and the title, and between the title and the controls.
    static let blockGap: CGFloat = 14
    /// The widest the lyrics' column gets beside the enlarged art.
    static let enlargedColumnWidth: CGFloat = 640

    /// The left page, inside the margins, ending a margin before the crease.
    static func leftPage(in bounds: CGRect, creaseX: CGFloat) -> CGRect {
        let minX = bounds.minX + margin
        return CGRect(x: minX, y: bounds.minY, width: max(0, creaseX - margin - minX), height: bounds.height)
    }

    /// The right page, inside the margins, starting a margin after the crease.
    static func rightPage(in bounds: CGRect, creaseX: CGFloat) -> CGRect {
        let minX = creaseX + margin
        return CGRect(x: minX, y: bounds.minY, width: max(0, bounds.maxX - margin - minX), height: bounds.height)
    }

    /// The player block's width on the left page: a page's cover (`CollectionHeader`), so that going from
    /// an album to the player leaves it where it is. At least as wide as the controls, and never wider
    /// than the page.
    static func blockWidth(in page: CGRect, controlsWidth: CGFloat) -> CGFloat {
        min(page.width, max(controlsWidth, CollectionHeader.pageCover))
    }

    /// The art, title, and controls as one block at the left of its page, centered between the
    /// top and bottom margins. The art is as wide as the block, and smaller when the block
    /// would be too tall for the page.
    static func playerBlock(
        in page: CGRect,
        blockWidth: CGFloat,
        titleHeight: CGFloat,
        controlsHeight: CGFloat
    ) -> (artwork: CGRect, title: CGRect, controls: CGRect) {
        let textHeight = blockGap + titleHeight + blockGap + controlsHeight
        let side = max(0, min(blockWidth, page.height - margin - bottomMargin - textHeight))
        let x = page.minX
        let top = max(page.minY + margin, page.midY + (margin - bottomMargin - side - textHeight) / 2)
        let artwork = CGRect(x: x, y: top, width: side, height: side)
        let title = CGRect(x: x, y: artwork.maxY + blockGap, width: blockWidth, height: titleHeight)
        let controls = CGRect(x: x, y: title.maxY + blockGap, width: blockWidth, height: controlsHeight)
        return (artwork, title, controls)
    }

    /// The enlarged art: as large as the left page allows inside its margins, centered on it.
    static func enlargedArtwork(in page: CGRect) -> CGRect {
        let side = max(0, min(page.width, page.height - margin * 2))
        return CGRect(x: page.midX - side / 2, y: page.midY - side / 2, width: side, height: side)
    }

    /// The column of lyrics, title, and controls on the right page beside the enlarged art,
    /// up to a readable width, at the page's left.
    static func enlargedColumn(in page: CGRect) -> (x: CGFloat, width: CGFloat) {
        (page.minX, min(page.width, enlargedColumnWidth))
    }
}

/// Reads whether the device's hinge is partly open, as when iPhone Duo stands on a table or is
/// held like a book. Never on devices without a hinge, on Mac, or before iOS 27.1.
struct HalfOpenHingeReader: ViewModifier {
    @Binding var isHalfOpen: Bool

    func body(content: Content) -> some View {
        if #available(iOS 27.1, macOS 27.1, *) {
            content.onHingeChange { _, context in
                // This runs for every step of the angle as the hinge moves; only a change
                // between half open and closed or flat moves the layout.
                let halfOpen = Self.isHalfOpen(context.hinge)
                guard halfOpen != isHalfOpen else { return }
                // The lyrics' scroll follows a resize on the art's timing, so this keeps to it.
                withAnimation(.artworkResize) { isHalfOpen = halfOpen }
            }
        } else {
            content
        }
    }

    /// Half open, as the system judges from the angle and how the device is held. A device
    /// without a hinge, or one closed or open flat, isn't.
    @available(iOS 27.1, macOS 27.1, *)
    static func isHalfOpen(_ hinge: DeviceHinge?) -> Bool {
        hinge?.status == .partiallyOpen
    }
}

/// Reads whether the device's hinge is open at all, part way or flat, as when iPhone Duo's
/// inner screen is in use. Never on devices without a hinge, on Mac, or before iOS 27.1.
struct UnfoldedHingeReader: ViewModifier {
    @Binding var isUnfolded: Bool

    func body(content: Content) -> some View {
        if #available(iOS 27.1, macOS 27.1, *) {
            content.onHingeChange { _, context in
                let unfolded = Self.isUnfolded(context.hinge)
                if unfolded != isUnfolded { isUnfolded = unfolded }
            }
        } else {
            content
        }
    }

    /// Open part way or flat. A device without a hinge, or one closed, isn't.
    @available(iOS 27.1, macOS 27.1, *)
    static func isUnfolded(_ hinge: DeviceHinge?) -> Bool {
        guard let hinge else { return false }
        return hinge.status != .closed
    }
}

/// Where iPhone Duo's crease runs down the screen, so short messages can keep off it.
enum ScreenCrease {
    /// The whole screen, in global coordinates, from a full-screen view's safe area frame and
    /// its insets.
    static func screen(safeAreaFrame frame: CGRect, insets: EdgeInsets) -> CGRect {
        CGRect(
            x: frame.minX - insets.leading,
            y: frame.minY - insets.top,
            width: frame.width + insets.leading + insets.trailing,
            height: frame.height + insets.top + insets.bottom
        )
    }

    /// The crease's global x while an unfolded screen is wider than it's tall, so the crease
    /// runs down its middle. Nil when the device is closed or has no hinge, or when the open
    /// screen is turned so the crease runs across it.
    static func verticalCreaseX(isUnfolded: Bool, screen: CGRect) -> CGFloat? {
        guard isUnfolded, screen.width > screen.height else { return nil }
        return screen.midX
    }
}

extension EnvironmentValues {
    /// The global x of iPhone Duo's crease when it runs down the screen; nil otherwise.
    @Entry var verticalCreaseX: CGFloat? = nil
}
