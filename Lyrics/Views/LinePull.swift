import SwiftUI

/// What the listener does with the lyrics themselves: a line pulled aside, or held with its menu up.
/// Meanwhile they stay where they are, under the finger, however far the song goes on.
@MainActor
@Observable
final class LyricHold {
    /// The lines pulled aside, by their place in the song. Letting go keeps them, once `isSet`.
    private(set) var pulled: ClosedRange<Int>?
    private(set) var isSet = false
    /// It's only being demonstrated.
    private(set) var isShowingHow = false
    /// How far the words have gone along with the finger. Apart, as it changes with every frame.
    private(set) var distance: CGFloat = 0
    /// Lines pointed out for a moment, which the song goes on from.
    private(set) var pointedOut: ClosedRange<Int>?
    /// The one that the tip about keeping lines offers to keep.
    var offered: Int?

    private var isMenuUp = false
    /// All of the song's lines.
    @ObservationIgnored var song: [LyricLine] = []
    /// Where the lines are among each other.
    var frames: [Int: CGRect] = [:]

    /// At once: with those kept next to them, they can be more (`KeptLine.most`).
    private static let mostLines = 4

    var isBusy: Bool { isMenuUp || pulled != nil }

    func menu(isUp: Bool) {
        if isMenuUp != isUp { isMenuUp = isUp }
    }

    /// The line at a place in the lyrics, or between it and the next.
    func line(at y: CGFloat) -> Int? {
        frames.min { abs($0.value.midY - y) - $0.value.height / 2 < abs($1.value.midY - y) - $1.value.height / 2 }?.key
    }

    func begin(_ line: Int) {
        // Over the demonstration, too.
        isShowingHow = false
        withAnimation(.easeOut(duration: 0.2)) {
            pulled = line...line
            isSet = false
        }
    }

    /// `finger` is how far it has gone to the side, and `y` where it is. Going down it takes in the
    /// lines after the first.
    func move(_ finger: CGFloat, to y: CGFloat) {
        guard let first = pulled?.lowerBound else { return }
        distance = Self.distance(finger)
        let isSet = Self.isSet(finger, wasSet: isSet)
        if isSet != self.isSet { withAnimation(.spring(duration: 0.3, bounce: 0.45)) { self.isSet = isSet } }
        let last = isSet ? min(max(line(at: y) ?? first, first), first + Self.mostLines - 1) : first
        if last != pulled?.upperBound { withAnimation(.snappy(duration: 0.2)) { pulled = first...last } }
    }

    func end() {
        withAnimation(.spring(duration: 0.4, bounce: 0.25)) {
            pulled = nil
            isSet = false
            distance = 0
        }
    }

    /// For as long as it takes to see that this is the line that was asked for.
    func pointOut(_ lines: ClosedRange<Int>) async {
        withAnimation(.easeOut(duration: 0.3)) { pointedOut = lines }
        try? await Task.sleep(for: .seconds(1.8))
        withAnimation(.easeOut(duration: 0.7)) { pointedOut = nil }
    }

    /// Shows how it's done, on the line being sung.
    func demonstrate(on line: Int) async {
        guard !isBusy else { return }
        isShowingHow = true
        withAnimation(.smooth(duration: 0.45)) {
            pulled = line...line
            distance = Self.distance(40)
            isSet = true
        }
        try? await Task.sleep(for: .seconds(0.9))
        guard isShowingHow else { return }
        isShowingHow = false
        end()
    }

    /// It follows, and more and more reluctantly.
    nonisolated static func distance(_ finger: CGFloat) -> CGFloat { 26 * (1 - exp(-max(finger, 0) / 44)) }

    /// Pulled back a little, it's still set, so that it doesn't flicker at the edge.
    nonisolated static func isSet(_ finger: CGFloat, wasSet: Bool) -> Bool { finger > (wasSet ? 18 : 34) }
}

/// Moves a line along with the finger.
struct PulledLine: ViewModifier {
    let index: Int
    let hold: LyricHold
    let isInSight: Bool

