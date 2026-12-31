import Combine
import QuartzCore
import SwiftUI
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// How a song's row or card shows its place in playback.
enum SongRowState: Equatable {
    case idle
    /// Just tapped, and not playing yet.
    case selected
    /// The song Spotify has loaded.
    case playing, paused

    var isHighlighted: Bool { self != .idle }

    /// Shown with the highlight, so it isn't told by shade alone.
    var symbol: String? {
        switch self {
        case .idle: nil
        case .selected: "play.fill"
        // Not a loudspeaker, which stands for a device in the players. `SongCue` draws its own.
        case .playing, .paused: "waveform"
        }
    }

    /// What VoiceOver adds to the song, besides that it's selected.
    var accessibilityValue: String {
        switch self {
        case .idle: ""
        case .selected: "Starting"
        case .playing: "Now playing"
        case .paused: "Paused"
        }
    }
}

/// The song or podcast episode just picked and the song playing, for every list of them. A tap
/// highlights its row at once, as Spotify can take seconds to start a song and more to report it;
/// the highlight goes when the song starts, fails to, or never turns up. `AppShell` feeds it
/// (`SongSelectionUpdates`).
///
/// An episode only ever shows as picked: Spotify says that one is playing, but not which.
@MainActor
@Observable
final class SongSelection {
    struct Selection: Equatable {
        /// As its list has it: Spotify may play a song under another ID, when that copy isn't
        /// available where the user is.
        let item: PlayableItem
        /// The row tapped, and its page (nil for a section's first page, and the queue).
        let row: UUID
        let page: AppRoute?
        /// False once that row is off screen or shows something else.
        var isRowShowing = true

        /// Whether another row of the song shows the pick too: one on another page does, but not
        /// another copy on the same page, unless the row tapped is gone.
        func isShown(by row: UUID, on page: AppRoute?) -> Bool {
            row == self.row || page != self.page || !isRowShowing
        }
    }

    private(set) var selected: Selection?
    private(set) var current: Track?
    private(set) var isPlaying = false
    /// The album, playlist or artist it's playing from.
    var contextURI: String?
    /// The pick that started `current`, which tells the copy playing from others in its playlist:
    /// Spotify doesn't. `nil` when it started some other way, and all of them show it.
    private var started: Selection?

    @ObservationIgnored private var expiry: Task<Void, Never>?
    private let hold: Duration
    private let overtakenHold: Duration
    private let repeatHold: Duration

    /// - Parameters:
    ///   - hold: How long a song has to start.
    ///   - overtakenHold: The same once another song has started instead, which may be an earlier
    ///     tap's, with this one still to come, or may have replaced it.
    ///   - repeatHold: How long picking the song already playing shows, or an episode during
    ///     another, as nothing reports that it started.
    init(hold: Duration = .seconds(30), overtakenHold: Duration = .seconds(10), repeatHold: Duration = .seconds(2)) {
        self.hold = hold
        self.overtakenHold = overtakenHold
        self.repeatHold = repeatHold
    }

    /// `row` was tapped to play `item`. Call it before playing.
    func select(_ item: PlayableItem, row: UUID, on page: AppRoute? = nil) {
        let isWaiting = selected != nil
        selected = Selection(item: item, row: row, page: page)
        let time = switch item {
        case .track where isPlaying && isCurrent(item): isWaiting ? overtakenHold : repeatHold
        // An episode is on already, and nothing tells one from the next.
        case .episode where isPlaying && current == nil: repeatHold
        default: hold
        }
        expire(after: time)
    }

    /// The song didn't start, or the lists belong to another account now.
    func clearSelection() {
        expiry?.cancel()
        expiry = nil
        selected = nil
    }

    /// `row` shows `item` now, or nothing once it's off screen. A list that tells its rows apart
    /// by position gives them other songs when it changes.
    func row(_ row: UUID, shows item: PlayableItem?) {
        func isShowing(_ pick: Selection) -> Bool { item.map { Self.isSame($0, pick.item) } ?? false }
        if let selected, selected.row == row { self.selected?.isRowShowing = isShowing(selected) }
        if let started, started.row == row { self.started?.isRowShowing = isShowing(started) }
    }

