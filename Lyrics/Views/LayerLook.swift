#if os(macOS)
import SwiftUI

/// How far a view has stepped back, apart from what's in it.
struct StepBack: Equatable {
    var opacity: Double
    var scale: CGFloat
    /// The share of the height that stays where it is.
    var anchor: CGFloat
}

/// How it gets there.
enum StepMotion: Equatable {
    case spring(Spring)
    case curve(CAMediaTimingFunctionName, TimeInterval)
    /// A scrub lights the new line almost at once, while its size changes at the usual pace.
    case scrubToLine

    /// `velocity` is in ways per second, from where it is to where it's going.
    func animation(_ keyPath: String, velocity: Double) -> CABasicAnimation {
        switch self {
        case .spring(let spring):
            let animation = CASpringAnimation(keyPath: keyPath)
            animation.initialVelocity = velocity
            animation.mass = spring.mass
            animation.stiffness = spring.stiffness
            animation.damping = spring.damping
            // Until there's less than a thousandth left of it.
            animation.duration = 14 * spring.mass / spring.damping
            return animation
        case .curve(let name, let duration):
            let animation = CABasicAnimation(keyPath: keyPath)
            animation.timingFunction = CAMediaTimingFunction(name: name)
            animation.duration = duration
            return animation
        case .scrubToLine:
            let curve: Self = keyPath == "opacity" ? .curve(.linear, 0.02) : .curve(.easeOut, 0.1)
            return curve.animation(keyPath, velocity: velocity)
        }
    }
}

/// A number on its way to another, for the speed it has when it's sent elsewhere before it's there.
struct Course {
    let from: Double
    let to: Double
    let velocity: Double
    let motion: StepMotion
    let start: TimeInterval

    init(from: Double, to: Double, after last: Course?, motion: StepMotion, now: TimeInterval) {
        self.from = from
        self.to = to
        velocity = last?.velocity(at: now) ?? 0
        self.motion = motion
        start = now
    }

    func velocity(at now: TimeInterval) -> Double {
        guard case .spring(let spring) = motion else { return 0 }
        return spring.velocity(target: to - from, initialVelocity: velocity, time: max(0, now - start))
    }

    func animation(_ keyPath: String) -> CABasicAnimation {
        let way = to - from
        return motion.animation(keyPath, velocity: abs(way) < 0.0005 ? 0 : velocity / way)
    }
}

/// Has the render server fade and scale `content`, which the app would otherwise do again for every frame.
/// `content` is built again only as `id` changes, or the environment that text goes by.
struct LayerLook<Content: View, ID: Equatable & Sendable, Moment: Equatable>: View {
    let look: StepBack
    let moment: Moment
    /// How another look that comes with another moment is moved to. Any other is there at once.
    let motion: (_ old: Moment, _ new: Moment) -> StepMotion?
    let id: ID
    @ViewBuilder let content: Content
    @Environment(\.layoutDirection) private var direction
    @State private var place = LayerPlace()

    private struct Step: Equatable { let look: StepBack, moment: Moment, isMirrored: Bool }

    var body: some View {
        let step = Step(look: look, moment: moment, isMirrored: direction == .rightToLeft)
        LayeredContent(place: place, first: (look, step.isMirrored), id: id, content: content)
            .equatable()
            // Straight to the layer: an update of the view would have all the lines measured and placed again,
            // as if its size could be another.
            .onChange(of: step) { old, new in
                place.latest = (new.look, new.isMirrored)
                place.view?.show(new.look, isMirrored: new.isMirrored, motion: old.moment == new.moment ? nil : motion(old.moment, new.moment))
            }
    }
}

/// Where a `LayerLook` finds its view.
@MainActor
private final class LayerPlace {
    weak var view: LayerLookView?
    /// The look since the first one, for a view that's only made by then.
    var latest: (look: StepBack, isMirrored: Bool)?
}

