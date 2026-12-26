import SwiftUI

/// The player and library put type and artwork directly on the same shaded cover.
enum PlayerStyle {
    static let compactInset: CGFloat = 20
    static let inset: CGFloat = 24
    static let artworkGap: CGFloat = 14
    static let metadataGap: CGFloat = 2

    static let rowArtworkSide: CGFloat = 44
    static let thumbnailRadius: CGFloat = 10
    static let coverRadius: CGFloat = 12
    static let largeCoverRadius: CGFloat = 16

    static let title = Font.title3.bold()
    static let subtitle = Font.subheadline

    // Align rows with the system title and toolbar on each platform.
    #if os(macOS)
    static let browseInset = inset
    #else
    static let browseInset = compactInset
    #endif

    static func secondaryText(_ contrast: ColorSchemeContrast) -> Color {
        .white.opacity(BackdropShade.textOpacity(0.65, increasedContrast: contrast == .increased))
    }
}