    /// What Spotify has loaded, whenever it changes. For an episode that's no song, playing.
    func update(current track: Track?, isPlaying: Bool) {
        let resumed = isPlaying && !self.isPlaying
        if self.isPlaying != isPlaying { self.isPlaying = isPlaying }
        let changed = switch (current, track) {
        case (nil, nil): false
        case (let old?, let new?): !Self.isSame(old, new)
        default: true
        }
        if changed {
            current = track
            started = nil
        }
        guard changed || resumed, let selected else { return }
        switch (selected.item, track) {
        case (.track(let picked), let track?) where Self.isSame(picked, track) || Self.isSameRecording(picked, track):
            started = selected
            clearSelection()
        case (.episode, nil) where isPlaying:
            clearSelection()
        case (_, .some) where changed:
            expire(after: overtakenHold)
        default:
            break
        }
    }

    private func isCurrent(_ item: PlayableItem) -> Bool {
        [current.map(PlayableItem.track), started?.item].contains { $0.map { Self.isSame($0, item) } ?? false }
    }

    /// - Parameters:
    ///   - showsCurrent: False for songs still to come, which aren't the one playing even when
    ///     they're the same song.
    ///   - isKnownCurrent: The screen knows this is the song playing.
    func state(of item: PlayableItem, row: UUID, on page: AppRoute? = nil, showsCurrent: Bool = true, isKnownCurrent: Bool = false) -> SongRowState {
        let isLoaded = isKnownCurrent
            || (showsCurrent && isCurrent(item) && started?.isShown(by: row, on: page) != false)
        // Until the shell has said what's loaded, a screen that knows better is believed.
        if isLoaded, isPlaying || current == nil { return .playing }
        // Before paused, as picking the paused song starts it again.
        if let selected, Self.isSame(selected.item, item),
           showsCurrent ? selected.isShown(by: row, on: page) : selected.row == row {
            return .selected
        }
        return isLoaded ? .paused : .idle
    }

    private func expire(after time: Duration) {
        expiry?.cancel()
        expiry = Task { [weak self] in
            try? await Task.sleep(for: time)
            guard !Task.isCancelled else { return }
            self?.selectionExpired()
        }
    }

    private func selectionExpired() {
        // The song was playing already, and nothing went wrong: it plays from this row now.
        if let selected, isPlaying, isCurrent(selected.item) { started = selected }
        clearSelection()
    }

    private static func isSame(_ a: PlayableItem, _ b: PlayableItem) -> Bool {
        if case .track(let a) = a, case .track(let b) = b { return isSame(a, b) }
        return a.uri == b.uri
    }

    private static func isSame(_ a: Track, _ b: Track) -> Bool {
        a.id == b.id || a.playURI == b.playURI
    }

    private static func isSameRecording(_ a: Track, _ b: Track) -> Bool {
        !a.name.isEmpty && a.name == b.name && a.artistNames == b.artistNames && abs(a.durationMs - b.durationMs) <= 2000
    }
}

/// Puts the selection in the environment and keeps it up to date with playback.
struct SongSelectionUpdates: ViewModifier {
    let selection: SongSelection
    let track: Track?
    let isPlaying: Bool
    /// Another sign-in may be another account.
    let signIn: Int
    var playService = PlayService.shared

    private struct NowPlaying: Equatable {
        let track: Track?
        let isPlaying: Bool
    }

    /// How `PlayService`'s messages about other things start: a failed like, playlist change or
    /// hand-off from Up Next says nothing of the song picked.
    private static let otherFailures = [
        "Couldn't add to Liked Songs",
        "Local files can't be added to Liked Songs",
        "Couldn't refresh the playlist",
        "Couldn't change ",
        "Couldn't give Spotify your next song",
        "Spotify couldn't queue "
    ]

    func body(content: Content) -> some View {
        content
            .environment(selection)
            .onChange(of: NowPlaying(track: track, isPlaying: isPlaying), initial: true) { _, now in
                selection.update(current: now.track, isPlaying: now.isPlaying)
            }
            .onReceive(SpotifyPlayerService.shared.$options.map { $0?.context?.uri }.removeDuplicates()) {
                selection.contextURI = $0
            }
            // Closing the device picker ends here too, as there's then nothing to play on.
            .onReceive(playService.$errorMessage) { message in
                guard let message, !Self.otherFailures.contains(where: message.hasPrefix) else { return }
                // A queued song that can't start in its playlist is tried on its own straight
                // after, which takes the message back, so look once that has had its turn.
                Task { @MainActor in
                    if playService.errorMessage != nil { selection.clearSelection() }
                }
            }
            .onChange(of: signIn) { selection.clearSelection() }
    }
}

// MARK: Looks

