import SwiftUI

extension String {
    /// As it's printed: lyrics come with a typewriter's apostrophes.
    nonisolated var typeset: String {
        utf8.contains(UInt8(ascii: "'")) ? replacing("'", with: "’") : self
    }
    /// What has to stay on one row. Japanese and Chinese are written without spaces, and go on in the next
    /// anywhere; a word of another language among them doesn't.
    nonisolated var unbrokenWords: [Substring] {
        split { $0.isWhitespace || $0.unicodeScalars.contains { (0x3000...0x9FFF).contains($0.value) } }
    }
    /// Those one under another, for `EvenLines` to see how wide the longest is.
    nonisolated var wordRows: String { unbrokenWords.joined(separator: "\n") }
    /// Whether any of it is Hebrew or Arabic.
    nonisolated var hasRightToLeft: Bool { unicodeScalars.contains(where: \.isRightToLeft) }
    /// Whether it starts from the right, as its first letter does.
    nonisolated var isRightToLeft: Bool { unicodeScalars.first(where: \.properties.isAlphabetic)?.isRightToLeft == true }
}

private extension Unicode.Scalar {
    nonisolated var isRightToLeft: Bool { (0x0590...0x08FF).contains(value) }
}

/// The player and library put type and artwork directly on the cover's color.
enum PlayerStyle {
    static let compactInset: CGFloat = 20
    static let inset: CGFloat = 24
    /// Of a phone's player, with room beside the lyrics for a quotation mark.
    static let playerInset: CGFloat = 30
    static let artworkGap: CGFloat = 14
    static let metadataGap: CGFloat = 2

    static let rowArtworkSide: CGFloat = 44
    static let thumbnailRadius: CGFloat = 5
    static let coverRadius: CGFloat = 6
    /// Of glass and highlights, not of pictures, which are cut nearly square like a sleeve.
    static let boxRadius: CGFloat = 14
    static let largeCoverRadius: CGFloat = 8

    static let title = Font.title3.bold()
    /// What's sung, wherever it's written. What the app itself has to say is in the system's own type.
    static func sung(_ style: Font.TextStyle, _ weight: Font.Weight = .semibold) -> Font {
        .system(style, design: .serif, weight: weight)
    }
    static func sung(size: CGFloat, _ weight: Font.Weight = .semibold) -> Font {
        .system(size: size, weight: weight, design: .serif)
    }
    /// The same, to measure words in.
    static func sungPlatformFont(size: CGFloat) -> PlatformFont {
        let font = PlatformFont.systemFont(ofSize: size, weight: .semibold)
        guard let serif = font.fontDescriptor.withDesign(.serif) else { return font }
        #if os(macOS)
        return PlatformFont(descriptor: serif, size: size) ?? font
        #else
        return PlatformFont(descriptor: serif, size: size)
        #endif
    }
    static let subtitle = Font.subheadline
    /// An album or playlist in a list: lighter than the headings over it.
    static let rowTitle = Font.body.weight(.medium)
    /// A song in a list of songs from all over.
    static let songTitle = Font.body.weight(.medium)
    /// A song on the page of its album, or of a playlist.
    static let entryTitle = Font.title3.weight(.semibold)

    /// What lines rows up with the system's title and toolbar: nearer the edge on narrow phones.
    static func browseInset(screenWidth: CGFloat) -> CGFloat {
        #if os(macOS)
        inset
        #else
        screenWidth < 414 ? 16 : compactInset
        #endif
    }

    /// The line between the songs of a list.
    static func rowRule(_ contrast: ColorSchemeContrast) -> Color {
        .white.opacity(contrast == .increased ? 0.4 : 0.14)
    }

    /// The same on a page with an ink of its own.
    static func secondary(_ ink: Color, _ contrast: ColorSchemeContrast) -> Color {
        ink.opacity(BackdropShade.textOpacity(0.72, increasedContrast: contrast == .increased))
    }

    static func secondaryText(_ contrast: ColorSchemeContrast) -> Color {
        .white.opacity(BackdropShade.textOpacity(0.72, increasedContrast: contrast == .increased))
    }
}
