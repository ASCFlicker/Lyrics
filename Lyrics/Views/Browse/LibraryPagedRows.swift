import SwiftUI

/// Generate the index and stable identity on demand. Paging doesn't need a second array of rows.
struct LibraryRows<Item, ID: Hashable>: RandomAccessCollection {
    struct Entry: Identifiable {
        let index: Int
        let item: Item
        let id: ID
    }

    let items: [Item]
    let id: KeyPath<Item, ID>

    var startIndex: Int { items.startIndex }
    var endIndex: Int { items.endIndex }

    subscript(index: Int) -> Entry {
        let item = items[index]
        return Entry(index: index, item: item, id: item[keyPath: id])
    }
}

/// One per collection. Unchanged value arrays compare by shared storage first, so a spinner,
/// a toast, or a change to the shelf doesn't repeat the localized name comparisons.
final class LibraryOrder<Item: Equatable> {
    private var source: [Item] = []
    private var alphabetical: [Item] = []
    private var locale: Locale?

    func items(_ items: [Item], sort: LibrarySort, locale: Locale, name: (Item) -> String) -> [Item] {
        guard sort == .alphabetical else { return items }
        if locale != self.locale || items != source {
            alphabetical = LibraryModel.sorted(items, by: sort, name: name)
            source = items
            self.locale = locale
        }
        return alphabetical
    }
}

struct LibraryPagedRows<Item: Decodable & Sendable & Equatable, ID: Hashable, Row: View>: View {
    @ObservedObject var pager: LibraryPager<Item>
    /// Leads the playlists, being one itself.
    var likedSongs: LibraryPager<SavedTrack>? = nil
    let sort: LibrarySort
    let id: KeyPath<Item, ID>
    let name: (Item) -> String
    let empty: LibraryFilter
    let retry: () -> Void
    @ViewBuilder let row: (Item) -> Row

    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.verticalCreaseX) private var creaseX
    @State private var firstColumn: CGFloat?
    @ScaledMetric(relativeTo: .headline) private var columnWidth = 300.0
    /// How many columns of `columnWidth` fit.
    @State private var fittingColumns = 1
    @State private var order = LibraryOrder<Item>()

    private var columns: [GridItem] {
        if let firstColumn {
            return [GridItem(.fixed(firstColumn), spacing: PlayerStyle.inset), GridItem(.flexible())]
        }
        let size: GridItem.Size = type.isAccessibilitySize ? .flexible() : .adaptive(minimum: columnWidth)
        return [GridItem(size, spacing: PlayerStyle.inset)]
    }

    /// How much sooner than in a single column to ask for the next page, in items, so that
    /// it's the same number of rows before the end.
    private var prefetchLead: Int {
        let count = firstColumn != nil ? 2 : type.isAccessibilitySize ? 1 : fittingColumns
        return LibraryPager<Item>.prefetchDistance * (count - 1)
    }

    var body: some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: 16) {
            if let likedSongs {
                PageLink(.likedSongs) {
                    LibraryLikedSongsRow(pager: likedSongs)
                }
                PageLink(.keptLines) {
                    LibraryKeptLinesRow(count: KeptLines.shared.lines.count)
                }
            }
            switch pager.state {
            case .idle, .loading:
                RowPlaceholders(count: 6, cover: LibraryItemRow.artworkSide, isRound: empty == .artists)
            case .failed:
                EmptyView()
            case .loaded:
                let items = order.items(pager.items, sort: sort, locale: locale, name: name)
                let lead = prefetchLead
                let prefetchStart = items.count - LibraryPager<Item>.prefetchDistance - lead
                ForEach(LibraryRows(items: items, id: id)) { entry in
                    row(entry.item)
                        .onAppear {
                            guard sort == .recents, entry.index >= prefetchStart else { return }
                            Task { await pager.loadMore(after: entry.index + lead) }
                        }
                }
            }
        }
        .scrollTargetLayout()
        .buttonStyle(.pressable)
        // An open Duo's side toolbar makes the columns unequal. Center the gutter on
        // the physical crease so the second column's artwork stays on the right page.
        .onGeometryChange(for: CGFloat?.self) { [creaseX] proxy in
            FoldedPages.leftWidth(creaseX: creaseX, frame: proxy.frame(in: .global)).map { $0 - PlayerStyle.inset / 2 }
        } action: { firstColumn = $0 }
        .onGeometryChange(for: Int.self) { [columnWidth] proxy in
            max(1, Int((proxy.size.width + PlayerStyle.inset) / (columnWidth + PlayerStyle.inset)))
        } action: { fittingColumns = $0 }

        status
            .frame(maxWidth: .infinity)
            .padding(.top, 12)
    }

    @ViewBuilder
    private var status: some View {
        switch pager.state {
        case .idle, .loading:
            EmptyView()
        case .failed(let message):
            ErrorStateView(message: message, retry: retry)
        case .loaded:
            if pager.items.isEmpty && !pager.hasMore {
                EmptyStateView(title: "No \(empty.title)", systemImage: Self.emptySymbol(empty), message: Self.emptyMessage(empty))
            } else {
                LibraryPagerFooter(pager: pager, retry: retry)
            }
        }
    }

    static func emptySymbol(_ filter: LibraryFilter) -> String {
        switch filter {
        case .playlists: "music.note.list"
        case .albums: "square.stack"
        case .artists: "music.microphone"
        case .podcasts: "mic"
        }
    }

    static func emptyMessage(_ filter: LibraryFilter) -> String {
        switch filter {
        case .playlists: "Playlists you make or follow in Spotify show up here."
        case .albums: "Albums you save in Spotify show up here."
        case .artists: "Artists you follow in Spotify show up here."
        case .podcasts: "Podcasts you follow in Spotify show up here."
        }
    }
}