/// The symbol for a song that's starting or playing. Give it a font.
struct SongCue: View {
    let state: SongRowState
    var color: Color = .white

    var body: some View {
        if let symbol = state.symbol {
            Image(systemName: symbol)
                .opacity(state == .selected ? 1 : 0)
                .overlay {
                    if state != .selected { PlayingBars(isPlaying: state == .playing, color: color) }
                }
                .foregroundStyle(color)
                .accessibilityHidden(true)
        }
    }
}

/// Geometry and precomputed seamless wave keyframes for `PlayingBars`.
enum PlayingBarsModel {
    /// One of a bar's two waves, over one turn (`keyframes.first == keyframes.last`), as fractions of the height.
    struct Wave: Sendable {
        let period: TimeInterval
        let keyframes: [Double]

        init(speed: Double, height: (TimeInterval) -> Double) {
            let period = 2 * .pi / speed
            self.period = period
            let turn = (0..<stepsPerTurn).map { height(Double($0) / Double(stepsPerTurn) * period) }
            keyframes = turn + [turn[0]]
        }
    }

    struct Spec: Sendable {
        let still: Double
        let speed: Double
        /// Around the middle height, and what's added to it. Together they come round only every few minutes.
        let wave: Wave
        let added: Wave

        init(still: Double, speed: Double) {
            self.still = still
            self.speed = speed
            wave = Wave(speed: speed) { middle + swing * 0.6 * sin($0 * speed + still * 9) }
            added = Wave(speed: speed * secondaryRatio) { swing * 0.4 * sin($0 * speed * secondaryRatio + still * 4) }
        }

        /// Two waves out of step, so it doesn't look like a machine.
        func fraction(at time: TimeInterval) -> Double {
            let wave = sin(time * speed + still * 9) * 0.6 + sin(time * speed * secondaryRatio + still * 4) * 0.4
            return middle + swing * wave
        }
    }

    static let spacingFraction: CGFloat = 0.12
    static let pausedFraction: Double = 0.22
    static let middle: Double = 0.62
    static let swing: Double = 0.38
    static let transitionDuration: CFTimeInterval = 0.25
    static let secondaryRatio: Double = 0.47
    static let stepsPerTurn = 48

    static let specs = [Spec(still: 0.5, speed: 7.1), Spec(still: 1, speed: 5.3), Spec(still: 0.65, speed: 8.3), Spec(still: 0.85, speed: 6.2)]

    static func heightFraction(bar index: Int, at time: TimeInterval, isPlaying: Bool, reduceMotion: Bool) -> Double {
        guard isPlaying else { return pausedFraction }
        let spec = specs[index]
        guard !reduceMotion else { return spec.still }
        return spec.fraction(at: time)
    }

    static func phaseOffset(at time: TimeInterval, period: TimeInterval) -> TimeInterval {
        let offset = time.truncatingRemainder(dividingBy: period)
        return offset >= 0 ? offset : offset + period
    }

    static func barFrame(in size: CGSize, index: Int, heightFraction: Double) -> CGRect {
        guard size.width > 0, size.height > 0 else { return .zero }
        let spacing = size.width * spacingFraction
        let count = CGFloat(specs.count)
        let width = (size.width - spacing * (count - 1)) / count
        let height = size.height * CGFloat(heightFraction)
        return CGRect(
            x: CGFloat(index) * (width + spacing),
            y: (size.height - height) * 0.5,
            width: width,
            height: height
        )
    }
}

/// Drives four rounded `CALayer` bars in Core Animation with zero per-frame SwiftUI updates.
/// Core Animation clamps rendered `cornerRadius` to `min(bounds.width, bounds.height) / 2`, so
/// animating `bounds.size.height` keeps exact capsule end caps at every size and height.
@MainActor
final class PlayingBarsLayerController {
    static let waveKey = "wave"
    static let addedKey = "added"
    static let transitionKey = "transition"

    let bars: [CALayer]
    private(set) var size: CGSize = .zero
    private(set) var isPlaying = false
    private(set) var reduceMotion = false
    private var color: CGColor?
    private var hasAppliedState = false

    init() {
        bars = PlayingBarsModel.specs.map { _ in CALayer() }
    }

    func attach(to parent: CALayer) {
        for bar in bars where bar.superlayer !== parent {
            parent.addSublayer(bar)
        }
    }