    func body(content: Content) -> some View {
        let isPulled = hold.pulled?.contains(index) == true
        content
            // See `LineRoom`.
            #if os(iOS)
            .allowsHitTesting(isInSight)
            #endif
            .offset(x: isPulled ? hold.distance : 0)
            .opacity(hold.pulled == nil || isPulled ? 1 : 0.4)
    }
}

/// Behind the lines pulled aside, all that letting go keeps.
struct PullBand: View {
    let hold: LyricHold
    @Environment(\.isLargeLayout) private var isLarge
    @Environment(NowPlayingArtwork.self) private var artwork: NowPlayingArtwork?

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
            if let pulled = hold.pulled ?? hold.pointedOut ?? hold.offered.map({ $0...$0 }), let first = hold.frames[pulled.lowerBound], let last = hold.frames[pulled.upperBound] {
                // Around the mark in the margin.
                let margin: CGFloat = isLarge ? 34 : 26, lines = first.union(last)
                let place = CGRect(x: lines.minX - margin, y: lines.minY - 9, width: lines.width + margin + 20, height: lines.height + 18)
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill((artwork?.ink ?? .paper).color.opacity(hold.isSet || hold.pulled == nil ? 0.2 : 0.08))
                    .frame(width: max(place.width, 0), height: max(place.height, 0))
                    .offset(x: place.minX, y: place.minY)
                    .transition(.opacity)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// A quotation mark in the margin where kept words start, in the color of their song, as beside the ones
/// under a song on its album. It comes out as a line is slid aside, and stays once that's let go of.
struct KeptMarks: View {
    struct Mark: Identifiable, Equatable {
        /// The line's place in the song.
        let index: Int
        /// See `LyricLineLook`.
        let offset: Int
        let opacity: Double
        /// See `clearsWayForLine`.
        var isInTheWay = false

        var id: Int { index }
    }

    let marks: [Mark]
    let hold: LyricHold
    /// How large the lines are that aren't being sung.
    let scale: CGFloat
    let animation: Animation
    @Environment(\.isLargeLayout) private var isLarge
    @Environment(NowPlayingArtwork.self) private var artwork: NowPlayingArtwork?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Grows with the lyrics.
    @ScaledMetric(relativeTo: .title) private var unit: CGFloat = 1

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
            ForEach(marks) { mark in
                if let place = place(of: mark) {
                    KeptMark(size: place.height)
                        .foregroundStyle((artwork?.ink ?? .paper).color)
                        .frame(width: place.width, height: place.height)
                        .clearsWayForLine(mark.isInTheWay)
                        .followsLine(by: mark.isInTheWay ? 0 : mark.offset)
                        .opacity(mark.opacity)
                        .animation(animation, value: mark)
                        .offset(x: place.minX, y: place.minY)
                        .animation(animation, value: mark.offset)
                        // Around itself, where it's drawn.
                        .transition(reduceMotion ? .opacity : .scale(scale: 0.4, anchor: UnitPoint(x: place.midX / place.width, y: place.midY / place.height)).combined(with: .opacity))
                }
            }
        }
        // Said with the line.
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }

    /// In the margin, level with the top of the capitals of its first row.
    private func place(of mark: Mark) -> CGRect? {
        guard let line = hold.frames[mark.index] else { return nil }
        // Sung ones get smaller toward their top, the ones to come toward their foot.
        let size = mark.offset == 0 ? 1 : scale
        let top = mark.offset > 0 ? line.maxY - line.height * size : line.minY
        let unit = min(unit, 1.4) * (isLarge ? 1.25 : 1), side = 13 * unit
        return CGRect(x: line.minX - 6 - side, y: top + 8 * unit * size, width: side, height: side)
    }
}

/// What a kept line has where it's among others, in its song or under it.
struct KeptMark: View {
    let size: CGFloat

    var body: some View {
        Image(systemName: "quote.opening")
            .resizable()
            .aspectRatio(contentMode: .fit)
            .fontWeight(.bold)
            .frame(width: size, height: size, alignment: .top)
    }
}

/// What sliding a lyric will do, once it's let go of.
struct KeepNote: View {
    let text: String

