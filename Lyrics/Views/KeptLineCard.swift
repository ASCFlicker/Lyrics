import CoreTransferable
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// Where a kept line was tapped, for its page to grow out of it.
struct KeptLineSpot: Hashable {
    enum Place: Hashable { case list, library, search, player }

    let id: KeptLine.ID
    let place: Place
}

/// A kept line on a page of its own, as large as it can be, with the others to either side of it. On an
/// open iPhone Duo that's the left page, beside the list.
struct KeptLinePage: View {
    let spot: KeptLineSpot
    @State private var shown: KeptLine.ID?
    @State private var pages = KeptLinePager()
    /// The one there's most of.
    @State private var front: Int?
    /// The card has opened up far enough for the words.
    @State private var hasOpened = false
    @State private var safeArea = EdgeInsets()
    private let kept = KeptLines.shared
    @Environment(\.verticalCreaseX) private var creaseX
    @Environment(\.miniPlayerHeight) private var miniPlayerHeight
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// An iPhone on its side has no height for the buttons under the song, so they're next to it.
    @Environment(\.compactBrowseHeight) private var isShort
    @Environment(CoverZoom.self) private var zoom: CoverZoom?

    init(spot: KeptLineSpot) {
        self.spot = spot
        _shown = State(initialValue: spot.id)
    }

    var body: some View {
        Group {
            if creaseX != nil {
                KeptLinesView(selected: $shown)
            } else {
                cards
            }
        }
        .onChange(of: kept.lines.map(\.id)) { _, lines in
            guard !lines.isEmpty else { return dismiss() }
            // The one that's shown was removed, and there's another in its place.
            if let shown, !lines.contains(shown) {
                self.shown = lines[creaseX != nil ? 0 : min(front ?? 0, lines.count - 1)]
            }
        }
        // Opened or closed, iPhone Duo has the same one, which the cards go to again.
        .onChange(of: creaseX == nil) {
            pages.isPlaced = false
            front = nil
        }
        .modifier(GrowsFromLine(spot: source))
        .onChange(of: source, initial: true) { zoom?.line = source }
        // Those of the card go with it as it grows, and these come in on it once there's room.
        .environment(\.waitsForPage, !hasOpened)
        .onAppear {
            // On an open iPhone Duo the page fades in over the card, and has room for them from the start.
            withAnimation(creaseX != nil ? .easeOut(duration: 0.16) : .easeOut(duration: 0.22).delay(0.08)) { hasOpened = true }
        }
        .onDisappear {
            // Back where it was, it keeps the color of its page for a moment.
            if zoom?.line == source { withAnimation(.easeOut(duration: 0.6)) { zoom?.line = nil } }
        }
    }

    /// In the Library there's only the one.
    private var source: KeptLineSpot {
        KeptLineSpot(id: spot.place == .library ? spot.id : shown ?? spot.id, place: spot.place)
    }

    /// The opening quotation mark is in it.
    private static let inset: CGFloat = 36

    private static let shortActionsWidth: CGFloat = 250

