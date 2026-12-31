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
        let view = LayerLookView(AnyView(Text("Porch light")))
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
        #expect(view.hosting?.frame.size == CGSize(width: 300, height: 60))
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

    @Test func scrubbingLightsTheLineBeforeItFinishesGrowing() throws {
        let (view, layer) = try makeView()
        view.show(Self.next, isMirrored: false, motion: nil)
        view.show(Self.sung, isMirrored: false, motion: .scrubToLine)
        let fade = try #require(layer.animation(forKey: "fade"))
        let scale = try #require(layer.animation(forKey: "scale"))
        #expect(fade.duration == 0.02)
        #expect(scale.duration == 0.1)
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

    // MARK: In a list

    /// Rows of 100 in a list that shows three of them.
    private func makeList(rows: Int) -> (NSWindow, NSScrollView, [LayerLookView]) {
        let size = CGSize(width: 200, height: 300)
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let list = NSScrollView(frame: CGRect(origin: .zero, size: size)), content = Flipped(frame: CGRect(x: 0, y: 0, width: 200, height: rows * 100))
        list.documentView = content
        window.contentView?.wantsLayer = true
        window.contentView?.addSubview(list)
        let views = (0..<rows).map { row in
            let view = LayerLookView(AnyView(Text("Porch light \(row)")))
            view.frame = CGRect(x: 0, y: row * 100, width: 200, height: 100)
            content.addSubview(view)
            return view
        }
        window.contentView?.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        return (window, list, views)
    }

    private final class Flipped: NSView { override var isFlipped: Bool { true } }

    private func filled(_ views: [LayerLookView]) -> [Int] { views.indices.filter { views[$0].isFilled } }

    @Test func linesFarOffAreFilledBeforeTheListGetsThere() {
        let (window, list, views) = makeList(rows: 60)
        defer { window.close() }
        #expect(filled(views) == Array(0..<4))
        // In the same pass, so that none is seen empty.
        list.contentView.setBoundsOrigin(CGPoint(x: 0, y: 3000))
        #expect(filled(views) == Array(0..<4) + Array(28..<35))
        window.contentView?.layoutSubtreeIfNeeded()
        #expect(views[30].hosting?.frame == views[30].bounds)
    }

    /// Removing a translation higher up can put the next line on screen without scrolling or
    /// resizing it. SwiftUI moves the wrapper around the represented view in that case.
    @Test func aReflowFillsNewlyVisibleLinesInTheSamePass() throws {
        let (window, list, views) = makeList(rows: 20)
        defer { window.close() }
        let view = views[10], content = try #require(list.documentView)
        let wrapper = Flipped(frame: view.frame)
        content.addSubview(wrapper)
        wrapper.addSubview(view)
        view.setFrameOrigin(.zero)
        window.contentView?.layoutSubtreeIfNeeded()
        try #require(!view.isFilled)

        wrapper.setFrameOrigin(CGPoint(x: 0, y: 100))
        window.contentView?.layoutSubtreeIfNeeded()
        #expect(view.distance() == 0)
        #expect(view.hosting?.frame == view.bounds)
    }

    /// The list is there at once, but is seen going past the lines on the way.
    @Test func linesThatAGlidePassesAreFilled() throws {
        let (window, list, views) = makeList(rows: 60)
        defer { window.close() }
        let glide = ScrollGlide()
        glide.attach(to: list)
        try #require(glide.isReady)
        glide.jump(by: 3000, Spring(response: 0.6, dampingRatio: 0.9)) { list.contentView.setBoundsOrigin(CGPoint(x: 0, y: 3000)) }
        #expect(filled(views) == Array(0..<35))
    }

    /// Around what's seen, and not the rest, which would only take longer to go away with the song.
    @Test func linesAroundTheOnesSeenAreFilledInTheEnd() async throws {
        let (window, list, views) = makeList(rows: 60)
        defer { window.close() }
        func settle(at expected: [Int]) async throws {
            for _ in 0..<200 where filled(views) != expected { try await Task.sleep(for: .milliseconds(20)) }
            window.contentView?.layoutSubtreeIfNeeded()
            #expect(filled(views) == expected)
            #expect(expected.allSatisfy { views[$0].hosting?.frame == views[$0].bounds })
        }
        try await settle(at: Array(0..<8))
        // Those far behind are emptied, and filled again on the way back before they're seen.
        list.contentView.setBoundsOrigin(CGPoint(x: 0, y: 3000))
        try await settle(at: Array(25..<38))
        list.contentView.setBoundsOrigin(.zero)
        #expect(filled(views).starts(with: 0..<4))
        try await settle(at: Array(0..<8))
    }

    @Test func linesThatAreGoneAreLetGoOf() async throws {
        weak var line: LayerLookView?
        try autoreleasepool {
            let (window, list, views) = makeList(rows: 20)
            line = try #require(views.first)
            list.documentView = nil
            window.close()
        }
        for _ in 0..<200 where line != nil { try await Task.sleep(for: .milliseconds(20)) }
        #expect(line == nil)
    }

    // MARK: In SwiftUI

    private final class Stage: ObservableObject {
        @Published var look = LayerLookTests.next
        @Published var line = 0
        @Published var words = "Porch light"
        var placed = 0
    }

    private struct Placed: Layout {
        let stage: Stage

        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            MainActor.assumeIsolated { stage.placed += 1 }
            return subviews[0].sizeThatFits(proposal)
        }

        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            subviews[0].place(at: bounds.origin, proposal: proposal)
        }
    }

    private struct StageView: View {
        @ObservedObject var stage: Stage

        var body: some View {
            LayerLook(look: stage.look, moment: stage.line, motion: { _, _ in LayerLookTests.spring }, id: stage.words) {
                Text(stage.words)
            }
        }
    }

    /// Or every line would be, whenever the song goes on to the next.
    @Test func aStepIsAnimatedWithoutLayingOutTheListAgain() async throws {
        let stage = Stage()
        let window = await HostedWindow(size: CGSize(width: 300, height: 200)) { Placed(stage: stage) { StageView(stage: stage) } }
        defer { window.close() }
        let view = try #require(window.views(LayerLookView.self).first), layer = try #require(view.layer)
        #expect(abs(layer.opacity - 0.4) < 0.001 && layer.animationKeys() == nil)

        // SwiftUI compares views of a kind only from the second time on.
        stage.line = 1
        await window.settle()

        let placed = stage.placed
        stage.look = Self.sung
        stage.line = 2
        await window.settle()
        #expect(layer.opacity == 1)
        #expect(layer.animation(forKey: "fade") is CASpringAnimation)
        #expect(stage.placed == placed)

        // At the same line there's nothing to move for.
        stage.look = Self.next
        await window.settle()
        #expect(abs(layer.opacity - 0.4) < 0.001 && layer.animationKeys() == nil)

        let width = view.frame.width
        stage.words = "Porch light on the river"
        await window.settle()
        #expect(view.frame.width > width && stage.placed > placed)
    }
}
#endif