/// The content of a `LayerLook`, which is the same however far it has stepped back.
private struct LayeredContent<Content: View, ID: Equatable & Sendable>: View, Equatable {
    let place: LayerPlace
    /// The look it comes with.
    let first: (look: StepBack, isMirrored: Bool)
    let id: ID
    let content: Content

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id && lhs.place === rhs.place }

    var body: some View {
        // It has its size from here, so a line that's far off needs nothing more yet.
        content.hidden().overlay { LayerHost(place: place, first: first, id: id, content: content) }
    }
}

private struct LayerHost<Content: View, ID: Equatable & Sendable>: NSViewRepresentable {
    let place: LayerPlace
    let first: (look: StepBack, isMirrored: Bool)
    let id: ID
    let content: Content

    @MainActor
    final class Coordinator {
        fileprivate var shown: (id: ID, environment: TextEnvironment)?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> LayerLookView {
        context.coordinator.shown = (id, TextEnvironment(context.environment))
        let view = LayerLookView(root(context.environment))
        let (look, isMirrored) = place.latest ?? first
        view.show(look, isMirrored: isMirrored, motion: nil)
        place.view = view
        return view
    }

    func updateNSView(_ view: LayerLookView, context: Context) {
        let new = (id: id, environment: TextEnvironment(context.environment))
        guard let old = context.coordinator.shown, old != new else { return }
        context.coordinator.shown = new
        view.root = root(context.environment)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: LayerLookView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }

    private func root(_ environment: EnvironmentValues) -> AnyView {
        AnyView(content.environment(\.self, environment))
    }
}

/// What text looks different for.
struct TextEnvironment: Equatable {
    let type: DynamicTypeSize, weight: LegibilityWeight?, contrast: ColorSchemeContrast, scheme: ColorScheme
    let locale: Locale, direction: LayoutDirection, scale: CGFloat, reduceMotion: Bool

    init(_ environment: EnvironmentValues) {
        type = environment.dynamicTypeSize
        weight = environment.legibilityWeight
        contrast = environment.colorSchemeContrast
        scheme = environment.colorScheme
        locale = environment.locale
        direction = environment.layoutDirection
        scale = environment.displayScale
        reduceMotion = environment.accessibilityReduceMotion
    }
}

final class LayerLookView: NSView {
    /// What it shows, once it's filled.
    var root: AnyView {
        didSet { hosting?.rootView = root }
    }
    private(set) var hosting: NSHostingView<AnyView>?
    private var size = CGSize.zero
    private var look: StepBack?
    private var isMirrored = false
    private var scaling: Course?
    private var fading: Course?

    init(_ root: AnyView) {
        self.root = root
        super.init(frame: .zero)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }

    /// It has its content. Making that takes much of the time a song's lines need to come up, so the ones that
    /// can't be seen yet get theirs a moment later. See `LayerFiller`.
    var isFilled: Bool { hosting != nil }
    fileprivate var isWaiting = false

    func fill() {
        guard !isFilled else { return }
        stopWatchingFrame()
        let hosting = NSHostingView(rootView: root)
        hosting.sizingOptions = []
        hosting.sceneBridgingOptions = []
        hosting.safeAreaRegions = []
        // `layout` has it in its place. The constraints it would get for that instead have SwiftUI take the line's
        // size for another, and lay out the whole list again.
        hosting.translatesAutoresizingMaskIntoConstraints = false
        hosting.frame = bounds
        self.hosting = hosting
        addSubview(hosting)
        LayerFiller.shared.hasFilled(self)
    }

    /// Out of reach again. It's still sized, and filled as before once the list comes near.
    func empty() {
        hosting?.removeFromSuperview()
        hosting = nil
        needsLayout = true
    }

    /// How far it is from what's seen of the list, or was before the list went on by `way`, in screenfuls.
    /// Nil outside of a list.
    func distance(along way: CGFloat = 0) -> CGFloat? {
        guard let clip = enclosingScrollView?.contentView else { return nil }
        let frame = convert(bounds, to: clip), seen = clip.bounds.union(clip.bounds.offsetBy(dx: 0, dy: -way))
        return max(seen.minY - frame.maxY, frame.minY - seen.maxY, 0) / max(clip.bounds.height, 1)
    }

