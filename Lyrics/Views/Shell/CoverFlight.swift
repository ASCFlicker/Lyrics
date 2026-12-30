import SwiftUI

/// The playing song's cover and title on their way between the mini player and the iPhone's
/// player: each grows out of the first into its place in the second, and back. Both ends say where
/// they have theirs (`coverFlightEnd`, `titleFlightEnd`), and `FlyingSong` stands in for them
/// meanwhile. So do the lyric being sung (`lineFlightEnd`) and the artist's line under the title
/// (`artistFlightEnd`), which only comes in on the way where the mini player has the lyric there.
@MainActor
@Observable
final class CoverFlight {
    enum Piece {
        case cover, title, artist, line
    }

    enum End {
        case miniPlayer, player
    }

    struct Place: Equatable {
        /// On the screen, for the player's when it's up.
        var frame: CGRect
        var cornerRadius: CGFloat = 0
        /// The player's title's or artist's.
        var font: Font?
        /// The lyric's.
        var line: Line?

        struct Line: Equatable {
            let text: String
            /// In points, at the usual text size. It grows with it as `style` does.
            let size: CGFloat
            let style: Font.TextStyle
            let weight: Font.Weight
            /// White, or its song's if it's kept.
            var color = Color.white
            /// At that size, whatever the one there is scaled to as it takes its turn.
            var width: CGFloat = 0

            /// How large the one there is just now, `frame` being its place: smaller than that size until it
            /// has taken its turn.
            func scale(in frame: CGRect) -> CGFloat { width > 0 ? min(max(frame.width / width, 0.5), 1) : 1 }

            /// Hebrew or Arabic, or with some in it.
            var hasRightToLeft: Bool { text.hasRightToLeft }
        }
    }

    /// The words of a line and how wide they are, to put in one row or in several.
    struct Words {
        private(set) var texts: [String] = []
        private var widths: [CGFloat] = []
        /// After each.
        private var spaces: [CGFloat] = []

        init(_ line: CoverFlight.Place.Line) {
            let font = PlayerStyle.sungPlatformFont(size: line.size)
            func width(_ text: String) -> CGFloat { (text as NSString).size(withAttributes: [.font: font]).width }
            let space = width(" ")
            for word in line.text.split(separator: " ") {
                // Japanese and Chinese go on in the next row after any character.
                let parts = word.unicodeScalars.contains { (0x3040...0x9FFF).contains($0.value) } ? word.map(String.init) : [String(word)]
                texts += parts
                widths += parts.map(width)
                spaces += parts.indices.map { $0 == parts.count - 1 ? space : 0 }
            }
        }

        /// Where each starts, and in which row, broken as text is at `width`. `scale` is for larger type.
        func places(within width: CGFloat, scale: CGFloat) -> [(x: CGFloat, end: CGFloat, row: Int)] {
            var x: CGFloat = 0, row = 0
            return zip(widths, spaces).map { own, space in
                let own = own * scale
                if x > 0, x + own > width { (x, row) = (0, row + 1) }
                defer { x += own + space * scale }
                return (x, x + own, row)
            }
        }
    }

    private struct Key: Hashable {
        let piece: Piece
        let end: End
    }

    /// The words on a kept line's own page.
    struct Quote: Equatable {
        let id: KeptLine.ID
        let text: String
        let color: Color
        /// In points, as large as it's there.
        let size: CGFloat
        /// On the screen.
        let frame: CGRect
    }

    /// Those that are on the screen.
    @ObservationIgnored var quotes: [KeptLine.ID: Quote] = [:]
    /// Its song was just played from there: the words go up with the player, to their place in the song.
    private(set) var quote: Quote? {
        didSet { catchUpWithLine() }
    }

    /// Takes the words of `line` along with the player, once that sets off.
    func carry(_ line: KeptLine) {
        carries += 1
        quote = line.parts.count == 1 ? quotes[line.id] : nil
    }
    func putDownQuote() { if quote != nil { quote = nil } }
    /// How often one was taken along.
    @ObservationIgnored fileprivate var carries = 0

    /// Its place in the player, once the lyrics are at that line.
    var quoteEnd: Place? {
        guard let quote, let end = linePlace(at: .player), end.line?.text == quote.text else { return nil }
        return end
    }

    /// It's on its way there, and not where it was.
    func isCarrying(_ id: KeptLine.ID) -> Bool { quote?.id == id && landed != .miniPlayer && quoteEnd != nil && origin != nil }

    var isBringingQuote: Bool { quote != nil && landed != .player }

    /// What takes the player's lyrics on to the next line.
    @ObservationIgnored weak var lyricsGlide: ScrollGlide?

    private var places: [Key: Place] = [:]
    /// The lyric's, apart, as it moves with every frame while the lyrics scroll. Always the latest, but at rest
    /// a move alone isn't announced: nothing shows it, and setting off reads where the line is by then.
    @ObservationIgnored private var linePlaces: [End: Place] = [:]
    /// Announces `linePlaces`.
    private var lineChanges = 0
    /// It has moved since that was last announced.
    @ObservationIgnored private var hasQuietMove = false