    private var cards: some View {
        let lines = kept.lines
        let start = lines.firstIndex { $0.id == shown ?? spot.id } ?? 0
        let front = min(front ?? start, lines.count - 1)
        let line = lines.indices.contains(front) ? lines[front] : nil
        // These stay, and speak for whichever line is there.
        let actions = line.map { KeptLineActions(line: $0).modifier(KeptLineColors(lines: lines, pages: pages)) }
        return VStack(spacing: isShort ? 12 : 18) {
            ScrollView(.horizontal) {
                LazyHStack(spacing: 0) {
                    ForEach(lines) { line in
                        VStack(alignment: .leading, spacing: isShort ? 12 : 20) {
                            KeptLineWords(line: line)
                            KeptLineSong(line: line)
                                .padding(.trailing, isShort ? Self.shortActionsWidth + 12 : 0)
                        }
                        .padding(.horizontal, Self.inset)
                        .frame(maxWidth: 640)
                        .padding(.leading, safeArea.leading)
                        .padding(.trailing, safeArea.trailing)
                        .containerRelativeFrame(.horizontal)
                        // On the way past each other they'd read as one.
                        .scrollTransition(.interactive, axis: .horizontal) { content, phase in
                            content.opacity(1 - min(abs(phase.value) * 1.3, 1))
                        }
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.paging)
            .scrollPosition(id: $shown)
            .scrollIndicators(.hidden)
            .onScrollGeometryChange(for: CGFloat.self) {
                $0.containerSize.width > 0 ? $0.contentOffset.x / $0.containerSize.width : 0
            } action: { _, position in
                // It starts at the first one, and goes to its line from there.
                if pages.isPlaced || abs(position - CGFloat(start)) < 0.01 { pages.isPlaced = true } else { return }
                pages.position = position
                let index = min(max(Int(position.rounded()), 0), max(lines.count - 1, 0))
                if index != self.front { withAnimation(.snappy(duration: 0.25)) { self.front = index } }
            }
            // It turns by its whole width, which the pages would be narrower than beside a safe area.
            .ignoresSafeArea(.container, edges: .horizontal)
            .overlay(alignment: .bottom) {
                if isShort {
                    actions
                        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                        .frame(width: Self.shortActionsWidth)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .padding(.horizontal, Self.inset)
                        .frame(maxWidth: 640)
                }
            }
            if !isShort {
                actions
                    .padding(.horizontal, Self.inset)
                    .frame(maxWidth: 640)
            }
            if lines.count > 1 {
                KeptLineDots(lines: lines, pages: pages)
            }
        }
        .onGeometryChange(for: EdgeInsets.self, of: \.safeAreaInsets) { safeArea = $0 }
        .opacity(hasOpened ? 1 : 0)
        .padding(.bottom, 14 + miniPlayerHeight)
        .background { KeptLineGround(lines: lines, pages: pages).ignoresSafeArea() }
        // Not on the way back from its album, with another one there by then.
        .onAppear { if !pages.isPlaced { pages.position = CGFloat(start) } }
        #if os(iOS)
        .background { if !reduceMotion { LeavesAsCard(wash: line?.ground ?? CoverWash(.night)) } }
        #endif
        .navigationTitle("Kept Line")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(removing: .title)
        #endif
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                if let line {
                    Menu("More", systemImage: "ellipsis") { KeptLineMenu(line: line) }
                }
            }
        }
    }
}

/// How far along the lines the pages are, for the colors to go along with a finger.
@Observable
private final class KeptLinePager {
    var position: CGFloat = 0
    @ObservationIgnored var isPlaced = false

    /// How much of the page at `index` there is to see.
    func share(of index: Int) -> CGFloat { max(0, 1 - abs(position - CGFloat(index))) }
}

/// The colors of the line that's shown, turning into the next one's on the way there.
private struct KeptLineColors: ViewModifier {
    let lines: [KeptLine]
    let pages: KeptLinePager
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let last = max(lines.count - 1, 0)
        let position = min(max(pages.position, 0), CGFloat(last)), index = Int(position)
        let from = ink(index), to = ink(min(index + 1, last)), share = position - CGFloat(index)
        content
            .environment(\.ink, contrast == .increased ? .white : from.color.mix(with: to.color, by: share, in: .perceptual))
            .environment(\.ground, from.ground.color.mix(with: to.ground.color, by: share, in: .perceptual))
    }

    private func ink(_ index: Int) -> CoverInk { (lines.indices.contains(index) ? lines[index].ink : nil) ?? .paper }
}

private struct KeptLineGround: View {
    let lines: [KeptLine]
    let pages: KeptLinePager

    var body: some View {
        let last = max(lines.count - 1, 0)
        let position = min(max(pages.position, 0), CGFloat(last)), index = Int(position)
        if lines.indices.contains(index) {
            WashView(wash: lines[index].ground, next: lines[min(index + 1, last)].ground, share: position - CGFloat(index))
        }
    }
}

extension EnvironmentValues {
    /// The page has yet to grow out of a line's card, and its words would be larger than it is.
    @Entry var waitsForPage = false
}

/// A dash for each line, in its color.
private struct KeptLineDots: View {
    let lines: [KeptLine]
    let pages: KeptLinePager
    private static let most = 12

