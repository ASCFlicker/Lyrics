import SwiftUI

/// Keep the cover and the entire label a single target. Large text can use the full width.
struct LibraryItemRow: View {
    let artworkURL: URL?
    let title: String
    let subtitle: String
    let id: String
    let symbol: String
    var isRound = false
    /// What the row opens a page of, which grows out of its cover.
    var opens: SearchItem? = nil

    static let artworkSide: CGFloat = 60

    var body: some View {
        LibraryRowLabel(title: title, subtitle: subtitle, opens: opens?.route, item: opens) {
            ArtworkView(
                url: artworkURL,
                cornerRadius: isRound ? Self.artworkSide / 2 : PlayerStyle.thumbnailRadius,
                cache: .libraryThumbnails
            ) {
                LibraryArtwork(id: id, symbol: symbol)
            }
        }
    }
}

struct LibraryLikedSongsRow: View {
    @ObservedObject var pager: LibraryPager<SavedTrack>

    var body: some View {
        LibraryRowLabel(title: "Liked Songs", subtitle: LibraryLikedSongsView.subtitle(total: pager.total), opens: .likedSongs) {
            OwnCover.likedSongs.view(cornerRadius: PlayerStyle.thumbnailRadius, symbolSize: 26)
        }
    }
}

struct LibraryRowLabel<Cover: View>: View {
    let title: String
    let subtitle: String
    let opens: AppRoute?
    var item: SearchItem? = nil
    @ViewBuilder let cover: Cover
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        let layout = type.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: PlayerStyle.artworkGap))
        layout {
            cover
                .frame(width: LibraryItemRow.artworkSide, height: LibraryItemRow.artworkSide)
                .zoomsInto(opens, showing: item)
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
    /// A song's.
    var state = SongRowState.idle
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        VStack(alignment: .leading, spacing: PlayerStyle.metadataGap) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                SongNameCue(state: state)
                Text(title)
                    .font(onShelf ? .subheadline.weight(.semibold) : PlayerStyle.rowTitle)
                    .foregroundStyle(.ink)
                    .lineLimit(type.isAccessibilitySize ? (onShelf ? 3 : nil) : onShelf ? 1 : 2)
                    .allowsTightening(onShelf)
                    .minimumScaleFactor(onShelf ? 0.85 : 1)
            }
            if !subtitle.isEmpty {
                Text(subtitle)
                    .font(onShelf ? .footnote : PlayerStyle.subtitle)
                    .foregroundStyle(.paleInk)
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
    /// The line of the day is to its left, on an open iPhone Duo.
    var isBesideLine = false
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.compactBrowseHeight) private var compactHeight
    @Environment(\.collectionHeaderRoom) private var room
    @Environment(\.verticalCreaseX) private var creaseX
    @Environment(\.isLargeLayout) private var isLarge
    @ScaledMetric(relativeTo: .subheadline) private var coverWidth: CGFloat = 142

    private var side: CGFloat {
        if type.isAccessibilitySize || compactHeight { return 84 }
        // Leaves the screen for the list below, on a phone and on the open Duo.
        return creaseX != nil ? min(coverWidth, 120) : isLarge ? coverWidth : min(coverWidth, 96)
    }

    var body: some View {
        if case .loaded(let items) = model.recentlyPlayed, !items.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("Recently Played")
                    .font(PlayerStyle.title)
                    .foregroundStyle(.ink)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.horizontal, inset)
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: PlayerStyle.artworkGap) {
                        ForEach(items, id: \.track.playURI) { item in
                            LibraryRecentCard(item: item, side: side) {
                                Task { await model.play(item.replay) }
                            }
                        }
                    }
                    .scrollTargetLayout()
                }
                .contentMargins(.horizontal, inset, for: .scrollContent)
                .scrollClipDisabled()
                .fadesOffStart(isBesideLine, margin: inset)
                .scrollIndicators(.hidden)
                .scrollTargetBehavior(.viewAligned)
            }
            .padding(.bottom, room == .short || !isLarge ? 12 : PlayerStyle.artworkGap)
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
            VStack(alignment: .leading, spacing: 8) {
                ArtworkView(
                    url: item.track.artworkURL(fitting: side),
                    cornerRadius: PlayerStyle.coverRadius, hasShadow: true
                ) {
                    LibraryArtwork(id: item.track.id)
                }
                .frame(width: side, height: side)
                LibraryMetadata(title: item.track.name, subtitle: item.track.artistNames, onShelf: true, state: state)
                    .clearsSideBar()
            }
            // The width leaves out the shelf's margins already.
            .containerRelativeFrame(.horizontal, alignment: .leading) { width, _ in
                type.isAccessibilitySize ? min(width, 400) : side
            }
            .contentShape(.rect)
        }
        .buttonStyle(.pressable)
        .accessibilityLabel("\(item.track.name), \(item.track.artistNames)")
        .accessibilityHint("Plays this song again")
        // Under half the gap between cards, so two highlights side by side don't touch.
        .songHighlight(state, outset: CGSize(width: 6, height: 6))
        .songRow(row, shows: .track(item.track), in: selection)
    }
}
