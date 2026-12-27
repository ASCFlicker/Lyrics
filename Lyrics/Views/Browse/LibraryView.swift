import SwiftUI

/// The shelf replays songs. The filters below it apply only to the saved collections.
struct LibraryView: View {
    @ObservedObject var model: LibraryModel
    @ObservedObject private var store = LibraryStore.shared

    @AppStorage("library.filter") private var filter: LibraryFilter = .playlists
    @AppStorage("library.sort") private var sort: LibrarySort = .recents
    @Environment(\.isLargeLayout) private var isLarge
    @Environment(\.miniPlayerHeight) private var miniPlayerHeight
    @Environment(\.browseInset) private var inset
    @Environment(\.collectionHeaderRoom) private var room
    @Environment(\.compactBrowseHeight) private var compactHeight
    @Environment(AppNavigation.self) private var navigation: AppNavigation?
    // Let the scroll view follow a collection across changes in column count.
    @State private var position = ScrollPosition(idType: String.self)
    /// The list has scrolled the filters to the top, where they stay while it goes on.
    @State private var arePinned = false
    @State private var isScrolled = false
    /// The page's own name has scrolled away, on an open iPhone Duo (see `nameRoom`).
    @State private var isPastName = false
    /// How far down the page the filters are.
    @State private var filtersTop: CGFloat = 0
    @State private var way = BesideFilter.Way()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Where the page starts under its title (global), which is where the filters stay.
    @State private var top: CGFloat = 0
    @Environment(\.verticalCreaseX) private var creaseX

    /// See `TodaysLine`.
    private var todaysLine: KeptLine? { TodaysLine.of(KeptLines.shared.lines) }

    /// On an iPhone Duo, whose bar is down the side, the name is in the page, over the line.
    private var namesItself: Bool { todaysLine != nil && hasSideBar }
    /// How wide the left page is on an open one: the line has it, and what was played lately the right one.
    @State private var leftPage: CGFloat?
    private var hasSideBar: Bool { sideBarX != nil }
    /// For the name at the top of a scrolled page on an open iPhone Duo, which has no bar for it to be in.
    private var nameRoom: CGFloat { hasSideBar && creaseX != nil ? 42 : 0 }
    @State private var sideBarX: CGFloat?

    /// How much of the page shows at once, less the bars.
    @State private var pageHeight: CGFloat = 0
    /// How tall the filters are, with what's under them on a phone.
    @State private var controlsHeight: CGFloat = 44

    /// An upright phone or a closed iPhone Duo.
    private var isPhone: Bool { !isLarge && creaseX == nil && !compactHeight }

    var body: some View {
        ScrollViewReader { proxy in
            page
                .onChange(of: filter) {
                    // Another list starts from its top, under the filters.
                    if arePinned { proxy.scrollTo(Self.filters, anchor: .top) }
                }
        }
    }

