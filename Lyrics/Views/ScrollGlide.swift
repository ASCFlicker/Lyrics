import SwiftUI

/// Moves the lyrics on to the next line without the app drawing a frame of it: the list goes there at once,
/// and a spring in the render server has it arrive from where it was. An animated `scrollTo` lays the whole
/// window out again for every frame instead.
@MainActor
final class ScrollGlide {
    #if os(macOS)
    typealias Scroller = NSScrollView
    #else
    typealias Scroller = UIScrollView
    #endif

    private weak var scroller: Scroller?
    private var observation: Any?
    #if os(macOS)
    private var clicks: Any? {
        didSet { if let oldValue { NSEvent.removeMonitor(oldValue) } }
    }
    #endif
    private var y: CGFloat = 0
    /// How far the list is about to jump, how that's to look, and until when a change can be it.
    private var pending: (distance: CGFloat, spring: Spring, deadline: ContinuousClock.Instant)?
    private var jumps = 0
    /// Of the glides that may still be on their way, and how they go.
    private var keys: [String] = []
    private var spring: Spring?

    #if os(macOS)
    var clip: NSClipView? { scroller?.contentView }

    isolated deinit { clicks = nil }
    #endif

    /// Without its layer, the list has to scroll in the usual way.
    var isReady: Bool { layer?.superlayer != nil }

    /// Has the next change of the scroll offset, which is to be about `distance` or as much of that as the
    /// list has left, look like `spring`.
    func jump(by distance: CGFloat, _ spring: Spring, _ scroll: () -> Void) {
        let range = range
        let distance = min(max(y + distance, range.lowerBound), range.upperBound) - y
        // Unless the list is there already.
        pending = abs(distance) > 0.5 ? (distance, spring, .now + .milliseconds(250)) : nil
        jumps += 1
        scroll()
    }

    /// How far what's seen of the list is from where it is, for a touch to find the line that's under it.
    var remaining: CGFloat {
        guard let layer, let shown = layer.presentation() else { return 0 }
        return shown.bounds.origin.y - layer.bounds.origin.y
    }

    /// The scroll offsets there are.
    private var range: ClosedRange<CGFloat> {
        #if os(macOS)
        guard let scroller, let content = scroller.documentView else { return 0...0 }
        let insets = scroller.contentInsets, size = content.frame.height, height = scroller.contentView.bounds.height
        #else
        guard let scroller else { return 0...0 }
        let insets = scroller.adjustedContentInset, size = scroller.contentSize.height, height = scroller.bounds.height
        #endif
        return -insets.top...max(-insets.top, size + insets.bottom - height)
    }

    /// A finger has the list: it stays where it's seen, and whatever moves it next is no jump.
    func settle() {
        pending = nil
        let remaining = remaining
        stop()
        if abs(remaining) > 0.5 { move(by: remaining) }
    }

    /// There's something else to show, right where the list is.
    func stop() {
        pending = nil
        for key in keys { layer?.removeAnimation(forKey: key) }
        keys = []
    }

    /// Scrolls without anything to see on the way.
    private func move(by distance: CGFloat) {
        guard let scroller else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        #if os(macOS)
        let clip = scroller.contentView
        clip.setBoundsOrigin(CGPoint(x: clip.bounds.origin.x, y: clip.bounds.origin.y + distance))
        scroller.reflectScrolledClipView(clip)
        #else
        scroller.contentOffset.y += distance
        #endif
        CATransaction.commit()
    }

    #if os(macOS)
    /// For a click to find what's seen under it, a menu included, the list is there while it's handed out.
    /// Then it goes on, from there to where it was going.
    func letClickThrough() {
        let remaining = remaining
        guard abs(remaining) > 0.5, let spring else { return }
        settle()
        // SwiftUI looks for what's under a click by the scroll offset it last laid out.
        if let root = scroller?.window?.contentView {
            root.needsLayout = true
            root.layoutSubtreeIfNeeded()
        }
        RunLoop.main.perform(inModes: [.common]) { [weak self] in
            MainActor.assumeIsolated {
                self?.jump(by: -remaining, spring) { self?.move(by: -remaining) }
            }
        }
    }
    #endif

