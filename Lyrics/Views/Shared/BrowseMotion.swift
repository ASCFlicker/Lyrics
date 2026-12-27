import SwiftUI
#if os(iOS)
import UIKit
#endif

/// Covers, cards and rows that open or play something: they give a little under the finger.
struct PressableStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let isPressed = configuration.isPressed
        configuration.label
            .opacity(isPressed ? 0.75 : 1)
            .scaleEffect(isPressed && !reduceMotion ? 0.97 : 1)
            .animation(isPressed ? .easeOut(duration: 0.1) : .spring(duration: 0.35, bounce: 0.3), value: isPressed)
    }
}

extension ButtonStyle where Self == PressableStyle {
    static var pressable: PressableStyle { PressableStyle() }
}

/// Opens a page out of the cover in its label.
struct PageLink<Label: View>: View {
    let route: AppRoute
    @ViewBuilder let label: Label
    @Environment(AppNavigation.self) private var navigation: AppNavigation?
    @Environment(CoverZoom.self) private var zoom: CoverZoom?

    init(_ route: AppRoute, @ViewBuilder label: () -> Label) {
        self.route = route
        self.label = label()
    }

    var body: some View {
        #if os(iOS)
        if let navigation, let zoom {
            Button {
                zoom.open(route)
                // The system takes the cover as it was drawn last, so that comes first.
                DispatchQueue.main.async { navigation.open(route) }
            } label: {
                // The cover in the row is hidden, with one drawn over it (`CoverZoomSource`), and what's hidden
                // takes no taps.
                label.contentShape(.rect)
            }
            // Under the rows around it, which what's drawn behind the cover would cover otherwise.
            .zIndex(zoom.opening == route ? -1 : 0)
        } else {
            NavigationLink(value: route) { label }
        }
        #else
        NavigationLink(value: route) { label }
        #endif
    }
}

/// The albums, artists and playlists a section's rows have shown, so that a page opens with its
/// cover and title already there while the rest of it loads.
@MainActor
final class KnownPages {
    private var items: [AppRoute: SearchItem] = [:]

    func add(_ item: SearchItem, as route: AppRoute) { items[route] = item }

    func album(id: String) -> SimplifiedAlbum? {
        if case .album(let album) = items[.album(id: id)] { album } else { nil }
    }

    func artist(id: String) -> FullArtist? {
        if case .artist(let artist) = items[.artist(id: id)] { artist } else { nil }
    }

    func playlist(id: String) -> SimplifiedPlaylist? {
        if case .playlist(let playlist) = items[.playlist(id: id)] { playlist } else { nil }
    }
}

extension EnvironmentValues {
    @Entry var knownPages: KnownPages?
    /// Joins the covers of a section's lists to the pages they open.
    @Entry var coverZoom: Namespace.ID?
}

extension View {
    /// The cover its page grows out of, and shrinks back into. `item` is what the page is of.
    func zoomsInto(_ route: AppRoute?, showing item: SearchItem? = nil) -> some View {
        modifier(CoverZoomSource(route: route, item: item))
    }

    /// The card its page grows out of, all of it.
    func growsInto(_ route: AppRoute, showing item: SearchItem, cornerRadius: CGFloat) -> some View {
        modifier(CardZoomSource(route: route, item: item, cornerRadius: cornerRadius))
    }

    /// A page that grows out of the cover that opened it.
    func zoomsFromCover(_ route: AppRoute) -> some View {
        modifier(CoverZoomPage(route: route))
    }
}

/// Where a page has its cover, on a screen of this size.
struct PageCoverPlace: Equatable {
    var page: CGSize
    var cover: CGRect
}

/// Where the pages have their covers, for the ones in the lists to grow into them and shrink back.
@MainActor
@Observable
final class CoverZoom {
    /// The pages of each kind are laid out alike, so the last one opened tells where the next has its.
    enum Kind {
        case artist, songs, lines

        init(_ route: AppRoute) {
            self = switch route {
            case .artist: .artist
            case .keptLines, .keptLine: .lines
            default: .songs
            }
        }
    }