    private var page: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if let todaysLine {
                    if namesItself {
                        Text("Library")
                            .font(.title.bold())
                            .foregroundStyle(.ink)
                            .accessibilityAddTraits(.isHeader)
                            .frame(minHeight: leftPage == nil ? 36 : 44)
                            .padding(.horizontal, inset)
                            .fadesOffTop(from: top, lead: 0)
                            .padding(.top, leftPage == nil ? 0 : 2)
                            .padding(.bottom, leftPage == nil ? 8 : 14)
                    }
                    if !namesItself || leftPage == nil {
                        KeptCard(line: todaysLine, place: .library, size: .today)
                            .frame(maxWidth: 520)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, inset)
                            .fadesOffTop(from: top, lead: 0)
                            .padding(.bottom, isPhone ? 16 : 18)
                    }
                }
                HStack(alignment: .top, spacing: 0) {
                    if let todaysLine, let leftPage {
                        KeptCard(line: todaysLine, place: .library, size: .today)
                            // The space between them is over the crease, as between the list's columns.
                            .frame(width: max(leftPage - inset - PlayerStyle.inset / 2, 0))
                            .padding(.leading, inset)
                            .padding(.trailing, PlayerStyle.inset - inset)
                            .padding(.bottom, PlayerStyle.artworkGap)
                    }
                    LibraryRecentlyPlayedShelf(model: model, inset: inset, isBesideLine: todaysLine != nil && leftPage != nil)
                        .environment(\.sideBarX, sideBarX)
                }
                .fixedSize(horizontal: false, vertical: true)
                .fadesOffTop(from: creaseX != nil ? 36 : nil)
                controls
                    .opacity(arePinned ? 0 : 1)
                    .accessibilityHidden(arePinned)
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(Self.list)).minY } action: { filtersTop = $0 }
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { controlsHeight = $0 }
                    .padding(.bottom, isPhone ? 10 : PlayerStyle.artworkGap)
                    .background(alignment: .top) {
                        Color.clear.frame(height: 1).alignmentGuide(.top) { _ in nameRoom }.id(Self.filters)
                    }
                section(for: filter)
                    .padding(.horizontal, inset)
                    // See `PageLink`: the filters are over the first rows.
                    .zIndex(-1)
                    // The old rows are all but gone as the new ones come, so they aren't read together.
                    .transition(.asymmetric(
                        insertion: .opacity.animation(.easeOut(duration: 0.14).delay(0.07))
                            .combined(with: AnyTransition(BesideFilter(way: way)).animation(.smooth(duration: 0.3))),
                        removal: .opacity.animation(.easeIn(duration: 0.07))
                            .combined(with: AnyTransition(BesideFilter(way: way)).animation(.easeIn(duration: 0.07)))
                    ))
            }
            .animation(.easeOut(duration: 0.26), value: filter)
            .padding(.top, room == .short ? 0 : isPhone ? 6 : 12)
            .coordinateSpace(.named(Self.list))
            // The scroll view accounts for the tab bar. Leave enough extra scroll room
            // to bring the last row and any retry button above the mini player's fade.
            .padding(.bottom, PlayerStyle.inset + miniPlayerHeight)
            // Changing to a short list leaves the filters where they are, under the finger.
            .frame(minHeight: max(0, filtersTop - nameRoom + pageHeight), alignment: .top)
        }
        .scrollPosition($position)
        .onScrollGeometryChange(for: CGFloat.self, of: \.containerSize.height) { pageHeight = $1 }
        .onScrollGeometryChange(for: CGFloat.self, of: \.contentOffset.y) { _, offset in
            // Half a point early, so they're still pinned where switching between them lands.
            arePinned = offset + top + nameRoom > filtersTop - 0.5
            isScrolled = offset + top > 2
            isPastName = nameRoom > 0 && offset + top > 40
        }
        // Under the pinned filters too, up to where what's beside or under them ends. On an open iPhone
        // Duo there's no bar to go under, and the covers fade out toward the top of the screen.
        .hidesUnderBar(
            arePinned || isScrolled && creaseX != nil,
            depth: arePinned ? nameRoom + controlsHeight + 28 : isPastName ? nameRoom + 8 : 36,
            fade: arePinned ? 24 : isPastName ? 16 : top + 36
        )
        .staysClearOfClock(isScrolled && creaseX != nil)
        .fadesAboveMiniPlayer()
        .scrollEdgeEffectStyle(.soft, for: .top)
        .overlay(alignment: .top) {
            // Over the page and not in its safe area, which would move the page as it comes and goes.
            ZStack(alignment: .topLeading) {
                Color.clear
                    .frame(height: 0)
                    .onGeometryChange(for: CGFloat.self, of: { $0.frame(in: .global).minY }) { top = $0 }
                if isPastName {
                    Text("Library")
                        .font(.title3.bold())
                        .foregroundStyle(.ink)
                        .frame(height: nameRoom)
                        .padding(.leading, inset)
                        .accessibilityAddTraits(.isHeader)
                        .transition(.opacity)
                }
                if arePinned {
                    controls
                        .padding(.top, nameRoom)
                }
            }
        }
        .animation(.easeOut(duration: 0.15), value: isPastName)
        .browseSurface()
        .onGeometryChange(for: CGFloat?.self, of: { $0.safeAreaInsets.trailing > 40 ? $0.frame(in: .global).maxX : nil }) { sideBarX = $0 }
        .onGeometryChange(for: CGFloat?.self) { [creaseX] in
            FoldedPages.leftWidth(creaseX: creaseX, frame: $0.frame(in: .global))
        } action: { leftPage = $0 }
        .navigationTitle("Library")
        #if os(iOS)
        .toolbarTitleDisplayMode(namesItself ? .inline : isLarge ? .large : .inlineLarge)
        .toolbar(removing: namesItself ? .title : nil)
        #endif
        .toolbar {
            #if os(iOS)
            if filter == .playlists {
                ToolbarItem(placement: .primaryAction) { NewPlaylistButton() }
                ToolbarSpacer(.fixed, placement: .primaryAction)
            }
            if let navigation, !navigation.nowPlayingIsTab {
                ToolbarItem(placement: .primaryAction) {
                    Button("Account", systemImage: "person.crop.circle") { navigation.showsAccount = true }
                }
            }
            #endif
            #if os(macOS)
            if filter == .playlists {
                ToolbarItem(placement: .primaryAction) { NewPlaylistButton() }
            }
            ToolbarItem {
                RefreshButton { await model.refresh(filter, sort: sort) }
            }
            #endif
        }
        .task(id: LoadKey(filter: filter, sort: sort)) {
            await model.load(filter, sort: sort)
        }
        .task {
            await model.loadRecentlyPlayedIfNeeded()
            // For how many there are, on their row; their page then opens with its songs.
            await model.likedSongs.loadIfNeeded()
        }
        .refreshable {
            await model.refresh(filter, sort: sort)
        }
        // The model has the change already (`LibraryModel.apply`); this asks for new items.
        .onChange(of: store.revision) {
            Task { await model.load(filter, sort: sort) }
        }
        .libraryMessage(model, miniPlayerHeight: miniPlayerHeight)
    }

    private static let list = "library.list"
    private static let filters = "library.filters"

    /// The filters, and what goes with the list after them where there's room, or else under them. In
    /// the page, and over it once that has scrolled them to the top.
    private var controls: some View {
        ViewThatFits(in: .horizontal) {
            ForEach([true, false], id: \.self) { isNamed in
                HStack(spacing: 0) {
                    LibraryFilterBar(selection: choice, inset: inset, isBesideSort: true)
                    Spacer(minLength: 0)
                    sortMenu(isNamed: isNamed)
                        .padding(.trailing, inset)
                }
            }
            // The room to tap reaches into the gaps.
            VStack(alignment: .leading, spacing: -4) {
                LibraryFilterBar(selection: choice, inset: inset)
                sortMenu(isNamed: true)
                    .padding(.horizontal, inset)
            }
        }
    }

    private var choice: Binding<LibraryFilter> {
        Binding {
            filter
        } set: { new in
            let all = LibraryFilter.allCases
            let isAfter = all.firstIndex(of: new)! > all.firstIndex(of: filter)!
            way.side = reduceMotion ? 0 : isAfter ? 1 : -1
            filter = new
        }
    }

    private func sortMenu(isNamed: Bool) -> some View {
        Menu {
            Picker("Sort By", selection: $sort) {
                ForEach(LibrarySort.allCases) { sort in
                    Text(sort.title).tag(sort)
                }
            }
        } label: {
            if isNamed {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.up.arrow.down")
                        .font(.footnote.weight(.semibold))
                    Text(sort.title)
                    Image(systemName: "chevron.down")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.white.opacity(0.6))
                }
            } else {
                Image(systemName: "arrow.up.arrow.down")
                    .font(.footnote.weight(.bold))
                    .frame(width: 38, height: 38)
                    .glassEffect(.regular.interactive(), in: .circle)
            }
        }
        .listAction()
        .menuIndicator(.hidden)
        .accessibilityLabel("Sort by")
        .accessibilityValue(sort.title)
        .help("Sort by \(sort.title)")
    }

    /// Try Again, for the section showing.
    private func retry() {
        Task { await model.retry(filter, sort: sort) }
    }

    @ViewBuilder
    private func section(for filter: LibraryFilter) -> some View {
        switch filter {
        case .playlists:
            LibraryPagedRows(pager: model.playlists, likedSongs: model.likedSongs, sort: sort, id: \.id, name: \.name, empty: .playlists, retry: retry) { playlist in
                PageLink(.playlist(id: playlist.id)) {
                    LibraryItemRow(
                        artworkURL: playlist.images.url(fitting: LibraryItemRow.artworkSide),
                        title: playlist.name,
                        subtitle: Self.playlistSubtitle(playlist),
                        id: playlist.id, symbol: "music.note.list",
                        opens: .playlist(playlist)
                    )
                }
            }
        case .albums:
            LibraryPagedRows(pager: model.albums, sort: sort, id: \.album.id, name: \.album.album.name, empty: .albums, retry: retry) { saved in
                let album = saved.album.album
                PageLink(.album(id: album.id)) {
                    LibraryItemRow(
                        artworkURL: album.artworkURL(fitting: LibraryItemRow.artworkSide),
                        title: album.name,
                        subtitle: album.artistNames,
                        id: album.id, symbol: "square.stack",
                        opens: .album(album)
                    )
                }
                .libraryRemoval(uri: album.uri, title: "Remove from Library", model: model)
            }
        case .artists:
            LibraryPagedRows(pager: model.artists, sort: sort, id: \.id, name: \.name, empty: .artists, retry: retry) { artist in
                PageLink(.artist(id: artist.id)) {
                    LibraryItemRow(
                        artworkURL: artist.images.url(fitting: LibraryItemRow.artworkSide),
                        title: artist.name,
                        subtitle: "",
                        id: artist.id, symbol: "person.fill",
                        isRound: true,
                        opens: .artist(artist)
                    )
                }
                .libraryRemoval(uri: artist.uri, title: "Unfollow", model: model)
            }
        case .podcasts:
            LibraryPagedRows(pager: model.shows, sort: sort, id: \.show.id, name: \.show.name, empty: .podcasts, retry: retry) { saved in
                let show = saved.show
                LibraryItemRow(
                    artworkURL: show.images.url(fitting: LibraryItemRow.artworkSide),
                    title: show.name,
                    subtitle: show.publisher ?? "",
                    id: show.id, symbol: "mic.fill"
                )
                .rowTap { Task { await model.playShow(show) } }
                .accessibilityHint("Plays the podcast")
                .contextMenu {
                    Button("Play", systemImage: "play.fill") { Task { await model.playShow(show) } }
                    LibraryRemovalButton(uri: show.uri, title: "Remove from Library", model: model)
                }
                .accessibilityActions {
                    LibraryRemovalButton(uri: show.uri, title: "Remove from Library", model: model)
                }
            }
        }
    }

    /// "Ava · 24 songs". The filter says that they're playlists.
    static func playlistSubtitle(_ playlist: SimplifiedPlaylist) -> String {
        let count = playlist.itemCount.map { $0 == 1 ? "1 song" : "\($0.formatted()) songs" }
        return [playlist.owner?.displayName ?? playlist.owner?.id, count]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private struct LoadKey: Equatable {
        let filter: LibraryFilter
        let sort: LibrarySort
    }
}