    var body: some View {
        Group {
            if lines.count > Self.most {
                Text("\(min(max(Int(pages.position.rounded()), 0), lines.count - 1) + 1) of \(lines.count)")
                    .font(.footnote.weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(.paleInk)
            } else {
                HStack(spacing: 6) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                        let share = pages.share(of: index)
                        Capsule()
                            .fill((line.ink ?? .paper).color.opacity(0.4 + 0.6 * share))
                            .frame(width: 6 + 14 * share, height: 6)
                    }
                }
            }
        }
        .frame(height: 8)
        .accessibilityHidden(true)
    }
}

/// The words of a kept line, as large as there's room for.
struct KeptLineWords: View {
    let line: KeptLine
    var largest: CGFloat = 46
    @ScaledMetric(relativeTo: .largeTitle) private var scale: CGFloat = 1
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(CoverFlight.self) private var flight: CoverFlight?

    var body: some View {
        let ink = contrast == .increased ? .white : (line.ink ?? .paper).color
        let isRightToLeft = line.text.isRightToLeft
        GeometryReader { geo in
            let size = Self.size(for: line.text.typeset, in: geo.size, largest: largest * scale)
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                Text(isRightToLeft ? "”" : "“")
                    .fixedSize()
                    .frame(width: 0, alignment: .trailing)
                EvenLines {
                    // With a mark after it that has it go on from the right.
                    Text(verbatim: "\(line.text.typeset)\(isRightToLeft ? "“\u{200F}" : "”")")
                    Text(line.text.typeset.wordRows).hidden()
                }
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) {
                        flight?.quotes[line.id] = .init(id: line.id, text: line.text.typeset, color: ink, size: size, frame: $0)
                    }
                    .onDisappear { flight?.quotes[line.id] = nil }
            }
            .font(PlayerStyle.sung(size: size))
            .foregroundStyle(ink)
            // Gone up with the player.
            .animation(nil) { $0.opacity(flight?.isCarrying(line.id) == true ? 0 : 1) }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .leading)
        }
        // Or the quotation marks are at the wrong ends.
        .environment(\.layoutDirection, isRightToLeft ? .rightToLeft : layoutDirection)
        .accessibilityElement()
        .accessibilityLabel(line.text)
    }

    /// About the largest at which it all fits and no word has to be broken: a little smaller, if its rows
    /// are fuller then.
    static func size(for text: String, in room: CGSize, largest: CGFloat) -> CGFloat {
        guard room.width > 0, room.height > 0 else { return largest }
        let text = "\(text)”" as NSString
        func bounds(_ size: CGFloat, width: CGFloat) -> CGSize {
            text.boundingRect(
                with: CGSize(width: width, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: [.font: PlayerStyle.sungPlatformFont(size: size)], context: nil
            ).size
        }
        let whole = bounds(100, width: .greatestFiniteMagnitude)
        let widest = (text as String).isUnspaced ? 0 : (text as String).split(whereSeparator: \.isWhitespace)
            .map { (String($0) as NSString).size(withAttributes: [.font: PlayerStyle.sungPlatformFont(size: 100)]).width }.max() ?? 0
        var size = widest > 0 ? min(largest, room.width / widest * 98) : largest
        while size > 17, bounds(size, width: room.width).height > room.height { size *= 0.95 }
        let fullest = stride(from: size, to: size * 0.74, by: -1).map { size -> (size: CGFloat, share: CGFloat) in
            let rows = max((bounds(size, width: room.width).height / (whole.height * size / 100)).rounded(), 1)
            return (size, whole.width * size / 100 / (rows * room.width) + 0.6 * size / largest)
        }.max { $0.share < $1.share }
        return fullest?.size ?? size
    }
}

/// Whose line it is. Opens the album.
private struct KeptLineSong: View {
    let line: KeptLine
    @Environment(AppNavigation.self) private var navigation: AppNavigation?

    var body: some View {
        if let albumID = line.albumID, !albumID.isEmpty {
            Button { navigation?.open(.album(id: albumID)) } label: { label.contentShape(.rect) }
                .buttonStyle(.pressable)
                .accessibilityHint("Opens the album")
        } else {
            label
        }
    }

