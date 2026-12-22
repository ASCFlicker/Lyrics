import CoreGraphics

/// Where the Mac's floating lyrics window sits and how big it can be. Kept free of AppKit so it
/// can be tested anywhere.
///
/// The window opens as the iPhone's 21:9 strip and resizes freely. The lyrics scale with the
/// window's width, or its height when it's shorter than the strip's shape, so the sung and next
/// lines always fit; a taller window shows the lines after them too.
enum LyricsMiniWindowLayout {
    static let defaultWidth: CGFloat = 420
    /// The strip at its smallest: still the sung line and the next.
    static let minimumSize = size(width: 280)
    static let maximumSize = CGSize(width: 1400, height: 1400)
    /// The fewest lines after the next one the window asks for; see `laterLines(for:)`.
    static let fewestLaterLines = 16
    /// A little less than a later line takes in the layout (about 43 points with its spacing, if
    /// it doesn't wrap), so counting with it never comes out short.
    static let laterLineHeight: CGFloat = 38
    /// Space kept from the screen's edges when placing it.
    static let margin: CGFloat = 20

    /// The strip's shape at `width`.
    static func size(width: CGFloat) -> CGSize {
        CGSize(width: width, height: (width * LyricsPiPCard.size.height / LyricsPiPCard.size.width).rounded())
    }

    /// Where the window first opens: the top right of the screen, under the menu bar, out of
    /// the way of most windows. `visible` is the screen's frame less the menu bar and Dock, in
    /// AppKit's bottom-up coordinates.
    static func defaultFrame(in visible: CGRect) -> CGRect {
        let size = size(width: min(defaultWidth, max(minimumSize.width, visible.width - 2 * margin)))
        return CGRect(
            x: visible.maxX - margin - size.width,
            y: visible.maxY - margin - size.height,
            width: size.width,
            height: size.height
        )
    }

    /// `frame` within the size limits and on screen: a window saved on a display that's since
    /// been unplugged or shrunk comes back where it can be seen.
    static func fitted(_ frame: CGRect, in visible: CGRect) -> CGRect {
        func clamp(_ value: CGFloat, _ low: CGFloat, _ high: CGFloat) -> CGFloat {
            min(max(value, low), max(low, high))
        }
        let size = CGSize(
            width: clamp(frame.width, minimumSize.width, min(maximumSize.width, visible.width)),
            height: clamp(frame.height, minimumSize.height, min(maximumSize.height, visible.height))
        )
        // Keep the top-left corner where it was, then pull it back inside.
        var origin = CGPoint(x: frame.minX, y: frame.maxY - size.height)
        origin.x = clamp(origin.x, visible.minX, visible.maxX - size.width)
        origin.y = clamp(origin.y, visible.minY, visible.maxY - size.height)
        return CGRect(origin: origin, size: size)
    }

    /// How much the lyrics, laid out for `LyricsPiPCard.size`, are scaled in a window `size`:
    /// by its width, or its height when it's shorter than the strip's shape.
    static func scale(for size: CGSize) -> CGFloat {
        min(size.width / LyricsPiPCard.size.width, size.height / LyricsPiPCard.size.height)
    }

    /// The size the lyrics are laid out at before scaling: the strip's, or longer or wider for
    /// a window that's taller or wider than its shape.
    static func layoutSize(for size: CGSize) -> CGSize {
        let scale = scale(for: size)
        guard scale > 0 else { return LyricsPiPCard.size }
        return CGSize(width: size.width / scale, height: size.height / scale)
    }

    /// How many lines after the next one to ask for in a window `size`, enough to reach its
    /// bottom. The lyrics scale with the width, so a narrow window fits more of them.
    static func laterLines(for size: CGSize) -> Int {
        let room = layoutSize(for: size).height - LyricsPiPCard.size.height
        return max(fewestLaterLines, Int((room / laterLineHeight).rounded(.up)))
    }
}
