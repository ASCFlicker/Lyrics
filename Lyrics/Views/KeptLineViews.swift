import SwiftUI

/// Touch and hold a lyric to keep it, or to copy it.
struct KeepsLine: ViewModifier {
    let line: LyricLine
    /// `nil` where lines can't be kept.
    let track: Track?
    let hold: LyricHold
    /// See `LineRoom`.
    var isThere = true
    @Environment(NowPlayingArtwork.self) private var artwork: NowPlayingArtwork?

    func body(content: Content) -> some View {
        if let track, line != .instrumental {
            let isKept = KeptLines.shared.isKept(line.text, of: track)
            let action = isKept ? "Remove from Kept Lines" : "Add to Kept Lines"
            // With the ones it goes together with.
            let count = isKept ? KeptLines.shared.passages(with: line.text, of: track).reduce(0) { $0 + $1.parts.count } : 0
            // With its quotation mark, or the menu's own picture of the line would have a piece missing until
            // it has closed.
            // And with half the space to the lines around it, where a finger is as likely to be.
            content.padding(Self.menuInsets(1)).contentShape(LineRoom(isThere: isThere)).contextMenu {
                Button(action, systemImage: isKept ? "minus.circle" : "quote.opening") {
                    toggle(line, of: track, isKept: isKept)
                }
                if count > 1 {
                    Button("Remove All \(count) Lines", systemImage: "text.badge.minus") { Self.removeAll(with: line, of: track) }
                }
                Button("Copy", systemImage: "document.on.document") { Pasteboard.copy(line.text) }
            } preview: {
                LineCard(text: line.text.typeset, track: track, artwork: artwork)
                    .onAppear { hold.menu(isUp: true) }
                    .onDisappear { hold.menu(isUp: false) }
            }
            .padding(Self.menuInsets(-1))
            .accessibilityAction(named: action) { toggle(line, of: track, isKept: isKept) }
        } else {
            content
        }
    }

    private static func menuInsets(_ sign: CGFloat) -> EdgeInsets {
        EdgeInsets(top: sign * 8, leading: sign * 24, bottom: sign * 8, trailing: 0)
    }

    private func toggle(_ line: LyricLine, of track: Track, isKept: Bool) {
        if isKept {
            Self.remove(line, of: track, in: hold.song)
        } else {
            let index = hold.song.firstIndex(of: line)
            Self.keep(index.map { $0...$0 } ?? 0...0, in: index == nil ? [line] : hold.song, of: track, look: artwork)
        }
    }

    /// With the ones next to them that are kept already.
    static func keep(_ lines: ClosedRange<Int>, in song: [LyricLine], of track: Track, look: NowPlayingArtwork?) {
        let kept = KeptLines.shared.lines(of: track)
        let lines = song[KeptLine.joining(lines, in: song, with: kept)].filter { $0 != .instrumental }
        guard !lines.isEmpty else { return }
        let look = look?.isOf(track) == true ? look : nil
        let line = KeptLine(lines, of: track, ink: look?.ink, wash: look?.wash, like: kept)
        save("Kept in your Library", of: line) { try KeptLines.shared.keep(line) }
    }

    static func remove(_ line: LyricLine, of track: Track, in song: [LyricLine]) {
        save("Removed from Kept Lines") { try KeptLines.shared.removeLine(line.text, of: track, in: song) }
    }

    private static func removeAll(with line: LyricLine, of track: Track) {
        save("Removed from Kept Lines") { try KeptLines.shared.removeAll(with: line.text, of: track) }
    }

    /// `line` is what was kept, to go to from the message.
    fileprivate static func save(_ confirmation: String, of line: KeptLine? = nil, change: () throws -> Void) {
        do {
            // Or Undo would leave out what's only read now.
            try KeptLines.shared.readIfNeeded()
            let before = KeptLines.shared.lines
            try withAnimation(.snappy(duration: 0.3), change)
            PlayService.shared.announce(confirmation: confirmation, about: line) {
                do {
                    try withAnimation(.snappy(duration: 0.3)) { try KeptLines.shared.bringBack(before) }
                } catch {
                    PlayService.shared.announce(error: "Couldn't undo that. \(error.localizedDescription)")
                }
            }
        } catch {
            PlayService.shared.announce(error: "Couldn't save the line. \(error.localizedDescription)")
        }
    }
}