    private var label: some View {
        HStack(spacing: 12) {
            ArtworkView(url: line.artworkURL.flatMap(URL.init), cornerRadius: PlayerStyle.coverRadius) {
                LibraryArtwork(id: line.trackURI, symbol: "music.note")
            }
            .frame(width: 52, height: 52)
            KeptLineCredit(line: line)
            Spacer(minLength: 0)
        }
    }
}

private struct KeptLineCredit: View {
    let line: KeptLine
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        let ink = contrast == .increased ? .white : (line.ink ?? .paper).color
        VStack(alignment: .leading, spacing: 2) {
            Text(line.title)
                .font(.headline)
                .foregroundStyle(ink)
            Text(line.artist)
                .font(PlayerStyle.subtitle)
                .foregroundStyle(ink.opacity(contrast == .increased ? 1 : 0.84))
        }
        .lineLimit(type.isAccessibilitySize ? 2 : 1)
        .fixedSize(horizontal: false, vertical: type.isAccessibilitySize)
        // The words of the line need the room.
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }
}

/// Plays the song from the line, in the player, or shares a picture of it.
struct KeptLineActions: View {
    let line: KeptLine
    @Environment(\.ink) private var ink
    @Environment(\.ground) private var ground
    @Environment(AppNavigation.self) private var navigation: AppNavigation?
    @Environment(CoverFlight.self) private var flight: CoverFlight?

    var body: some View {
        HStack(spacing: 10) {
            Button { line.playInPlayer(navigation, flight: flight) } label: {
                HStack(spacing: 7) {
                    Image(systemName: "play.fill")
                    Text(line.time.map { "Play from \(TrackRow.formatDuration(ms: Int($0 * 1000)))" } ?? "Play")
                        .monospacedDigit()
                        .contentTransition(.numericText())
                }
                .mainAction(ink: ink, ground: ground, fills: true)
            }
            .buttonStyle(.pressable)
            let picture = KeptLinePicture(line: line)
            ShareLink(item: picture, preview: SharePreview("“\(line.text.typeset)”", image: picture)) {
                Image(systemName: "square.and.arrow.up")
                    // Its box is taller than what's in it looks.
                    .offset(y: -1.5)
                    .roundAction(ink: ink)
            }
            .buttonStyle(.pressable)
            .accessibilityLabel("Share")
        }
    }
}

/// A kept line for others to see: its card, with no more on it than whose words they are.
struct KeptLinePicture: Transferable {
    let line: KeptLine

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .png) { try await $0.png() }
            .suggestedFileName { "\($0.line.title).png" }
    }

    @MainActor
    private func png() async throws -> Data {
        var cover: PlatformImage?
        if let url = line.artworkURL.flatMap(URL.init) { cover = await ArtworkCache.shared.image(for: url) }
        let renderer = ImageRenderer(content: KeptLinePoster(line: line, cover: cover))
        renderer.scale = 3
        let data = NSMutableData()
        guard let image = renderer.cgImage,
              let png = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
        else { throw CocoaError(.fileWriteUnknown) }
        CGImageDestinationAddImage(png, image, nil)
        guard CGImageDestinationFinalize(png) else { throw CocoaError(.fileWriteUnknown) }
        return data as Data
    }
}

/// 1080 by 1350 once drawn.
private struct KeptLinePoster: View {
    let line: KeptLine
    let cover: PlatformImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            KeptLineWords(line: line, largest: 50)
            HStack(spacing: 12) {
                ArtworkView(image: cover, cornerRadius: PlayerStyle.coverRadius)
                    .frame(width: 48, height: 48)
                KeptLineCredit(line: line)
            }
        }
        .padding([.vertical, .trailing], 36)
        // For the quotation mark.
        .padding(.leading, 44)
        .frame(width: 360, height: 450)
        .background { WashView(wash: line.ground) }
    }
}