    var body: some View {
        ZStack(alignment: .leading) {
            Text(text)
                .id(text)
                // One after the other, not one through the other.
                .transition(.asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.12).delay(0.1)), removal: .opacity.animation(.easeOut(duration: 0.08))))
        }
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(.white)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .glassEffect(.regular, in: .capsule)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Tells a new listener that lyrics can be kept, until they have kept one or say they know.
struct KeepHint: View {
    /// Keeps the one being sung, for a first try without the gesture; nil between lines.
    let keep: (() -> Void)?
    let dismiss: () -> Void
    @Environment(NowPlayingArtwork.self) private var artwork: NowPlayingArtwork?
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        let ink = (artwork?.ink ?? .paper).color
        let isStacked = type.isAccessibilitySize
        let layout = isStacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
        layout {
            Text(Self.text)
                .foregroundStyle(.white)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.trailing, 8)
            Button { keep?() } label: {
                Text("Keep This")
                    .foregroundStyle((artwork?.ink?.ground ?? .night).color)
                    .padding(.horizontal, 11)
                    .frame(minHeight: 30)
                    .background(ink, in: .capsule)
                    .frame(minHeight: 44)
                    .contentShape(.rect)
            }
            .fixedSize()
            .disabled(keep == nil)
            .opacity(keep == nil ? 0.5 : 1)
            .accessibilityHint("Keeps the lyric being sung")
            Button(action: dismiss) {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.white.opacity(0.7))
                    .frame(width: 32, height: 44)
                    .contentShape(.rect)
            }
            .accessibilityLabel("Dismiss")
        }
        .buttonStyle(.pressable)
        .font(.subheadline.weight(.semibold))
        .padding(.leading, 14)
        .padding(.vertical, isStacked ? 10 : 0)
        .glassEffect(.regular, in: isStacked ? AnyShape(.rect(cornerRadius: MiniPlayer.cornerRadius)) : AnyShape(.capsule))
    }

    #if os(iOS)
    static let text = "Slide a lyric right to keep it"
    static let shortText = "Slide a lyric right to add it"
    #else
    static let text = "Control-click a lyric to add it to Kept Lines"
    static let shortText = "Control-click a lyric to add it"
    #endif
}

#if os(iOS)
/// A pull to the right, which leaves the lyrics to scroll up and down.
struct SidewaysPull: UIGestureRecognizerRepresentable {
    let space: NamedCoordinateSpace
    let began: (_ place: CGPoint) -> Void
    let moved: (_ distance: CGFloat, _ place: CGPoint) -> Void
    /// Whether it was let go of, rather than interrupted.
    let ended: (_ isDone: Bool) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        return pan
    }

    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        let place = context.converter.location(in: space)
        switch pan.state {
        case .began: began(place)
        case .changed: moved(pan.translation(in: pan.view).x, place)
        case .ended: ended(true)
        case .cancelled, .failed: ended(false)
        default: break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer else { return false }
            let velocity = pan.velocity(in: pan.view)
            return velocity.x > 0 && velocity.x > abs(velocity.y)
        }
    }
}

/// Hears of every touch, and leaves it to whatever it's on.
struct TouchWatcher: UIGestureRecognizerRepresentable {
    let changed: (_ isTouched: Bool) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> Watcher {
        let watcher = Watcher()
        watcher.cancelsTouchesInView = false
        watcher.delaysTouchesEnded = false
        watcher.delegate = context.coordinator
        watcher.changed = changed
        return watcher
    }

    func updateUIGestureRecognizer(_ watcher: Watcher, context: Context) { watcher.changed = changed }

    /// Never recognizes anything, and fails once the last finger is up.
    final class Watcher: UIGestureRecognizer {
        var changed: (Bool) -> Void = { _ in }
        private var isTouched = false {
            didSet { if isTouched != oldValue { changed(isTouched) } }
        }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) { isTouched = true }
        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { end(event) }
        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { end(event) }

        private func end(_ event: UIEvent) {
            let left = event.touches(for: self) ?? []
            if left.allSatisfy({ $0.phase == .ended || $0.phase == .cancelled }) { state = .failed }
        }

        override func reset() {
            super.reset()
            isTouched = false
        }

        override func canBePrevented(by other: UIGestureRecognizer) -> Bool { false }
        override func canPrevent(_ other: UIGestureRecognizer) -> Bool { false }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    }
}
#endif
