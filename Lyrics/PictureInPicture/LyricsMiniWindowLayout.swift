import CoreGraphics

/// Where the Mac's floating lyrics window sits and how big it can be. Kept free of AppKit so it
/// can be tested anywhere.
enum LyricsMiniWindowLayout {
    /// The window keeps the iPhone strip's 21:9 shape, so the lyrics just scale with it.
    static let aspectRatio = LyricsPiPCard.size.width / LyricsPiPCard.size.height
    static let defaultWidth: CGFloat = 420
    static let minimumWidth: CGFloat = 280
    static let maximumWidth: CGFloat = 1000
    /// Space kept from the screen's edges when placing it.
    static let margin: CGFloat = 20

    static func size(width: CGFloat) -> CGSize {
        CGSize(width: width, height: (width / aspectRatio).rounded())
    }

    /// Where the window first opens: the top right of the screen, under the menu bar, out of
    /// the way of most windows. `visible` is the screen's frame less the menu bar and Dock, in
    /// AppKit's bottom-up coordinates.
    static func defaultFrame(in visible: CGRect) -> CGRect {
        let size = size(width: min(defaultWidth, max(minimumWidth, visible.width - 2 * margin)))
        return CGRect(
            x: visible.maxX - margin - size.width,
            y: visible.maxY - margin - size.height,
            width: size.width,
            height: size.height
        )
    }

    /// `frame` back in its 21:9 shape, within the size limits, and on screen: a window saved on
    /// a display that's since been unplugged or shrunk comes back where it can be seen.
    static func fitted(_ frame: CGRect, in visible: CGRect) -> CGRect {
        let largest = min(maximumWidth, visible.width, visible.height * aspectRatio)
        let width = min(max(frame.width, minimumWidth), max(minimumWidth, largest))
        let size = size(width: width)
        // Keep the top-left corner where it was, then pull it back inside.
        var origin = CGPoint(x: frame.minX, y: frame.maxY - size.height)
        origin.x = min(max(origin.x, visible.minX), max(visible.minX, visible.maxX - size.width))
        origin.y = min(max(origin.y, visible.minY), max(visible.minY, visible.maxY - size.height))
        return CGRect(origin: origin, size: size)
    }

    /// How much the strip, drawn at `LyricsPiPCard.size`, is scaled to fill a window `size`.
    static func scale(for size: CGSize) -> CGFloat {
        min(size.width / LyricsPiPCard.size.width, size.height / LyricsPiPCard.size.height)
    }
}
