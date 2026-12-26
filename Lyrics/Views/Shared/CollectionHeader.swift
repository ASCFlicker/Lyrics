import SwiftUI

/// The top of an album, playlist, artist or Liked Songs page: big artwork, title, subtitle,
/// optional detail and description lines, and Play and Shuffle buttons. Leave `onPlay` or
/// `onShuffle` `nil` to hide that button.
struct CollectionHeader: View {
    let artworkURL: URL?
    let title: String
    var subtitle: String? = nil
    /// Small print under the subtitle, such as "Album · 2024 · 12 songs, 48 min".
    var detail: String? = nil
    /// Optional longer description shown beneath the metadata (used by playlists).
    var description: String? = nil
    /// `music.microphone` for artists, whose picture is round.
    var placeholderSymbol = "music.note"
    /// Stable ID for the `LibraryArtwork` fallback gradient; defaults to `title`.
    var artworkID: String? = nil
    /// Draws the signature Liked Songs gradient and heart cover instead of `LibraryArtwork`.
    var isLikedSongs = false
    var isRound = false
    var onPlay: (() -> Void)? = nil
    var onShuffle: (() -> Void)? = nil
    /// Goes under Play and Shuffle, in the same column (an artist's Follow button).
    var accessory: AnyView? = nil

    static let artworkSide: CGFloat = 220
    /// How wide Play and Shuffle are together beside the artwork.
    private static let horizontalActionsWidth: CGFloat = 340
    /// From the artwork's leading edge to Shuffle's trailing one, side by side.
    static let horizontalWidth = artworkSide + PlayerStyle.inset + horizontalActionsWidth

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.compactBrowseHeight) private var compactHeight
    @State private var width: CGFloat?

    /// Wide layouts pair artwork and metadata side by side unless accessibility text needs full width.
    private var isHorizontal: Bool {
        Self.isHorizontal(isAccessibilitySize: dynamicTypeSize.isAccessibilitySize, width: width)
    }

    /// `width` is the header's own: a large layout can still leave it a narrow column, in a small
    /// Mac window or beside iPad's sidebar.
    static func isHorizontal(isAccessibilitySize: Bool, width: CGFloat?) -> Bool {
        !isAccessibilitySize && (width ?? 0) >= 510
    }

    private var artworkLength: CGFloat {
        let preferred: CGFloat = compactHeight ? 112 : dynamicTypeSize.isAccessibilitySize ? 144 : Self.artworkSide
        return min(preferred, width ?? preferred)
    }

    private var textAlignment: TextAlignment {
        isHorizontal ? .leading : .center
    }

    /// Play and Shuffle side by side, or one under the other when the text is too large for that.
    private var buttonLayout: AnyLayout {
        dynamicTypeSize.isAccessibilitySize || (width ?? 0) < 240
            ? AnyLayout(VStackLayout(spacing: 12))
            : AnyLayout(HStackLayout(spacing: 12))
    }

    var body: some View {
        Group {
            if isHorizontal {
                HStack(alignment: .center, spacing: PlayerStyle.inset) {
                    artwork
                    VStack(alignment: .leading, spacing: PlayerStyle.artworkGap) {
                        metadata
                        actions
                        accessory
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                VStack(spacing: PlayerStyle.artworkGap) {
                    artwork
                    metadata
                    actions
                    accessory
                }
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity, alignment: isHorizontal ? .leading : .center)
        .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { width = $0 }
        .padding(.top, 12)
        .padding(.bottom, accessory == nil ? 12 : 0)
    }

    @ViewBuilder
    private var artwork: some View {
        let side = artworkLength
        let radius = isRound ? side / 2 : PlayerStyle.largeCoverRadius
        if isLikedSongs {
            RoundedRectangle(cornerRadius: radius)
                .fill(LinearGradient(colors: [.indigo, .purple, .pink], startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay {
                    Image(systemName: "heart.fill")
                        .font(.system(size: side * 0.4, weight: .semibold))
                        .foregroundStyle(.white)
                }
                .frame(width: side, height: side)
                .shadow(color: .black.opacity(0.35), radius: 16, y: 8)
                .accessibilityHidden(true)
        } else {
            ArtworkView(
                url: artworkURL,
                cornerRadius: radius,
                hasShadow: true
            ) {
                LibraryArtwork(id: artworkID ?? title, symbol: placeholderSymbol, symbolSize: side * 0.36)
            }
            .frame(width: side, height: side)
        }
    }

    private var metadata: some View {
        let secondary = PlayerStyle.secondaryText(contrast)
        return VStack(alignment: isHorizontal ? .leading : .center, spacing: 4) {
            Text(title)
                .font(isHorizontal ? .largeTitle.bold() : .title2.bold())
                .foregroundStyle(.white)
                .multilineTextAlignment(textAlignment)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            if let subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(isHorizontal ? .title3.weight(.semibold) : .headline)
                    .foregroundStyle(secondary)
                    .multilineTextAlignment(textAlignment)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let detail, !detail.isEmpty {
                Text(detail)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(secondary)
                    .multilineTextAlignment(textAlignment)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let description, !description.isEmpty {
                Text(description)
                    .font(PlayerStyle.subtitle)
                    .foregroundStyle(secondary)
                    .multilineTextAlignment(textAlignment)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 520, alignment: isHorizontal ? .leading : .center)
                    .padding(.top, 4)
            }
        }
    }

    @ViewBuilder
    private var actions: some View {
        if onPlay != nil || onShuffle != nil {
            let maxWidth: CGFloat = (onPlay != nil && onShuffle != nil) ? (isHorizontal ? Self.horizontalActionsWidth : 360) : 200
            buttonLayout {
                if let onPlay {
                    Button(action: onPlay) {
                        Label("Play", systemImage: "play.fill")
                            .frame(maxWidth: .infinity, minHeight: 28)
                    }
                    .buttonStyle(.greenProminent)
                }
                if let onShuffle {
                    Button(action: onShuffle) {
                        Label("Shuffle", systemImage: "shuffle")
                            .frame(maxWidth: .infinity, minHeight: 28)
                    }
                    .buttonStyle(.glass)
                }
            }
            .font(.body.weight(.semibold))
            .controlSize(.large)
            // In a list, labels get the list's own style, whose tinted symbols don't show on
            // Play's button of the same color.
            .labelStyle(.titleAndIcon)
            // A list also sets its labels' symbols further from their titles.
            .labelIconToTitleSpacing(8)
            .frame(maxWidth: maxWidth)
        }
    }
}