/// What was just kept, looking as it does in the Library from now on. A tap goes to it there.
struct KeptNote: View {
    let line: KeptLine
    var onUndo: (() -> Void)?
    @Environment(AppNavigation.self) private var navigation: AppNavigation?
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.dynamicTypeSize) private var type

    private static let shape = RoundedRectangle(cornerRadius: MiniPlayer.cornerRadius, style: .continuous)

    var body: some View {
        let ink = contrast == .increased ? .white : (line.ink ?? .paper).color
        let isStacked = type.isAccessibilitySize
        let layout = isStacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 8))
        layout {
            Button {
                PlayService.shared.clearMessages()
                navigation?.open(.keptLine(KeptLineSpot(id: line.id, place: .player)))
            } label: {
                HStack(spacing: 12) {
                    if !isStacked {
                        ArtworkView(url: line.artworkURL.flatMap(URL.init), cornerRadius: PlayerStyle.coverRadius, hasShadow: false) {
                            LibraryArtwork(id: line.trackURI, symbol: "music.note")
                        }
                        .frame(width: 48, height: 48)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        // Smaller before it's in two rows.
                        ViewThatFits(in: .horizontal) {
                            words(line, .callout).lineLimit(1)
                            words(line, .subheadline).lineLimit(isStacked ? 1 : 2).frame(idealWidth: 0, maxWidth: .infinity, alignment: .leading)
                        }
                        HStack(spacing: 4) {
                            Text(line.parts.count > 1 ? "\(line.parts.count) lines kept · View" : "Kept · View line")
                            Image(systemName: "chevron.right").imageScale(.small).fontWeight(.bold)
                        }
                        .font(.footnote.weight(.medium))
                        .lineLimit(isStacked ? 2 : 1)
                        .minimumScaleFactor(0.75)
                        .opacity(0.86)
                    }
                    .foregroundStyle(ink)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(.rect)
            }
            .accessibilityHint("Opens it in your Library")
            if let onUndo {
                Button(action: onUndo) {
                    Text("Undo")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(ink)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 30)
                        .background(ink.opacity(0.18), in: .capsule)
                        .frame(minHeight: 44)
                        .contentShape(.rect)
                }
                .fixedSize()
            }
        }
        .buttonStyle(.pressable)
        .padding(.leading, isStacked ? 14 : 6)
        .padding(.trailing, 10)
        .padding(.vertical, 6)
        // Darker than the player, which is the same color.
        .background((line.ink ?? .paper).ground.color, in: Self.shape)
        .overlay { Self.shape.strokeBorder(ink.opacity(0.28), lineWidth: 0.75) }
        .shadow(color: .black.opacity(0.35), radius: 16, y: 6)
        .frame(maxWidth: 420)
    }

    private func words(_ line: KeptLine, _ style: Font.TextStyle) -> some View {
        Text(line.parts.count > 1 ? "\(line.parts[0].typeset) …" : line.text.typeset).font(PlayerStyle.sung(style))
    }
}

/// The line lifted out of its song, on the colors of its cover.
private struct LineCard: View {
    let text: String
    let track: Track
    let artwork: NowPlayingArtwork?

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text(text)
                .font(PlayerStyle.sung(.title))
                .foregroundStyle((artwork?.ink ?? .paper).color)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                ArtworkView(image: artwork?.image, cornerRadius: 6)
                    .frame(width: 32, height: 32)
                VStack(alignment: .leading, spacing: 0) {
                    Text(track.name).fontWeight(.semibold)
                    Text(track.artistNames).foregroundStyle(.white.opacity(0.75))
                }
                .font(.footnote)
                .lineLimit(1)
            }
        }
        .foregroundStyle(.white)
        .padding(24)
        .frame(width: 330, alignment: .leading)
        .background { WashView(wash: artwork?.wash ?? CoverWash((artwork?.ink ?? .paper).card)) }
    }
}

