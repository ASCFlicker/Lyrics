#if os(macOS)
import SwiftUI

/// Moves the lyrics on to the next line without the app drawing a frame of it: the list goes there at once,
/// and a spring in the render server has it arrive from where it was. An animated `scrollTo` lays the whole
/// window out again for every frame instead. The Mac's alone: fingers would find the list where it's going, not
/// where it's seen, and the iPhone has its own menus and pulls to begin there.
@MainActor
final class ScrollGlide {
    private weak var scroller: NSScrollView?
    private var observation: Any?
    private(set) var clicks: Any?
    private var y: CGFloat = 0
    /// How far the list is about to jump, how that's to look, and until when a change can be it.
    private var pending: (distance: CGFloat, spring: Spring, deadline: ContinuousClock.Instant)?
    private var jumps = 0
    /// Changes with whatever has the list go somewhere else, or stay.
    private var turn = 0
    /// Of the glides that may still be on their way.
    private var keys: [String] = []

    var clip: NSClipView? { scroller?.contentView }

    isolated deinit { stopWatchingClicks() }

    private func stopWatchingClicks() {
        guard let clicks else { return }
        NSEvent.removeMonitor(clicks)
        self.clicks = nil
    }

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
        turn += 1
        scroll()
    }

    /// How far what's seen of the list is from where it is, for a touch to find the line that's under it.
    var remaining: CGFloat {
        guard let layer, let shown = layer.presentation() else { return 0 }
        return shown.bounds.origin.y - layer.bounds.origin.y
    }

    /// The scroll offsets there are.
    private var range: ClosedRange<CGFloat> {
        guard let scroller, let content = scroller.documentView else { return 0...0 }
        let insets = scroller.contentInsets, size = content.frame.height, height = scroller.contentView.bounds.height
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
        turn += 1
        pending = nil
        for key in keys { layer?.removeAnimation(forKey: key) }
        keys = []
    }

    /// Scrolls without anything to see on the way.
    private func move(by distance: CGFloat) {
        guard let scroller else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let clip = scroller.contentView
        clip.setBoundsOrigin(CGPoint(x: clip.bounds.origin.x, y: clip.bounds.origin.y + distance))
        scroller.reflectScrolledClipView(clip)
        CATransaction.commit()
    }

    /// For a click to find what's seen under it, a menu included, the list is there while it's handed out.
    /// Then it goes on as it was, unless something else has moved it by then.
    func letClickThrough() {
        let remaining = remaining
        guard abs(remaining) > 0.5, let scroller, let layer else { return }
        nonisolated(unsafe) let going = keys.compactMap { key in layer.animation(forKey: key).map { (key, $0) } }
        let end = y
        settle()
        let seen = y, turn = turn
        // SwiftUI looks for what's under a click by the scroll offset it last laid out.
        if let root = scroller.window?.contentView {
            root.needsLayout = true
            root.layoutSubtreeIfNeeded()
        }
        RunLoop.main.perform(inModes: [.common]) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let layer = self.layer, self.turn == turn, abs(self.y - seen) < 0.5 else { return }
                self.move(by: end - self.y)
                for (key, animation) in going { layer.add(animation, forKey: key) }
                self.keys = going.map(\.0)
            }
        }
    }

    func attach(to scroller: NSScrollView?) {
        if let scroller, scroller === self.scroller { return }
        observation = nil
        stop()
        self.scroller = scroller
        stopWatchingClicks()
        guard let scroller else { return }
        // Both tell of a change as it's made, so the spring starts in the same frame.
        let clip = scroller.contentView
        y = clip.bounds.origin.y
        clip.postsBoundsChangedNotifications = true
        observation = Observer(NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification, object: clip, queue: nil
        ) { [weak self, weak clip] _ in
            MainActor.assumeIsolated { if let clip { self?.moved(to: clip.bounds.origin.y) } }
        })
        clicks = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self, let clip = self.clip, let window = event.window, window === clip.window,
                      clip.bounds.contains(clip.convert(event.locationInWindow, from: nil)) else { return }
                self.letClickThrough()
            }
            return event
        }
    }

    private var layer: CALayer? {
        scroller?.contentView.layer
    }

    private func moved(to new: CGFloat) {
        let change = new - y
        y = new
        // Not the last of an animation that the jump puts an end to.
        guard let pending, let layer, change / pending.distance > 0.5 else { return }
        self.pending = nil
        guard .now < pending.deadline else { return }
        LayerFiller.shared.fillNear(scroller, along: change)
        let key = "glide \(jumps)"
        keys = keys.filter { layer.animation(forKey: $0) != nil } + [key]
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

    private final class Observer {
        let token: any NSObjectProtocol
        init(_ token: any NSObjectProtocol) { self.token = token }
        deinit { NotificationCenter.default.removeObserver(token) }
    }
}

/// Among what scrolls, finds the scroll view.
struct ScrollGlideAnchor {
    let glide: ScrollGlide
}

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
#endif