    struct Screen: Equatable {
        var size: CGSize = .zero
        var top: CGFloat = 0
        /// Where an open iPhone Duo's crease runs down it.
        var creaseX: CGFloat?
    }

    var screen = Screen()
    /// The page on its way in. It fades in over what's marked in the list, which covers the rows around
    /// it from the start, or they'd show through.
    private(set) var opening: AppRoute?
    /// What opened a page on its way that has no such cover, or was opened by it and is on its way back:
    /// the page grows out of its place, not out of a larger and larger copy of it.
    private(set) var vacated: AppRoute?
    /// The kept line whose page is open, which grew out of it and goes back into it.
    var line: KeptLineSpot?
    private var resting: [Kind: PageCoverPlace] = [:]
    /// The open pages', which may be scrolled.
    private var open: [AppRoute: PageCoverPlace] = [:]

    func place(for route: AppRoute) -> PageCoverPlace? {
        let kind = Kind(route)
        guard let place = open[route] ?? resting[kind], place.page == screen.size else {
            return Self.expected(kind, on: screen)
        }
        return place
    }

    func set(_ place: PageCoverPlace, for route: AppRoute, isScrolled: Bool) {
        if open[route] != place { open[route] = place }
        let kind = Kind(route)
        if !isScrolled, resting[kind] != place { resting[kind] = place }
    }

    func open(_ route: AppRoute) {
        opening = route
        opensAtTop(route)
        Task {
            try? await Task.sleep(for: .seconds(0.7))
            if opening == route { opening = nil }
        }
    }

    /// A page about to open is at its top, also when the other section has it scrolled.
    func opensAtTop(_ route: AppRoute) {
        if open[route] != nil { open[route] = nil }
    }

    func vacate(_ route: AppRoute, for time: Duration) {
        vacated = route
        Task {
            try? await Task.sleep(for: time)
            if vacated == route { withAnimation(.easeOut(duration: 0.2)) { vacated = nil } }
        }
    }

    /// Closed pages open again at their top.
    func keepOnly(_ routes: [AppRoute]) {
        let kept = open.filter { routes.contains($0.key) }
        if kept.count != open.count { open = kept }
    }

    /// About where the first page of a kind will have it, on an iPhone; nil where there's no telling.
    private static func expected(_ kind: Kind, on screen: Screen) -> PageCoverPlace? {
        let size = screen.size
        guard size.width > 0, screen.creaseX != nil || size.width < 600 else { return nil }
        // There it has a line in the place of a cover.
        if kind == .lines, screen.creaseX != nil { return nil }
        let room = CollectionHeaderRoom.onScreen(height: size.height)
        let width = screen.creaseX ?? size.width
        // Under the bar, which a closed iPhone Duo has down its side.
        let top = screen.top > 0 ? screen.top + 66 : 42
        let cover: CGRect = switch kind {
        case .artist:
            PagePicture.cover(in: PagePicture.size(width: width, height: size.height, isLeftPage: screen.creaseX != nil, room: room))
        case _ where screen.creaseX != nil:
            CGRect(x: PlayerStyle.inset, y: 30, width: CollectionHeader.pageCover, height: CollectionHeader.pageCover)
        case .songs, .lines:
            CGRect(x: PlayerStyle.browseInset(screenWidth: size.width), y: top, width: CollectionHeader.shortArtworkSide, height: CollectionHeader.shortArtworkSide)
        }
        return PageCoverPlace(page: size, cover: cover)
    }
}

private struct CoverZoomSource: ViewModifier {
    let route: AppRoute?
    let item: SearchItem?
    @Environment(\.coverZoom) private var namespace
    @Environment(CoverZoom.self) private var zoom: CoverZoom?
    @Environment(\.knownPages) private var known

    func body(content: Content) -> some View {
        source(content)
            .onAppear {
                if let route, let item { known?.add(item, as: route) }
            }
    }