/// In the Library. Until a line has been kept, it says how.
struct LibraryKeptLinesRow: View {
    let count: Int

    var body: some View {
        LibraryRowLabel(title: "Kept Lines", subtitle: count == 0 ? KeepHint.shortText : KeptLinesView.subtitle(count: count), opens: .keptLines) {
            OwnCover.keptLines.view(cornerRadius: PlayerStyle.thumbnailRadius, symbolSize: 26)
        }
    }
}

/// The lines kept, each on a card in the colors of its song. A tap opens one on a page of its own; on an
/// open iPhone Duo that's the left one, beside them.
struct KeptLinesView: View {
    private let kept = KeptLines.shared
    /// The one on the left page. At first the newest.
    @State private var newest: KeptLine.ID?
    /// Its page's, on which it stays the same as iPhone Duo is opened and closed.
    private let page: Binding<KeptLine.ID?>?
    @Environment(\.miniPlayerHeight) private var miniPlayerHeight
    @Environment(\.verticalCreaseX) private var creaseX
    @Environment(CoverZoom.self) private var zoom: CoverZoom?

    /// Opened from its own place in the Library, not from one of its lines.
    private let isWhole: Bool

    init(selected: Binding<KeptLine.ID?>? = nil) {
        page = selected
        isWhole = selected == nil
    }

    private var selected: KeptLine.ID? {
        get { page?.wrappedValue ?? newest }
        nonmutating set {
            if let page { page.wrappedValue = newValue } else { newest = newValue }
        }
    }

    var body: some View {
        let lines = kept.lines
        let shown = lines.first { $0.id == selected } ?? lines.first
        // One of the listener's own files would have Spotify refuse them all.
        let songs = Self.songs(of: lines).filter { !$0.hasPrefix("spotify:local:") }
        let play = songs.isEmpty ? nil : { _ = Task { await PlayService.shared.play(trackURIs: songs) } }
        let shuffle = songs.isEmpty ? nil : { _ = Task { await PlayService.shared.shuffle(trackURIs: songs) } }
        CollectionPage(artworkURL: OwnCover.keptLines.url, standIn: OwnCover.keptLines.image) {
            KeptLinesHeader(line: shown, header: CollectionHeader(
                artworkURL: nil,
                title: "Kept Lines",
                subtitle: Self.summary(of: lines),
                ownCover: .keptLines,
                playTitle: "Play Songs",
                onPlay: play,
                onShuffle: shuffle
            ))
        } content: { header in
            ScrollViewReader { proxy in
                List {
                    if let header {
                        header.browseRow()
                    } else if !lines.isEmpty {
                        KeptLinesHeading(lines: lines, play: play, shuffle: shuffle)
                            .browseRow()
                    }
                    if lines.isEmpty {
                        EmptyStateView(title: "No Kept Lines", systemImage: "quote.opening", message: Self.howTo)
                            .browseRow()
                    }
                    ForEach(lines) { line in
                        KeptCard(line: line, place: .list, isShown: header == nil && line == shown, select: header != nil ? nil : {
                            withAnimation(.easeOut(duration: 0.35)) { selected = line.id }
                        })
                        .browseRow(vertical: 5)
                        .swipeActions {
                            Button("Remove", systemImage: "trash", role: .destructive, action: line.remove)
                                // Not the page's white.
                                .tint(.red)
                        }
                    }
                }
                .contentMargins(.bottom, PlayerStyle.inset + miniPlayerHeight, for: .scrollContent)
                .fadesAboveMiniPlayer()
                .clearList()
                // Going from line to line on their pages, the way back is to the last one.
                .onChange(of: zoom?.line) { _, spot in
                    if let spot, spot.place == .list { proxy.scrollTo(spot.id) }
                }
            }
        }
        .navigationTitle("Kept Lines")
        #if os(iOS)
        // On an open iPhone Duo it has no cover for the one in the Library to grow into.
        .onAppear { if isWhole, creaseX != nil { zoom?.vacate(.keptLines, for: .seconds(0.6)) } }
        .background { OnLeavingPage { if isWhole, creaseX != nil { zoom?.vacate(.keptLines, for: .seconds(0.14)) } } }
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    #if os(iOS)
    private static let howTo = "While a song plays, slide one of its lyrics to the right to keep it, and on down to keep the next ones with it."
    #else
    private static let howTo = "While a song plays, Control-click one of its lyrics to keep it. Those next to each other go together."
    #endif

    static func subtitle(count: Int) -> String {
        count == 1 ? "1 line" : "\(count.formatted()) lines"
    }

    /// "7 lines · 5 songs", which are what Play plays.
    static func summary(of lines: [KeptLine]) -> String {
        let songs = songs(of: lines).count
        let lines = subtitle(count: lines.reduce(0) { $0 + $1.parts.count })
        return songs == 0 ? lines : "\(lines) · \(songs == 1 ? "1 song" : "\(songs.formatted()) songs")"
    }

    /// Each song once, in the order of its newest line.
    static func songs(of lines: [KeptLine]) -> [String] {
        var seen: Set<String> = []
        return lines.map(\.trackURI).filter { seen.insert($0).inserted }
    }
}

/// The line that's shown has the left page of an open iPhone Duo.
private struct KeptLinesHeader: View {
    let line: KeptLine?
    let header: CollectionHeader
    @Environment(\.collectionHeaderRoom) private var room

