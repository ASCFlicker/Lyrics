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
    private var y: CGFloat = 0
    /// How far the list is about to jump, how that's to look, and until when a change can be it.
    private var pending: (distance: CGFloat, spring: Spring, deadline: ContinuousClock.Instant)?
    private var jumps = 0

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

    /// A finger has the list, and whatever it does is no jump.
    func cancel() { pending = nil }

    func attach(to scroller: Scroller?) {
        guard scroller !== self.scroller else { return }
        observation = nil
        pending = nil
        self.scroller = scroller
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
        layer.add(Self.animation(from: -change, spring: pending.spring), forKey: "glide \(jumps)")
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
