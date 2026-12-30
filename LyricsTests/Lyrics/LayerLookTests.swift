#if os(macOS)
import SwiftUI
import Testing
@testable import Lyrics

@MainActor
@Suite("Lyric lines that step back in layers")
struct LayerLookTests {
    private static let spring = StepMotion.spring(Spring(response: 0.5, dampingRatio: 0.85))
    private static let sung = StepBack(opacity: 1, scale: 1, anchor: 0.5)
    private static let next = StepBack(opacity: 0.4, scale: 0.8, anchor: 1)

    private func makeView(in window: NSWindow? = nil) throws -> (LayerLookView, CALayer) {
        let view = LayerLookView(hosting: NSHostingController(rootView: AnyView(Text("Porch light"))))
        view.frame = CGRect(x: 0, y: 0, width: 200, height: 100)
        window?.contentView?.addSubview(view)
        view.layoutSubtreeIfNeeded()
        return (view, try #require(view.layer))
    }

    /// Where the view's own `point` is drawn.
    private func seen(_ point: CGPoint, in view: NSView, _ layer: CALayer) -> CGPoint {
        let anchor = CGPoint(x: layer.anchorPoint.x * view.bounds.width, y: layer.anchorPoint.y * view.bounds.height)
        let drawn = CGPoint(x: point.x - anchor.x, y: point.y - anchor.y)
            .applying(CATransform3DGetAffineTransform(layer.sublayerTransform))
        return CGPoint(x: drawn.x + anchor.x, y: drawn.y + anchor.y)
    }

    private func expect(_ a: CGPoint, _ b: CGPoint) {
        #expect(abs(a.x - b.x) < 0.001 && abs(a.y - b.y) < 0.001, "\(a) \(b)")
    }

    @Test func theFirstLookIsThereAtOnce() throws {
        let (view, layer) = try makeView()
        view.show(Self.next, isMirrored: false, motion: Self.spring)
        #expect(layer.animationKeys() == nil)
        #expect(abs(layer.opacity - 0.4) < 0.001)
        // The upcoming ones shrink toward their bottom, at the leading edge.
        expect(seen(CGPoint(x: 0, y: 100), in: view, layer), CGPoint(x: 0, y: 100))
        expect(seen(CGPoint(x: 200, y: 0), in: view, layer), CGPoint(x: 160, y: 20))
    }

    @Test func itShrinksTowardTheRightInRightToLeft() throws {
        let (view, layer) = try makeView()
        view.show(Self.next, isMirrored: true, motion: nil)
        expect(seen(CGPoint(x: 200, y: 100), in: view, layer), CGPoint(x: 200, y: 100))
        expect(seen(CGPoint(x: 0, y: 100), in: view, layer), CGPoint(x: 40, y: 100))
    }

    @Test func itKeepsItsEdgeAsItsSizeChanges() throws {
        let (view, layer) = try makeView()
        view.show(Self.next, isMirrored: false, motion: nil)
        view.frame.size = CGSize(width: 300, height: 60)
        view.layoutSubtreeIfNeeded()
        expect(seen(CGPoint(x: 0, y: 60), in: view, layer), CGPoint(x: 0, y: 60))
        #expect(view.hosting.view.frame.size == CGSize(width: 300, height: 60))
    }

    @Test func aChangeIsAnimatedOnlyWithAMotion() throws {
        let (view, layer) = try makeView()
        view.show(Self.next, isMirrored: false, motion: Self.spring)
        view.show(Self.sung, isMirrored: false, motion: Self.spring)
        let fade = try #require(layer.animation(forKey: "fade") as? CASpringAnimation)
        let spring = Spring(response: 0.5, dampingRatio: 0.85)
        #expect(abs(fade.stiffness - spring.stiffness) < 0.001 && abs(fade.damping - spring.damping) < 0.001)
        #expect(layer.animation(forKey: "scale") != nil)
        view.show(Self.next, isMirrored: false, motion: nil)
        #expect(layer.animationKeys() == nil)
    }

    /// Sent back halfway, it slows down and turns, instead of standing still at once.
    @Test func itKeepsItsSpeedWhenSentElsewhere() throws {
        let there = Course(from: 0, to: 1, after: nil, motion: Self.spring, now: 0)
        #expect(there.animation("opacity").value(forKey: "initialVelocity") as? Double == 0)
        let spring = Spring(response: 0.5, dampingRatio: 0.85)
        let speed = spring.velocity(target: 1.0, time: 0.1)
        #expect(speed > 1)
        let halfway = spring.value(target: 1.0, time: 0.1)
        let back = Course(from: halfway, to: 0, after: there, motion: Self.spring, now: 0.1)
        #expect(abs(back.velocity - speed) < 0.0001)
        // Away from where it's going now.
        let velocity = try #require(back.animation("opacity").value(forKey: "initialVelocity") as? Double)
        #expect(abs(velocity + speed / halfway) < 0.0001)
        #expect(Course(from: 1, to: 1, after: back, motion: Self.spring, now: 9).animation("opacity").value(forKey: "initialVelocity") as? Double == 0)
    }

    /// From the lines to come to the sung ones at once, as in a seek: as small, but toward its other edge.
    @Test func itMovesFromOneEdgeToTheOther() throws {
        let (view, layer) = try makeView()
        view.show(Self.next, isMirrored: false, motion: nil)
        let from = layer.sublayerTransform
        view.show(StepBack(opacity: 0.4, scale: 0.8, anchor: 0), isMirrored: false, motion: Self.spring)
        let scale = try #require(layer.animation(forKey: "scale") as? CABasicAnimation)
        #expect(CATransform3DEqualToTransform(try #require(scale.fromValue as? CATransform3D), from))
        expect(seen(.zero, in: view, layer), .zero)
    }

    /// A line that wraps on its way goes on along the edge it has now.
    @Test func itsWayFollowsItsSize() throws {
        let (view, layer) = try makeView()
        view.show(Self.next, isMirrored: false, motion: nil)
        view.show(Self.sung, isMirrored: false, motion: Self.spring)
        view.frame.size.height = 200
        view.layoutSubtreeIfNeeded()
        let scale = try #require(layer.animation(forKey: "scale") as? CABasicAnimation)
        layer.sublayerTransform = try #require(scale.fromValue as? CATransform3D)
        expect(seen(CGPoint(x: 0, y: 200), in: view, layer), CGPoint(x: 0, y: 200))
        #expect(scale.beginTime > 0)
    }
}
#endif
