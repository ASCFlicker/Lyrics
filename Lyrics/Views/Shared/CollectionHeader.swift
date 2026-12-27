import SwiftUI

/// The top of an album, playlist, artist or Liked Songs page: the cover, what it is, and Play and
/// Shuffle beside the small print. Leave `onPlay` or `onShuffle` `nil` to hide that button.
struct CollectionHeader: View {
    let artworkURL: URL?
    /// See `ArtworkView.standIn`.
    var standIn: PlatformImage? = nil
    let title: String
    /// The artists, or whose playlist it is.
    var subtitle: String? = nil
    /// Opens the artist's page.
    var onSubtitle: (() -> Void)? = nil
    /// The small print, on one line: "2025", "12 songs".
    var notes: [String] = []
    /// "43 min", the last of the notes. It takes all the songs to know.
    var length: String? = nil
    /// Optional longer description shown beneath the metadata (used by playlists).
    var description: String? = nil
    /// `music.microphone` for artists, whose picture is round.
    var placeholderSymbol = "music.note"
    /// Stable ID for the `LibraryArtwork` fallback gradient; defaults to `title`.
    var artworkID: String? = nil
    /// The cover, where Spotify has none.
    var ownCover: OwnCover? = nil
    var isRound = false
    /// What Play plays, so that it says Pause while that's on.
    var contextURI: String? = nil
    /// What Play says, where what it plays isn't what the page shows.
    var playTitle: String? = nil
    var onPlay: (() -> Void)? = nil
    var onShuffle: (() -> Void)? = nil
    /// An artist's Follow button: under Play and Shuffle, or under the name where the screen is
    /// short. Given whether the text beside it is leading.
    var accessory: ((_ isLeading: Bool) -> AnyView)? = nil

    static let artworkSide: CGFloat = 220
    /// On a page of its own, and the text under it: as tall as with every line, so that all covers
    /// are at one height, and Play and Shuffle too.
    static let pageCover: CGFloat = 372
    private static let pageText: CGFloat = 136
    /// The least width for the small print and the buttons beside it.
    private static let columnWidth: CGFloat = 340
    static let shortArtworkSide: CGFloat = 148
    /// The least width for the small cover beside the buttons. A small Mac window leaves less next to its sidebar.
    private static let shortWidth: CGFloat = 300

