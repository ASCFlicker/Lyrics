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
    case easeOut(TimeInterval)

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
        case .easeOut(let duration):
            let animation = CABasicAnimation(keyPath: keyPath)
            animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
            animation.duration = duration
            return animation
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

    func animation(_ keyPath: String) -> CABasicAnimation? {
        let way = to - from
        return abs(way) < 0.0005 ? nil : motion.animation(keyPath, velocity: velocity / way)
    }
}

/// Has the render server fade and scale `content`, which the app would otherwise do again for every frame.
/// `content` is built again only as `id` changes, or the environment that text goes by.
struct LayerLook<Content: View, ID: Equatable, Moment: Equatable>: NSViewRepresentable {
    let look: StepBack
    let motion: StepMotion
    /// Another look that comes with another moment is moved to, as is one that comes with an animation.
    let moment: Moment
    let id: ID
    @ViewBuilder let content: Content

    @MainActor
    final class Coordinator {
        fileprivate var shown: (id: ID, environment: TextEnvironment)?
        fileprivate var moment: Moment?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> LayerLookView {
        context.coordinator.shown = (id, TextEnvironment(context.environment))
        return LayerLookView(hosting: NSHostingController(rootView: root(context.environment)))
    }

    func updateNSView(_ view: LayerLookView, context: Context) {
        let new = (id: id, environment: TextEnvironment(context.environment))
        if let old = context.coordinator.shown, old != new {
            context.coordinator.shown = new
            view.hosting.rootView = root(context.environment)
        }
        let moves = context.coordinator.moment != moment || context.transaction.animation != nil
        context.coordinator.moment = moment
        view.show(look, isMirrored: new.environment.direction == .rightToLeft, motion: moves ? motion : nil)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: LayerLookView, context: Context) -> CGSize? {
        nsView.hosting.sizeThatFits(in: CGSize(width: proposal.width ?? .greatestFiniteMagnitude, height: .greatestFiniteMagnitude))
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
    let hosting: NSHostingController<AnyView>
    private var look: StepBack?
    private var isMirrored = false
    private var scaling: Course?
    private var fading: Course?

    init(hosting: NSHostingController<AnyView>) {
        self.hosting = hosting
        super.init(frame: .zero)
        hosting.sizingOptions = []
        (hosting.view as? NSHostingView<AnyView>)?.safeAreaRegions = []
        wantsLayer = true
        addSubview(hosting.view)
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }

    // The view around it hears of clicks, and tells VoiceOver what's here.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }
    override func accessibilityChildren() -> [Any]? { [] }

    override func layout() {
        super.layout()
        guard hosting.view.frame != bounds else { return }
        hosting.view.frame = bounds
        withoutActions { layer?.sublayerTransform = transform }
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
        if let animation = scaling.animation("sublayerTransform") {
            animation.fromValue = from.transform
            layer.add(animation, forKey: "scale")
        }
        if let animation = fading.animation("opacity") {
            animation.fromValue = from.opacity
            layer.add(animation, forKey: "fade")
        }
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
#endif