    private func linePlace(at end: End) -> Place? {
        _ = lineChanges
        return linePlaces[end]
    }

    /// The flying lyric follows every move of the line.
    private var followsLine: Bool { landed == nil || isMoving || quote != nil }

    private func setLine(_ place: Place?, at end: End) {
        let old = linePlaces[end]
        guard old != place else { return }
        let couldFly = ends(of: .line) != nil
        linePlaces[end] = place
        if followsLine || old?.line != place?.line || couldFly != (ends(of: .line) != nil) {
            announceLine()
        } else {
            hasQuietMove = true
        }
    }

    private func announceLine() {
        hasQuietMove = false
        lineChanges += 1
    }

    /// Something sets off: whatever read the line's place before its last quiet move reads it again.
    private func catchUpWithLine() {
        if hasQuietMove, followsLine { announceLine() }
    }

    /// Keep only the moving line’s unscaled measurements.
    /// Wrapping and Dynamic Type still follow the current width and scale in FlyingLine.
    @ObservationIgnored private var measured: (line: Place.Line, words: Words)?

    func words(for line: Place.Line) -> Words {
        if let measured, measured.line.size == line.size, measured.line.style == line.style,
           measured.line.weight == line.weight, measured.line.text.utf8.elementsEqual(line.text.utf8) {
            return measured.words
        }
        let words = Words(line)
        measured = (line, words)
        return words
    }

    /// Where they are, once they're there: nil while they're on their way. The two ends go by this,
    /// as each animates on a clock of its own and could come back after the flying one is gone.
    /// Internal for tests, as is `isMoving`: only `FlyingSong` sets them.
    var landed: End? {
        didSet { catchUpWithLine() }
    }
    /// The player is off the mini player, whose glass would be left empty behind it.
    fileprivate(set) var isAway = false
    /// The player is all but up: what the flying lyric would cross on its way can be there.
    fileprivate(set) var isNearPlayer = false
    /// The player is on its way up or down, or under a finger: the lyrics stay as they are meanwhile.
    var isMoving = false {
        didSet { catchUpWithLine() }
    }
    /// A finger is pulling the player down: what the flying lyric will cross goes already.
    fileprivate(set) var isPulled = false
    /// The mini player itself, which the player grows out of.
    private(set) var miniPlayer: CGRect?
    /// Which views those are from: another section's mini player may come before this one goes.
    @ObservationIgnored private var placeOwners: [Key: UUID] = [:]
    @ObservationIgnored private var miniPlayerOwner: UUID?

    func set(_ place: Place?, of piece: Piece, at end: End, by owner: UUID) {
        let key = Key(piece: piece, end: end)
        guard place != nil || placeOwners[key] == owner else { return }
        placeOwners[key] = owner
        if piece == .line {
            setLine(place, at: end)
        } else if places[key] != place {
            places[key] = place
        }
    }

    func setMiniPlayer(_ frame: CGRect?, by owner: UUID) {
        guard frame != nil || miniPlayerOwner == owner else { return }
        miniPlayerOwner = owner
        if miniPlayer != frame { miniPlayer = frame }
    }

    /// Where a piece leaves from and arrives, when both are on the screen for one to turn into the
    /// other. The title only goes along with the cover, and the artist's line with the title.
    func ends(of piece: Piece) -> (miniPlayer: Place, player: Place)? {
        if piece == .line {
            if let quote, let player = quoteEnd, origin != nil { return (Place(frame: quote.frame, line: player.line), player) }
            guard let origin, let miniPlayer = linePlace(at: .miniPlayer), let player = linePlace(at: .player),
                  // Scrolled away, it has nowhere to fly to.
                  player.frame.minX >= 0, player.frame.minY > 0, player.frame.maxY < origin.minY
            else { return nil }
            return (miniPlayer, player)
        }
        if piece == .artist {
            guard let title = ends(of: .title)?.miniPlayer.frame, let player = places[Key(piece: .artist, end: .player)] else { return nil }
            if let miniPlayer = places[Key(piece: .artist, end: .miniPlayer)] {
                return Self.areSameShape(miniPlayer.frame.size, player.frame.size) ? (miniPlayer, player) : nil
            }
            return (Place(frame: CGRect(origin: CGPoint(x: title.minX, y: title.maxY), size: player.frame.size)), player)
        }
        guard let miniPlayer = places[Key(piece: piece, end: .miniPlayer)],
              let player = places[Key(piece: piece, end: .player)],
              // Swiped off to the left for the lyrics alone, it has nowhere to fly to.
              player.frame.minX >= 0, player.frame.width > 0
        else { return nil }
        guard piece == .title else { return (miniPlayer, player) }
        guard ends(of: .cover) != nil, Self.areSameShape(miniPlayer.frame.size, player.frame.size) else { return nil }
        return (miniPlayer, player)
    }

    /// The mini player has the artist's line too, not the lyric.
    var hasArtistInMiniPlayer: Bool { places[Key(piece: .artist, end: .miniPlayer)] != nil }