/// The left page of Kept Lines on an open iPhone Duo: a card like those beside it, opened up.
struct KeptLineSheet: View {
    let line: KeptLine
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.waitsForPage) private var waits

    var body: some View {
        let ink = line.ink ?? .paper
        VStack(alignment: .leading, spacing: 20) {
            Group {
                KeptLineWords(line: line, largest: 56)
                KeptLineSong(line: line)
            }
            .id(line.id)
            // One after the other: two lines at once can't be read.
            .transition(.asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.25).delay(0.12)), removal: .opacity.animation(.easeOut(duration: 0.12))))
            KeptLineActions(line: line)
        }
        .opacity(waits ? 0 : 1)
        .environment(\.ink, contrast == .increased ? .white : ink.color)
        .environment(\.ground, ink.ground.color)
        .padding(24)
        // For the quotation mark.
        .padding(.leading, 14)
        .frame(idealHeight: 100, maxHeight: .infinity)
        .background {
            ZStack { WashView(wash: line.ground).id(line.id).transition(.opacity) }
                .clipShape(.rect(cornerRadius: 24, style: .continuous))
        }
        .padding(.top, 24)
    }
}

/// Joins a line's card to its page, which it opens up into.
struct GrowsIntoLinePage: ViewModifier {
    let spot: KeptLineSpot
    let radius: CGFloat
    @Environment(\.coverZoom) private var namespace

    func body(content: Content) -> some View {
        #if os(iOS)
        if let namespace {
            content.matchedTransitionSource(id: spot, in: namespace) { $0.clipShape(.rect(cornerRadius: radius)) }
        } else {
            content
        }
        #else
        content
        #endif
    }
}

#if os(iOS)
/// On its way back a line's page is an empty card, which goes into the one it came out of: words that large
/// would run through the page under it.
private struct LeavesAsCard: UIViewControllerRepresentable {
    let wash: CoverWash

    func makeUIViewController(context: Context) -> LeavingPage { LeavingPage() }
    func updateUIViewController(_ controller: LeavingPage, context: Context) {
        controller.leaves = { [wash] page in
            let card = UIHostingController(rootView: WashView(wash: wash).ignoresSafeArea())
            card.view.frame = page.bounds
            page.hideContents(under: card.view)
        }
    }
}

/// In a page, to do something as it sets off on its way back.
struct OnLeavingPage: UIViewControllerRepresentable {
    let action: () -> Void

    func makeUIViewController(context: Context) -> LeavingPage { LeavingPage() }
    func updateUIViewController(_ controller: LeavingPage, context: Context) { controller.leaves = { _ in action() } }
}

final class LeavingPage: UIViewController {
    var leaves: (_ page: UIView) -> Void = { _ in }

    private var page: UIViewController? {
        sequence(first: self as UIViewController, next: \.parent).first { $0.parent is UINavigationController }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // Caught on its way out, it stays after all.
        page?.view.showContents()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        // Under a finger it stays whole, to be looked at and let go of.
        guard animated, let page, page.transitionCoordinator?.isInteractive != true, page.navigationController?.viewControllers.contains(page) != true
        else { return }
        leaves(page.view)
    }
}

extension UIView {
    /// Covers what's in it with `card`, for a page on its way out, which isn't drawn again. `kept` stays.
    func hideContents(under card: UIView, but kept: UIView? = nil) {
        let contents = layer.sublayers ?? []
        let veil = Veil(frame: bounds)
        veil.addSubview(card)
        if let kept { veil.addSubview(kept) }
        addSubview(veil)
        card.alpha = 0
        UIView.animate(withDuration: 0.07) { card.alpha = 1 }
        // Or it would show through the card as they both fade. The main thread is too busy with
        // the list then for a completion to come in time.
        let hiding = CAKeyframeAnimation(keyPath: "opacity")
        hiding.calculationMode = .discrete
        hiding.values = [1, 0]
        hiding.keyTimes = [0, 0.5, 1]
        hiding.duration = 0.16
        hiding.fillMode = .forwards
        hiding.isRemovedOnCompletion = false
        contents.forEach { $0.add(hiding, forKey: "hiding") }
    }

    /// Undoes that.
    func showContents() {
        for case let veil as Veil in subviews { veil.removeFromSuperview() }
        layer.sublayers?.forEach { $0.removeAnimation(forKey: "hiding") }
    }

    private final class Veil: UIView {}
}
#endif

private struct GrowsFromLine: ViewModifier {
    let spot: KeptLineSpot
    @Environment(\.coverZoom) private var namespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        #if os(iOS)
        if let namespace, !reduceMotion {
            content.navigationTransition(.zoom(sourceID: spot, in: namespace))
        } else {
            content
        }
        #else
        content
        #endif
    }
}