    /// From the artwork's leading edge to Shuffle's trailing one, side by side.
    static let horizontalWidth = artworkSide + PlayerStyle.inset + 268

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.compactBrowseHeight) private var compactHeight
    @Environment(\.collectionHeaderRoom) private var room
    @Environment(\.pageTop) private var pageTop
    @Environment(PageCoverReader.self) private var page: PageCoverReader?
    @Environment(\.carriesCover) private var isCarried
    @State private var width: CGFloat?
    #if os(iOS)
    @State private var mark = PageCoverMark.Holder()
    #endif
    @ScaledMetric(relativeTo: .largeTitle) private var pageTitle: CGFloat = 46

    /// Wide layouts pair artwork and metadata side by side unless accessibility text needs full width.
    private var isHorizontal: Bool {
        Self.isHorizontal(isAccessibilitySize: dynamicTypeSize.isAccessibilitySize, width: width)
    }

    /// `width` is the header's own: a large layout can still leave it a narrow column, in a small
    /// Mac window or beside iPad's sidebar.
    static func isHorizontal(isAccessibilitySize: Bool, width: CGFloat?) -> Bool {
        !isAccessibilitySize && (width ?? 0) >= 510
    }

    /// A small cover beside the title and the buttons: on a phone it's the songs that need the room.
    private var isShort: Bool {
        !isWholePage && !isHorizontal && !dynamicTypeSize.isAccessibilitySize && (width ?? .infinity) >= Self.shortWidth
    }

    /// The cover over the title, and then the small print with the buttons beside it.
    private var isSleeve: Bool {
        isWholePage && !isHorizontal && !isRound && !dynamicTypeSize.isAccessibilitySize
    }

    private var isLeading: Bool { isHorizontal || isShort || isSleeve }

    private var isWholePage: Bool {
        if case .wholePage = room { true } else { false }
    }

    private var artworkLength: CGFloat {
        let preferred: CGFloat = if compactHeight {
            112
        } else if dynamicTypeSize.isAccessibilitySize {
            144
        } else if isShort {
            Self.shortArtworkSide
        } else if case .wholePage(let cover) = room {
            cover
        } else {
            Self.artworkSide
        }
        return min(preferred, width ?? preferred)
    }

    private var textAlignment: TextAlignment {
        isLeading ? .leading : .center
    }

    private func actions(fills: Bool = false) -> some View {
        CollectionActions(
            contextURI: contextURI, playTitle: playTitle, onPlay: onPlay, onShuffle: onShuffle,
            fills: fills, fadesFrom: pageTop
        )
    }

    var body: some View {
        Group {
            if isHorizontal {
                HStack(alignment: .center, spacing: PlayerStyle.inset) {
                    artwork
                    VStack(alignment: .leading, spacing: PlayerStyle.artworkGap) {
                        metadata
                        actions()
                        accessory?(true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else if isShort {
                HStack(spacing: PlayerStyle.artworkGap + 2) {
                    artwork
                    VStack(alignment: .leading, spacing: 10) {
                        metadata
                        accessory?(true)
                        actions(fills: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else if isSleeve {
                VStack(alignment: .leading, spacing: 16) {
                    artwork
                    VStack(alignment: .leading, spacing: 6) {
                        titleText
                        HStack(spacing: PlayerStyle.artworkGap) {
                            VStack(alignment: .leading, spacing: 1) { byline }
                            Spacer(minLength: 0)
                            actions()
                        }
                        descriptionText
                            .padding(.top, 4)
                            .fadesOffTop(from: pageTop)
                    }
                    .frame(minHeight: Self.pageText + Self.pageCover - artworkLength, alignment: .top)
                    .frame(maxWidth: max(artworkLength, Self.columnWidth), alignment: .leading)
                }
            } else {
                VStack(spacing: isWholePage ? 18 : PlayerStyle.artworkGap) {
                    artwork
                    metadata
                        .frame(minHeight: isWholePage ? 104 + Self.pageCover - artworkLength : 0, alignment: .top)
                    actions(fills: true)
                        .frame(maxWidth: dynamicTypeSize.isAccessibilitySize ? 360 : 268)
                    accessory?(false)
                }
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity, alignment: isHorizontal || isSleeve ? .leading : .center)
        .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { width = $0 }
        .coordinateSpace(.named(Self.space))
        .padding(.top, 4)
        .padding(.bottom, accessory == nil ? 8 : 0)
    }

    private static let space = "header"

    private var artwork: some View {
        let side = artworkLength
        let cover = PageCover(
            artworkURL: artworkURL, standIn: standIn, title: title, placeholderSymbol: placeholderSymbol,
            artworkID: artworkID, ownCover: ownCover, isRound: isRound
        )
        return cover
            .opacity(isCarried ? 0 : 1)
            .frame(width: side, height: side)
            #if os(iOS)
            .background { if page != nil { PageCoverMark(holder: mark) } }
            // Only the header that's shown gets to know where it is.
            .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { _ in page?.set(cover, at: mark) }
            #endif
            .shrinksOffTop(from: isCarried ? nil : pageTop, anchor: isShort ? .bottomLeading : .bottom)
            .onChange(of: title, initial: true) { page?.name = title }
    }

    private var smallPrint: String { smallPrint(withLength: true) }
    private var shortPrint: String { smallPrint(withLength: false) }

    private func smallPrint(withLength: Bool) -> String {
        (notes + [withLength ? length : nil]).compactMap(\.self).filter { !$0.isEmpty }
            // Broken between the notes, not within "1 hr 23 min".
            .map { $0.replacing(" ", with: "\u{00A0}") }.joined(separator: " · ")
    }

    private var titleFont: Font {
        if isWholePage { return .system(size: pageTitle, weight: .bold) }
        return isHorizontal || isSleeve ? .largeTitle.bold() : isShort ? .title.bold() : .title2.bold()
    }

    private var metadata: some View {
        VStack(alignment: isLeading ? .leading : .center, spacing: 2) {
            titleText
            byline
            descriptionText
                .padding(.top, 2)
                .fadesOffTop(from: pageTop)
        }
    }

    private var titleText: some View {
        Text(title)
            .font(titleFont)
            .foregroundStyle(.ink)
            .multilineTextAlignment(textAlignment)
            .lineLimit(isSleeve ? 2 : nil)
            .minimumScaleFactor(isSleeve ? 0.55 : 1)
            .fixedSize(horizontal: false, vertical: !isSleeve)
            .accessibilityAddTraits(.isHeader)
            .onGeometryChange(for: CGFloat.self, of: { $0.frame(in: .named(Self.space)).minY }) { page?.titleTop = $0 }
            .fadesOffTop(from: pageTop)
    }

    /// Whose it is, and the small print.
    @ViewBuilder
    private var byline: some View {
        if let subtitle, !subtitle.isEmpty {
            let name = Text(subtitle)
                .font(isWholePage || isHorizontal || isSleeve ? .title3 : .body)
                .multilineTextAlignment(textAlignment)
                .lineLimit(isSleeve ? 1 : nil)
                .minimumScaleFactor(isSleeve ? 0.8 : 1)
                .fixedSize(horizontal: false, vertical: true)
            Group {
                if let onSubtitle {
                    Button(action: onSubtitle) {
                        name
                            .fontWeight(.medium)
                            .foregroundStyle(.ink)
                            .padding(.vertical, 6)
                            .contentShape(.rect)
                            .padding(.vertical, -6)
                    }
                    .buttonStyle(.pressable)
                } else {
                    name.foregroundStyle(.paleInk)
                }
            }
            .fadesOffTop(from: pageTop)
        }
        if !smallPrint.isEmpty {
            Group {
                if isShort || isSleeve, length != nil {
                    // On one line if it can be, without how long it takes if need be.
                    ViewThatFits(in: .horizontal) {
                        Text(smallPrint).lineLimit(1)
                        Text(shortPrint).lineLimit(1)
                        Text(smallPrint)
                    }
                } else {
                    Text(smallPrint)
                }
            }
            .font(PlayerStyle.subtitle)
            .foregroundStyle(.paleInk)
            .multilineTextAlignment(textAlignment)
            .fixedSize(horizontal: false, vertical: true)
            .contentTransition(.opacity)
            .animation(.easeOut(duration: 0.25), value: length)
            .fadesOffTop(from: pageTop)
        }
    }

    @ViewBuilder
    private var descriptionText: some View {
        if let description, !description.isEmpty {
            Text(description)
                .font(PlayerStyle.subtitle)
                .foregroundStyle(.paleInk)
                .multilineTextAlignment(textAlignment)
                .lineLimit(isShort ? 2 : nil)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 520, alignment: isLeading ? .leading : .center)
        }
    }
}

/// Under an album's songs: the day it came out.
struct CollectionFooter: View {
    let date: String

    var body: some View {
        Text(date)
        .font(.footnote)
        .foregroundStyle(.paleInk)
    }
}

/// The cover at the top of a page.
struct PageCover: View {
    let artworkURL: URL?
    let standIn: PlatformImage?
    let title: String
    let placeholderSymbol: String
    let artworkID: String?
    let ownCover: OwnCover?
    let isRound: Bool

    var body: some View {
        GeometryReader { geo in
            let side = geo.size.width
            let radius = isRound ? side / 2 : PlayerStyle.largeCoverRadius
            if let ownCover {
                ownCover.view(cornerRadius: radius, symbolSize: side * 0.4)
                    .compositingGroup()
                    .shadow(color: .black.opacity(0.35), radius: 16, y: 8)
                    .accessibilityHidden(true)
            } else {
                ArtworkView(
                    url: artworkURL,
                    standIn: standIn,
                    cornerRadius: radius,
                    hasShadow: true
                ) {
                    LibraryArtwork(id: artworkID ?? title, symbol: placeholderSymbol, symbolSize: side * 0.36)
                }
            }
        }
    }
}

/// A page's Play, with Shuffle beside it as a round button: there's one thing to do first. While the
/// page is what's playing, Play is Pause.
struct CollectionActions: View {
    let contextURI: String?
    var playTitle: String? = nil
    let onPlay: (() -> Void)?
    let onShuffle: (() -> Void)?
    /// Play takes all the width there is.
    var fills = false
    /// See `fadesOffTop(from:)`.
    var fadesFrom: CGFloat? = nil

    @Environment(\.ink) private var ink
    @Environment(\.ground) private var ground
    @Environment(SongSelection.self) private var selection: SongSelection?

    var body: some View {
        let isCurrent = contextURI != nil && selection?.contextURI == contextURI && selection?.current != nil
        let isPlaying = isCurrent && selection?.isPlaying == true
        HStack(spacing: 10) {
            if let onPlay {
                // Paused in the middle of the page, it goes on from there.
                Button { if isCurrent { PlaybackCoordinator.shared.togglePlayPause() } else { onPlay() } } label: {
                    // As wide with either word, so that nothing beside it moves.
                    ZStack {
                        Self.label("Pause", "pause.fill").hidden()
                        Self.label(isPlaying ? "Pause" : playTitle ?? "Play", isPlaying ? "pause.fill" : "play.fill")
                    }
                    .mainAction(ink: ink, ground: ground, fills: fills)
                }
                .buttonStyle(.pressable)
                .animation(.snappy(duration: 0.25), value: isPlaying)
            }
            if let onShuffle {
                Button(action: onShuffle) {
                    Image(systemName: "shuffle").roundAction(ink: ink)
                }
                .buttonStyle(.pressable)
                .accessibilityLabel("Shuffle")
                .help("Shuffle")
            }
        }
        .fadesOffTop(from: fadesFrom)
    }

    private static func label(_ title: String, _ symbol: String) -> some View {
        HStack(spacing: 7) {
            Image(systemName: symbol)
                .contentTransition(.symbolEffect(.replace))
            Text(title)
                .contentTransition(.opacity)
        }
    }
}

extension View {
    /// The one thing to do first on a page: its label, on the page's ink.
    func mainAction(ink: Color, ground: Color, fills: Bool) -> some View {
        modifier(MainAction(ink: ink, ground: ground, fills: fills))
    }

    /// The label of what's beside that.
    func roundAction(ink: Color) -> some View {
        font(.body.weight(.bold))
            .foregroundStyle(ink)
            // It stays in its circle.
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .frame(width: 46, height: 46)
            .background(ink.opacity(0.13), in: .circle)
            .contentShape(.circle)
    }
}

private struct MainAction: ViewModifier {
    let ink: Color
    let ground: Color
    let fills: Bool
    @Environment(\.dynamicTypeSize) private var type

    func body(content: Content) -> some View {
        content
            .font(.body.weight(.bold))
            .foregroundStyle(ground)
            .lineLimit(type.isAccessibilitySize ? 2 : 1)
            .minimumScaleFactor(0.8)
            .fixedSize(horizontal: !fills, vertical: type.isAccessibilitySize)
            // Larger, "Play from 1:01" doesn't fit beside Share.
            .dynamicTypeSize(...DynamicTypeSize.accessibility3)
            .padding(.horizontal, type.isAccessibilitySize ? 20 : fills ? 10 : 18)
            .padding(.vertical, type.isAccessibilitySize ? 8 : 0)
            .frame(maxWidth: fills ? .infinity : nil)
            .frame(minHeight: 46, maxHeight: type.isAccessibilitySize ? nil : 46)
            .background(ink, in: .capsule)
            .contentShape(.capsule)
    }
}

/// The covers of the lists that Spotify has no picture of.
enum OwnCover {
    case likedSongs, keptLines

    private var colors: [Color] {
        switch self {
        case .likedSongs: [.indigo, .purple, .pink]
        // A sheet of paper.
        case .keptLines: [Color(red: 0.98, green: 0.96, blue: 0.92), Color(red: 0.86, green: 0.82, blue: 0.76)]
        }
    }

    func view(cornerRadius: CGFloat, symbolSize: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: cornerRadius)
            .fill(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay {
                if self == .keptLines {
                    KeptLinesCover()
                } else {
                    Image(systemName: "heart.fill")
                        .font(.system(size: symbolSize, weight: .semibold))
                        .foregroundStyle(.white)
                }
            }
    }

    /// Stands for the picture's address (`CollectionPage.artworkURL`); nothing is loaded from it.
    var url: URL? { URL(string: self == .likedSongs ? "lyrics:liked-songs" : "lyrics:kept-lines") }

    /// What its page takes its colors from: the cover's own are too loud for a whole page.
    @MainActor var image: PlatformImage? { self == .likedSongs ? Self.likedSongsImage : Self.keptLinesImage }

    @MainActor private static let likedSongsImage = render([
        Color(red: 0.30, green: 0.28, blue: 0.55), Color(red: 0.36, green: 0.22, blue: 0.46), Color(red: 0.42, green: 0.22, blue: 0.34)
    ])
    @MainActor private static let keptLinesImage = render([Color(red: 0.36, green: 0.34, blue: 0.33), Color(red: 0.20, green: 0.19, blue: 0.20)])

    @MainActor private static func render(_ colors: [Color]) -> PlatformImage? {
        let muted = LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
        let renderer = ImageRenderer(content: muted.frame(width: 64, height: 64))
        #if os(macOS)
        return renderer.nsImage
        #else
        return renderer.uiImage
        #endif
    }
}

/// The kept lines from afar: the newest ones, each as long as it is and in the color of its song.
private struct KeptLinesCover: View {
    var body: some View {
        GeometryReader { geo in
            let side = geo.size.width
            VStack(alignment: .leading, spacing: side * 0.055) {
                Image(systemName: "quote.opening")
                    .font(.system(size: side * 0.25, weight: .semibold))
                    .foregroundStyle(Color(red: 0.16, green: 0.14, blue: 0.14))
                    .padding(.bottom, side * 0.03)
                let lines = KeptLines.shared.lines.prefix(4)
                ForEach(0..<4, id: \.self) { index in
                    let line = lines.indices.contains(index) ? lines[index] : nil
                    let length = line.map { min(max(CGFloat($0.parts[0].count) / 40, 0.4), 1) } ?? [0.7, 1, 0.8, 0.5][index]
                    Capsule()
                        .fill((line?.ink ?? .paper).pigment.color.opacity(line == nil ? 0.12 : 1))
                        .frame(width: side * length * 0.72, height: side * 0.05)
                }
            }
            .padding(side * 0.14)
            .frame(width: side, height: side, alignment: .leading)
        }
    }
}

/// How much of the screen a page's header may take.
enum CollectionHeaderRoom: Equatable {
    /// A screen too short for a big cover over a list: iPhone Duo closed.
    case short
    case regular
    /// The left page of an open iPhone Duo, with a cover this large.
    case wholePage(cover: CGFloat)

    /// Shorter than any iPhone but iPhone Duo, closed, and the smallest ones.
    static func onScreen(height: CGFloat) -> CollectionHeaderRoom {
        height > 0 && height < 720 ? .short : .regular
    }
}

extension EnvironmentValues {
    @Entry var collectionHeaderRoom = CollectionHeaderRoom.regular
    /// Where a page starts under its bar (global), for its header's parts to fade out there one by one
    /// (`fadesOffTop(from:)`); nil where the header doesn't scroll.
    @Entry var pageTop: CGFloat?
}