    func update(
        isPlaying: Bool,
        reduceMotion: Bool,
        color: CGColor,
        animated: Bool = true,
        now: TimeInterval = Date.timeIntervalSinceReferenceDate,
        mediaTime: CFTimeInterval = CACurrentMediaTime()
    ) {
        let stateChanged = !hasAppliedState || self.isPlaying != isPlaying || self.reduceMotion != reduceMotion
        let colorChanged = self.color != color
        self.isPlaying = isPlaying
        self.reduceMotion = reduceMotion
        self.color = color

        if colorChanged {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for bar in bars { bar.backgroundColor = color }
            CATransaction.commit()
        }

        guard size.width > 0, size.height > 0, stateChanged else { return }
        let shouldAnimate = animated && hasAppliedState && !reduceMotion
        applyState(animated: shouldAnimate, now: now, mediaTime: mediaTime)
    }

    func layout(
        size: CGSize,
        now: TimeInterval = Date.timeIntervalSinceReferenceDate,
        mediaTime: CFTimeInterval = CACurrentMediaTime()
    ) {
        guard size != self.size else { return }
        self.size = size
        guard size.width > 0, size.height > 0 else { return }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (index, bar) in bars.enumerated() {
            let frame = PlayingBarsModel.barFrame(in: size, index: index, heightFraction: 0.62)
            bar.bounds.size.width = frame.width
            bar.position = CGPoint(x: frame.midX, y: size.height * 0.5)
            bar.cornerRadius = frame.width * 0.5
        }
        CATransaction.commit()

        applyState(animated: false, now: now, mediaTime: mediaTime)
    }

    func ensureAnimatingIfNeeded(
        now: TimeInterval = Date.timeIntervalSinceReferenceDate,
        mediaTime: CFTimeInterval = CACurrentMediaTime()
    ) {
        guard size.width > 0, size.height > 0, isPlaying, !reduceMotion else { return }
        guard bars.first?.animation(forKey: Self.waveKey) == nil else { return }
        applyState(animated: false, now: now, mediaTime: mediaTime)
    }

    private func applyState(animated: Bool, now: TimeInterval, mediaTime: CFTimeInterval) {
        hasAppliedState = true
        let containerHeight = size.height
        let duration = PlayingBarsModel.transitionDuration

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        for (index, bar) in bars.enumerated() {
            let fromHeight = bar.presentation()?.bounds.height ?? bar.bounds.height
            bar.removeAnimation(forKey: Self.waveKey)
            bar.removeAnimation(forKey: Self.addedKey)
            bar.removeAnimation(forKey: Self.transitionKey)

            if isPlaying && !reduceMotion {
                let spec = PlayingBarsModel.specs[index]
                let waveStart = animated ? now + duration : now
                let targetHeight = containerHeight * CGFloat(spec.fraction(at: waveStart))
                bar.bounds.size.height = targetHeight

                if animated && abs(fromHeight - targetHeight) > 0.01 {
                    let transition = CABasicAnimation(keyPath: "bounds.size.height")
                    transition.fromValue = fromHeight
                    transition.toValue = targetHeight
                    transition.duration = duration
                    transition.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    bar.add(transition, forKey: Self.transitionKey)
                }

                for (key, wave) in [(Self.waveKey, spec.wave), (Self.addedKey, spec.added)] {
                    let animation = CAKeyframeAnimation(keyPath: "bounds.size.height")
                    animation.values = wave.keyframes.map { containerHeight * CGFloat($0) }
                    animation.duration = wave.period
                    animation.repeatCount = .infinity
                    animation.isRemovedOnCompletion = false
                    animation.calculationMode = .linear
                    animation.isAdditive = key == Self.addedKey
                    // Slow enough for no more, or a display that can would be kept at its fastest.
                    animation.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 30, preferred: 30)
                    animation.timeOffset = PlayingBarsModel.phaseOffset(at: waveStart, period: wave.period)
                    animation.beginTime = animated ? mediaTime + duration : mediaTime
                    bar.add(animation, forKey: key)
                }
            } else {
                let fraction = PlayingBarsModel.heightFraction(
                    bar: index, at: now, isPlaying: isPlaying, reduceMotion: reduceMotion
                )
                let targetHeight = containerHeight * CGFloat(fraction)
                bar.bounds.size.height = targetHeight

                if animated && abs(fromHeight - targetHeight) > 0.01 {
                    let transition = CABasicAnimation(keyPath: "bounds.size.height")
                    transition.fromValue = fromHeight
                    transition.toValue = targetHeight
                    transition.duration = duration
                    transition.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    bar.add(transition, forKey: Self.transitionKey)
                }
            }
        }
    }
}

