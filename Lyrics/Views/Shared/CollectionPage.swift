import SwiftUI

/// The page of an album, playlist, artist or Liked Songs: its header, then what's in it. They
/// scroll together in one column. On an open iPhone Duo the header stays on the left page
/// instead, beside the crease, and only the right page scrolls.
struct CollectionPage<Header: View, Content: View>: View {
    /// The page's own cover, which colors it.
    var artworkURL: URL? = nil
    /// See `ArtworkView.standIn`.
    var standIn: PlatformImage? = nil
    /// Draws the cover along the top of the page from edge to edge, behind the header: an
    /// artist's picture. Not on pages wider than a phone's, which it wouldn't suit.
    var showsPicture = false
    @ViewBuilder var header: Header
    /// The scroll view, given the header to put at its top; nil while that has the left page.
    @ViewBuilder var content: (_ header: Header?) -> Content

    @Environment(\.verticalCreaseX) private var creaseX
    @Environment(\.miniPlayerHeight) private var miniPlayerHeight
    @Environment(\.collectionHeaderRoom) private var room
    @Environment(\.dynamicTypeSize) private var type
    @State private var artwork = NowPlayingArtwork()
    /// How wide the left page is, up to the crease.
    @State private var leftPage: CGFloat?
    @State private var area = PageArea()
    /// Opening or closing the device moves the header; opening the page doesn't.
    @State private var isLaidOut = false
    @State private var isPastTitle = false
    @State private var isScrolled = false
    /// Scrolled up from the top, however little.
    @State private var isUp = false
    @State private var scroll = PageScroll()
    @State private var opening = Opening.cover
    /// The page has had time to show, so that a color coming in now fades in.
    @State private var hasOpened = false
    @State private var reader = PageCoverReader()
    @Environment(CoverZoom.self) private var zoom: CoverZoom?
    @Environment(\.appRoute) private var route
    @Environment(\.coverZoom) private var namespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// A page grows out of the cover that opened it, and goes back into it. On its way it's no more than
    /// that cover and its color: the rest would be a small copy of it over the list.
    private enum Opening {
        case cover, everything, done
    }

    private var zooms: Bool {
        #if os(iOS)
        // A line's page grows out of the line, and on an open iPhone Duo there's no cover among them either.
        switch route {
        case .keptLine: false
        case .keptLines where creaseX != nil: false
        default: namespace != nil && !reduceMotion
        }
        #else
        false
        #endif
    }

    /// How much of the page the picture takes, the parts under its bars included; nil without one.
    private var picture: CGSize? {
        guard showsPicture, !type.isAccessibilitySize, area.size.width > 0 else { return nil }
        guard leftPage != nil || area.size.width < 600 else { return nil }
        return PagePicture.size(
            width: leftPage.map { area.insets.leading + $0 } ?? area.whole.width, height: area.whole.height,
            isLeftPage: leftPage != nil, room: room
        )
    }

    /// On a phone the cover goes up into the bar as the page is scrolled, and stays there beside its name.
    private var hasBarCover: Bool {
        #if os(iOS)
        // Not on a closed iPhone Duo, whose bar is down its side: it has room over the page only while the
        // page has a title there.
        leftPage == nil && !showsPicture && area.insets.top > 40 && area.insets.trailing < 40 && area.size.width < 600
            && !reduceMotion && !type.isAccessibilitySize
        #else
        false
        #endif
    }

    private var carriesCover: Bool { hasBarCover && isUp && opening == .done && reader.isCarriable }