    /// The player has the title under the cover, where the mini player has it beside.
    var isTitleBelowCover: Bool {
        guard let title = places[Key(piece: .title, end: .player)], let cover = places[Key(piece: .cover, end: .player)] else { return false }
        return title.frame.minY >= cover.frame.maxY
    }

    /// How far down the player its cover and title reach, side by side. Only they and what's beside
    /// them are under the mini player's row on the way: the lyrics below can stay.
    var rowBottom: CGFloat? {
        guard let cover = places[Key(piece: .cover, end: .player)], places[Key(piece: .title, end: .player)] != nil,
              !isTitleBelowCover
        else { return nil }
        return cover.frame.maxY
    }

    /// How much further down the row with the cover is in the player than in the mini player. The buttons in it,
    /// which don't fly, start out that much higher, or they'd trail behind the title on its way.
    var rowDrop: CGFloat {
        guard rowBottom != nil, let origin, let cover = ends(of: .cover) else { return 0 }
        return cover.player.frame.midY - (cover.miniPlayer.frame.midY - origin.minY)
    }

    /// Whether one is the other at another size. A title cut short, or on two lines, in only one
    /// of them isn't.
    nonisolated static func areSameShape(_ a: CGSize, _ b: CGSize) -> Bool {
        guard a.width > 0, a.height > 0, b.width > 0, b.height > 0 else { return false }
        return abs((a.width * b.height) / (a.height * b.width) - 1) < 0.15
    }

    /// Where the player comes from and goes back to, when the cover flies with it.
    var origin: CGRect? { ends(of: .cover) == nil ? nil : miniPlayer }

    /// How close to an end counts as there. A spring takes long over the last bit.
    nonisolated static let slack: CGFloat = 0.001

    /// How far up the player is all there, on its way out of the mini player and back into it: down, only
    /// just over it, or what's in the list between the two would show through.
    nonisolated static func fadeEnd(isUp: Bool) -> CGFloat { isUp ? 0.08 : 0.05 }

    /// How the flying one goes once it has landed: a moment later, when the one there is sure to be
    /// back. The spring can also pass the end for an instant before it settles.
    nonisolated static let handover = Animation.easeOut(duration: 0.05).delay(0.05)

    /// How tall the player is on its way, from its own top. It opens from where the mini player ends,
    /// and closes down to there: any less would show the place left empty for it.
    nonisolated static func playerHeight(
        from bar: CGRect, rowBottom: CGFloat?, to screen: CGFloat, progress: CGFloat, playerY: CGFloat
    ) -> CGFloat {
        func between(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * min(max(progress, 0), 1) }
        let row = rowBottom.map { between(bar.height, $0 + 10) } ?? bar.height
        let rest = rowBottom == nil ? pow(between(0, 1), 1.35) : pow(max(between(-0.25, 1), 0), 1.2)
        return max(row + (screen - row) * rest, bar.maxY - playerY)
    }

    /// Where a piece is, `progress` of the way up to its place in the player, whose top is at
    /// `playerY`. It rides on the player, so the two are never out of step, however it's moved.
    nonisolated static func place(
        from mini: Place, in bar: CGRect, to player: Place, progress: CGFloat, playerY: CGFloat
    ) -> Place {
        func between(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * progress }
        return Place(
            frame: CGRect(
                x: between(mini.frame.minX, player.frame.minX),
                y: playerY + between(mini.frame.minY - bar.minY, player.frame.minY),
                width: max(0, between(mini.frame.width, player.frame.width)),
                height: max(0, between(mini.frame.height, player.frame.height))
            ),
            cornerRadius: max(0, between(mini.cornerRadius, player.cornerRadius))
        )
    }

    /// The same for text that goes from beside the cover to under it: down past the cover's edge
    /// first, and then in under it, so that the two never cross.
    nonisolated static func place(
        from mini: Place, in bar: CGRect, to player: Place, around cover: (miniPlayer: Place, player: Place),
        progress: CGFloat, playerY: CGFloat
    ) -> Place {
        func ease(_ start: CGFloat, _ end: CGFloat) -> CGFloat {
            let t = min(max((progress - start) / (end - start), 0), 1)
            return t * t * (3 - 2 * t)
        }
        var place = place(from: mini, in: bar, to: player, progress: progress, playerY: playerY)
        let art = Self.place(from: cover.miniPlayer, in: bar, to: cover.player, progress: progress, playerY: playerY).frame
        let isDown = ease(0, 0.3), isUnder = ease(0.25, 0.65)
        let beside = CGPoint(
            x: art.maxX + mini.frame.minX - cover.miniPlayer.frame.maxX,
            y: art.midY + mini.frame.minY - cover.miniPlayer.frame.midY
        )
        let under = CGPoint(
            x: art.minX + player.frame.minX - cover.player.frame.minX,
            // Closer while it's small.
            y: art.maxY + (player.frame.minY - cover.player.frame.maxY) * place.frame.height / max(player.frame.height, 1)
        )
        place.frame.origin = CGPoint(
            x: beside.x + (under.x - beside.x) * isUnder, y: beside.y + (under.y - beside.y) * isDown
        )
        return place
    }
}