#if os(iOS)
final class PlayingBarsView: UIView {
    let controller = PlayingBarsLayerController()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        controller.attach(to: layer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        controller.layout(size: bounds.size)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { controller.ensureAnimatingIfNeeded() }
    }
}
#elseif os(macOS)
final class PlayingBarsView: NSView {
    let controller = PlayingBarsLayerController()

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        if let layer { controller.attach(to: layer) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        controller.layout(size: bounds.size)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { controller.ensureAnimatingIfNeeded() }
    }
}
#endif

/// Bars that move while the song plays, and lie low while it's paused. The system's waveform dims
/// most of itself as it moves, which is hard to see over a cover.
private struct PlayingBars: View {
    let isPlaying: Bool
    let color: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.self) private var environment

    var body: some View {
        PlayingBarsRepresentable(
            isPlaying: isPlaying,
            reduceMotion: reduceMotion,
            color: color.resolve(in: environment).cgColor
        )
    }
}

#if os(iOS)
private struct PlayingBarsRepresentable: UIViewRepresentable {
    let isPlaying: Bool
    let reduceMotion: Bool
    let color: CGColor

    func makeUIView(context: Context) -> PlayingBarsView {
        PlayingBarsView()
    }

    func updateUIView(_ view: PlayingBarsView, context: Context) {
        view.controller.update(isPlaying: isPlaying, reduceMotion: reduceMotion, color: color)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: PlayingBarsView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }
}
#elseif os(macOS)
private struct PlayingBarsRepresentable: NSViewRepresentable {
    let isPlaying: Bool
    let reduceMotion: Bool
    let color: CGColor

    func makeNSView(context: Context) -> PlayingBarsView {
        PlayingBarsView()
    }

    func updateNSView(_ view: PlayingBarsView, context: Context) {
        view.controller.update(isPlaying: isPlaying, reduceMotion: reduceMotion, color: color)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: PlayingBarsView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }
}
#endif

/// The symbol before a song's name, whose cover stays as it is.
struct SongNameCue: View {
    let state: SongRowState
    @Environment(\.ink) private var ink

    var body: some View {
        if state.isHighlighted {
            SongCue(state: state, color: ink)
                .font(.subheadline.weight(.semibold))
                .padding(.trailing, 2)
                .transition(.opacity)
        }
    }
}

/// The fill behind a song just tapped. With Increase Contrast an outline does more of the work,
/// as a brighter fill would take contrast from the text.
struct SongHighlight: View {
    let state: SongRowState
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: PlayerStyle.boxRadius, style: .continuous)
        shape
            .fill(.white.opacity(fill))
            .overlay { shape.strokeBorder(.white.opacity(outline), lineWidth: 1) }
            .animation(Self.animation(to: state, reduceMotion: reduceMotion), value: state)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    /// A tap shows at once, and fades as the song starts or something else does.
    static func animation(to state: SongRowState, reduceMotion: Bool) -> Animation? {
        state == .selected || reduceMotion ? nil : .easeOut(duration: 0.25)
    }

    private var fill: Double {
        switch state {
        // The playing song has its color and symbol: a box around it looks like a second mini
        // player just above the real one.
        case .idle, .playing, .paused: 0
        case .selected: contrast == .increased ? 0.08 : 0.2
        }
    }

    private var outline: Double {
        switch state {
        case .idle: 0
        case .selected: contrast == .increased ? 0.9 : 0.3
        case .playing, .paused: contrast == .increased ? 0.7 : 0
        }
    }
}

extension View {
    /// Keeps `selection` told of the song or episode this row shows.
    func songRow(_ row: UUID, shows item: PlayableItem, in selection: SongSelection?) -> some View {
        onAppear { selection?.row(row, shows: item) }
            .onChange(of: item.uri) { selection?.row(row, shows: item) }
            .onDisappear { selection?.row(row, shows: nil) }
    }

    /// Highlights a song's row or card, reaching `outset` past it without moving it, and tells
    /// VoiceOver. Put it on the row's own accessibility element.
    func songHighlight(_ state: SongRowState, outset: CGSize) -> some View {
        // Before the background, so these go on that element and not on a view around it.
        accessibilityValue(state.accessibilityValue)
            .accessibilityAddTraits(state.isHighlighted ? .isSelected : [])
            .background {
                SongHighlight(state: state)
                    .padding(.horizontal, -outset.width)
                    .padding(.vertical, -outset.height)
            }
    }
}