    @ViewBuilder
    private func source(_ content: Content) -> some View {
        #if os(iOS)
        if let namespace, let route {
            if let place = zoom?.place(for: route), place.cover.width > 0 {
                let isOpening = zoom?.opening == route
                // The system grows what's marked here into the whole page, from edge to edge. So
                // that it's the cover that grows into the page's own, a clear view the shape of the
                // page is marked, with the cover where the page has it.
                content.hidden().overlay {
                    GeometryReader { geo in
                        let scale = geo.size.width / place.cover.width
                        let x = place.cover.minX * scale, y = place.cover.minY * scale
                        content
                            .frame(width: geo.size.width, height: geo.size.height)
                            .offset(x: x, y: y)
                            .frame(width: place.page.width * scale, height: place.page.height * scale, alignment: .topLeading)
                            .matchedTransitionSource(id: route, in: namespace) {
                                $0.background(isOpening ? CoverInk.night.color : .clear)
                            }
                            .offset(x: -x, y: -y)
                    }
                    .allowsHitTesting(false)
                }
            } else {
                content
                    .opacity(zoom?.vacated == route ? 0 : 1)
                    .matchedTransitionSource(id: route, in: namespace)
            }
        } else {
            content
        }
        #else
        content
        #endif
    }
}

private struct CardZoomSource: ViewModifier {
    let route: AppRoute
    let item: SearchItem
    let cornerRadius: CGFloat
    @Environment(\.coverZoom) private var namespace
    @Environment(\.knownPages) private var known

    func body(content: Content) -> some View {
        Group {
            #if os(iOS)
            if let namespace {
                content.matchedTransitionSource(id: route, in: namespace) { $0.clipShape(.rect(cornerRadius: cornerRadius)) }
            } else {
                content
            }
            #else
            content
            #endif
        }
        .onAppear { known?.add(item, as: route) }
    }
}

private struct CoverZoomPage: ViewModifier {
    let route: AppRoute
    @Environment(\.coverZoom) private var namespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        #if os(iOS)
        if case .keptLine = route {
            // Out of a line, not a cover (`KeptLinePage`).
            content
        } else if let namespace, !reduceMotion {
            content
                // The page's color comes in as the cover grows (`CollectionPage`).
                .containerBackground(.clear, for: .navigation)
                .navigationTransition(.zoom(sourceID: route, in: namespace))
        } else {
            content
        }
        #else
        content
        #endif
    }
}

#if os(iOS)
/// Tells a page when it starts on its way onto the screen.
struct PageArrival: UIViewControllerRepresentable {
    let reader: PageCoverReader

    func makeUIViewController(context: Context) -> Controller { Controller(reader: reader) }
    func updateUIViewController(_ controller: Controller, context: Context) {}

    final class Controller: UIViewController {
        let reader: PageCoverReader

        init(reader: PageCoverReader) {
            self.reader = reader
            super.init(nibName: nil, bundle: nil)
        }

        required init?(coder: NSCoder) { fatalError() }

        /// The one the system grows out of the cover.
        private var page: UIViewController? {
            sequence(first: self as UIViewController, next: \.parent).first { $0.parent is UINavigationController }
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            reader.page = page?.view
            reader.hasArrived = true
            // Caught on its way out, it stays after all.
            page?.view.showContents()
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            // Under a finger it stays whole, to be looked at and let go of.
            guard animated, let page, page.transitionCoordinator?.isInteractive != true,
                  page.navigationController?.viewControllers.contains(page) != true
            else { return }
            hideAllButCover(of: page.view)
        }

        /// The page itself isn't drawn again once it's on its way out, so this goes over it.
        private func hideAllButCover(of page: UIView) {
            guard let frame = reader.leaves?.intersection(page.bounds), !frame.isEmpty, let ground = reader.ground,
                  let cover = page.resizableSnapshotView(from: frame, afterScreenUpdates: false, withCapInsets: .zero)
            else { return }
            cover.frame = frame
            let card = UIView(frame: page.bounds)
            card.backgroundColor = UIColor(ground)
            page.hideContents(under: card, but: cover)
        }
    }
}

/// Marks where a page's cover is, for UIKit to measure: SwiftUI's own coordinate spaces are off by
/// the safe area inside a list.
struct PageCoverMark: UIViewRepresentable {
    /// The header's own: a page tries several, and the others' marks aren't where its cover is.
    @MainActor
    final class Holder {
        weak var view: UIView?
    }

    let holder: Holder

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: UIView, context: Context) { holder.view = view }
}
#endif