private struct LibraryRemovalButton: View {
    let uri: String
    let title: String
    let model: LibraryModel

    var body: some View {
        Button(title, systemImage: "minus.circle", role: .destructive) {
            Task { await model.remove(uri: uri) }
        }
    }
}

private extension View {
    /// A small control for the list under it, brighter than the list's own small print, which
    /// can't be tapped.
    func listAction() -> some View {
        font(.subheadline.weight(.semibold))
            .foregroundStyle(.white.opacity(0.9))
            .fixedSize()
            .frame(minHeight: 44)
            .contentShape(.rect)
            .buttonStyle(.pressable)
    }

    func libraryRemoval(uri: String, title: String, model: LibraryModel) -> some View {
        let remove = LibraryRemovalButton(uri: uri, title: title, model: model)
        return contextMenu { remove }
            .accessibilityActions { remove }
    }
}

/// The lists lie side by side in the order of their filters: one comes in a little from the side its
/// filter is on, and the last leaves the other way.
private struct BesideFilter: Transition {
    /// A class, as the list that leaves still has the transition from when it came.
    final class Way {
        /// 1 for the trailing side, -1 for the leading one.
        var side: CGFloat = 0
    }

    let way: Way

    func body(content: Content, phase: TransitionPhase) -> some View {
        content.offset(x: phase == .identity ? 0 : (phase == .willAppear ? 28 : -28) * way.side)
    }
}

