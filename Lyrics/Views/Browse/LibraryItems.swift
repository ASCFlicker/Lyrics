import SwiftUI

/// Keep the cover and the entire label a single target. Large text can use the full width.
struct LibraryItemRow: View {
    let artworkURL: URL?
    let title: String
    let subtitle: String
    let id: String
    let symbol: String
    var isRound = false

    static let artworkSide: CGFloat = 60
    // Match the 3x resolution requested by url(fitting:) even when only a large original exists.
    private static let thumbnails = ArtworkCache(thumbnailPixels: Int(artworkSide * 3))

    var body: some View {
        LibraryRowLabel(title: title, subtitle: subtitle) {
            ArtworkView(
                url: artworkURL,
                cornerRadius: isRound ? Self.artworkSide / 2 : PlayerStyle.thumbnailRadius,
                cache: Self.thumbnails
            ) {
                LibraryArtwork(id: id, symbol: symbol)
            }
        }
    }
}

struct LibraryLikedSongsRow: View {
    @ObservedObject var pager: LibraryPager<SavedTrack>

    var body: some View {
        LibraryRowLabel(title: "Liked Songs", subtitle: LibraryLikedSongsView.subtitle(total: pager.total)) {
            RoundedRectangle(cornerRadius: PlayerStyle.thumbnailRadius)
                .fill(LinearGradient(colors: [.indigo, .purple, .pink], startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay {
                    Image(systemName: "heart.fill")
                        .font(.system(size: 26, weight: .semibold))
                        .foregroundStyle(.white)
                }
        }
    }
}

private struct LibraryRowLabel<Cover: View>: View {
    let title: String
    let subtitle: String
    @ViewBuilder let cover: Cover
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        let layout = type.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: PlayerStyle.artworkGap))
        layout {
            cover
                .frame(width: LibraryItemRow.artworkSide, height: LibraryItemRow.artworkSide)
                .accessibilityHidden(true)
            LibraryMetadata(title: title, subtitle: subtitle)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

private struct LibraryMetadata: View {
    let title: String
    let subtitle: String
    var onShelf = false
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        VStack(alignment: .leading, spacing: PlayerStyle.metadataGap) {
            Text(title)
                .font(onShelf ? .subheadline.bold() : .headline)
                .foregroundStyle(.white)
                .lineLimit(type.isAccessibilitySize ? (onShelf ? 3 : nil) : 2)
            if !subtitle.isEmpty {
                Text(subtitle)
                    .font(onShelf ? .footnote : PlayerStyle.subtitle)
                    .foregroundStyle(PlayerStyle.secondaryText(contrast))
                    .lineLimit(type.isAccessibilitySize ? (onShelf ? 2 : nil) : 1)
            }
        }
        .multilineTextAlignment(.leading)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// At most twelve tracks. Size the shelf to the tallest label, including offscreen titles,
/// so moving sideways never clips a second line or shifts the collection below it.
struct LibraryRecentlyPlayedShelf: View {
    @ObservedObject var model: LibraryModel
    let inset: CGFloat
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.compactBrowseHeight) private var compactHeight
    @ScaledMetric(relativeTo: .subheadline) private var coverWidth: CGFloat = 142

    var body: some View {
        if case .loaded(let items) = model.recentlyPlayed, !items.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text("Recently Played")
                    .font(PlayerStyle.title)
                    .foregroundStyle(.white)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.horizontal, inset)
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: PlayerStyle.artworkGap) {
                        ForEach(items, id: \.track.playURI) { item in
                            LibraryRecentCard(item: item, side: type.isAccessibilitySize || compactHeight ? 84 : coverWidth) {
                                Task { await model.play(item.replay) }
                            }
                        }
                    }
                    .scrollTargetLayout()
                }
                .contentMargins(.horizontal, inset, for: .scrollContent)
                .scrollClipDisabled()
                .scrollIndicators(.hidden)
                .scrollTargetBehavior(.viewAligned)
            }
            .padding(.bottom, PlayerStyle.inset)
        }
    }
}

private struct LibraryRecentCard: View {
    let item: PlayHistoryItem
    let side: CGFloat
    let onPlay: () -> Void
    @Environment(SongSelection.self) private var selection: SongSelection?
    @Environment(\.appRoute) private var page
    @Environment(\.dynamicTypeSize) private var type
    @State private var row = UUID()

    var body: some View {
        let state = selection?.state(of: .track(item.track), row: row, on: page) ?? .idle
        Button {
            selection?.select(.track(item.track), row: row, on: page)
            onPlay()
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                ArtworkView(url: item.track.artworkURL(fitting: side), cornerRadius: PlayerStyle.coverRadius, hasShadow: true) {
                    LibraryArtwork(id: item.track.id)
                }
                .frame(width: side, height: side)
                .overlay(alignment: .bottomTrailing) {
                    if state.isHighlighted {
                        SongCue(state: state)
                            .font(.system(size: 15, weight: .semibold))
                            .frame(width: 34, height: 34)
                            .background(.black.opacity(0.65), in: .circle)
                            .padding(8)
                    }
                }
                LibraryMetadata(title: item.track.name, subtitle: item.track.artistNames, onShelf: true)
            }
            // The width leaves out the shelf's margins already.
            .containerRelativeFrame(.horizontal, alignment: .leading) { width, _ in
                type.isAccessibilitySize ? min(width, 400) : side
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(item.track.name), \(item.track.artistNames)")
        .accessibilityHint("Plays this song again")
        // Under half the gap between cards, so two highlights side by side don't touch.
        .songHighlight(state, outset: CGSize(width: 6, height: 6))
        .songRow(row, shows: .track(item.track), in: selection)
    }
}
