import SwiftUI

struct LyricsScrollView: View {
    let lines: [LyricLine]
    /// The lines being sung, as `PlaybackCoordinator.current` describes them: empty between
    /// lines, positioned at the next one.
    let current: Range<Int>
    /// The playback position, which only the instrumental dots watch.
    let clock: PlaybackClock
    /// A long intro or instrumental break being played through, shown as dots where its next
    /// line will be.
    var instrumentalBreak: InstrumentalBreak? = nil
    /// Romanized text by line id, shown under each line.
    var romanized: [Int: String] = [:]
    /// Translated text by line id, shown under each line.
    var translated: [Int: String] = [:]
    /// Lines whose translation is still coming, which show a shimmer instead.
    var translating: Set<Int> = []
    /// Called when a synced line is tapped; `nil` disables tapping.
    var onSelect: ((LyricLine) -> Void)?
    /// Source attribution shown after the last line.
    var footer: String?
    /// While paused, lines scrolled to stay clear until playback resumes.
    var isPlaying = true

    @Environment(\.isLargeLayout) private var isLarge
    /// VoiceOver reads the line its focus is on, and following the song would scroll that
    /// focus away, so the view stays put while it runs.
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    /// The user scrolled the lyrics to read them: every line shows clearly, and the view stops
    /// following the song until a few seconds after they let go.
    @State private var isBrowsing = false
    @State private var browsingEnd: Task<Void, Never>?
    /// Whether the user's finger is on the lyrics, so a resize doesn't move them under it.
    @State private var scrollPhase = ScrollPhase.idle
    @State private var position = ScrollPosition(idType: Int.self)
    /// The latest scroll offset, kept in a box so scrolling doesn't redraw the view every frame.
    @State private var offset = Offset()
    @State private var resizeGeneration = 0
    /// Bumped once a resize has settled, and once more a little later, to go back to the sung line.
    @State private var settledResizes = 0
    /// The lines on screen, kept in a box so scrolling doesn't redraw the view.
    @State private var visibleLines = VisibleLyricLines()

    private final class Offset {
        var y: CGFloat = 0
    }