    var body: some View {
        if case .wholePage = room, let line {
            KeptLineSheet(line: line)
        } else {
            header
        }
    }
}

/// What the header says elsewhere, over the list beside that.
private struct KeptLinesHeading: View {
    let lines: [KeptLine]
    let play: (() -> Void)?
    let shuffle: (() -> Void)?
    @Environment(\.ink) private var ink

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Kept Lines")
                    .font(.title2.bold())
                    .foregroundStyle(.ink)
                    .accessibilityAddTraits(.isHeader)
                Text(KeptLinesView.summary(of: lines))
                    .font(.footnote)
                    .foregroundStyle(.paleInk)
            }
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            Spacer(minLength: 0)
            if let play {
                Button(action: play) {
                    HStack(spacing: 7) {
                        Image(systemName: "play.fill")
                        Text("Play Songs")
                    }
                    .mainAction(ink: ink.opacity(0.13), ground: ink, fills: false)
                }
            }
            if let shuffle {
                Button(action: shuffle) { Image(systemName: "shuffle").roundAction(ink: ink) }
                    .accessibilityLabel("Shuffle")
                    .help("Shuffle")
            }
        }
        .buttonStyle(.pressable)
    }
}

/// A kept line on a card, the same wherever there are lines to choose from: the cover, the words, and
/// whose they are, on the song's color, as the bar at the foot of the screen has the one that's playing. A
/// tap opens it, and its time plays the song from there.
struct KeptCard: View {
    enum Size {
        /// One under another.
        case list
        /// The one at the top of the Library: as tall as it's given, if that's more.
        case today
        /// Side by side.
        case shelf(width: CGFloat)
    }

