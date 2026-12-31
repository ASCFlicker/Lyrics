import Combine
import SwiftUI

/// The song's position as a bar of layers. They follow the clock themselves and leave the way between two
/// ticks to the render server, so a tick lays out no views and the app draws no frames.
struct ProgressLayerBar {
    /// Not observed: only the layers take note of a tick.
    let clock: PlaybackClock
    let durationMs: Int
    /// Where the finger is, in place of the clock's position.
    var scrubFraction: Double?
    var hasHandle = false
    /// The mini player's thin line, with a round end.
    var isMini = false

    static func fraction(_ ms: Int, of durationMs: Int) -> Double {
        durationMs > 0 ? min(max(Double(ms) / Double(durationMs), 0), 1) : 0
    }

    private func makeView() -> ProgressLayerView { ProgressLayerView(bar: self) }

    private func update(_ view: ProgressLayerView, _ environment: EnvironmentValues) {
        view.show(self, isMirrored: environment.layoutDirection == .rightToLeft, scale: environment.displayScale)
    }
}

#if os(macOS)
typealias PlatformView = NSView

extension ProgressLayerBar: NSViewRepresentable {
    func makeNSView(context: Context) -> ProgressLayerView { makeView() }
    func updateNSView(_ view: ProgressLayerView, context: Context) { update(view, context.environment) }
}
#else
typealias PlatformView = UIView

extension ProgressLayerBar: UIViewRepresentable {
    func makeUIView(context: Context) -> ProgressLayerView { makeView() }
    func updateUIView(_ view: ProgressLayerView, context: Context) { update(view, context.environment) }
}
#endif

final class ProgressLayerView: PlatformView {
    private var bar: ProgressLayerBar
    private var isMirrored = false
    private var scale: CGFloat = 1
    private var subscription: AnyCancellable?
    let track = CALayer()
    let fill = CALayer()
    let handle = CALayer()
    /// What the layers show, or are on their way to.
    private var shown: (fraction: Double, size: CGSize, isDragging: Bool, isMirrored: Bool, scale: CGFloat)?
    /// Where that has the fill and the handle.
    private var placed: (fill: CGFloat, handle: CGFloat) = (0, 0)

    init(bar: ProgressLayerBar) {
        self.bar = bar
        super.init(frame: .zero)
        #if os(macOS)
        wantsLayer = true
        let root = layer
        #else
        isUserInteractionEnabled = false
        let root: CALayer? = layer
        #endif
        track.masksToBounds = true
        track.backgroundColor = CGColor(gray: 1, alpha: bar.isMini ? 0.28 : 0.22)
        fill.backgroundColor = CGColor(gray: 1, alpha: 1)
        handle.backgroundColor = CGColor(gray: 1, alpha: 1)
        handle.shadowColor = CGColor(gray: 0, alpha: 1)
        handle.shadowOpacity = 0.25
        handle.shadowRadius = 3
        handle.shadowOffset = CGSize(width: 0, height: 1)
        track.addSublayer(fill)
        root?.addSublayer(track)
        root?.addSublayer(handle)
        follow(bar.clock)
    }

    required init?(coder: NSCoder) { nil }