    /// Keeps the sung line a little above center.
    private static let anchor = UnitPoint(x: 0.5, y: 0.38)
    /// The instrumental dots' id, kept apart from line ids, which start at 0.
    private static let dotsID = -1
    /// How long lines stay clear after the user stops scrolling, before the view returns to
    /// the sung line.
    private static let browsingLinger: Duration = .seconds(5)

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: isLarge ? 32 : 24) {
                    ForEach(rows) { row in
                        switch row {
                        case .dots(let instrumentalBreak):
                            InstrumentalDots(
                                instrumentalBreak: instrumentalBreak,
                                clock: clock,
                                isPlaying: isPlaying,
                                isLarge: isLarge
                            )
                            .id(Self.dotsID)
                            .transition(.opacity)
                        case .line(let index, let line):
                            let canSelect = line.isSynced && onSelect != nil
                            LyricLineView(
                                text: line.text,
                                romanized: romanized[line.id],
                                translated: translated[line.id],
                                isTranslating: translating.contains(line.id),
                                seed: line.id,
                                // Plain lyrics have no sung line, so every line shows clearly.
                                offset: line.isSynced ? distance(of: index) : 0,
                                isLarge: isLarge,
                                isBrowsing: isBrowsing
                            )
                            .id(line.id)
                            .onScrollVisibilityChange(threshold: 0.5) { visibleLines.update(line.id, isVisible: $0) }
                            // A row that a jump leaves behind goes away without a visibility change.
                            .onDisappear { visibleLines.update(line.id, isVisible: false) }
                            .contentShape(.rect)
                            .onTapGesture { select(line) }
                            // One element per line, read with its romanization and translation.
                            .accessibilityElement(children: .combine)
                            .accessibilityAddTraits(canSelect ? .isButton : [])
                            .accessibilityHint(canSelect ? "Plays from this line" : "")
                            .accessibilityAction { select(line) }
                        }
                    }

                    if let footer {
                        Text(footer)
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(.white.opacity(0.5))
                            .padding(.top, 24)
                    }
                }
                .padding(.horizontal, Self.lineInset(isLarge: isLarge))
                .padding(.vertical, 160)
                // The lines below slide to make room for the dots, and back once the break ends.
                .animation(.spring(response: 0.5, dampingFraction: 0.85), value: instrumentalBreak)
            }
            .scrollIndicators(.hidden)
            .mask(edgeFade)
            .onAppear { scroll(proxy, animated: false) }
            .onChange(of: current) { follow(proxy) }
            .onChange(of: instrumentalBreak) { follow(proxy) }
            .onChange(of: lines) {
                visibleLines.clear()
                stopBrowsing(proxy, animated: false)
            }
            // Romanization and translation change the lines' heights, which pushes the sung line
            // off its anchor (turning translation on while paused, say), so go back to it.
            .onChange(of: romanized) { follow(proxy) }
            .onChange(of: translated) { follow(proxy) }
            .onChange(of: translating) { follow(proxy) }
            .onScrollPhaseChange { _, phase in
                scrollPhase = phase
                // A finger on the lyrics takes over from a resize still putting back the line
                // being read, which would otherwise scroll them back once it settles.
                if LyricsResize.endsPendingResize(phase) {
                    resizeGeneration += 1
                    visibleLines.releaseReadingLine()
                }
                switch phase {
                case .interacting:
                    browsingEnd?.cancel()
                    withAnimation(.easeOut(duration: 0.25)) { isBrowsing = true }
                case .idle where isBrowsing && isPlaying:
                    scheduleBrowsingEnd(proxy)
                default:
                    break
                }
            }
            .onChange(of: isPlaying) {
                if isPlaying && isBrowsing {
                    scheduleBrowsingEnd(proxy)
                } else {
                    browsingEnd?.cancel()
                }
            }
            // Here rather than in the linger's task, which holds the view as it was when the
            // user let go, so this goes to the line sung now.
            .onChange(of: isBrowsing) {
                if !isBrowsing { follow(proxy) }
            }
            // Likewise, for the task that waits for a resize to settle.
            .onChange(of: settledResizes) { follow(proxy) }
            .scrollPosition($position)
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y } action: { _, y in
                offset.y = y
            }
            // A resize (the album art growing or shrinking, or rotation) keeps the scroll offset,
            // which would leave the sung line at an edge. Scrolling to the line can't fix that
            // mid-animation, since it measures the in-between size, so shift the offset by
            // what keeps the anchor's content at the anchor, gliding along with the resize.
            // Once it settles, scroll to the line itself, which only moves anything when a new
            // width rewrapped the lines. Mid-drag the lines stay under the user's finger instead.
            //
            // While the user reads, a new width (iPhone Duo folding or unfolding, which changes
            // the type size too) rewraps every line, and the shifted offset would land somewhere
            // unrelated, so the line they were reading goes back to the top instead, now and
            // again once the resize has settled. Further resizes put back the same one until they
            // scroll again.
            .onGeometryChange(for: CGSize.self) { $0.size } action: { old, new in
                guard old.height > 0, old != new, scrollPhase != .interacting else { return }
                resizeGeneration += 1
                let currentResize = resizeGeneration
                if LyricsResize.keepsReadingLine(isBrowsing: isBrowsing, old: old, new: new),
                   let line = visibleLines.holdReadingLine() {
                    proxy.scrollTo(line, anchor: LyricsResize.readingAnchor)
                    Task {
                        try? await Task.sleep(for: LyricsResize.settleDelay)
                        if LyricsResize.repeatsScroll(
                            sameResize: resizeGeneration == currentResize,
                            isBrowsing: isBrowsing,
                            scrollPhase: scrollPhase
                        ) {
                            proxy.scrollTo(line, anchor: LyricsResize.readingAnchor)
                        }
                    }
                    return
                }
                withAnimation(.artworkResize) {
                    position.scrollTo(y: max(0, offset.y + Self.anchor.y * (old.height - new.height)))
                }
                // Timed rather than in the animation's completion, which can come right away, before
                // the shifted offset has taken hold and wins over the line.
                Task {
                    for _ in 0..<LyricsResize.followRepeats {
                        try? await Task.sleep(for: LyricsResize.settleDelay)
                        guard resizeGeneration == currentResize else { return }
                        settledResizes += 1
                    }
                }
            }
        }
    }

    /// A row of the list: a line, or the instrumental dots before the line they lead into.
    private enum Row: Identifiable {
        case dots(InstrumentalBreak)
        case line(index: Int, LyricLine)

        /// The dots get a list id of their own, so scrolling to them works even before the lazy
        /// stack has built their row (a seek into a break far down the song, say).
        var id: Int {
            switch self {
            case .dots: LyricsScrollView.dotsID
            case .line(_, let line): line.id
            }
        }
    }

    private var rows: [Row] {
        var rows = lines.enumerated().map { Row.line(index: $0.offset, $0.element) }
        if let instrumentalBreak, lines.indices.contains(instrumentalBreak.nextIndex) {
            rows.insert(.dots(instrumentalBreak), at: instrumentalBreak.nextIndex)
        }
        return rows
    }

    /// Plain lyrics have no sung line to return to, so they stay wherever the user scrolls them.
    private var isSynced: Bool {
        lines.first?.isSynced ?? true
    }

    /// How far line `index` is from the sung lines: negative once sung, 0 while being sung,
    /// positive still to come. Between lines, the next one to be sung is 1.
    private func distance(of index: Int) -> Int {
        if index < current.lowerBound { return index - current.lowerBound }
        return current.contains(index) ? 0 : index - current.upperBound + 1
    }

    /// The line kept at the anchor: the first one being sung, or the next one between lines
    /// (the last line once they've all been sung).
    private var anchorIndex: Int {
        min(current.lowerBound, lines.count - 1)
    }

    /// Plays from `line`, when it's synced and playback can be controlled.
    private func select(_ line: LyricLine) {
        guard line.isSynced else { return }
        onSelect?(line)
    }

    /// Keeps the sung line in view, unless the user is reading elsewhere or VoiceOver is on.
    private func follow(_ proxy: ScrollViewProxy) {
        guard !isBrowsing, isSynced, !voiceOverEnabled else { return }
        scroll(proxy, animated: true)
    }

    private func scheduleBrowsingEnd(_ proxy: ScrollViewProxy) {
        guard isSynced else { return }
        browsingEnd?.cancel()
        browsingEnd = Task {
            try? await Task.sleep(for: Self.browsingLinger)
            guard !Task.isCancelled else { return }
            // `onChange(of: isBrowsing)` returns to the sung line, unless VoiceOver is on.
            withAnimation(.easeInOut(duration: 0.4)) { isBrowsing = false }
        }
    }

    /// Ends browsing and goes to the sung line, even under VoiceOver, for a new song's lyrics.
    private func stopBrowsing(_ proxy: ScrollViewProxy, animated: Bool) {
        browsingEnd?.cancel()
        withAnimation(.easeInOut(duration: 0.4)) { isBrowsing = false }
        scroll(proxy, animated: animated)
    }

    private func scroll(_ proxy: ScrollViewProxy, animated: Bool) {
        let id: Int
        if instrumentalBreak != nil {
            // The dots stand in for the next line until it starts.
            id = Self.dotsID
        } else {
            let index = anchorIndex
            guard lines.indices.contains(index) else { return }
            id = lines[index].id
        }
        if animated {
            withAnimation(.spring(response: 0.6, dampingFraction: 0.9)) {
                proxy.scrollTo(id, anchor: Self.anchor)
            }
        } else {
            proxy.scrollTo(id, anchor: Self.anchor)
        }
    }

    private var edgeFade: some View {
        LinearGradient(
            stops: [
                .init(color: .clear, location: 0),
                .init(color: .black, location: Self.topFadeEnd),
                .init(color: .black, location: 0.82),
                .init(color: .clear, location: 1)
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }
}

extension LyricsScrollView {
    /// How far down the list, as a share of its height, its top edge fades in; lines below it
    /// show fully.
    static let topFadeEnd: CGFloat = 0.14

    /// How far the lines sit inside the list's sides. Now Playing frames the lyrics this much
    /// wider than the column they line up with, and the queue that takes their place keeps
    /// its rows the same distance in, so both line up with the rest of the screen.
    static func lineInset(isLarge: Bool) -> CGFloat {
        isLarge ? 32 : 24
    }
}

/// The lyric lines at least half on screen, by id, so a resize that rewraps them can bring
/// back the one the user was reading.
final class VisibleLyricLines {
    private(set) var ids: Set<Int> = []

    func update(_ id: Int, isVisible: Bool) {
        if isVisible {
            ids.insert(id)
        } else {
            ids.remove(id)
        }
    }

    func clear() {
        ids.removeAll()
        readingLine = nil
    }

    /// The highest line on screen. Line ids count up from the first line.
    var topmost: Int? {
        ids.min()
    }

    /// The line resizes put back at the top, while the user hasn't scrolled since the first one.
    private(set) var readingLine: Int?

    /// The line for a resize to put back: the topmost, held from then on. Put back below the top
    /// fade, it has the line before it above it, so taking the topmost again at each step of a
    /// window being resized would walk back through the song a line at a time.
    func holdReadingLine() -> Int? {
        if readingLine == nil {
            readingLine = topmost
        }
        return readingLine
    }

    /// The user scrolled, so the next resize looks for the topmost line again.
    func releaseReadingLine() {
        readingLine = nil
    }
}

enum LyricsResize {
    /// How long a resize's animation takes to settle, after which the line being read is put
    /// back once more at its final size.
    static let settleDelay: Duration = .milliseconds(600)

    /// How many times, `settleDelay` apart, the view goes back to the sung line after a resize. One
    /// that's part of a spring, like the album art growing, still moves a little at the first, and
    /// the second puts right what that left off.
    static let followRepeats = 2

    /// A resize while the user reads that changes the width rewraps every line, so the line
    /// they were reading is put back at the top, rather than the offset shifted. A change of
    /// height alone, like the album art growing, keeps the lines as they are.
    static func keepsReadingLine(isBrowsing: Bool, old: CGSize, new: CGSize) -> Bool {
        isBrowsing && old.width != new.width
    }

    /// Where the line being read is put back: at the top, just below the top edge's fade, so
    /// it shows fully. At the very top it would sit in the fade, all but invisible.
    static let readingAnchor = UnitPoint(x: 0.5, y: LyricsScrollView.topFadeEnd)

    /// Whether a change of scroll phase means the user took over the lyrics, so a resize still
    /// waiting to put back the line they were reading shouldn't move them any more.
    static func endsPendingResize(_ phase: ScrollPhase) -> Bool {
        phase == .interacting
    }

    /// Whether the line being read goes back to the top again once the resize has settled.
    /// Not after another resize, which puts back its own line, nor once reading has ended and
    /// the view went back to the sung line, nor while a finger is on the lyrics.
    static func repeatsScroll(sameResize: Bool, isBrowsing: Bool, scrollPhase: ScrollPhase) -> Bool {
        sameResize && isBrowsing && scrollPhase == .idle
    }
}

private struct LyricLineView: View {
    let text: String
    let romanized: String?
    let translated: String?
    let isTranslating: Bool
    /// Varies the shimmer's length between lines.
    let seed: Int
    /// 0 for the line being sung, negative for sung lines, positive for upcoming ones.
    let offset: Int
    /// Bigger type for full-screen iPad.
    let isLarge: Bool
    /// The user is scrolling through the lyrics, so every line is sharp and easy to read.
    let isBrowsing: Bool

    @Environment(\.colorSchemeContrast) private var contrast

    private var look: LyricLineLook {
        LyricLineLook(offset: offset, isBrowsing: isBrowsing, increasedContrast: contrast == .increased)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(text)
                .font(isLarge ? .largeTitle.weight(.bold) : .title.weight(.bold))
            if let romanized {
                Text(romanized)
                    .font(isLarge ? .title2.weight(.semibold) : .title3.weight(.semibold))
                    .opacity(look.romanizedOpacity)
            }
            if let translated {
                Text(translated)
                    .font(isLarge ? .title2 : .title3)
                    .opacity(look.translatedOpacity)
                    .transition(.opacity.combined(with: .blurReplace))
            } else if isTranslating {
                TranslationShimmer(font: isLarge ? .title2 : .title3, seed: seed)
                    .opacity(offset == 0 ? 0.9 : 0.55)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.35), value: translated)
        .foregroundStyle(.white.opacity(look.opacity))
        .blur(radius: look.blur)
        .scaleEffect(offset == 0 ? 1 : 0.94, anchor: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(.spring(response: 0.5, dampingFraction: 0.85), value: offset)
    }
}

/// How far a lyric line steps back from the one being sung. With Increase Contrast, every line can
/// be read, and the sung one still stands out by its size and its full white.
struct LyricLineLook: Equatable {
    /// 0 for the line being sung, negative for sung lines, positive for upcoming ones.
    var offset: Int
    var isBrowsing: Bool
    var increasedContrast: Bool

    /// The white text's opacity.
    var opacity: Double {
        let isReadable = isBrowsing || increasedContrast
        return switch offset {
        case 0: 1
        case ..<0: isReadable ? 0.6 : 0.28
        default: isReadable ? 0.75 : 0.45
        }
    }

    /// The romanization's and the translation's, on top of the line's own.
    var romanizedOpacity: Double { BackdropShade.textOpacity(0.75, increasedContrast: increasedContrast) }
    var translatedOpacity: Double { BackdropShade.textOpacity(0.65, increasedContrast: increasedContrast) }

    var blur: CGFloat {
        offset == 0 || isBrowsing || increasedContrast ? 0 : min(CGFloat(abs(offset)) * 0.4, 1.6)
    }
}

/// Apple Music's dots for a long intro or instrumental break: they light up one after another as
/// it plays, breathing gently, and shrink away just before the next line starts.
private struct InstrumentalDots: View {
    let instrumentalBreak: InstrumentalBreak
    /// Watched here alone, so the lyrics around the dots don't redraw as it ticks.
    @ObservedObject var clock: PlaybackClock
    /// Paused, the dots hold still along with the song.
    let isPlaying: Bool
    let isLarge: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Follows the text size, like the lines around the dots.
    @ScaledMetric(relativeTo: .title) private var dotSize: CGFloat = 12

    /// The dots leave this long before the next line, so it doesn't arrive under them.
    private static let exitLead: TimeInterval = 0.5
    private static let breathPeriod: TimeInterval = 2.4

    var body: some View {
        // As tall as a line, so the dots sit where the next line will be.
        Text(verbatim: " ")
            .font(isLarge ? .largeTitle.weight(.bold) : .title.weight(.bold))
            .hidden()
            .overlay(alignment: .leading) {
                TimelineView(.animation(paused: reduceMotion || isEnding || !isPlaying)) { context in
                    dots
                        .scaleEffect(breath(at: context.date), anchor: .leading)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement()
            .accessibilityLabel("Instrumental")
    }

    private var dots: some View {
        let size = dotSize * (isLarge ? 1.35 : 1)
        return HStack(spacing: size * 0.75) {
            ForEach(0..<3, id: \.self) { index in
                Circle()
                    .fill(.white)
                    .frame(width: size, height: size)
                    .opacity(0.3 + 0.7 * fill(of: index))
            }
        }
        // Each tick of the clock eases in, rather than stepping five times a second.
        .animation(.linear(duration: 0.2), value: clock.progressMs)
        // With Reduce Motion they only fade.
        .scaleEffect(isEnding && !reduceMotion ? 0.2 : 1, anchor: .leading)
        .opacity(isEnding ? 0 : 1)
        .animation(.easeIn(duration: Self.exitLead), value: isEnding)
    }

    private var seconds: TimeInterval {
        Double(clock.progressMs) / 1000
    }

    private var isEnding: Bool {
        seconds >= instrumentalBreak.end - Self.exitLead
    }

    /// How lit dot `index` is, from 0 to 1. The break is split between the three, so the last
    /// one is fully lit as the dots leave.
    private func fill(of index: Int) -> Double {
        let length = max(0.001, instrumentalBreak.end - Self.exitLead - instrumentalBreak.start)
        let progress = (seconds - instrumentalBreak.start) / length
        return min(max(progress * 3 - Double(index), 0), 1)
    }

    /// A slow swell and shrink while the break plays; none while paused or with Reduce Motion.
    private func breath(at date: Date) -> CGFloat {
        guard isPlaying, !reduceMotion else { return 1 }
        let phase = date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: Self.breathPeriod) / Self.breathPeriod
        return 1 + 0.08 * CGFloat(sin(phase * 2 * .pi))
    }
}

/// Centered glass card for loading, empty, and error states. Where the lyrics have less height,
/// as under the enlarged art, or the text is large, it's the text in small type with its button,
/// which scrolls if it has to. In a low place, as beside the enlarged art on an iPhone, it's a
/// line or two with the button beside the text. It never covers the title and controls below.
struct LyricsStatusView: View {
    /// `nil` shows a spinner.
    let symbol: String?
    let text: String
    /// A button under the text, like Try Again after a failed load.
    var action: Action?

    struct Action {
        let title: String
        let perform: @MainActor () -> Void
    }

    var body: some View {
        ViewThatFits(in: .vertical) {
            card
            smallCard
                .modifier(SmallCardGlass())
            ScrollView {
                smallCard
            }
            .scrollBounceBehavior(.basedOnSize)
            // Its own ideal height is all of the text, which is what didn't fit.
            .frame(idealHeight: 100)
            .modifier(SmallCardGlass())
            row(lines: 2)
                .padding(.horizontal, 14)
                .padding(.vertical, 5)
                .glassEffect(.regular, in: .capsule)
            // Not even a capsule fits between the buttons and a title of two lines.
            row(lines: 1)
        }
        .foregroundStyle(.white.opacity(0.85))
        .padding(.horizontal, 24)
        // The place's size, even when nothing fits it, so the text can't spill over the title.
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
        .clipped()
    }

    private var card: some View {
        VStack(spacing: 14) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: 34, weight: .semibold))
            } else {
                ProgressView()
                    .controlSize(.large)
                    .tint(.white)
            }
            Text(text)
                .font(.headline)
                .multilineTextAlignment(.center)
            if let action {
                Button(action: action.perform) {
                    Text(action.title)
                        .font(.subheadline.weight(.semibold))
                }
                .buttonStyle(.glass)
            }
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 24)
        .frame(maxWidth: 340)
        .glassEffect(.regular, in: .rect(cornerRadius: 28))
        // Room for the glass's edge.
        .padding(.vertical, 8)
    }

    /// The card in small type, without its symbol.
    private var smallCard: some View {
        VStack(spacing: 8) {
            Text(text)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if let action {
                Button(action: action.perform) {
                    Text(action.title)
                }
                .buttonStyle(.glass)
            } else if symbol == nil {
                ProgressView()
                    .controlSize(.small)
                    .tint(.white)
            }
        }
        .font(.footnote.weight(.semibold))
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }

    private struct SmallCardGlass: ViewModifier {
        func body(content: Content) -> some View {
            content
                .frame(maxWidth: 340)
                .clipShape(.rect(cornerRadius: 22))
                .glassEffect(.regular, in: .rect(cornerRadius: 22))
                // Room for the glass's edge.
                .padding(.vertical, 4)
        }
    }

    /// The card's pieces side by side, in small type.
    private func row(lines: Int) -> some View {
        HStack(spacing: 10) {
            if let symbol {
                Image(systemName: symbol)
            } else {
                ProgressView()
                    .controlSize(.small)
                    .tint(.white)
            }
            Text(text)
                .lineLimit(lines)
            if let action {
                Button(action: action.perform) {
                    Text(action.title)
                        .fixedSize()
                        .padding(.horizontal, 10)
                        .padding(.vertical, 2)
                        .background(.white.opacity(0.2), in: .capsule)
                        // Easier to hit than it looks, without making the row any taller.
                        .padding(8)
                        .contentShape(.rect)
                        .padding(-8)
                }
                .buttonStyle(.plain)
            }
        }
        .font(.footnote.weight(.semibold))
    }
}
