import QuartzCore
import SwiftUI

/// Draws `MeshBackdrop`'s drift with Core Animation. Every `interval` it renders one exact
/// `MeshGradient`, and the render server fades between them, so no SwiftUI frame runs in the app.
///
/// The points drift slowly enough that a fade between two moments a second apart looks the same as
/// the mesh halfway. `Benchmarks/mesh/drift.sh` measures how close it comes.
@MainActor
final class MeshDrift {
    /// Seconds between exact snapshots.
    static let interval: TimeInterval = 1
    /// A snapshot is stretched over the view. The mesh is smooth and its points are shares of the
    /// size, so one square fits every window.
    static let side = 256

    let layer: CALayer
    private(set) var colors: [Color] = []
    private(set) var isRunning = false
    private var snapshots: [Int: CGImage] = [:]
    private var timer: Timer?
    var isTicking: Bool { timer != nil }

    init(layer: CALayer) {
        self.layer = layer
        layer.contentsGravity = .resize
        layer.isOpaque = true
    }

    isolated deinit {
        timer?.invalidate()
    }

    func update(colors: [Color], isRunning: Bool) {
        guard colors != self.colors || isRunning != self.isRunning else { return }
        if colors != self.colors {
            self.colors = colors
            snapshots = [:]
        }
        self.isRunning = isRunning
        if isOnScreen { start() }
    }

    /// Whether the layer is in a window whose scene is in front. Core Animation drops the fade when
    /// it isn't, and drawing in the background isn't allowed on iOS, so nothing renders until then.
    var isOnScreen = false {
        didSet {
            guard isOnScreen != oldValue else { return }
            if isOnScreen { start() } else { stop() }
        }
    }

    private func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func start() {
        stop()
        guard !colors.isEmpty else { return }
        guard isRunning else {
            hold(at: Date.timeIntervalSinceReferenceDate)
            return
        }
        advance()
        let timer = Timer(timeInterval: Self.interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.advance() }
        }
        timer.tolerance = Self.interval / 4
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// Fades through the snapshots around `time`. They reach a whole interval past the next call,
    /// so one that comes late doesn't show.
    func advance(
        at time: TimeInterval = Date.timeIntervalSinceReferenceDate,
        mediaTime: CFTimeInterval = CACurrentMediaTime()
    ) {
        let first = Int((time / Self.interval).rounded(.down))
        let knots = Array(first...first + 3)
        snapshots = snapshots.filter { knots.contains($0.key) }
        let images = knots.compactMap { knot -> CGImage? in
            if snapshots[knot] == nil {
                snapshots[knot] = Self.snapshot(colors, at: Double(knot) * Self.interval)
            }
            return snapshots[knot]
        }
        guard images.count == knots.count else { return }
        let fade = CAKeyframeAnimation(keyPath: "contents")
        fade.values = images
        fade.calculationMode = .linear
        fade.beginTime = layer.convertTime(mediaTime, from: nil) + Double(first) * Self.interval - time
        fade.duration = Double(knots.count - 1) * Self.interval
        fade.fillMode = .both
        fade.isRemovedOnCompletion = false
        let rate = Float(1 / MeshBackdrop.frameInterval)
        fade.preferredFrameRateRange = CAFrameRateRange(minimum: rate, maximum: rate, preferred: rate)
        withoutActions {
            layer.contents = images.last
            layer.add(fade, forKey: "drift")
        }
    }

    func hold(at time: TimeInterval) {
        snapshots = [:]
        guard let image = Self.snapshot(colors, at: time) else { return }
        withoutActions {
            layer.contents = image
            layer.removeAnimation(forKey: "drift")
        }
    }

    private func withoutActions(_ change: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        change()
        CATransaction.commit()
    }

    static func snapshot(_ colors: [Color], at time: TimeInterval) -> CGImage? {
        let renderer = ImageRenderer(content: MeshGradient(
            width: 3, height: 3, points: MeshBackdrop.points(at: time), colors: colors
        ).frame(width: CGFloat(side), height: CGFloat(side)))
        renderer.scale = 1
        renderer.isOpaque = true
        // The linear modes give these dark palettes the wrong colors.
        renderer.colorMode = .nonLinear
        return renderer.cgImage
    }
}

#if os(macOS)
struct MeshDriftView: NSViewRepresentable {
    let colors: [Color]
    let isRunning: Bool

    func makeNSView(context: Context) -> DriftView { DriftView() }
    func updateNSView(_ view: DriftView, context: Context) {
        view.drift.update(colors: colors, isRunning: isRunning)
    }

    final class DriftView: NSView {
        let drift = MeshDrift(layer: CALayer())

        init() {
            super.init(frame: .zero)
            layer = drift.layer
            wantsLayer = true
        }

        required init?(coder: NSCoder) { nil }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            drift.isOnScreen = window != nil
        }
    }
}
#else
struct MeshDriftView: UIViewRepresentable {
    let colors: [Color]
    let isRunning: Bool

    func makeUIView(context: Context) -> DriftView { DriftView() }
    func updateUIView(_ view: DriftView, context: Context) {
        view.drift.update(colors: colors, isRunning: isRunning)
    }

    final class DriftView: UIView {
        private(set) lazy var drift = MeshDrift(layer: layer)

        init() {
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            let center = NotificationCenter.default
            center.addObserver(self, selector: #selector(sceneLeft), name: UIScene.didEnterBackgroundNotification, object: nil)
            center.addObserver(self, selector: #selector(sceneCame), name: UIScene.willEnterForegroundNotification, object: nil)
        }

        required init?(coder: NSCoder) { nil }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            drift.isOnScreen = window.map { $0.windowScene?.activationState != .background } ?? false
        }

        @objc private func sceneLeft(_ note: Notification) {
            if note.object as? UIScene === window?.windowScene { drift.isOnScreen = false }
        }

        /// The scene still counts as in the background here.
        @objc private func sceneCame(_ note: Notification) {
            if let window, note.object as? UIScene === window.windowScene { drift.isOnScreen = true }
        }
    }
}
#endif