    #if os(macOS)
    override var isFlipped: Bool { true }
    /// The gesture is the SwiftUI view's around it.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func layout() {
        super.layout()
        refresh()
    }
    #else
    override func layoutSubviews() {
        super.layoutSubviews()
        refresh()
    }
    #endif

    func show(_ bar: ProgressLayerBar, isMirrored: Bool, scale: CGFloat) {
        if bar.clock !== self.bar.clock { follow(bar.clock) }
        self.bar = bar
        self.isMirrored = isMirrored
        self.scale = max(scale, 1)
        refresh()
    }

    private func follow(_ clock: PlaybackClock) {
        subscription = clock.objectWillChange.sink { [weak self] in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    /// How a change of position is shown. A step under a physical pixel has nothing in between to draw,
    /// and the finger is followed at once.
    static func glide(from old: Double, to new: Double, width: CGFloat, scale: CGFloat, isScrubbing: Bool) -> TimeInterval? {
        !isScrubbing && abs(new - old) * width * scale >= 1 ? 0.2 : nil
    }

    private func refresh() {
        let size = bounds.size
        guard size.width > 0, size.height > 0 else { return }
        let isDragging = bar.scrubFraction != nil
        let fraction = bar.scrubFraction ?? ProgressLayerBar.fraction(bar.clock.progressMs, of: bar.durationMs)
        let new = (fraction: fraction, size: size, isDragging: isDragging, isMirrored: isMirrored, scale: scale)
        let old = shown
        if let old, old == new, handle.isHidden == !bar.hasHandle { return }
        shown = new
        let x = position(fraction)
        // Most ticks are less than a pixel.
        if var old, x == placed, handle.isHidden == !bar.hasHandle {
            old.fraction = fraction
            if old == new { return }
        }
        placed = x

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        guard let old, old.size == size, old.isMirrored == isMirrored, old.scale == scale else {
            for layer in [track, fill, handle] { layer.removeAllAnimations() }
            arrange(isDragging: isDragging, animated: false)
            move(to: x, duration: nil)
            return
        }
        if old.isDragging != isDragging { arrange(isDragging: isDragging, animated: true) }
        handle.isHidden = !bar.hasHandle
        if old.isDragging != isDragging {
            move(to: x, duration: 0.15, timing: .easeOut)
        } else {
            move(to: x, duration: Self.glide(from: old.fraction, to: fraction, width: size.width, scale: scale, isScrubbing: isDragging))
        }
    }

    /// The centers of the fill and the handle, on physical pixels. The fill is as long as the bar, and
    /// slides along in it.
    private func position(_ fraction: Double) -> (fill: CGFloat, handle: CGFloat) {
        let width = bounds.width
        let end = (width * fraction * scale).rounded() / scale
        let knob = min(max(end, 6), max(width - 6, 6))
        return isMirrored ? (width * 1.5 - end, width - knob) : (end - width / 2, knob)
    }

    private func move(to x: (fill: CGFloat, handle: CGFloat), duration: TimeInterval?, timing: CAMediaTimingFunctionName = .linear) {
        set(fill, "position.x", x.fill, duration, timing)
        set(handle, "position.x", x.handle, duration, timing)
    }

    /// Everything but how far along it is.
    private func arrange(isDragging: Bool, animated: Bool) {
        let size = bounds.size
        let height: CGFloat = bar.isMini ? size.height : isDragging ? 11 : 6
        let side: CGFloat = isDragging ? 20 : 12
        let duration = animated ? 0.15 : nil
        track.position = CGPoint(x: size.width / 2, y: size.height / 2)
        set(track, "bounds", CGRect(x: 0, y: 0, width: size.width, height: height), duration, .easeOut)
        set(track, "cornerRadius", height / 2, duration, .easeOut)
        // Taller than the bar ever is, but for the round end of the mini player's.
        fill.bounds = CGRect(x: 0, y: 0, width: size.width, height: bar.isMini ? height : 24)
        fill.cornerRadius = bar.isMini ? height / 2 : 0
        set(fill, "position.y", height / 2, duration, .easeOut)
        set(fill, "opacity", Float(bar.isMini ? 0.8 : isDragging ? 1 : 0.85), duration, .easeOut)
        handle.isHidden = !bar.hasHandle
        handle.position.y = size.height / 2
        let circle = CGRect(x: 0, y: 0, width: side, height: side)
        set(handle, "bounds", circle, duration, .easeOut)
        set(handle, "cornerRadius", side / 2, duration, .easeOut)
        set(handle, "shadowPath", CGPath(ellipseIn: circle, transform: nil), duration, .easeOut)
    }

    /// The layer has its value at once, and any animation only leads up to it: it never runs ahead of the clock.
    private func set<Value: Equatable>(
        _ layer: CALayer, _ key: String, _ value: Value, _ duration: TimeInterval?, _ timing: CAMediaTimingFunctionName
    ) {
        if layer.value(forKeyPath: key) as? Value == value { return }
        let from = (layer.presentation() ?? layer).value(forKeyPath: key)
        layer.setValue(value, forKeyPath: key)
        guard let duration else { return layer.removeAnimation(forKey: key) }
        let animation = CABasicAnimation(keyPath: key)
        animation.fromValue = from
        animation.duration = duration
        animation.timingFunction = CAMediaTimingFunction(name: timing)
        layer.add(animation, forKey: key)
    }
}

/// The position in words, which changes with the seconds rather than with each tick.
struct PlaybackSeconds: Equatable {
    var played: Int
    var left: Int

    init(ms: Int, durationMs: Int) {
        played = max(0, ms / 1000)
        left = max(0, (durationMs - ms) / 1000)
    }

    var playedText: String { Self.format(played) }
    var leftText: String { "-" + Self.format(left) }

    static func format(_ seconds: Int) -> String {
        if seconds >= 3600 {
            return String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
        }
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}

extension View {
    /// Keeps `ms` at a position that reads the same as the clock's, so the view that holds it is only
    /// built again when one of its times changes. The clock isn't followed at all while `isOn` is false.
    func followsSeconds(of clock: PlaybackClock, durationMs: Int, in ms: Binding<Int>, isOn: Bool = true) -> some View {
        let read = {
            let now = clock.progressMs
            if PlaybackSeconds(ms: now, durationMs: durationMs) != PlaybackSeconds(ms: ms.wrappedValue, durationMs: durationMs) {
                ms.wrappedValue = now
            }
        }
        let ticks = isOn ? clock.objectWillChange.eraseToAnyPublisher() : Empty(completeImmediately: false).eraseToAnyPublisher()
        return onReceive(ticks) { read() }
            .onChange(of: durationMs, initial: true) { read() }
            .onChange(of: isOn) { read() }
    }
}