    /// Whether it's seen, or is within so many screenfuls of that.
    func isNear(_ screens: CGFloat, along way: CGFloat = 0) -> Bool { distance(along: way).map { $0 <= screens } ?? true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            LayerFiller.shared.letGo(of: superview ?? self)
        } else if !isFilled {
            needsLayout = true
        }
    }

    /// SwiftUI can move the view around us without a scroll or a change to our own bounds, for
    /// instance when a translation further up goes away. Recheck the new place before drawing.
    private weak var watchedFrame: NSView?

    private func stopWatchingFrame() {
        guard let watchedFrame else { return }
        NotificationCenter.default.removeObserver(self, name: NSView.frameDidChangeNotification, object: watchedFrame)
        self.watchedFrame = nil
    }

    private func watchFrame() {
        guard let superview, watchedFrame !== superview else { return }
        stopWatchingFrame()
        watchedFrame = superview
        superview.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(moved(_:)), name: NSView.frameDidChangeNotification, object: superview
        )
    }

    @objc private func moved(_ note: Notification) { needsLayout = true }

    override func setFrameOrigin(_ newOrigin: NSPoint) {
        super.setFrameOrigin(newOrigin)
        if !isFilled { needsLayout = true }
    }

    // The view around it hears of clicks, and tells VoiceOver what's here.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }
    override func accessibilityChildren() -> [Any]? { [] }

    override func layout() {
        super.layout()
        // Only now does it have its place.
        if !isFilled {
            if isNear(0.1) {
                fill()
            } else {
                watchFrame()
                LayerFiller.shared.add(self)
            }
        }
        let old = size, new = bounds.size
        guard old != new else { return }
        size = new
        hosting?.frame = bounds
        guard let layer else { return }
        withoutActions { layer.sublayerTransform = transform }
        // On its way still, it goes on along the edge that's there now.
        if old.width > 0, old.height > 0, let scaling, var from = (layer.animation(forKey: "scale") as? CABasicAnimation)?.fromValue as? CATransform3D {
            from.m41 *= new.width / old.width
            from.m42 *= new.height / old.height
            let scale = scaling.animation("sublayerTransform")
            scale.fromValue = from
            scale.beginTime = layer.convertTime(scaling.start, from: nil)
            layer.add(scale, forKey: "scale")
        }
    }

    /// Goes to `look` from wherever it's seen now, or is there at once without a `motion`.
    func show(_ look: StepBack, isMirrored: Bool, motion: StepMotion?) {
        guard look != self.look || isMirrored != self.isMirrored, let layer else { return }
        let isFirst = self.look == nil, seen = layer.presentation() ?? layer
        let from = (transform: seen.sublayerTransform, opacity: seen.opacity)
        self.look = look
        self.isMirrored = isMirrored
        withoutActions {
            layer.sublayerTransform = transform
            alphaValue = look.opacity
        }
        guard !isFirst, let motion else {
            layer.removeAnimation(forKey: "scale")
            layer.removeAnimation(forKey: "fade")
            (scaling, fading) = (nil, nil)
            return
        }
        let now = CACurrentMediaTime()
        let scaling = Course(from: from.transform.m11, to: look.scale, after: scaling, motion: motion, now: now)
        let fading = Course(from: Double(from.opacity), to: look.opacity, after: fading, motion: motion, now: now)
        (self.scaling, self.fading) = (scaling, fading)
        let scale = scaling.animation("sublayerTransform"), fade = fading.animation("opacity")
        scale.fromValue = from.transform
        fade.fromValue = from.opacity
        // From an edge to the other too, at the same size. One that has nowhere to go still ends the one before it.
        layer.add(scale, forKey: "scale")
        layer.add(fade, forKey: "fade")
    }

    /// Scaled toward the leading edge, whatever AppKit has the layer's own anchor at.
    private var transform: CATransform3D {
        guard let look, let layer else { return CATransform3DIdentity }
        let x = (isMirrored ? bounds.width : 0) - layer.anchorPoint.x * bounds.width
        let y = (look.anchor - layer.anchorPoint.y) * bounds.height
        return CATransform3DTranslate(CATransform3DScale(CATransform3DMakeTranslation(x, y, 0), look.scale, look.scale, 1), -x, -y, 0)
    }

    private func withoutActions(_ change: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        change()
        CATransaction.commit()
    }
}

