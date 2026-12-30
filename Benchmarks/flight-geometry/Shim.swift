import AppKit
import SwiftUI

// What `CoverFlight.swift` needs of the app, without the rest of it.
typealias PlatformImage = NSImage

struct KeptLine: Identifiable {
    let id: String
    let parts: [String]
}

@Observable
final class NowPlayingPull {
    var offset: CGFloat = 0
    static func position(isUp: Bool, offset: CGFloat, below: CGFloat) -> CGFloat { isUp ? offset : below }
}

@Observable
final class NowPlayingArtwork { var image: PlatformImage? }

struct ArtworkView: View {
    let image: PlatformImage
    let cornerRadius: CGFloat
    var body: some View { Image(nsImage: image) }
}

enum PlayerStyle {
    static func sung(size: CGFloat, _ weight: Font.Weight = .semibold) -> Font { .system(size: size, weight: weight, design: .serif) }
    static func sungPlatformFont(size: CGFloat) -> NSFont { .systemFont(ofSize: size, weight: .semibold) }
    static func secondaryText(_ contrast: ColorSchemeContrast) -> Color { .gray }
}

extension String { nonisolated var hasRightToLeft: Bool { false } }