    let line: KeptLine
    let place: KeptLineSpot.Place
    var size = Size.list
    /// The words searched for, which stand out.
    var found: [Range<String.Index>]?
    /// It's the one on the page beside the list.
    var isShown = false
    /// Shows it there.
    var select: (() -> Void)?
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.verticalCreaseX) private var creaseX
    @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1

    /// Around the cover, whose corners are as round as fits in the card's.
    private static let inset: CGFloat = 8
    private static let radius: CGFloat = 16
    private static let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)

    var body: some View {
        let own = line.ink ?? .paper
        let ink = contrast == .increased ? .white : own.color
        let layout = type.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10)) : AnyLayout(HStackLayout(spacing: gap))
        layout {
            cover
            VStack(alignment: .leading, spacing: 0) {
                // Smaller, if that's what it takes.
                ViewThatFits(in: .vertical) {
                    ForEach(fonts, id: \.self) { style in
                        EvenLines {
                            words(style)
                            Text(String(line.text[start...]).typeset.wordRows).font(PlayerStyle.sung(style)).hidden()
                        }
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    words(fonts.last ?? .callout).minimumScaleFactor(0.7)
                }
                .frame(maxHeight: .infinity, alignment: .leading)
                credit
            }
            .padding(.vertical, isTall ? 6 : 1)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(Self.inset)
        .padding(.trailing, 4)
        .modifier(CardFrame(size: size, height: type.isAccessibilitySize ? nil : side + Self.inset * 2, scale: scale))
        .background { WashView(wash: line.ground).clipShape(Self.shape) }
        .overlay {
            if isShown { Self.shape.strokeBorder(ink, lineWidth: 2).transition(.opacity) }
        }
        .environment(\.ink, ink)
        .environment(\.ground, own.ground.color)
        .opensLine(line, from: place, select: select, radius: Self.radius)
        #if os(iOS)
        .contentShape(.contextMenuPreview, Self.shape)
        #endif
        .accessibilityAddTraits(isShown ? .isSelected : [])
    }

    /// The card at the top of the Library on an open iPhone Duo, with a page's width and more height.
    private var isTall: Bool { if case .today = size, creaseX != nil { true } else { false } }
    private var isOnShelf: Bool { if case .shelf = size { true } else { false } }
    /// Beside the page it opens on, there's half as much room.
    private var isNarrow: Bool { isOnShelf || select != nil }

    private var side: CGFloat { (isNarrow && !isOnShelf ? 76 : 84) * min(scale, 1.3) }
    private var gap: CGFloat { isTall ? 18 : isNarrow ? 12 : 14 }

    /// The largest first.
    private var fonts: [Font.TextStyle] {
        // Two on a page are narrow enough that the largest wouldn't do for all of them.
        isTall ? [.title, .title2, .title3] : isOnShelf && creaseX != nil ? [.subheadline] : isNarrow ? [.body, .callout, .subheadline] : [.title3, .body, .callout, .subheadline]
    }

    @ViewBuilder
    private var cover: some View {
        let art = ArtworkView(url: line.artworkURL.flatMap(URL.init), cornerRadius: PlayerStyle.largeCoverRadius, hasShadow: false) {
            LibraryArtwork(id: line.trackURI, symbol: "music.note")
        }
        if type.isAccessibilitySize {
            art.frame(width: 64, height: 64)
        } else {
            // As tall as the card, whatever that is.
            art.frame(minWidth: side, idealWidth: side, minHeight: side, idealHeight: side).aspectRatio(1, contentMode: .fit)
        }
    }

    /// Whose words they are, and where in the song.
    private var credit: some View {
        let layout = type.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : AnyLayout(HStackLayout(spacing: 8))
        return layout {
            // At the top of the Library there's no heading to say what it is.
            if case .today = size {
                ViewThatFits(in: .horizontal) {
                    small("Kept from \(line.title)")
                    small(line.title)
                }
            } else {
                // Rather no artist than half of one.
                ViewThatFits(in: .horizontal) {
                    small("\(line.title) · \(line.artist)")
                    small(line.title)
                }
            }
            // Two on a page of an open iPhone Duo have no room for it beside the song's name.
            if !isOnShelf || creaseX == nil {
                if !type.isAccessibilitySize { Spacer(minLength: 0) }
                Button(action: line.play) {
                    LineStart(line: line)
                        .frame(minHeight: 44)
                        .contentShape(.rect)
                }
                .buttonStyle(.pressable)
                // Its room to tap reaches into the card's.
                .padding(.vertical, type.isAccessibilitySize ? 0 : -10)
            }
        }
    }

    private var ink: Color { contrast == .increased ? .white : (line.ink ?? .paper).color }

    private func small(_ text: String) -> some View {
        Text(text)
            .font(.footnote.weight(.medium))
            .foregroundStyle(ink.opacity(contrast == .increased ? 1 : 0.86))
            .lineLimit(type.isAccessibilitySize ? 2 : 1)
            .minimumScaleFactor(0.85)
    }

    /// What was searched for would be past the end of a long passage.
    private var start: String.Index { line.start(showing: found ?? []) }

    private func words(_ style: Font.TextStyle) -> Text {
        guard let found else { return Text(line.text.typeset).font(PlayerStyle.sung(style)).foregroundStyle(ink) }
        var text = AttributedString(line.text)
        text.foregroundColor = ink.opacity(contrast == .increased ? 1 : 0.78)
        for range in found {
            if let range = Range(range, in: text) {
                text[range].foregroundColor = ink
                text[range].font = PlayerStyle.sung(style, .heavy)
            }
        }
        if start > line.text.startIndex, let start = AttributedString.Index(start, within: text) {
            text.removeSubrange(text.startIndex..<start)
        }
        return Text(text).font(PlayerStyle.sung(style))
    }
}