/// Fills the lines around what's seen of a list, a few at a time, or at once where the list goes further first.
/// The ones left far behind are emptied again: a song's lines take longer to go away the more of them are filled.
@MainActor
final class LayerFiller {
    static let shared = LayerFiller()
    /// How many screenfuls around what's seen are filled, and from how many on they're emptied.
    static let reach: CGFloat = 1.5, limit: CGFloat = 3

    private struct Row { weak var view: LayerLookView? }

    /// Lines without content, and lines with.
    private var waiting: [Row] = []
    private var filled: [Row] = []
    private var scrolls: Any?
    private var work: Task<Void, Never>?
    /// Lines that are gone already. All of a song's at once would take AppKit longer than a frame to take apart.
    private var gone: [NSView] = []
    private var clearing: Task<Void, Never>?

    /// Holds on to a view that has left its window for a little longer.
    func letGo(of view: NSView) {
        gone.append(view)
        clearing = clearing ?? Task { [weak self] in
            repeat { try? await Task.sleep(for: .milliseconds(24)) } while self?.clear() == true
            self?.clearing = nil
        }
    }

    private func clear() -> Bool {
        autoreleasepool { gone.removeFirst(min(6, gone.count)) }
        return !gone.isEmpty
    }

    func add(_ view: LayerLookView) {
        // Each far-off row registers during layout. Scanning the earlier rows for every one
        // of them would make bringing up a long song quadratic.
        guard !view.isWaiting else { return }
        view.isWaiting = true
        waiting.append(Row(view: view))
        view.enclosingScrollView?.contentView.postsBoundsChangedNotifications = true
        // Told of as the list goes there, before that's drawn.
        scrolls = scrolls ?? NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification, object: nil, queue: nil
        ) { [weak self] note in
            MainActor.assumeIsolated { self?.fillNear((note.object as? NSClipView)?.enclosingScrollView) }
        }
        start()
    }

    func hasFilled(_ view: LayerLookView) { filled.append(Row(view: view)) }

    /// The ones near what's seen of the list, or near `way`, which it glides along to get there.
    func fillNear(_ list: NSScrollView?, along way: CGFloat = 0) {
        guard let list, !waiting.isEmpty else { return }
        // Further than it goes at a time, as a quick scroll may be drawn ahead of this.
        let near = waiting.compactMap(\.view).filter { $0.enclosingScrollView === list && $0.isNear(0.5, along: way) }
        for view in near { view.fill() }
        start()
    }

    private func start() {
        work = work ?? Task { [weak self] in
            repeat { try? await Task.sleep(for: .milliseconds(24)) } while self?.goOn() == true
            self?.rest()
        }
    }

    /// Fills the nearest ones, or empties some of the furthest, in much less than a frame's time. False once
    /// there's nothing to do until the list goes on.
    private func goOn() -> Bool {
        waiting.removeAll {
            guard let view = $0.view else { return true }
            guard view.window == nil || view.isFilled else { return false }
            view.isWaiting = false
            return true
        }
        filled.removeAll { $0.view?.isFilled != true }
        let next = waiting.compactMap(\.view).map { ($0, $0.distance() ?? 0) }.filter { $0.1 <= Self.reach }.sorted { $0.1 < $1.1 }.prefix(3)
        guard next.isEmpty else {
            for (view, _) in next { view.fill() }
            return true
        }
        let past = filled.compactMap(\.view).filter { ($0.distance() ?? 0) > Self.limit }.prefix(3)
        for view in past { view.empty() }
        return !past.isEmpty
    }

    private func rest() {
        work = nil
        guard waiting.isEmpty, let scrolls else { return }
        NotificationCenter.default.removeObserver(scrolls)
        self.scrolls = nil
    }
}
#endif