/// The cover, title and artist in flight, over the whole screen, sections and player alike. The rest
/// of the mini player goes along beside the cover while the player is low.
struct FlyingSong<Bar: View>: View {
    let flight: CoverFlight
    let pull: NowPlayingPull
    let image: PlatformImage?
    let title: String?
    let artist: String?
    let isUp: Bool
    let screenHeight: CGFloat
    /// The mini player's content, at its width.
    @ViewBuilder let bar: (CGFloat) -> Bar
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        ZStack {
            Landing(flight: flight, isUp: isUp, progress: isUp ? 1 : 0)
            pieces
        }
        .onChange(of: pull.offset > 0 || flight.landed == nil) { flight.isMoving = $1 }
        .onChange(of: pull.offset > 12) { flight.isPulled = $1 }
        .task(id: flight.landed) {
            guard flight.landed != nil, flight.quote != nil else { return }
            let carries = flight.carries
            // Once the player's own is there, or it's back on its page.
            try? await Task.sleep(for: .seconds(0.2))
            if !Task.isCancelled, flight.carries == carries { flight.putDownQuote() }
        }
    }

    @ViewBuilder
    private var pieces: some View {
        if !reduceMotion, let origin = flight.origin, let cover = flight.ends(of: .cover) {
            let playerY = NowPlayingPull.position(isUp: isUp, offset: pull.offset, below: origin.minY)
            ZStack {
                FlyingBar(
                    place: origin, cover: cover, isTitleBelowCover: flight.isTitleBelowCover,
                    isUp: isUp, progress: isUp ? 1 : 0, playerY: playerY, content: bar
                )
                if let image {
                    Flying(from: cover.miniPlayer, bar: origin, to: cover.player, isUp: isUp, progress: isUp ? 1 : 0, playerY: playerY) {
                        ArtworkView(image: image, cornerRadius: $0.cornerRadius)
                    }
                }
                FlyingLyric(flight: flight, bar: origin, isUp: isUp, playerY: playerY, screenHeight: screenHeight)
                if let title, let ends = flight.ends(of: .title) {
                    let around = flight.isTitleBelowCover ? cover : nil
                    Flying(
                        from: ends.miniPlayer, bar: origin, to: ends.player, around: around,
                        isUp: isUp, progress: isUp ? 1 : 0, playerY: playerY
                    ) {
                        Text(title)
                            .font(ends.player.font)
                            .foregroundStyle(.white)
                            .fixedSize()
                            // Small type is spaced a little wider: it ends up as wide as the one there.
                            .scaleEffect(
                                x: $0.frame.width / ends.player.frame.width, y: $0.frame.height / ends.player.frame.height
                            )
                    }
                    if let artist, let ends = flight.ends(of: .artist) {
                        let isInBoth = flight.hasArtistInMiniPlayer
                        Flying(
                            from: ends.miniPlayer, bar: origin, to: ends.player, around: around, comesInOnTheWay: !isInBoth,
                            isUp: isUp, progress: isUp ? 1 : 0, playerY: playerY
                        ) {
                            Text(artist)
                                .font(ends.player.font)
                                .foregroundStyle(PlayerStyle.secondaryText(contrast))
                                .lineLimit(1)
                                .fixedSize(horizontal: isInBoth, vertical: false)
                                .scaleEffect(
                                    x: isInBoth ? $0.frame.width / ends.player.frame.width : 1,
                                    y: isInBoth ? $0.frame.height / ends.player.frame.height : 1
                                )
                        }
                    }
                }
            }
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    /// Notes when they've landed.
    private struct Landing: View, Animatable {
        let flight: CoverFlight
        let isUp: Bool
        var progress: CGFloat

        nonisolated var animatableData: CGFloat {
            get { progress }
            set { progress = newValue }
        }

        var body: some View {
            let end: CoverFlight.End = isUp ? .player : .miniPlayer
            let isThere = abs(progress - (isUp ? 1 : 0)) <= CoverFlight.slack
            Color.clear
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                .onChange(of: isThere ? end : nil, initial: true) { flight.landed = $1 }
                // It goes as the player comes in over it, and is back for the player to go out over.
                .onChange(of: progress > (isUp ? 0.02 : CoverFlight.fadeEnd(isUp: false) + 0.01), initial: true) { flight.isAway = $1 }
                .onChange(of: progress > (isUp ? 0.8 : 0.99), initial: true) { flight.isNearPlayer = $1 }
        }
    }

    /// The rest of the mini player, which stays level with the cover, and its text beside it.
    private struct FlyingBar: View, Animatable {
        let place: CGRect
        let cover: (miniPlayer: CoverFlight.Place, player: CoverFlight.Place)
        let isTitleBelowCover: Bool
        let isUp: Bool
        var progress: CGFloat
        var playerY: CGFloat
        let content: (CGFloat) -> Bar

        nonisolated var animatableData: AnimatablePair<CGFloat, CGFloat> {
            get { AnimatablePair(progress, playerY) }
            set { (progress, playerY) = (newValue.first, newValue.second) }
        }

        var body: some View {
            let isFlying = abs(progress - (isUp ? 1 : 0)) > CoverFlight.slack
            // Made for the way only: they're gone well before the top.
            ZStack {
                if isFlying, progress < 0.7 {
                    let progress = max(progress, 0)
                    let down = (cover.player.frame.midY - cover.miniPlayer.frame.midY + place.minY) * progress
                    content(place.width)
                        .frame(width: place.width, height: place.height)
                        .environment(\.barFlight, BarFlight(
                            progress: progress,
                            coverGrowth: (cover.player.frame.maxX - cover.miniPlayer.frame.maxX) * progress,
                            // On the way down, once the player's own buttons are gone.
                            end: isUp ? 0.25 : 0.32,
                            // As the player's own comes in under the cover, if it has nowhere to fly to.
                            titleEnd: isTitleBelowCover ? 0.4 : isUp ? 0.25 : 0.32
                        ))
                        .position(x: place.midX, y: playerY + place.height / 2 + down)
                        // On the way up it's gone at once: it would stay behind while it faded.
                        .transition(isUp ? .identity : .asymmetric(
                            insertion: .identity, removal: .opacity.animation(CoverFlight.handover)
                        ))
                }
            }
        }
    }

    /// A view of its own, so that only it follows the lyrics as they scroll.
    struct FlyingLyric: View {
        let flight: CoverFlight
        let bar: CGRect
        let isUp: Bool
        let playerY: CGFloat
        let screenHeight: CGFloat

        var body: some View {
            // Without a place for it, as while the last song is still there, the lyric goes as ever.
            if let quote = flight.quote, let end = flight.quoteEnd {
                FlyingQuote(quote: quote, end: end, isUp: isUp, progress: isUp ? 1 : 0)
            } else if let ends = flight.ends(of: .line), let small = ends.miniPlayer.line, let large = ends.player.line {
                FlyingLine(
                    from: ends.miniPlayer.frame, bar: bar, to: ends.player.frame, glide: flight.lyricsGlide, small: small, large: large,
                    words: flight.words(for: large), rowBottom: flight.rowBottom, screenHeight: screenHeight,
                    isUp: isUp, progress: isUp ? 1 : 0, playerY: playerY
                )
            }
        }
    }

    /// The lyric growing out of the mini player's line into the one that's lit in the player, which
    /// may be on more rows: there's only ever one of it.
    private struct FlyingLine: View, Animatable {
        let from: CGRect
        let bar: CGRect
        let to: CGRect
        /// While the lyrics are still on their way to the line, it isn't seen at `to` yet.
        let glide: ScrollGlide?
        let small: CoverFlight.Place.Line
        let large: CoverFlight.Place.Line
        /// See `CoverFlight.playerHeight`.
        let rowBottom: CGFloat?
        let screenHeight: CGFloat
        let isUp: Bool
        var progress: CGFloat
        var playerY: CGFloat
        private let words: CoverFlight.Words
        @ScaledMetric private var smallSize: CGFloat
        @ScaledMetric private var largeSize: CGFloat

        nonisolated var animatableData: AnimatablePair<CGFloat, CGFloat> {
            get { AnimatablePair(progress, playerY) }
            set { (progress, playerY) = (newValue.first, newValue.second) }
        }

        init(
            from: CGRect, bar: CGRect, to: CGRect, glide: ScrollGlide?, small: CoverFlight.Place.Line, large: CoverFlight.Place.Line,
            words: CoverFlight.Words, rowBottom: CGFloat?, screenHeight: CGFloat, isUp: Bool, progress: CGFloat, playerY: CGFloat
        ) {
            (self.from, self.bar, self.to, self.glide, self.small, self.large) = (from, bar, to, glide, small, large)
            (self.rowBottom, self.screenHeight) = (rowBottom, screenHeight)
            (self.isUp, self.progress, self.playerY) = (isUp, progress, playerY)
            self.words = words
            _smallSize = ScaledMetric(wrappedValue: small.size, relativeTo: small.style)
            _largeSize = ScaledMetric(wrappedValue: large.size, relativeTo: large.style)
        }

        /// Whether a word there is past the end of the mini player's row, with type of that size in it.
        private func isCutOff(_ word: (x: CGFloat, end: CGFloat, row: Int), at size: CGFloat) -> Bool {
            word.end * size / largeSize > from.width + 2
        }

        /// How far along it is from `start` to `end`, eased, with that much room under it.
        private func amount(_ start: CGFloat, _ end: CGFloat, room: CGFloat) -> CGFloat {
            let way = min(max((progress - start) / (end - start), 0), 1)
            return min(way * way * (3 - 2 * way), min(max(room / 30, 0), 1))
        }

        var body: some View {
            let isFlying = abs(progress - (isUp ? 1 : 0)) > CoverFlight.slack
            ZStack(alignment: .topLeading) {
                if isFlying {
                    let seen = to.offsetBy(dx: 0, dy: -(glide?.remaining ?? 0))
                    let place = CoverFlight.place(
                        from: .init(frame: from), in: bar, to: .init(frame: seen), progress: progress, playerY: playerY
                    )
                    let scale = largeSize / large.size
                    let rows = words.places(within: large.width + 2, scale: scale)
                    let row = words.places(within: .infinity, scale: scale)
                    // How wide the mini player has it, for this type: a little wider, or smaller if it's long.
                    let fit = from.width / max((row.last?.end ?? 1) * smallSize / largeSize, 1)
                    let start = smallSize * min(max(fit, 0.8), 1)
                    let own = large.scale(in: to), height = to.height / own
                    let size = start + (largeSize * own - start) * progress
                    // On more than one row only with room for them all on the player.
                    let floor = playerY + CoverFlight.playerHeight(
                        from: bar, rowBottom: rowBottom, to: screenHeight, progress: progress, playerY: playerY
                    )
                    let room = floor - place.frame.minY - height * size / largeSize
                    let down = amount(0.05, 0.3, room: room)
                    // On more rows it's another picture of the line: the one goes, and the other comes, each as a
                    // whole. Word by word it would look like a line that has come apart.
                    let isOnRows = (rows.last?.row ?? 0) > 0
                    let swap = amount(0.06, 0.42, room: room)
                    // In the mini player's row, however much further the player's line has to come.
                    let lift = min(0, room - bar.maxY + from.maxY + (height / largeSize - from.height / smallSize) * size)
                    let showsRows = isOnRows && swap >= 0.45
                    ZStack(alignment: .topLeading) {
                        ForEach(words.texts.indices, id: \.self) { index in
                            let one = row[index], end = rows[index]
                            Text(words.texts[index])
                                .fixedSize()
                                .offset(
                                    x: showsRows ? end.x : one.x,
                                    y: showsRows ? CGFloat(end.row) * height / CGFloat((rows.last?.row ?? 0) + 1) : 0
                                )
                                // Cut off in the mini player.
                                .opacity(showsRows || !isCutOff(one, at: start) ? 1 : isOnRows ? 0 : swap)
                        }
                    }
                    .compositingGroup()
                    .opacity(!isOnRows ? 1 : showsRows ? (swap - 0.45) / 0.55 : 1 - swap / 0.45)
                    .font(PlayerStyle.sung(size: largeSize, large.weight))
                    // Small type is spaced a little wider: it ends up as wide as the one there.
                    .scaleEffect(
                        x: size / largeSize * (1 + (max(fit, 1) - 1) * (1 - progress)), y: size / largeSize, anchor: .topLeading
                    )
                    .foregroundStyle(large.color)
                    .offset(x: place.frame.minX, y: place.frame.minY + lift * (1 - down))
                    .transition(.asymmetric(insertion: .identity, removal: .opacity.animation(CoverFlight.handover)))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    /// The words of a kept line's page on their way to where they're sung.
    private struct FlyingQuote: View, Animatable {
        let quote: CoverFlight.Quote
        let end: CoverFlight.Place?
        let isUp: Bool
        var progress: CGFloat
        @ScaledMetric private var endSize: CGFloat

        nonisolated var animatableData: CGFloat {
            get { progress }
            set { progress = newValue }
        }

        init(quote: CoverFlight.Quote, end: CoverFlight.Place?, isUp: Bool, progress: CGFloat) {
            (self.quote, self.end, self.isUp, self.progress) = (quote, end, isUp, progress)
            _endSize = ScaledMetric(wrappedValue: end?.line?.size ?? 32, relativeTo: end?.line?.style ?? .title)
        }

        var body: some View {
            let isFlying = abs(progress - (isUp ? 1 : 0)) > CoverFlight.slack
            ZStack(alignment: .topLeading) {
                if let end {
                    let to = end.frame
                    let size = quote.size + (endSize * (end.line?.scale(in: to) ?? 1) - quote.size) * progress
                    // Its rows may be others there. They change where it's at its fastest, from one frame to
                    // the next: two of them going over into each other can't be read.
                    let isThere = progress > 0.3
                    let own = isThere ? endSize : quote.size
                    text(own, width: isThere ? max(to.width, end.line?.width ?? 0) : quote.frame.width, marks: isThere ? 0 : 1 - progress / 0.2)
                        .scaleEffect(size / own, anchor: .topLeading)
                        .offset(
                            x: quote.frame.minX + (to.minX - quote.frame.minX) * progress,
                            y: quote.frame.minY + (to.minY - quote.frame.minY) * progress
                        )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .animation(isFlying ? nil : CoverFlight.handover) { $0.opacity(isFlying ? 1 : 0) }
        }

        /// With its quotation marks, as on the page, while there's any of them to see.
        private func text(_ size: CGFloat, width: CGFloat, marks: CGFloat) -> some View {
            let mark = quote.color.opacity(max(marks, 0))
            let words = Text(quote.text)
            return HStack(alignment: .firstTextBaseline, spacing: 0) {
                Text("“").foregroundStyle(mark).fixedSize().frame(width: 0, alignment: .trailing)
                (progress > 0.3 ? words : Text("\(words)\(Text("”").foregroundStyle(mark))"))
                    .fixedSize(horizontal: false, vertical: true)
                    // A hair more, or its last word might go into another row.
                    .frame(width: width + 1, alignment: .leading)
            }
            .font(PlayerStyle.sung(size: size))
            .foregroundStyle(quote.color)
        }
    }

    private struct Flying<Content: View>: View, Animatable {
        let from: CoverFlight.Place
        let bar: CGRect
        let to: CoverFlight.Place
        /// The cover it goes around, to its place under it.
        var around: (miniPlayer: CoverFlight.Place, player: CoverFlight.Place)?
        /// Takes the place of what the mini player has under the title.
        var comesInOnTheWay = false
        let isUp: Bool
        var progress: CGFloat
        var playerY: CGFloat
        @ViewBuilder let content: (CoverFlight.Place) -> Content

        nonisolated var animatableData: AnimatablePair<CGFloat, CGFloat> {
            get { AnimatablePair(progress, playerY) }
            set { (progress, playerY) = (newValue.first, newValue.second) }
        }

        var body: some View {
            let place = if let around {
                CoverFlight.place(from: from, in: bar, to: to, around: around, progress: progress, playerY: playerY)
            } else {
                CoverFlight.place(from: from, in: bar, to: to, progress: progress, playerY: playerY)
            }
            let isFlying = abs(progress - (isUp ? 1 : 0)) > CoverFlight.slack
            content(place)
                .frame(width: place.frame.width, height: place.frame.height)
                .position(x: place.frame.midX, y: place.frame.midY)
                .animation(isFlying ? nil : CoverFlight.handover) {
                    $0.opacity(!isFlying ? 0 : comesInOnTheWay ? min(max((progress - 0.2) / 0.2, 0), 1) : 1)
                }
        }
    }
}

/// Where the copy of the mini player's content is that goes along with the player.
struct BarFlight: Equatable {
    /// How far up the player is.
    var progress: CGFloat
    /// How much further its cover reaches than in the mini player.
    var coverGrowth: CGFloat
    /// How far up the player is when it has all faded out, and when the title has.
    var end: CGFloat
    var titleEnd: CGFloat
}

extension EnvironmentValues {
    /// Set in the copy of the mini player's content that goes along with the player.
    @Entry var barFlight: BarFlight?
}

extension View {
    /// One end of the cover's way: this view's cover steps aside while the flying one is out.
    /// `offset` is from `space` to the screen.
    func coverFlightEnd(
        _ end: CoverFlight.End, cornerRadius: CGFloat, in space: CoordinateSpace = .global, offset: CGSize = .zero
    ) -> some View {
        modifier(FlightEnd(piece: .cover, end: end, cornerRadius: cornerRadius, space: space, offset: offset))
    }

    /// The same for the song's title, on a view no larger than its text. `font` is the player's.
    func titleFlightEnd(
        _ end: CoverFlight.End, font: Font? = nil, in space: CoordinateSpace = .global, offset: CGSize = .zero
    ) -> some View {
        modifier(FlightEnd(piece: .title, end: end, font: font, space: space, offset: offset))
    }

    /// The same for the lyric being sung, on a view no larger than its text. Nil while there's none, or
    /// this isn't it.
    func lineFlightEnd(
        _ end: CoverFlight.End, _ line: CoverFlight.Place.Line?, in space: CoordinateSpace = .global, offset: CGSize = .zero
    ) -> some View {
        modifier(FlightEnd(piece: .line, end: end, line: line, space: space, offset: offset))
    }

    /// Something in the lyrics that the flying one would cross: it's only there with the player up.
    func clearsWayForLine(_ isInTheWay: Bool) -> some View {
        modifier(ClearsWayForLine(isInTheWay: isInTheWay))
    }

    /// The lyrics after the flying one, by how far: it goes on its way alone, and they come in after it has
    /// its place, one after the other.
    func followsLine(by distance: Int) -> some View {
        modifier(FollowsLine(distance: distance))
    }

    /// Buttons beside a title that goes around the cover, which would be there well before it: they come
    /// in once it has its place.
    func waitsForTitle() -> some View {
        modifier(WaitsForTitle())
    }

    /// The mini player, which the iPhone's player grows out of.
    func playerOrigin() -> some View {
        modifier(PlayerOrigin())
    }

    /// The same for the artist's line, on a view no larger than its text. `font` is the player's.
    func artistFlightEnd(
        _ end: CoverFlight.End, font: Font? = nil, in space: CoordinateSpace = .global, offset: CGSize = .zero
    ) -> some View {
        modifier(FlightEnd(piece: .artist, end: end, font: font, space: space, offset: offset))
    }

    /// Something in the mini player that doesn't fly to a place of its own: a copy of it goes along
    /// on the player, and fades out on the way up; `until` is how far up at the latest.
    func ridesOnPlayer(until: CGFloat = 1, isTitle: Bool = false) -> some View {
        modifier(RidesOnPlayer(until: until, isTitle: isTitle))
    }

    /// The text beside the mini player's cover, whose copy makes room for the cover as it grows.
    func staysBesideCover() -> some View {
        modifier(StaysBesideCover())
    }
}

private struct ClearsWayForLine: ViewModifier {
    let isInTheWay: Bool
    @Environment(CoverFlight.self) private var flight: CoverFlight?

    func body(content: Content) -> some View {
        let isCrossed = isInTheWay && flight?.isNearPlayer == false
        let isHidden = isCrossed || isInTheWay && flight?.isPulled == true
        // Out of the way at once, as the lyric is on it a moment later.
        content.animation(isCrossed ? nil : .easeOut(duration: 0.18)) { $0.opacity(isHidden ? 0 : 1) }
    }
}

private struct FollowsLine: ViewModifier {
    let distance: Int
    @Environment(CoverFlight.self) private var flight: CoverFlight?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let waits = distance > 0 && flight?.isNearPlayer == false && !reduceMotion
        content.animation(waits ? .easeOut(duration: 0.06) : .easeOut(duration: 0.3).delay(0.05 * Double(distance - 1))) {
            $0.opacity(waits ? 0 : 1)
        }
    }
}

private struct WaitsForTitle: ViewModifier {
    @Environment(CoverFlight.self) private var flight: CoverFlight?

    func body(content: Content) -> some View {
        content.clearsWayForLine(flight?.origin != nil && flight?.isTitleBelowCover == true)
    }
}

private struct StaysBesideCover: ViewModifier {
    @Environment(\.barFlight) private var flight

    func body(content: Content) -> some View {
        content.offset(x: flight?.coverGrowth ?? 0)
    }
}

private struct PlayerOrigin: ViewModifier {
    @Environment(CoverFlight.self) private var flight: CoverFlight?
    @State private var id = UUID()
    @State private var frame: CGRect?

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) {
                frame = $0
                flight?.setMiniPlayer($0, by: id)
            }
            // Back in a section seen before, it's where it was.
            .onAppear { if let frame { flight?.setMiniPlayer(frame, by: id) } }
            .onDisappear { flight?.setMiniPlayer(nil, by: id) }
    }
}

private struct RidesOnPlayer: ViewModifier {
    var until: CGFloat = 1
    var isTitle = false
    var applies = true
    @Environment(CoverFlight.self) private var flight: CoverFlight?
    @Environment(\.barFlight) private var copy
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let isHere = !applies || reduceMotion || flight?.origin == nil || flight?.landed == .miniPlayer
        content.animation(nil) {
            $0.opacity(copy.map(opacity) ?? (isHere ? 1 : 0))
        }
    }
}

private extension RidesOnPlayer {
    func opacity(in copy: BarFlight) -> Double {
        let end = min(until, isTitle ? copy.titleEnd : copy.end)
        return min(max((end - copy.progress) / min(end, 0.15), 0), 1)
    }
}

private struct FlightEnd: ViewModifier {
    let piece: CoverFlight.Piece
    let end: CoverFlight.End
    var cornerRadius: CGFloat = 0
    var font: Font?
    var line: CoverFlight.Place.Line?
    let space: CoordinateSpace
    let offset: CGSize
    @Environment(CoverFlight.self) private var flight: CoverFlight?
    @Environment(NowPlayingArtwork.self) private var artwork: NowPlayingArtwork?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.barFlight) private var copy
    @State private var id = UUID()
    @State private var place: CoverFlight.Place?

    /// Text this large can be held smaller in one of the two.
    private var canFly: Bool {
        guard piece == .cover || !type.isAccessibilitySize else { return false }
        // Its words fly one by one, from the left.
        return piece != .line || line.map { !$0.hasRightToLeft } == true
    }

    func body(content: Content) -> some View {
        if copy != nil {
            // The copy on the player: only what has nowhere to fly to.
            content.ridesOnPlayer(isTitle: piece == .title || piece == .artist).opacity(flight?.ends(of: piece) == nil ? 1 : 0)
        } else {
            tracked(content)
        }
    }

    private func tracked(_ content: Content) -> some View {
        let isOffered = !reduceMotion && canFly && flight?.ends(of: piece) != nil && (piece != .cover || artwork?.image != nil)
        let isHere = !isOffered || flight?.landed == end
        return content
            // The artist's line lets some of the backdrop through, so two of it would be brighter.
            .animation(isHere && piece == .artist ? CoverFlight.handover : nil) { $0.opacity(isHere ? 1 : 0) }
            // A title with nowhere to fly to goes along with the rest of the mini player.
            .modifier(RidesOnPlayer(applies: (piece == .title || piece == .artist) && end == .miniPlayer && !isOffered))
            .onGeometryChange(for: CoverFlight.Place?.self) { [space, offset, cornerRadius, font, line, canFly] in
                guard canFly else { return nil }
                var line = line
                line?.width = $0.size.width
                return CoverFlight.Place(
                    frame: $0.frame(in: space).offsetBy(dx: offset.width, dy: offset.height),
                    cornerRadius: cornerRadius, font: font, line: line
                )
            } action: {
                place = $0
                flight?.set($0, of: piece, at: end, by: id)
            }
            // Back in a section seen before, it's where it was.
            .onAppear {
                if let place { flight?.set(place, of: piece, at: end, by: id) }
            }
            .onDisappear { flight?.set(nil, of: piece, at: end, by: id) }
    }
}
