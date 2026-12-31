import Combine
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
    /// The song's position is being dragged, and the lyrics go along even if they were being read.
    var isScrubbing = false
    /// The song, whose lines can be kept.
    var track: Track? = nil
    /// The controls under the lyrics have gone for now, and the lyrics go on down to the foot of the screen.
    /// They reach down there all the time, as their safe area says, but fade out before the controls.
    var hasControlsAway = false
    /// Brings those back.
    var bringControls: () -> Void = {}
    /// A line is pulled far enough to be kept, or no longer. The controls make way for the ones after it.
    var onPull: (Bool) -> Void = { _ in }
    /// The tip about keeping lines comes up, with buttons, and goes.
    var onTip: (Bool) -> Void = { _ in }
    /// The lyrics are on the screen, for a tip about them to show.
    var offersTips = false
    /// Where the line being sung is on the screen, for the mini player's to turn into (`CoverFlight`);
    /// nil while something covers it.
    var flight: Flight? = nil

    struct Flight: Equatable {
        let space: CoordinateSpace
        let offset: CGSize
    }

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
    #if os(macOS)
    @State private var glide = ScrollGlide()
    #endif
    @State private var resizeGeneration = 0
    /// Bumped once a resize has settled, and once more a little later, to go back to the sung line.
    @State private var settledResizes = 0
    /// The lines on screen, kept in a box so scrolling doesn't redraw the view.
    @State private var visibleLines = VisibleLyricLines()
    @State private var hold = LyricHold()
    /// What the rows act on, as of the last update: a row that hasn't changed keeps its older closures.
    @State private var latest = Latest()
    /// What was being sung as a line was taken hold of, or as the player set off for the mini player. The
    /// lyrics stay as they were until that's over.
    @State private var held: Held?
    /// One more each time that's over.
    @State private var releases = 0
    @State private var pointingOut: Task<Void, Never>?
    @Environment(CoverFlight.self) private var playerFlight: CoverFlight?
    @State private var showsHint = false
    @ObservedObject private var playService = PlayService.shared
    @AppStorage("lyrics.knowsKeeping") private var knowsKeeping = false
    @Environment(NowPlayingArtwork.self) private var artwork: NowPlayingArtwork?
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var type
    @ScaledMetric(relativeTo: .subheadline) private var largeNotice: CGFloat = 88

    private struct Held {
        let lines: Range<Int>
        let instrumentalBreak: InstrumentalBreak?
    }

    private var isHeld: Bool { hold.isBusy || playerFlight?.isMoving == true }

    /// The lines shown as being sung.
    private var shown: Range<Int> { held?.lines ?? current }

    private static let space = NamedCoordinateSpace.named("lyrics")

    /// Which part of the lyrics shows.
    private struct Room: Equatable {
        let y: CGFloat
        let height: CGFloat
    }

    private final class Offset {
        var y: CGFloat = 0
        /// How much of the lyrics shows.
        var height: CGFloat = 0
        /// When the lyrics last went to another line. Nothing shows it, so it's not for the view to hear of.
        var lastScroll = ContinuousClock.now
    }

    /// What the lyrics follow, together, as the lines make room for the one while the list goes to the other.
    private struct Sung: Equatable {
        let lines: Range<Int>
        let instrumentalBreak: InstrumentalBreak?
    }

    private final class Latest {
        private(set) var anchorIndex = 0
        private(set) var hasControlsAway = false
        private(set) var bringControls: () -> Void = {}
        private(set) var onSelect: ((LyricLine) -> Void)?

        func update(
            anchorIndex: Int, hasControlsAway: Bool, bringControls: @escaping () -> Void, onSelect: ((LyricLine) -> Void)?
        ) {
            self.anchorIndex = anchorIndex
            self.hasControlsAway = hasControlsAway
            self.bringControls = bringControls
            self.onSelect = onSelect
        }

        func select(_ line: LyricLine) {
            // With the controls away, a tap is for them, wherever it is.
            if hasControlsAway { return bringControls() }
            if line.isSynced { onSelect?(line) }
        }
    }

    /// Keeps the sung line in the upper third, with the one before it in sight above.
    private var anchor: UnitPoint { UnitPoint(x: 0.5, y: isLow ? 0.37 : 0.3) }
    /// There's little height for them, as on a closed iPhone Duo, whose upper third is one line.
    @State private var isLow = false
    /// Until when the lines are still finding their places at a new width.
    @State private var rewrapsUntil = ContinuousClock.now
    /// One more each time the line that's kept in view has to be gone back to meanwhile.
    @State private var moves = 0
    /// The instrumental dots' id, kept apart from line ids, which start at 0.
    private static let dotsID = -1

    /// Where a line is, to scroll to. Not the line itself, whose menu takes it out of the list, and gives it
    /// back only some time after closing.
    private struct Spot: Hashable {
        let line: Int
    }

    /// How long lines stay clear after the user stops scrolling, before the view returns to
    /// the sung line.
    private static let browsingLinger: Duration = .seconds(5)

    var body: some View {
        let verseStarts = Self.verseStarts(in: lines), verseGap: CGFloat = isLarge ? 30 : 22
        let tracksFlight = playerFlight != nil
        let activeFlight = tracksFlight ? flight : nil
        // Looked up here, once, and not by every row for itself.
        let kept = keptRows, pulled = hold.pulled
        let _ = latest.update(anchorIndex: anchorIndex, hasControlsAway: hasControlsAway, bringControls: bringControls, onSelect: onSelect)
        let _ = hold.song = lines
        // An unchanged row can keep these closures for the whole song. Capture only what they
        // use, so they don't also keep every earlier dictionary of translations alive.
        let actions = latest
        let place = placeLine
        ScrollViewReader { proxy in
            ScrollView {
                // All of them at once, or the ones far off would have no place to go to as the song is
                // scrubbed.
                VStack(alignment: .leading, spacing: isLarge ? 16 : 13) {
                    ForEach(rows) { row in
                        switch row {
                        case .dots(let instrumentalBreak):
                            InstrumentalDots(
                                instrumentalBreak: instrumentalBreak,
                                clock: clock,
                                isPlaying: isPlaying,
                                isLarge: isLarge
                            )
                            .id(Spot(line: Self.dotsID))
                            .padding(.top, verseStarts.contains(instrumentalBreak.nextIndex) ? verseGap : 0)
                            .transition(.opacity)
                        case .line(let index, let line):
                            let canSelect = line.isSynced && onSelect != nil
                            // Plain lyrics have no sung line, so every line shows clearly.
                            // Further off they're all alike, and needn't be drawn again for every line.
                            let offset = line.isSynced ? min(max(distance(of: index), -2), 3) : 0
                            LyricRow(
                                values: .init(
                                    index: index,
                                    line: line,
                                    track: track,
                                    romanized: romanized[line.id],
                                    translated: translated[line.id],
                                    isTranslating: translating.contains(line.id),
                                    offset: offset,
                                    isLarge: isLarge,
                                    isBrowsing: isBrowsing,
                                    isScrubbing: isScrubbing,
                                    isPulled: pulled?.contains(index) == true,
                                    isKept: kept.contains(index),
                                    isInSight: isInSight(offset: offset, isSynced: line.isSynced),
                                    canSelect: canSelect,
                                    tracksFlight: tracksFlight,
                                    flight: line.isSynced && index == shown.first && !isBrowsing ? activeFlight : nil
                                ),
                                space: Self.space,
                                hold: hold,
                                visibleLines: visibleLines,
                                select: { actions.select(line) },
                                place: { place(index, line.id, $0) }
                            )
                            .equatable()
                            .background { Color.clear.id(Spot(line: line.id)) }
                            .padding(.top, verseStarts.contains(index) && shownBreak?.nextIndex != index ? verseGap : 0)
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
                .background {
                    #if os(macOS)
                    ScrollGlideAnchor(glide: glide)
                    #endif
                    PullBand(hold: hold)
                    KeptMarks(
                        marks: marks(of: kept), hold: hold, scale: LyricLineView.scale(isLarge: isLarge),
                        animation: LyricLineView.animation(isScrubbing: isScrubbing)
                    )
                    // Words on their way here would cross the mark beside their place.
                    .animation(.easeOut(duration: 0.25)) { $0.opacity(playerFlight?.isBringingQuote == true ? 0 : 1) }
                }
                .coordinateSpace(Self.space)
                #if os(iOS)
                .contentShape(.rect)
                .onTapGesture(perform: bringControls)
                .gesture(SidewaysPull(space: Self.space, began: beginPull, moved: { hold.move($0, to: $1.y) }, ended: endPull))
                .sensoryFeedback(.impact(weight: .medium), trigger: hold.isSet) { $1 }
                .sensoryFeedback(.selection, trigger: hold.pulled?.upperBound) { $0 != nil && $1 != nil }
                #endif
                // The lines below slide to make room for the dots, and back once the break ends.
                .animation(.spring(response: 0.5, dampingFraction: 0.85), value: shownBreak)
            }
            .scrollIndicators(.hidden)
            .mask(alignment: .top) { edgeFade }
            // What sliding a line does, while it does it, in the place of the tip that says to.
            .overlay(alignment: .bottomLeading) {
                ZStack(alignment: .bottomLeading) {
                    if showsHint, !hasMessage, pullNote == nil {
                        KeepHint(keep: keepsShown ? keepShown : nil) { knowsKeeping = true }
                            .transition(reduceMotion ? .opacity : .offset(y: 10).combined(with: .opacity))
                    }
                }
                .padding(.leading, Self.lineInset(isLarge: isLarge) - 6)
                .padding(.bottom, 14)
                .animation(.easeOut(duration: 0.18), value: pullNote == nil)
            }
            .overlay(alignment: .bottomLeading) {
                ZStack(alignment: .bottomLeading) {
                    if let pullNote { KeepNote(text: pullNote).transition(.opacity) }
                }
                .padding(.leading, Self.lineInset(isLarge: isLarge) - 6)
                .padding(.bottom, 14)
                // Once the controls have left, and gone before the message about what it did.
                .animation(pullNote == nil ? .easeOut(duration: 0.08) : .easeOut(duration: 0.18).delay(0.15), value: pullNote)
                .modifier(AtFootOfScreen())
            }
            .onChange(of: hold.isSet && !hold.isShowingHow) { onPull($1) }
            .onDisappear { onPull(false) }
            .onChange(of: showsHint) { onTip($1) }
            .onDisappear { onTip(false) }
            .modifier(tips)
            .onChange(of: arrival, initial: true) {
                guard let arrival, let line = KeptLines.shared.arriving else { return }
                KeptLines.shared.arriving = nil
                pointingOut?.cancel()
                let place = arrival...min(arrival + line.parts.count - 1, lines.count - 1)
                // In its own time, however soon the next line is sung.
                pointingOut = Task {
                    // The player is on its way up, with the mini player's line.
                    try? await Task.sleep(for: .seconds(0.6))
                    guard !Task.isCancelled else { return }
                    await hold.pointOut(place)
                }
            }
            .onChange(of: isHeld) {
                guard !isHeld else {
                    if held == nil { held = Held(lines: current, instrumentalBreak: instrumentalBreak) }
                    return
                }
                // Once a kept line is let go of, a moment to see what became of it, and on to the line
                // that's sung by now.
                Task {
                    try? await Task.sleep(for: .seconds(0.45))
                    guard !isHeld else { return }
                    held = nil
                    releases += 1
                }
            }
            // Apart, since what's being sung may have changed in that moment.
            .onChange(of: releases) { follow(proxy, .smooth(duration: 0.85)) }
            .onAppear { scroll(proxy, animated: false) }
            .onChange(of: Sung(lines: current, instrumentalBreak: shownBreak)) { old, new in
                follow(proxy, glides: old.instrumentalBreak == new.instrumentalBreak)
            }
            .onChange(of: lines) {
                #if os(macOS)
                glide.stop()
                #endif
                held = nil
                pointingOut?.cancel()
                visibleLines.clear()
                hold.frames = [:]
                stopBrowsing(proxy, animated: false)
            }
            // Romanization and translation change the lines' heights, which pushes the sung line
            // off its anchor (turning translation on while paused, say), so go back to it.
            .onChange(of: romanized) { follow(proxy) }
            .onChange(of: translated) { follow(proxy) }
            .onChange(of: translating) { follow(proxy) }
            .onScrollPhaseChange { _, phase in
                scrollPhase = phase
                #if os(macOS)
                if phase == .interacting { glide.settle() }
                #endif
                // A finger on the lyrics takes over from a resize still putting back the line
                // being read, which would otherwise scroll them back once it settles.
                if LyricsResize.endsPendingResize(phase) {
                    resizeGeneration += 1
                    rewrapsUntil = .now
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
                    // With a finger on them still, once that's gone.
                    if scrollPhase == .idle { scheduleBrowsingEnd(proxy) }
                } else {
                    browsingEnd?.cancel()
                }
            }
            .onChange(of: isScrubbing) {
                if isScrubbing, isBrowsing { stopBrowsing(proxy, animated: true) }
            }
            // Here rather than in the linger's task, which holds the view as it was when the
            // user let go, so this goes to the line sung now.
            .onChange(of: isBrowsing) {
                if !isBrowsing { follow(proxy) }
            }
            // Likewise, for the task that waits for a resize to settle.
            .onChange(of: settledResizes) { follow(proxy) }
            .onChange(of: moves) { stay(proxy) }
            .onChange(of: isLow) { if !isRewrapping { follow(proxy) } }
            .scrollPosition($position)
            .onScrollGeometryChange(for: Room.self) { Room(y: $0.contentOffset.y, height: $0.containerSize.height) } action: { old, new in
                offset.y = new.y
                offset.height = new.height
                // On its way to a new size.
                if old.height != new.height, isRewrapping { moves += 1 }
            }
            // A change in height alone keeps the scroll offset, which would leave the sung line at an
            // edge, so the list glides to where it is at its place, along with the album art. A change in
            // width rewraps the lines, in steps if it's animated, and at each the sung line is somewhere
            // else: `place` has the list go straight back to it. Mid-drag the lines stay under the user's
            // finger instead.
            //
            // While the user reads, a new width (iPhone Duo folding or unfolding, which changes
            // the type size too) rewraps every line, and the shifted offset would land somewhere
            // unrelated, so the line they were reading goes back to the top instead, now and
            // again once the resize has settled. Further resizes put back the same one until they
            // scroll again.
            .onGeometryChange(for: CGSize.self) { $0.size } action: { old, new in
                isLow = new.height < 440
                guard old.height > 0, old != new, scrollPhase != .interacting else { return }
                resizeGeneration += 1
                let currentResize = resizeGeneration
                if old.width != new.width { rewrapsUntil = .now + LyricsResize.settleDelay * LyricsResize.followRepeats }
                if LyricsResize.keepsReadingLine(isBrowsing: isBrowsing, old: old, new: new),
                   let line = visibleLines.holdReadingLine() {
                    proxy.scrollTo(Spot(line: line), anchor: LyricsResize.readingAnchor)
                    Task {
                        try? await Task.sleep(for: LyricsResize.settleDelay)
                        if LyricsResize.repeatsScroll(
                            sameResize: resizeGeneration == currentResize,
                            isBrowsing: isBrowsing,
                            scrollPhase: scrollPhase
                        ) {
                            proxy.scrollTo(Spot(line: line), anchor: LyricsResize.readingAnchor)
                        }
                    }
                    return
                }
                if isRewrapping, canFollow {
                    scroll(proxy, animated: false)
                } else {
                    withAnimation(.artworkResize) {
                        position.scrollTo(y: max(0, rest(in: new.height) ?? offset.y + anchor.y * (old.height - new.height)))
                    }
                }
                // The animation can report completion before the scroll view has applied the resize.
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

        /// The dots get a list id of their own, to be scrolled to.
        var id: Int {
            switch self {
            case .dots: LyricsScrollView.dotsID
            case .line(_, let line): line.id
            }
        }
    }

    private var rows: [Row] {
        var rows = lines.enumerated().map { Row.line(index: $0.offset, $0.element) }
        if let shownBreak, lines.indices.contains(shownBreak.nextIndex) {
            rows.insert(.dots(shownBreak), at: shownBreak.nextIndex)
        }
        return rows
    }

    /// None while the lyrics go by under a finger: the dots would come and go between the lines.
    private var shownBreak: InstrumentalBreak? {
        if let held { return held.instrumentalBreak }
        return isScrubbing ? nil : instrumentalBreak
    }

    /// Plain lyrics have no sung line to return to, so they stay wherever the user scrolls them.
    private var isSynced: Bool {
        lines.first?.isSynced ?? true
    }

    /// How far line `index` is from the sung lines: negative once sung, 0 while being sung,
    /// positive still to come. Between lines, the next one to be sung is 1.
    private func distance(of index: Int) -> Int {
        // Under a finger there's always a line lit: between two, the one that comes next.
        if isScrubbing, shown.isEmpty { return index - anchorIndex }
        if index < shown.lowerBound { return index - shown.lowerBound }
        return shown.contains(index) ? 0 : index - shown.upperBound + 1
    }

    /// Those sung a while ago are gone, and leave taps to what's behind them.
    private func isInSight(_ index: Int) -> Bool {
        let isSynced = lines[index].isSynced
        guard isSynced else { return true }
        return isInSight(offset: min(max(distance(of: index), -2), 3), isSynced: isSynced)
    }

    private func isInSight(offset: Int, isSynced: Bool) -> Bool {
        guard isSynced else { return true }
        return LyricLineLook(
            offset: offset, isBrowsing: isBrowsing, isScrubbing: isScrubbing, increasedContrast: contrast == .increased
        ).opacity > 0
    }

    /// The line kept at the anchor: the first one being sung, or the next one between lines
    /// (the last line once they've all been sung).
    private var anchorIndex: Int {
        min(shown.lowerBound, lines.count - 1)
    }

    /// The first lines of the verses after the first one: the lyrics mark where the line before them ends.
    /// None where that's marked for so many that it can't be verses.
    static func verseStarts(in lines: [LyricLine]) -> Set<Int> {
        let starts = lines.indices.dropFirst().filter { index in
            lines[index - 1].endTime.map { lines[index].time > $0 } ?? false
        }
        return starts.count * 3 > lines.count ? [] : Set(starts)
    }

    /// Which of the lines are kept.
    private var keptRows: Set<Int> {
        guard let track else { return [] }
        return Set(lines.indices.filter { KeptLines.shared.isKept(lines[$0].text, of: track) })
    }

    /// Where the words start that are kept, or on their way to that.
    private func marks(of keptRows: Set<Int>) -> [KeptMarks.Mark] {
        guard let track else { return [] }
        let kept = KeptLines.shared
        return lines.indices.compactMap { index in
            let line = lines[index]
            let isKept = keptRows.contains(index)
            let isPulled = hold.pulled?.contains(index) == true
            // Kept already, it loses it.
            guard isPulled && hold.isSet ? !isKept || hold.pulled?.count != 1 : isKept else { return nil }
            // One for those kept together.
            let goesOn = isPulled && hold.isSet ? index != hold.pulled?.lowerBound
                : !kept.isFirst(line.text, of: track) && index > 0
                    && keptRows.contains(index - 1) && !kept.isLast(lines[index - 1].text, of: track)
            if goesOn { return nil }
            let offset = line.isSynced ? min(max(distance(of: index), -2), 3) : 0
            let look = LyricLineLook(
                offset: offset, isBrowsing: isBrowsing, isScrubbing: isScrubbing, increasedContrast: contrast == .increased
            )
            return .init(
                index: index, offset: offset, opacity: isPulled ? 1 : look.markOpacity * (hold.pulled == nil ? 1 : 0.4),
                isInTheWay: offset <= 0 && !isBrowsing
            )
        }
    }

    /// What letting go of the lines pulled aside will do.
    private var pullNote: String? {
        guard hold.isSet, !hold.isShowingHow, let pulled = hold.pulled, let track, lines.indices.contains(pulled.lowerBound) else { return nil }
        if pulled.count > 1 { return "Let go to keep \(pulled.count) lines" }
        return KeptLines.shared.isKept(lines[pulled.lowerBound].text, of: track)
            ? "Let go to remove, or slide down for more" : "Let go to keep, or slide down for more"
    }

    /// One of playback's is where the notes are.
    private var hasMessage: Bool { playService.errorMessage != nil || playService.confirmation != nil }

    /// Where the line is that was played from its own page, once the song has got there.
    private var arrival: Int? {
        guard offersTips, let line = KeptLines.shared.arriving, line.trackURI == track?.playURI else { return nil }
        return current.first { lines.indices.contains($0) && lines[$0].text == line.parts.first }
    }

    private var needsHint: Bool {
        offersTips && track != nil && isSynced && !knowsKeeping && KeptLines.shared.lines.isEmpty
    }

    private var tips: LyricTips {
        LyricTips(
            isNeeded: needsHint, line: isBrowsing ? nil : shown.first, offers: keepsShown, hold: hold, isShown: $showsHint
        )
    }

    /// There's a line being sung to keep from the tip about it.
    private var keepsShown: Bool {
        track != nil && shown.first.map { lines.indices.contains($0) && lines[$0] != .instrumental } == true
    }

    private func keepShown() {
        guard let track, let index = shown.first, lines.indices.contains(index) else { return }
        KeepsLine.keep(index...index, in: lines, of: track, look: artwork)
    }

    private func beginPull(at place: CGPoint) {
        guard track != nil, let index = hold.line(at: place.y), lines.indices.contains(index), lines[index] != .instrumental,
              // Not from the credits, or the room under them.
              hold.frames[index]?.insetBy(dx: 0, dy: -16).contains(CGPoint(x: hold.frames[index]?.midX ?? 0, y: place.y)) == true,
              isInSight(index)
        else { return }
        hold.begin(index)
    }

    /// Kept already, it's let go of.
    private func endPull(isDone: Bool) {
        if isDone, hold.isSet, let pulled = hold.pulled, let track, lines.indices.contains(pulled.upperBound) {
            if pulled.count == 1, KeptLines.shared.isKept(lines[pulled.lowerBound].text, of: track) {
                KeepsLine.remove(lines[pulled.lowerBound], of: track, in: lines)
            } else {
                KeepsLine.keep(pulled, in: lines, of: track, look: artwork)
            }
        }
        if hold.pulled != nil { hold.end() }
    }

    private var isRewrapping: Bool { .now < rewrapsUntil }

    /// `frame` is among the other lines. Read the bindings at the time of the move.
    private var placeLine: (Int, LyricLine.ID, CGRect) -> Void {
        { [hold, latest, visibleLines, until = $rewrapsUntil, browsing = $isBrowsing, moves = $moves] index, id, frame in
            let hasMoved = hold.frames[index]?.minY != frame.minY
            hold.frames[index] = frame
            guard hasMoved, .now < until.wrappedValue else { return }
            if browsing.wrappedValue ? id == visibleLines.readingLine : index == latest.anchorIndex { moves.wrappedValue += 1 }
        }
    }

    /// Goes straight back to the line that's kept in view.
    private func stay(_ proxy: ScrollViewProxy) {
        if isBrowsing, let line = visibleLines.readingLine {
            proxy.scrollTo(Spot(line: line), anchor: LyricsResize.readingAnchor)
        } else if canFollow {
            scroll(proxy, animated: false)
        }
    }

    /// The scroll offset that has the sung line at its place.
    private func rest(in height: CGFloat) -> CGFloat? {
        guard canFollow, shownBreak == nil, let line = hold.frames[anchorIndex] else { return nil }
        return line.minY + anchor.y * (line.height - height)
    }

    private var canFollow: Bool {
        !isBrowsing && isSynced && !voiceOverEnabled && !isHeld && held == nil
    }

    /// Keeps the sung line in view, unless the user is reading elsewhere or VoiceOver is on.
    /// `glides` while no line changes its height or makes room for another.
    private func follow(_ proxy: ScrollViewProxy, glides: Bool = false, _ animation: Animation? = nil) {
        guard canFollow else { return }
        // A line on its way here with the player has to have a place to go to by then.
        scroll(proxy, animated: playerFlight?.quote == nil, glides: glides, animation)
    }

    #if os(macOS)
    /// How far it is to the sung line, if that's near: from further off, the lines on the way would be missing.
    private var glideDistance: CGFloat? {
        guard glide.isReady, scrollPhase == .idle, !isScrubbing, !isRewrapping, let rest = rest(in: offset.height) else { return nil }
        let distance = rest - offset.y
        return abs(distance) > 1 && abs(distance) < offset.height / 2 ? distance : nil
    }
    #endif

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

    private func scroll(_ proxy: ScrollViewProxy, animated: Bool, glides: Bool = false, _ animation: Animation? = nil) {
        let id: Int
        if shownBreak != nil {
            // The dots stand in for the next line until it starts.
            id = Self.dotsID
        } else {
            let index = anchorIndex
            guard lines.indices.contains(index) else { return }
            id = lines[index].id
        }
        #if os(macOS)
        if animated, glides, let glideDistance {
            offset.lastScroll = .now
            return glide.jump(by: glideDistance, Spring(response: 0.6, dampingRatio: 0.9)) { proxy.scrollTo(Spot(line: id), anchor: anchor) }
        }
        // It would hold the lines back from where they're going.
        if isScrubbing { glide.settle() } else if !animated { glide.stop() }
        #endif
        if animated {
            // Under a finger they keep up with it, and with a quick one that takes all but jumping: slower, the
            // line that's there would still be below the screen when the next one is.
            let isQuick = isScrubbing && offset.lastScroll.duration(to: .now) < .seconds(0.15)
            offset.lastScroll = .now
            withAnimation(animation ?? (isQuick ? .linear(duration: 0.05) : isScrubbing ? .smooth(duration: 0.2) : .spring(response: 0.6, dampingFraction: 0.9))) {
                proxy.scrollTo(Spot(line: id), anchor: anchor)
            }
        } else {
            proxy.scrollTo(Spot(line: id), anchor: anchor)
        }
    }

    private var edgeFade: some View {
        GeometryReader { geo in
            // Down to the foot of the screen, under the controls.
            let height = max(geo.size.height + geo.safeAreaInsets.bottom, 1)
            let foot = hasControlsAway ? 48 : geo.safeAreaInsets.bottom
            // One line's height, however tall the list is, and gone just before the controls, or it
            // would leave the tops of letters there.
            // And above the tip, while it's there. Its buttons go under its words where those are large.
            let hasNotice = showsHint || hasMessage || pullNote != nil
            let end = max(0.3, 1 - (foot + (!hasNotice ? 8 : type.isAccessibilitySize ? largeNotice : 88)) / height)
            // Where there's little height, the line before goes up close to the song's name.
            let isLow = Self.topFadeEnd * height < 60
            // Beside a large cover on a phone there's room for only the sung line, which stays clear.
            let sung = anchor.y * max(height - 44, 0)
            LinearGradient(
                stops: [
                    .init(color: .clear, location: isLow ? min(14, sung / 2) / height : 0),
                    .init(color: .black, location: isLow ? min(74, sung) / height : Self.topFadeEnd),
                    .init(color: .black, location: max(0.2, end - 96 / height, hasNotice ? 0 : min((sung + 44) / height, end))),
                    .init(color: .clear, location: end)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: height)
            // Never over the controls, on their way out or back.
            .animation(hasControlsAway ? .smooth(duration: 0.6).delay(0.16) : .smooth(duration: 0.22), value: hasControlsAway)
        }
    }
}

/// Shows the tip about keeping lines, and how it's done on the one being sung.
private struct LyricTips: ViewModifier {
    let isNeeded: Bool
    /// Being sung, with the lyrics following it.
    let line: Int?
    /// It can be kept from the tip.
    let offers: Bool
    let hold: LyricHold
    @Binding var isShown: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Which one the tip's "This" is.
    private var offered: Int? { isShown && offers ? line : nil }

    func body(content: Content) -> some View {
        content
            .task(id: isNeeded) {
                guard isNeeded else { return show(false) }
                try? await Task.sleep(for: .seconds(1.2))
                guard !Task.isCancelled else { return }
                withAnimation(.smooth(duration: 0.45)) { isShown = true }
                #if os(iOS)
                if !reduceMotion, let line { await hold.demonstrate(on: line) }
                #endif
                // Said once, it's in the way. It comes back with the player, until a line is kept.
                try? await Task.sleep(for: .seconds(9))
                if !Task.isCancelled { show(false) }
            }
            .onChange(of: offered) { _, line in
                withAnimation(.smooth(duration: 0.35)) { hold.offered = line }
            }
    }

    private func show(_ isShown: Bool) {
        withAnimation(.smooth(duration: 0.3)) { self.isShown = isShown }
    }
}

/// Puts a note at the foot of the lyrics down where the controls were, while those are away.
struct AtFootOfScreen: ViewModifier {
    @State private var room: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .offset(y: max(room - 44, 0))
            .onGeometryChange(for: CGFloat.self, of: { $0.safeAreaInsets.bottom }) { room = $0 }
    }
}

extension LyricsScrollView {
    /// How far down the list, as a share of its height, its top edge fades in; lines below it
    /// show fully.
    static let topFadeEnd: CGFloat = 0.08

    /// How far the lines sit inside the list's sides. Now Playing frames the lyrics this much
    /// wider than the column they line up with, and the queue that takes their place keeps
    /// its rows the same distance in, so both line up with the rest of the screen.
    static func lineInset(isLarge: Bool) -> CGFloat {
        isLarge ? 32 : PlayerStyle.playerInset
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

/// A line and all that can be done with it. As the song goes from line to line only the few whose look
/// changes are built again, not every one in it.
struct LyricRow: View, Equatable {
    /// All that a row shows. Anything it comes to depend on belongs here, or it won't be updated.
    struct Values: Equatable {
        var index: Int
        var line: LyricLine
        var track: Track?
        var romanized: String?
        var translated: String?
        var isTranslating = false
        var offset: Int
        var isLarge = false
        var isBrowsing = false
        var isScrubbing = false
        var isPulled = false
        var isKept = false
        var isInSight = true
        var canSelect = false
        var tracksFlight = false
        var flight: LyricsScrollView.Flight?
    }

    let values: Values
    let space: NamedCoordinateSpace
    let hold: LyricHold
    let visibleLines: VisibleLyricLines
    /// These may be from an earlier update than the last.
    let select: () -> Void
    let place: (CGRect) -> Void

    /// On the iPhone that's up to `PulledLine`.
    private var takesClicks: Bool {
        #if os(macOS)
        values.isInSight
        #else
        true
        #endif
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.values == rhs.values && lhs.hold === rhs.hold && lhs.visibleLines === rhs.visibleLines
    }

    var body: some View {
        let line = values.line
        let text = line.text.typeset
        LyricLineView(
            text: text,
            romanized: values.romanized,
            translated: values.translated,
            isTranslating: values.isTranslating,
            seed: line.id,
            offset: values.offset,
            isLarge: values.isLarge,
            isBrowsing: values.isBrowsing,
            isScrubbing: values.isScrubbing,
            isPulled: values.isPulled,
            isKept: values.isKept,
            tracksFlight: values.tracksFlight,
            flight: values.flight
        )
        .onScrollVisibilityChange(threshold: 0.5) { visibleLines.update(line.id, isVisible: $0) }
        // A row that a jump leaves behind goes away without a visibility change.
        .onDisappear { visibleLines.update(line.id, isVisible: false) }
        .contentShape(LineRoom(isThere: takesClicks))
        .onTapGesture { select() }
        // One element per line, read with its romanization and translation.
        #if os(macOS)
        // Its words are in a view of their own, which these don't reach into.
        .accessibilityElement()
        .accessibilityLabel(
            [text, values.romanized, values.translated ?? (values.isTranslating ? "Translating" : nil)]
                .compactMap(\.self).filter { !$0.isEmpty }.joined(separator: ", ")
        )
        #else
        .accessibilityElement(children: .combine)
        #endif
        .accessibilityValue(values.isKept ? "Kept" : "")
        .accessibilityAddTraits(values.canSelect ? .isButton : [])
        .accessibilityHint(values.canSelect ? "Plays from this line" : "")
        .accessibilityAction { select() }
        .modifier(KeepsLine(line: line, track: values.track, hold: hold, isThere: takesClicks))
        #if os(iOS)
        .modifier(PulledLine(index: values.index, hold: hold, isInSight: values.isInSight))
        #endif
        .onGeometryChange(for: CGRect.self, of: { $0.frame(in: space) }, action: place)
    }
}

/// Where a line can be clicked: nowhere once it's out of sight. On the Mac `allowsHitTesting` would do the same,
/// but a change of it has the window go through every line for where its title bar can be dragged.
struct LineRoom: Shape {
    let isThere: Bool

    func path(in rect: CGRect) -> Path { isThere ? Path(rect) : Path() }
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
    /// They go by under a finger on the progress bar: all clear but the one there.
    let isScrubbing: Bool
    /// Pulled aside to be kept.
    let isPulled: Bool
    /// In the color of its song, as wherever a kept line is written.
    let isKept: Bool
    /// Whether a `CoverFlight` exists in the environment to receive the current line's frame.
    let tracksFlight: Bool
    /// Set for the one that the mini player's turns into.
    let flight: LyricsScrollView.Flight?

    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(NowPlayingArtwork.self) private var artwork: NowPlayingArtwork?
    @ScaledMetric(relativeTo: .title) private var size: CGFloat = Self.size
    @ScaledMetric(relativeTo: .largeTitle) private var largeSize: CGFloat = Self.largeSize

    private static let size: CGFloat = 32
    private static let largeSize: CGFloat = 41

    private var look: LyricLineLook {
        LyricLineLook(offset: offset, isBrowsing: isBrowsing, isScrubbing: isScrubbing, increasedContrast: contrast == .increased)
    }

    private var color: Color { isKept && contrast != .increased ? (artwork?.ink ?? .paper).color : .white }
    private var scale: CGFloat { offset == 0 ? 1 : Self.scale(isLarge: isLarge) }
    /// Away from the one being sung, which leaves the same gap between all of them.
    private var scaleAnchor: UnitPoint { offset < 0 ? .topLeading : offset > 0 ? .bottomLeading : .leading }

    #if os(macOS)
    private struct Words: Equatable {
        let text: String, romanized: String?, translated: String?, isTranslating: Bool, isLarge: Bool, isKept: Bool, color: Color
        let fontSize: CGFloat, contrast: ColorSchemeContrast
    }

    private struct Moment: Equatable {
        let offset: Int, isScrubbing: Bool, isBrowsing: Bool

        /// The same as on the iPhone, where SwiftUI does it.
        static func motion(from old: Moment, to new: Moment) -> StepMotion? {
            if old.offset != new.offset {
                if new.isScrubbing { return new.offset == 0 ? .scrubToLine : .curve(.easeOut, 0.1) }
                return .spring(Spring(response: 0.5, dampingRatio: 0.85))
            }
            if old.isScrubbing != new.isScrubbing { return .curve(.easeOut, 0.2) }
            if old.isBrowsing != new.isBrowsing { return new.isBrowsing ? .curve(.easeOut, 0.25) : .curve(.easeInEaseOut, 0.4) }
            return nil
        }
    }

    /// As on the iPhone, without a frame drawn by the app. No lyric flies in here for the others to make way for.
    var body: some View {
        LayerLook(
            look: StepBack(opacity: isPulled ? 1 : look.opacity, scale: scale, anchor: scaleAnchor.y),
            moment: Moment(offset: offset, isScrubbing: isScrubbing, isBrowsing: isBrowsing),
            motion: Moment.motion,
            id: Words(
                text: text, romanized: romanized, translated: translated, isTranslating: isTranslating,
                isLarge: isLarge, isKept: isKept, color: color,
                fontSize: isLarge ? largeSize : size, contrast: contrast
            )
        ) {
            // Give the hosted copy the same width as the one SwiftUI used to balance the text.
            words(opacity: 1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .animation(.easeOut(duration: 0.3), value: isKept)
        }
        // It glows on its own, and only while it's in sight, which the words' own view wouldn't hear of.
        .overlay(alignment: .bottomLeading) {
            ZStack {
                if translated == nil, isTranslating {
                    // Only here, as SwiftUI goes through every frame of an animation, even of nothing.
                    shimmer
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                        .scaleEffect(scale, anchor: scaleAnchor)
                        .animation(Self.animation(isScrubbing: isScrubbing), value: offset)
                        .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.35), value: translated)
        }
    }
    #else
    var body: some View {
        // Not in the color, which would have the text drawn again for every frame of a change. And never quite
        // none: below 0.001, which their readings and translations are to stay above too, VoiceOver has nothing to say.
        words(opacity: isPulled ? 1 : max(look.opacity, 0.002))
            // Bright at once under a finger on the progress bar, or the lines that a quick one passes never would be.
            .animation(isScrubbing && offset == 0 ? .linear(duration: 0.02) : Self.animation(isScrubbing: isScrubbing), value: offset)
            .animation(.easeOut(duration: 0.3), value: isKept)
            .clearsWayForLine(offset < 0 && !isBrowsing)
            .followsLine(by: isBrowsing ? 0 : offset)
            .scaleEffect(scale, anchor: scaleAnchor)
            .frame(maxWidth: .infinity, alignment: .leading)
            .animation(Self.animation(isScrubbing: isScrubbing), value: offset)
            .animation(.easeOut(duration: 0.2), value: isScrubbing)
    }
    #endif

    private var shimmer: some View {
        TranslationShimmer(font: isLarge ? .title2 : .title3, seed: seed)
            .opacity(offset == 0 ? 0.9 : 0.55)
    }

    private func words(opacity: Double) -> some View {
        let fontSize = isLarge ? largeSize : size
        return VStack(alignment: .leading, spacing: 4) {
            EvenLyricText(text: text, size: fontSize)
                .equatable()
                #if os(iOS)
                .opacity(opacity)
                .modifier(OptionalLineFlightEnd(
                    tracksFlight: tracksFlight,
                    line: flight == nil ? nil : .init(
                        text: text, size: isLarge ? Self.largeSize : Self.size,
                        style: isLarge ? .largeTitle : .title, weight: .semibold, color: color
                    ),
                    space: flight?.space ?? .global,
                    offset: flight?.offset ?? .zero
                ))
                #endif
            if let romanized {
                Text(romanized)
                    .font(isLarge ? .title2.weight(.semibold) : .title3.weight(.semibold))
                    .opacity(opacity * look.romanizedOpacity)
            }
            if let translated {
                Text(translated)
                    .font(isLarge ? .title2 : .title3)
                    .opacity(opacity * look.translatedOpacity)
                    .transition(.opacity.combined(with: .blurReplace))
            } else if isTranslating {
                #if os(macOS)
                // Room for it.
                Text(verbatim: "Translating")
                    .font(isLarge ? .title2 : .title3)
                    .hidden()
                    .frame(maxWidth: .infinity, alignment: .leading)
                #else
                shimmer.transition(.opacity)
                #endif
            }
        }
        .animation(.easeOut(duration: 0.35), value: translated)
        .foregroundStyle(color)
    }

    /// How large it is while another one is sung.
    static func scale(isLarge: Bool) -> CGFloat { isLarge ? 0.8 : 0.84 }

    static func animation(isScrubbing: Bool) -> Animation {
        isScrubbing ? .easeOut(duration: 0.1) : .spring(response: 0.5, dampingFraction: 0.85)
    }
}

/// Static lyric text and its balanced `EvenLines` layout, isolated from playback `offset` so
/// highlighting changes don't rebuild `wordRows` or flush the layout cache.
private struct EvenLyricText: View, Equatable {
    let text: String
    let size: CGFloat
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.legibilityWeight) private var legibilityWeight
    @Environment(\.displayScale) private var displayScale
    @Environment(\.locale) private var locale
    @Environment(\.layoutDirection) private var layoutDirection

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.text == rhs.text && lhs.size == rhs.size
    }

    var body: some View {
        EvenLines(cacheKey: .init(
            text: text,
            size: size,
            dynamicTypeSize: dynamicTypeSize,
            legibilityWeight: legibilityWeight,
            displayScale: displayScale,
            locale: locale,
            layoutDirection: layoutDirection
        )) {
            Text(text)
            Text(text.wordRows).hidden()
        }
        .font(PlayerStyle.sung(size: size))
    }
}

/// Attaches `lineFlightEnd` only when a `CoverFlight` exists in the environment, avoiding
/// per-frame `onGeometryChange` updates on platforms without a mini player flight (e.g. macOS).
private struct OptionalLineFlightEnd: ViewModifier {
    let tracksFlight: Bool
    let line: CoverFlight.Place.Line?
    let space: CoordinateSpace
    let offset: CGSize

    func body(content: Content) -> some View {
        if tracksFlight {
            content.lineFlightEnd(.player, line, in: space, offset: offset)
        } else {
            content
        }
    }
}

/// How far a lyric line steps back from the one being sung. With Increase Contrast, every line can
/// be read, and the sung one still stands out by its size and its full white.
struct LyricLineLook: Equatable {
    /// 0 for the line being sung, negative for sung lines, positive for upcoming ones.
    var offset: Int
    var isBrowsing: Bool
    var isScrubbing = false
    var increasedContrast: Bool

    /// The white text's opacity.
    var opacity: Double {
        if isScrubbing { return offset == 0 ? 1 : 0.45 }
        let isReadable = isBrowsing || increasedContrast
        return switch offset {
        case 0: 1
        // The line just sung. The ones before it would be cut off by the top edge.
        case -1: isReadable ? 0.6 : 0.3
        case ..<0: isReadable ? 0.6 : 0
        // The next line, to read ahead, and then less and less of them.
        case 1: isReadable ? 0.75 : 0.6
        case 2: isReadable ? 0.75 : 0.42
        default: isReadable ? 0.75 : 0.3
        }
    }

    /// The mark's beside a kept one: a little clearer than a line that isn't being sung, and gone with it.
    var markOpacity: Double { opacity == 0 ? 0 : min(opacity + 0.2, 1) }

    /// The romanization's and the translation's, on top of the line's own.
    var romanizedOpacity: Double { BackdropShade.textOpacity(0.75, increasedContrast: increasedContrast) }
    var translatedOpacity: Double { BackdropShade.textOpacity(0.65, increasedContrast: increasedContrast) }
}

/// Apple Music's dots for a long intro or instrumental break: they light up one after another as
/// it plays, breathing gently, and shrink away just before the next line starts.
private struct InstrumentalDots: View {
    let instrumentalBreak: InstrumentalBreak
    /// Followed by the layers. With each tick SwiftUI would go over the views of the whole window.
    let clock: PlaybackClock
    /// Paused, the dots hold still along with the song.
    let isPlaying: Bool
    let isLarge: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Follows the text size, like the lines around the dots.
    @ScaledMetric(relativeTo: .title) private var dotSize: CGFloat = 12
    @State private var isEnding: Bool

    init(instrumentalBreak: InstrumentalBreak, clock: PlaybackClock, isPlaying: Bool, isLarge: Bool) {
        (self.instrumentalBreak, self.clock, self.isPlaying, self.isLarge) = (instrumentalBreak, clock, isPlaying, isLarge)
        _isEnding = State(initialValue: DotFills(instrumentalBreak).isEnding(at: clock.progressMs))
    }

    var body: some View {
        // As tall as a line, so the dots sit where the next line will be.
        Text(verbatim: " ")
            .font(isLarge ? .largeTitle.weight(.bold) : .title.weight(.bold))
            .hidden()
            .overlay(alignment: .leading) {
                dots
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement()
            .accessibilityLabel("Instrumental")
    }

    private var dots: some View {
        let size = dotSize * (isLarge ? 1.35 : 1)
        return InstrumentalDotsView(
            clock: clock,
            fills: DotFills(instrumentalBreak),
            breath: !isPlaying || reduceMotion ? .none : isEnding ? .held : .running
        )
        .frame(width: size * 4.5, height: size)
        .allowsHitTesting(false)
        // With Reduce Motion they only fade.
        .scaleEffect(isEnding && !reduceMotion ? 0.2 : 1, anchor: .leading)
        .opacity(isEnding ? 0 : 1)
        .animation(.easeIn(duration: DotFills.exitLead), value: isEnding)
        .onReceive(clock.objectWillChange) { readEnding() }
        .onChange(of: instrumentalBreak) { readEnding() }
    }

    private func readEnding() {
        let isEnding = DotFills(instrumentalBreak).isEnding(at: clock.progressMs)
        if isEnding != self.isEnding { self.isEnding = isEnding }
    }
}

/// How a break is split between its three dots, and when they leave.
struct DotFills: Equatable {
    /// The dots leave this long before the next line, so it doesn't arrive under them.
    static let exitLead: TimeInterval = 0.5

    private let start: TimeInterval
    private let end: TimeInterval

    init(_ instrumentalBreak: InstrumentalBreak) { (start, end) = (instrumentalBreak.start, instrumentalBreak.end - Self.exitLead) }

    func isEnding(at ms: Int) -> Bool { Double(ms) / 1000 >= end }

    /// How lit each dot is, from 0 to 1. The last one is fully lit as the dots leave.
    func fills(at ms: Int) -> [Double] {
        let progress = (Double(ms) / 1000 - start) / max(0.001, end - start)
        return (0..<3).map { min(max(progress * 3 - Double($0), 0), 1) }
    }
}

/// The dots as layers, so Core Animation moves them: SwiftUI would draw them again for every frame.
private struct InstrumentalDotsView {
    let clock: PlaybackClock
    let fills: DotFills
    let breath: InstrumentalDotsLayer.Breath

    @MainActor private func update(_ layer: CALayer?, _ environment: EnvironmentValues) {
        guard let layer = layer as? InstrumentalDotsLayer else { return }
        layer.isMirrored = environment.layoutDirection == .rightToLeft
        layer.follow(clock, fills: fills, breath: breath)
    }
}

#if os(macOS)
extension InstrumentalDotsView: NSViewRepresentable {
    final class LayerView: NSView {
        override func makeBackingLayer() -> CALayer { InstrumentalDotsLayer() }
    }

    func makeNSView(context: Context) -> LayerView {
        let view = LayerView()
        view.wantsLayer = true
        return view
    }

    func updateNSView(_ view: LayerView, context: Context) { update(view.layer, context.environment) }
}
#else
extension InstrumentalDotsView: UIViewRepresentable {
    final class LayerView: UIView {
        override class var layerClass: AnyClass { InstrumentalDotsLayer.self }
    }

    func makeUIView(context: Context) -> LayerView { LayerView() }
    func updateUIView(_ view: LayerView, context: Context) { update(view.layer, context.environment) }
}
#endif

final class InstrumentalDotsLayer: CALayer {
    /// A slow swell and shrink while the break plays, held where it is as the dots leave.
    enum Breath { case none, held, running }

    static let breathPeriod: TimeInterval = 2.4
    static let breathKey = "breath"

    private(set) lazy var dots = CALayer()
    private var breath = Breath.none
    private var progressMs: Int?
    /// They light up from the right.
    var isMirrored = false {
        didSet { if isMirrored != oldValue { setNeedsLayout() } }
    }

    @MainActor private var clock: PlaybackClock?
    private var subscription: AnyCancellable?
    @MainActor private var fills: DotFills?

    @MainActor func follow(_ clock: PlaybackClock, fills: DotFills, breath: Breath) {
        self.fills = fills
        if clock !== self.clock {
            self.clock = clock
            subscription = clock.objectWillChange.sink { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, let clock = self.clock, let fills = self.fills else { return }
                    self.update(fills: fills.fills(at: clock.progressMs), progressMs: clock.progressMs, breath: self.breath)
                }
            }
        }
        update(fills: fills.fills(at: clock.progressMs), progressMs: clock.progressMs, breath: breath)
    }

    func update(fills: [Double], progressMs: Int, breath: Breath) {
        withoutActions {
            if dots.superlayer == nil {
                addSublayer(dots)
                for _ in fills {
                    let dot = CALayer()
                    dot.backgroundColor = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
                    dots.addSublayer(dot)
                }
            }
            for (dot, fill) in zip(dots.sublayers ?? [], fills) {
                let opacity = Float(0.3 + 0.7 * fill)
                guard opacity != dot.opacity else { continue }
                // Each tick of the clock eases in, rather than stepping five times a second. Added to
                // any still under way, as SwiftUI does.
                if let last = self.progressMs, last != progressMs {
                    let easing = CABasicAnimation(keyPath: "opacity")
                    easing.fromValue = dot.opacity - opacity
                    easing.toValue = 0
                    easing.isAdditive = true
                    easing.duration = 0.2
                    easing.timingFunction = CAMediaTimingFunction(name: .linear)
                    dot.add(easing, forKey: "tick \(progressMs)")
                }
                dot.opacity = opacity
            }
            self.progressMs = progressMs
            if breath != self.breath { breathe(breath) }
        }
    }

    override func layoutSublayers() {
        super.layoutSublayers()
        withoutActions {
            let size = bounds.height
            dots.bounds = CGRect(origin: .zero, size: bounds.size)
            dots.anchorPoint = CGPoint(x: isMirrored ? 1 : 0, y: 0.5)
            dots.position = CGPoint(x: isMirrored ? bounds.width : 0, y: bounds.midY)
            for (index, dot) in (dots.sublayers ?? []).enumerated() {
                let x = CGFloat(index) * size * 1.75
                dot.frame = CGRect(x: isMirrored ? bounds.width - size - x : x, y: 0, width: size, height: size)
                dot.cornerRadius = size / 2
            }
        }
    }

    private func breathe(_ breath: Breath) {
        self.breath = breath
        let now = CACurrentMediaTime()
        let phase = Date().timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: Self.breathPeriod)
        let scale = breath == .held ? Self.scale(at: phase / Self.breathPeriod) : 1
        dots.transform = CATransform3DMakeScale(scale, scale, 1)
        guard breath == .running else { return dots.removeAnimation(forKey: Self.breathKey) }
        let swell = CAKeyframeAnimation(keyPath: "transform.scale.xy")
        swell.values = (0...48).map { Self.scale(at: Double($0) / 48) }
        swell.duration = Self.breathPeriod
        swell.repeatCount = .infinity
        swell.beginTime = dots.convertTime(now, from: nil) - phase
        // Or it would be gone once the app has been in the background.
        swell.isRemovedOnCompletion = false
        dots.add(swell, forKey: Self.breathKey)
    }

    /// `phase` goes from 0 to 1 over a breath.
    static func scale(at phase: Double) -> CGFloat {
        1 + 0.08 * CGFloat(sin(phase * 2 * .pi))
    }

    private func withoutActions(_ change: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        change()
        CATransaction.commit()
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
                .clearGlassButton()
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
                .clearGlassButton()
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