private struct CardFrame: ViewModifier {
    let size: KeptCard.Size
    /// Its least, or as tall as what's in it.
    let height: CGFloat?
    let scale: CGFloat

    func body(content: Content) -> some View {
        switch size {
        case .list: content.frame(maxWidth: .infinity, alignment: .leading).frame(height: height)
        case .today: content.frame(maxWidth: .infinity, minHeight: height, idealHeight: height, maxHeight: .infinity, alignment: .leading)
        // No wider than a phone, however large the type.
        case .shelf(let width): content.frame(width: min(scale, 1.15) * width, height: height, alignment: .leading)
        }
    }
}

private struct OpensLine: ViewModifier {
    let line: KeptLine
    let place: KeptLineSpot.Place
    /// Shows it beside the list instead.
    let select: (() -> Void)?
    let radius: CGFloat
    @Environment(AppNavigation.self) private var navigation: AppNavigation?
    @Environment(CoverZoom.self) private var zoom: CoverZoom?

    func body(content: Content) -> some View {
        let spot = KeptLineSpot(id: line.id, place: place)
        content
            .modifier(GrowsIntoLinePage(spot: spot, radius: radius))
            .contentShape(.rect)
            .onTapGesture(perform: open)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(line.text), \(line.title), \(line.artist)")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(.default, open)
            .accessibilityAction(named: "Play from Here", line.play)
            .accessibilityActions {
                // The list has it from its swipe.
                if place != .list { Button("Remove", action: line.remove) }
            }
            .contextMenu { KeptLineMenu(line: line) }
    }

    private func open() {
        if let select { return select() }
        let spot = KeptLineSpot(id: line.id, place: place)
        zoom?.line = spot
        // See `PageLink`.
        DispatchQueue.main.async { navigation?.open(.keptLine(spot)) }
    }
}

extension View {
    /// A tap opens `line` on a page of its own, which grows out of this.
    func opensLine(
        _ line: KeptLine, from place: KeptLineSpot.Place, select: (() -> Void)?, radius: CGFloat
    ) -> some View {
        modifier(OpensLine(line: line, place: place, select: select, radius: radius))
    }
}

/// Under its song on an album, a playlist and the like: what was kept from it. A tap plays it from there.
/// Of a few there's one, and the others after a tap, so that the page stays the songs'.
struct KeptLinesOfSong: View {
    let lines: [KeptLine]
    @State private var showsAll = false
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.ink) private var ink
    @ScaledMetric(relativeTo: .subheadline) private var size: CGFloat = 15

    var body: some View {
        let layout = type.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : AnyLayout(HStackLayout(spacing: 8))
        VStack(alignment: .leading, spacing: 0) {
            ForEach(showsAll ? lines : Array(lines.prefix(1))) { line in
                layout {
                    HStack(alignment: .top, spacing: 6) {
                        KeptMark(size: size * 0.6)
                            .padding(.top, size * 0.27)
                            .accessibilityHidden(true)
                        EvenLines {
                            Text(line.text.typeset)
                            Text(line.text.typeset.wordRows).hidden()
                        }
                        .font(PlayerStyle.sung(size: size, .medium))
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    .foregroundStyle(contrast == .increased ? .white : ink)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    HStack(spacing: 8) {
                        if !showsAll, lines.count > 1 {
                            Button { withAnimation(.snappy(duration: 0.25)) { showsAll = true } } label: {
                                HStack(spacing: 3) {
                                    Text("+\(lines.count - 1)")
                                    Image(systemName: "chevron.down").imageScale(.small)
                                }
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(ink)
                                .padding(.horizontal, 8)
                                .frame(minHeight: 26)
                                .overlay { Capsule().strokeBorder(ink.opacity(0.3), lineWidth: 1) }
                                .frame(minHeight: 36)
                                .contentShape(.rect)
                            }
                            .buttonStyle(.pressable)
                            .fixedSize()
                            .accessibilityLabel(lines.count == 2 ? "Show 1 more kept line" : "Show \(lines.count - 1) more kept lines")
                        }
                        LineStart(line: line)
                    }
                }
                .frame(minHeight: 36)
                .contentShape(.rect)
                .onTapGesture(perform: line.play)
            }
        }
    }
}