/// The selected filter remains visible after relaunch, even when larger text needs scrolling.
private struct LibraryFilterBar: View {
    @Binding var selection: LibraryFilter
    let inset: CGFloat
    var isBesideSort = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var segments

    private static let gap: CGFloat = 2

    private func label(_ filter: LibraryFilter) -> some View {
        Text(filter.title)
            .font(.subheadline.weight(.semibold))
            .fixedSize()
            .padding(.horizontal, room == .short ? 7 : 10)
            .padding(.vertical, 6)
            .frame(minHeight: 32)
    }

    @Environment(\.collectionHeaderRoom) private var room

    var body: some View {
        // Scrolls only when it has to: a scroll view right under the title, where the filters stay
        // as the list scrolls, isn't drawn.
        ViewThatFits(in: .horizontal) {
            row
                .padding(.leading, inset)
                .padding(.trailing, isBesideSort ? 4 : inset)
            ScrollViewReader { proxy in
                ScrollView(.horizontal) { row }
                    .contentMargins(.horizontal, inset, for: .scrollContent)
                    .scrollIndicators(.hidden)
                    .onAppear { proxy.scrollTo(selection) }
                    .onChange(of: selection) {
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
                            proxy.scrollTo(selection)
                        }
                    }
            }
        }
        .sensoryFeedback(.selection, trigger: selection)
    }

    private var row: some View {
        HStack(spacing: Self.gap) {
            ForEach(LibraryFilter.allCases) { filter in
                let selected = filter == selection
                Button {
                    selection = filter
                } label: {
                    label(filter)
                        .foregroundStyle(.ink)
                        .matchedGeometryEffect(id: filter, in: segments)
                        .frame(minHeight: 44)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? [.isSelected, .isHeader] : [])
                .id(filter)
            }
        }
        // One highlight over them all, which slides from filter to filter. The titles are on
        // it in black, so that whatever it covers can be read all the way.
        .overlay {
            HStack(spacing: Self.gap) {
                ForEach(LibraryFilter.allCases) { filter in
                    label(filter).foregroundStyle(.black)
                }
            }
            .frame(maxHeight: .infinity)
            .background(.white)
            .mask {
                Capsule().matchedGeometryEffect(id: selection, in: segments, isSource: false)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .padding(.horizontal, 4)
        .background {
            Capsule()
                .fill(.clear)
                .glassEffect(.regular, in: .capsule)
                .padding(.vertical, 2)
        }
        .animation(reduceMotion ? nil : .snappy(duration: 0.3), value: selection)
    }
}

/// With no rows left after a removal, the footer itself asks for the next page.
struct LibraryPagerFooter<Item: Decodable & Sendable>: View {
    @ObservedObject var pager: LibraryPager<Item>
    let retry: () -> Void

    var body: some View {
        LibraryPagingRow(isLoading: pager.isLoadingMore, hasFailed: pager.loadingMoreFailed,
                         hasPaused: pager.loadingMorePaused || pager.items.isEmpty, retry: retry)
            .task(id: pager.items.isEmpty) {
                if pager.items.isEmpty, !pager.loadingMorePaused, !pager.loadingMoreFailed { await pager.loadMore() }
            }
    }
}

/// The end of a list that's still loading, or that stopped short because a page failed.
struct LibraryPagingRow: View {
    let isLoading: Bool
    let hasFailed: Bool
    /// Nothing went wrong, but it takes a tap to go on.
    var hasPaused = false
    let retry: () -> Void

    var body: some View {
        if isLoading {
            ProgressView()
                .tint(.white)
                .frame(maxWidth: .infinity)
                .browseRow()
                .accessibilityLabel("Loading more")
        } else if hasFailed {
            VStack(spacing: 8) {
                Text("Couldn't load everything")
                    .font(.subheadline)
                    .foregroundStyle(.paleInk)
                Button("Try Again", action: retry)
                    .buttonStyle(.glass)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .browseRow()
        } else if hasPaused {
            Button("Load More", action: retry)
                .buttonStyle(.glass)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .browseRow()
        }
    }
}

#if os(macOS)
/// Loads a list again: the Mac has no pull to refresh.
struct RefreshButton: View {
    let refresh: () async -> Void

    var body: some View {
        Button("Refresh", systemImage: "arrow.clockwise") {
            Task { await refresh() }
        }
        .keyboardShortcut("r")
        .help("Refresh")
    }
}
#endif

extension View {
    /// The Library's own messages, along the bottom.
    func libraryMessage(_ model: LibraryModel, miniPlayerHeight: CGFloat) -> some View {
        overlay(alignment: .bottom) {
            if let message = model.message {
                Toast(text: message, isError: true)
                    .padding(.bottom, 12 + miniPlayerHeight)
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: model.message)
    }
}

#Preview {
    NavigationStack {
        LibraryView(model: LibraryModel(isDemo: true))
    }
    .environment(NowPlayingArtwork())
    .preferredColorScheme(.dark)
}
