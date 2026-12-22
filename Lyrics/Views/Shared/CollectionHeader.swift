import SwiftUI

/// The top of an album, playlist or artist page: big artwork, title, subtitle, a detail line,
/// and Play and Shuffle buttons. Leave `onPlay` or `onShuffle` `nil` to hide that button.
struct CollectionHeader: View {
    let artworkURL: URL?
    let title: String
    var subtitle: String? = nil
    /// Small print under the subtitle, such as "Album · 2024 · 12 songs, 48 min".
    var detail: String? = nil
    /// `person.fill` for artists, whose picture is round.
    var placeholderSymbol = "music.note"
    var isRound = false
    var onPlay: (() -> Void)? = nil
    var onShuffle: (() -> Void)? = nil

    static let artworkSide: CGFloat = 220

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// Play and Shuffle side by side, or one under the other when the text is too large for that.
    private var buttonLayout: AnyLayout {
        dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 12))
            : AnyLayout(HStackLayout(spacing: 12))
    }

    var body: some View {
        VStack(spacing: 14) {
            ArtworkView(
                url: artworkURL,
                cornerRadius: isRound ? Self.artworkSide / 2 : 10,
                hasShadow: true,
                placeholderSymbol: placeholderSymbol
            )
            .frame(width: Self.artworkSide, height: Self.artworkSide)

            VStack(spacing: 4) {
                Text(title)
                    .font(.title2.bold())
                    .multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)
                if let subtitle {
                    Text(subtitle)
                        .font(.headline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                if let detail {
                    Text(detail)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
            }

            if onPlay != nil || onShuffle != nil {
                buttonLayout {
                    if let onPlay {
                        Button(action: onPlay) {
                            Label("Play", systemImage: "play.fill")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.glassProminent)
                    }
                    if let onShuffle {
                        Button(action: onShuffle) {
                            Label("Shuffle", systemImage: "shuffle")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.glass)
                    }
                }
                .font(.body.weight(.semibold))
                .controlSize(.large)
                // In a list, labels get the list's own style, whose tinted symbols don't show on
                // Play's button of the same color.
                .labelStyle(.titleAndIcon)
                .frame(maxWidth: 360)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
    }
}