/// The label of what plays a song from its kept line, the same everywhere: from when.
struct LineStart: View {
    let line: KeptLine
    @Environment(\.ink) private var ink

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "play.fill").imageScale(.small)
            if let time = line.time {
                Text(TrackRow.formatDuration(ms: Int(time * 1000))).monospacedDigit()
            }
        }
        .font(.footnote.weight(.semibold))
        .foregroundStyle(ink)
        .padding(.horizontal, 9)
        .frame(minHeight: 26)
        .background(ink.opacity(0.16), in: .capsule)
        .fixedSize()
    }
}

struct KeptLineMenu: View {
    let line: KeptLine
    @Environment(AppNavigation.self) private var navigation: AppNavigation?

    var body: some View {
        Button("Play from Here", systemImage: "play.fill", action: line.play)
        Button("Copy", systemImage: "document.on.document") { Pasteboard.copy(line.text) }
        if let albumID = line.albumID, !albumID.isEmpty {
            Divider()
            Button("Go to Album", systemImage: "square.stack") { navigation?.open(.album(id: albumID)) }
        }
        Divider()
        Button("Remove from Kept Lines", systemImage: "minus.circle", role: .destructive, action: line.remove)
    }
}

extension KeptLine {
    @MainActor
    func remove() {
        KeepsLine.save("Removed from Kept Lines") { try KeptLines.shared.remove(id) }
    }

    /// Plays its song from here, in the player, which points the line out.
    @MainActor
    func playInPlayer(_ navigation: AppNavigation?, flight: CoverFlight?) {
        // It says why, and there's nothing to see in the player.
        guard canPlay else { return play() }
        KeptLines.shared.expect(self)
        flight?.carry(self)
        play()
        Task {
            // The lyrics are at the line by then, for its words to go to.
            if flight?.quote != nil { try? await Task.sleep(for: .seconds(0.05)) }
            navigation?.showNowPlaying()
        }
    }

    /// Its song is the one that's playing, and not on its way out.
    @MainActor
    private var isPlayingSong: Bool {
        let coordinator = PlaybackCoordinator.shared
        return coordinator.track?.playURI == trackURI && !coordinator.isSongChanging
    }

    /// Spotify can't be asked for the listener's own files.
    @MainActor
    private var canPlay: Bool { isPlayingSong || !trackURI.hasPrefix("spotify:local:") }

    /// Plays its song from here.
    @MainActor
    func play() {
        guard canPlay else {
            return PlayService.shared.announce(error: "\(title) is a local file. Start it in Spotify first.")
        }
        if isPlayingSong {
            let coordinator = PlaybackCoordinator.shared
            coordinator.seek(to: startMs)
            if !coordinator.isPlaying { coordinator.togglePlayPause() }
            return
        }
        Task {
            // From its album, so that something follows it.
            if let albumID, !albumID.isEmpty {
                await PlayService.shared.play(contextURI: "spotify:album:\(albumID)", offset: .uri(trackURI), positionMs: startMs)
            } else {
                await PlayService.shared.play(trackURIs: [trackURI], positionMs: startMs)
            }
        }
    }
}

enum Pasteboard {
    static func copy(_ text: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #else
        UIPasteboard.general.string = text
        #endif
    }
}