    func attach(to scroller: Scroller?) {
        guard scroller !== self.scroller else { return }
        observation = nil
        stop()
        self.scroller = scroller
        #if os(macOS)
        clicks = nil
        #endif
        guard let scroller else { return }
        // Both tell of a change as it's made, so the spring starts in the same frame.
        #if os(macOS)
        let clip = scroller.contentView
        y = clip.bounds.origin.y
        clip.postsBoundsChangedNotifications = true
        observation = Observer(NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification, object: clip, queue: nil
        ) { [weak self, weak clip] _ in
            MainActor.assumeIsolated { if let clip { self?.moved(to: clip.bounds.origin.y) } }
        })
        clicks = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            MainActor.assumeIsolated { if event.window != nil, event.window === self?.scroller?.window { self?.letClickThrough() } }
            return event
        }
        #else
        y = scroller.contentOffset.y
        observation = scroller.observe(\.contentOffset) { [weak self] scroller, _ in
            MainActor.assumeIsolated { self?.moved(to: scroller.contentOffset.y) }
        }
        #endif
    }

    private var layer: CALayer? {
        #if os(macOS)
        scroller?.contentView.layer
        #else
        scroller?.layer
        #endif
    }

    private func moved(to new: CGFloat) {
        let change = new - y
        y = new
        // Not the last of an animation that the jump puts an end to.
        guard let pending, let layer, change / pending.distance > 0.5 else { return }
        self.pending = nil
        guard .now < pending.deadline else { return }
        let key = "glide \(jumps)"
        keys = keys.filter { layer.animation(forKey: $0) != nil } + [key]
        spring = pending.spring
        layer.add(Self.animation(from: -change, spring: pending.spring), forKey: key)
    }

    /// On top of the offset the list has, and of any glide that isn't over yet, whose speed it keeps that way.
    static func animation(from distance: CGFloat, spring: Spring) -> CAAnimation {
        let animation = CASpringAnimation(keyPath: "bounds.origin.y")
        animation.isAdditive = true
        animation.fromValue = distance
        animation.toValue = 0
        animation.mass = spring.mass
        animation.stiffness = spring.stiffness
        animation.damping = spring.damping
        // Until what's left of it is less than a pixel.
        animation.duration = log(max(abs(distance) * 8, 2)) * 2 * spring.mass / spring.damping
        return animation
    }

    #if os(macOS)
    private final class Observer {
        let token: any NSObjectProtocol
        init(_ token: any NSObjectProtocol) { self.token = token }
        deinit { NotificationCenter.default.removeObserver(token) }
    }
    #endif
}

/// Among what scrolls, finds the scroll view.
struct ScrollGlideAnchor {
    let glide: ScrollGlide
}

#if os(macOS)
extension ScrollGlideAnchor: NSViewRepresentable {
    func makeNSView(context: Context) -> Anchor { Anchor(glide) }
    func updateNSView(_ view: Anchor, context: Context) {}

    final class Anchor: NSView {
        private let glide: ScrollGlide

        init(_ glide: ScrollGlide) {
            self.glide = glide
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            glide.attach(to: window == nil ? nil : enclosingScrollView)
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
#else
extension ScrollGlideAnchor: UIViewRepresentable {
    func makeUIView(context: Context) -> Anchor { Anchor(glide) }
    func updateUIView(_ view: Anchor, context: Context) {}

    final class Anchor: UIView {
        private let glide: ScrollGlide

        init(_ glide: ScrollGlide) {
            self.glide = glide
            super.init(frame: .zero)
            isUserInteractionEnabled = false
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil else { return glide.attach(to: nil) }
            var view = superview
            while let next = view, !(next is UIScrollView) { view = next.superview }
            glide.attach(to: view as? UIScrollView)
        }
    }
}
#endif