    var body: some View {
        let picture = picture
        let carriesCover = carriesCover
        HStack(spacing: 0) {
            if let leftPage {
                Group {
                    if picture != nil {
                        header
                            .environment(\.collectionHeaderRoom, .wholePage(cover: CollectionHeader.pageCover))
                            .frame(maxHeight: .infinity, alignment: .bottom)
                            .padding(.bottom, PlayerStyle.inset + 10)
                    } else {
                        // A long title or description takes room from the cover first, then scrolls.
                        ViewThatFits(in: .vertical) {
                            ForEach([CollectionHeader.pageCover, 332, 300, 268, 232], id: \.self) { cover in
                                header
                                    .environment(\.collectionHeaderRoom, .wholePage(cover: cover))
                                    // Play and Shuffle are where they are on an artist's page.
                                    .frame(maxHeight: .infinity, alignment: .bottom)
                                    .padding(.bottom, PlayerStyle.inset + 2)
                            }
                            Group {
                                header
                                ScrollView { header }
                            }
                            .environment(\.collectionHeaderRoom, .regular)
                        }
                        .frame(maxHeight: .infinity)
                    }
                }
                .padding(.horizontal, PlayerStyle.inset)
                .frame(width: leftPage)
                .padding(.bottom, miniPlayerHeight)
                .transition(.opacity)
            }
            content(leftPage == nil ? header : nil)
                // The songs start level with the page beside them, not against the screen's edge.
                .safeAreaPadding(.top, leftPage == nil ? 0 : 12)
                .scrollEdgeEffectStyle(.soft, for: .top)
                // Beside the header there's no bar: the songs fade out at the top of the screen.
                .hidesUnderBar(isScrolled, depth: leftPage == nil ? 14 : 22)
                .onScrollGeometryChange(for: CGFloat.self) {
                    $0.contentOffset.y + $0.contentInsets.top
                } action: { _, offset in
                    // The list has its first row 12 points down.
                    let end = if let picture { picture.height - area.insets.top - 72 } else { reader.titleTop + 14 }
                    if isPastTitle != (offset > end) { isPastTitle = offset > end }
                    if isScrolled != (offset > 2) { isScrolled = offset > 2 }
                    reader.offset = offset
                    if hasBarCover, offset > 0 { reader.readBar() }
                    if isUp != (offset > 0) { isUp = offset > 0 }
                    if picture != nil || hasBarCover { scroll.offset = leftPage == nil ? offset : 0 }
                }
                .onScrollPhaseChange { _, phase in
                    reader.isMoving = phase != .idle
                    if phase == .idle { reader.read() }
                }
        }
        .opacity(opening == .cover ? 0 : 1)
        .overlay {
            if opening != .done, picture == nil, let cover = reader.cover {
                cover.view
                    .frame(width: cover.frame.width, height: cover.frame.height)
                    .offset(x: cover.frame.minX, y: cover.frame.minY)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .overlay(alignment: .topLeading) {
            if carriesCover { CarriedCover(reader: reader, scroll: scroll, isBesideName: isPastTitle).ignoresSafeArea() }
        }
        .environment(reader)
        .environment(\.carriesCover, carriesCover)
        .environment(\.pageTop, leftPage == nil ? area.insets.top : nil)
        .inked(from: artwork)
        #if os(iOS)
        .background { PageArrival(reader: reader) }
        #endif
        // Under the bar, where the picture's lower edge leaves off.
        .environment(\.pictureRoom, picture.map { $0.height - area.insets.top })
        // Measured from the page's own edge, which is the screen's: its place on screen is off
        // while it grows out of a cover.
        .onGeometryChange(for: PageArea.self) {
            PageArea(size: $0.size, insets: $0.safeAreaInsets)
        } action: { area = $0 }
        .onGeometryChange(for: CGFloat?.self) { [creaseX] in
            FoldedPages.leftWidth(creaseX: creaseX, frame: CGRect(origin: .init(x: $0.safeAreaInsets.leading, y: 0), size: $0.size))
        } action: { width in
            withAnimation(isLaidOut ? .smooth(duration: 0.35) : nil) { leftPage = width }
            isLaidOut = true
        }
        .background(alignment: .topLeading) {
            if let picture {
                PagePicture(url: artworkURL, standIn: standIn, size: picture, isBesidePage: leftPage != nil, scroll: scroll)
            }
        }
        .background {
            // Solid from the first moment, as the cover travels in.
            BrowseBackdrop()
                .inked(from: artwork)
                .animation(hasOpened ? .easeOut(duration: 0.35) : nil, value: artwork.ink)
        }
        .onChange(of: artwork.ink, initial: true) { reader.ground = ($1?.ground ?? .night).color }
        .onAppear {
            reader.changed = tellLists
            // Its place is the other section's since, if that opened the same page.
            if hasOpened { tellLists() }
            if zooms { reader.expect(route.flatMap { zoom?.place(for: $0) }?.cover) }
            if !zooms { opening = .done }
            if let standIn, let artworkURL { artwork.show(standIn, for: artworkURL) }
        }
        // It has the reader in it, which would keep the page for good.
        .onDisappear { reader.changed = {} }
        .task(id: artworkURL) { await artwork.load(artworkURL, standIn: standIn) }
        .task {
            try? await Task.sleep(for: .seconds(0.3))
            hasOpened = true
        }
        .task(id: reader.hasArrived) {
            guard reader.hasArrived, opening != .done else { return }
            // Nearly there.
            try? await Task.sleep(for: .seconds(0.24))
            // Laying out the songs can hold this up, so the cover here waits for the page's own to be whole.
            withAnimation(.easeOut(duration: 0.22)) { opening = .everything } completion: { opening = .done }
        }
        #if os(iOS)
        // The header says the name already, until it scrolls away. `BarName` sees to that itself, and
        // would go with the title.
        .toolbar(removing: isPastTitle && leftPage == nil || hasBarCover ? nil : .title)
        .toolbar {
            // The bar measures it once, so not before there's a name.
            if hasBarCover, !reader.name.isEmpty {
                ToolbarItem(placement: .principal) {
                    BarName(name: reader.name, isShown: isPastTitle, reader: reader)
                }
            }
        }
        #endif
    }

    /// Tells the lists where this page has its cover now, for the way back and the next page.
    private func tellLists() {
        guard let route, let page = reader.pageSize else { return }
        // With Reduce Motion there's no cover for it to go back into, and it leaves as it is.
        reader.leaves = reduceMotion ? nil : picture.map { CGRect(origin: .zero, size: $0) } ?? reader.cover?.frame
        if let cover = picture.map(PagePicture.cover) ?? reader.cover?.frame {
            zoom?.set(PageCoverPlace(page: page, cover: cover), for: route, isScrolled: isScrolled)
        }
    }
}

/// The page's own cover and where it is on the page.
@MainActor
@Observable
final class PageCoverReader {
    struct Cover {
        let view: PageCover
        var frame: CGRect
    }

    /// As it was when the page was last still: scrolling moves it with every frame, and the page
    /// isn't laid out again for that.
    private(set) var cover: Cover?
    /// The page is on the screen, or on its way there.
    var hasArrived = false
    /// Of the page, what goes back into the cover that opened it, and the color behind that.
    @ObservationIgnored var leaves: CGRect?
    @ObservationIgnored var ground: Color?
    /// How far down the header its title is.
    @ObservationIgnored var titleTop: CGFloat = 200
    @ObservationIgnored var isMoving = false
    /// How far the page is scrolled.
    @ObservationIgnored var offset: CGFloat = 0
    /// What the page is called.
    var name = ""
    /// Where the cover is before the page is scrolled, and its place in the bar; both on the page.
    private(set) var rest: CGRect?
    private(set) var barPlace: CGRect?

    var isCarriable: Bool { rest != nil && barPlace != nil }
    @ObservationIgnored var changed: () -> Void = {}
    #if os(iOS)
    @ObservationIgnored weak var page: UIView?
    @ObservationIgnored private var mark: PageCoverMark.Holder?
    @ObservationIgnored let barMark = PageCoverMark.Holder()
    #endif
    @ObservationIgnored private var view: PageCover?
    @ObservationIgnored private var expected: CGRect?

    var pageSize: CGSize? {
        #if os(iOS)
        page?.bounds.size
        #else
        nil
        #endif
    }

    #if os(iOS)
    func set(_ view: PageCover, at mark: PageCoverMark.Holder) {
        self.view = view
        self.mark = mark
        read()
        showExpected()
        // The page's bar may still be moving it.
        Task { read() }
    }
    #endif

    /// About where the cover will be. The page is drawn once before it can be measured, and with many
    /// songs it's a while until it's drawn again.
    func expect(_ frame: CGRect?) {
        expected = frame
        showExpected()
    }

    private func showExpected() {
        if cover == nil, let view, let expected { cover = Cover(view: view, frame: expected) }
    }

    /// UIKit has the bar, so only it knows where things in it are.
    func readBar() {
        #if os(iOS)
        guard let page, let view = barMark.view, view.window != nil, view.bounds.width > 0 else { return }
        let place = view.convert(view.bounds, to: page)
        if barPlace != place { barPlace = place }
        #endif
    }

    func read() {
        #if os(iOS)
        guard !isMoving, let page else { return }
        if let view, let mark = mark?.view, mark.window != nil, mark.bounds.width > 0 {
            let frame = mark.convert(mark.bounds, to: page)
            let rest = frame.offsetBy(dx: 0, dy: max(offset, 0))
            if self.rest != rest { self.rest = rest }
            if cover?.frame != frame { cover = Cover(view: view, frame: frame) }
        }
        changed()
        #endif
    }
}

extension EnvironmentValues {
    /// Where the page draws its picture behind the header, how far down that reaches from the
    /// page's bar.
    @Entry var pictureRoom: CGFloat?
    /// The page draws its cover itself, on its way into the bar.
    @Entry var carriesCover = false
}

/// The page's cover on its way up into the bar: its foot goes with the page and its head stays behind,
/// so it gets smaller until it fits there.
private struct CarriedCover: View {
    let reader: PageCoverReader
    let scroll: PageScroll
    /// In the middle of the bar until the name is there too.
    let isBesideName: Bool

    var body: some View {
        if let cover = reader.cover?.view, let rest = reader.rest, let place = reader.barPlace, let page = reader.pageSize {
            let way = max(rest.maxY - place.maxY, 1)
            let up = min(max(scroll.offset, 0), way), share = up / way
            let top = rest.minY + (place.minY - rest.minY) * share
            let side = max(rest.maxY - up - top, place.width)
            let scale = side / rest.width
            let middle = page.width / 2
            let x = rest.midX + (middle - rest.midX) * share * share
            cover
                .clipShape(.rect(cornerRadius: (PlayerStyle.largeCoverRadius + (6 - PlayerStyle.largeCoverRadius) * share) / scale))
                .shadow(color: .black.opacity(0.35), radius: 16, y: 8)
                .frame(width: rest.width, height: rest.width)
                .scaleEffect(scale)
                .position(x: x, y: top + side / 2)
                // As far as it's up there: a quick scroll has it back in the header before this is over.
                .modifier(BesideName(amount: isBesideName ? 1 : 0, distance: (place.midX - middle) * share * share))
                .animation(.smooth(duration: 0.3), value: isBesideName)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

private struct BesideName: ViewModifier, Animatable {
    var amount: CGFloat
    let distance: CGFloat

    nonisolated var animatableData: CGFloat {
        get { amount }
        set { amount = newValue }
    }

    func body(content: Content) -> some View { content.offset(x: distance * amount) }
}

/// The page's name in the bar once the one in the header has gone, beside the place its cover goes to.
private struct BarName: View {
    let name: String
    let isShown: Bool
    let reader: PageCoverReader
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 9) {
            Color.clear
                .frame(width: 30, height: 30)
                #if os(iOS)
                .background { PageCoverMark(holder: reader.barMark) }
                #endif
            Text(name)
                .font(.headline)
                .foregroundStyle(.white)
                .lineLimit(1)
                .opacity(isShown ? 1 : 0)
                .offset(x: isShown || reduceMotion ? 0 : 14)
                .animation(.easeOut(duration: 0.25), value: isShown)
        }
        .accessibilityHidden(!isShown)
    }
}

private struct PageArea: Equatable {
    var size: CGSize = .zero
    var insets = EdgeInsets()

    /// The parts under the page's bars included.
    var whole: CGSize {
        CGSize(width: size.width + insets.leading + insets.trailing, height: size.height + insets.top + insets.bottom)
    }
}

/// How far a page has scrolled. Its own object, read only by the picture that goes along, so that
/// scrolling doesn't lay out the page again.
@Observable
private final class PageScroll {
    var offset: CGFloat = 0
}

/// A page's picture, fading into the page's color at its lower edge. It goes up with the page, a
/// little slower, and grows when the page is pulled down.
struct PagePicture: View {
    let url: URL?
    let standIn: PlatformImage?
    let size: CGSize
    /// It has the left page of an open iPhone Duo, and fades out toward the crease too.
    let isBesidePage: Bool
    fileprivate let scroll: PageScroll
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// How much of the page it takes: `width` is what there is, across a phone or up to the crease.
    nonisolated static func size(width: CGFloat, height: CGFloat, isLeftPage: Bool, room: CollectionHeaderRoom) -> CGSize {
        // A little past the crease, where it has all but gone.
        if isLeftPage { return CGSize(width: width + 48, height: min(height, width + 48)) }
        return CGSize(width: width, height: room == .short ? 260 : min(width, height / 2))
    }

    /// Slow to start and to end: where a straight one does either, there's an edge to see.
    nonisolated private static func fade(from start: CGFloat) -> Gradient {
        Gradient(stops: (0...8).map {
            let t = CGFloat($0) / 8
            return .init(color: .black.opacity(1 - t * t * (3 - 2 * t)), location: start + (1 - start) * t)
        })
    }

    /// The whole square picture, of which that shows a part.
    nonisolated static func cover(in size: CGSize) -> CGRect {
        let side = max(size.width, size.height)
        // Of a picture taller than its place, more of the top, where faces are.
        return CGRect(x: (size.width - side) / 2, y: (size.height - side) * 0.3, width: side, height: side)
    }

    var body: some View {
        let up = max(0, scroll.offset)
        let pull = reduceMotion ? 0 : max(0, -scroll.offset)
        let cover = Self.cover(in: size)
        ArtworkView(url: url, standIn: standIn, cornerRadius: 0) { Color.clear }
            .frame(width: cover.width, height: cover.height)
            .offset(x: cover.minX, y: cover.minY)
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .clipped()
            .overlay {
                // For the status bar and buttons over it, and the name.
                LinearGradient(stops: [
                    .init(color: .black.opacity(0.35), location: 0),
                    .init(color: .clear, location: 0.3),
                    .init(color: .clear, location: 0.45),
                    .init(color: .black.opacity(0.45), location: 0.85)
                ], startPoint: .top, endPoint: .bottom)
            }
            .mask { LinearGradient(gradient: Self.fade(from: 0.5), startPoint: .top, endPoint: .bottom) }
            .mask {
                if isBesidePage {
                    LinearGradient(gradient: Self.fade(from: 0.4), startPoint: .leading, endPoint: .trailing)
                } else {
                    Color.black
                }
            }
            .scaleEffect(1 + pull / size.height, anchor: .top)
            .offset(y: -up * (reduceMotion ? 1 : 0.7))
            .opacity(1 - min(up / (size.height * 0.75), 1))
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// Where a view's content divides on an open iPhone Duo.
enum FoldedPages {
    /// The least width either side of the crease worth laying out as a page.
    static let minimumWidth: CGFloat = 260

    /// From the view's left edge to the crease; nil where the crease leaves a side too narrow,
    /// or there is none. `frame` is global, like `creaseX`.
    static func leftWidth(creaseX: CGFloat?, frame: CGRect) -> CGFloat? {
        guard let creaseX, min(creaseX - frame.minX, frame.maxX - creaseX) >= minimumWidth else { return nil }
        return creaseX - frame.minX
    }
}
