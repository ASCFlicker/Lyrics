import Foundation
import QuartzCore
import Testing
@testable import Lyrics

@MainActor
@Suite("Instrumental dots")
struct InstrumentalDotsTests {
    private let layer = InstrumentalDotsLayer()
    private var dots: [CALayer] { layer.dots.sublayers ?? [] }
    private var breath: CAKeyframeAnimation? {
        layer.dots.animation(forKey: InstrumentalDotsLayer.breathKey) as? CAKeyframeAnimation
    }
    private var scale: CGFloat { layer.dots.transform.m11 }

    private func update(_ fills: [Double] = [0, 0, 0], at progressMs: Int = 0, _ breath: InstrumentalDotsLayer.Breath = .running) {
        layer.update(fills: fills, progressMs: progressMs, breath: breath)
    }

    /// Core Animation drops an animation at the end of the transaction if its layer isn't in a window.
    private func inOneTransaction(_ body: () throws -> Void) rethrows {
        CATransaction.begin()
        defer { CATransaction.commit() }
        try body()
    }

    @Test func breathesOnTheWallClock() throws {
        update()
        let breath = try #require(breath)
        #expect(breath.duration == 2.4 && breath.repeatCount == .infinity && !breath.isRemovedOnCompletion)
        let values = try #require(breath.values as? [CGFloat])
        #expect(abs(values[12] - 1.08) < 1e-9 && abs(values[36] - 0.92) < 1e-9 && abs(values[0] - values[48]) < 1e-9)
        // How far straight lines between the values stray from the sine.
        for step in 0..<480 {
            let (index, part) = (step / 10, CGFloat(step % 10) / 10)
            let drawn = values[index] + (values[index + 1] - values[index]) * part
            #expect(abs(drawn - InstrumentalDotsLayer.scale(at: Double(step) / 480)) < 0.0002)
        }
        let elapsed = (CACurrentMediaTime() - breath.beginTime) / 2.4
        let wall = Date().timeIntervalSinceReferenceDate / 2.4
        #expect(abs(InstrumentalDotsLayer.scale(at: elapsed) - InstrumentalDotsLayer.scale(at: wall)) < 0.005)
    }

    @Test func ticksLeaveTheBreathAlone() throws {
        update()
        let began = try #require(breath).beginTime
        update([0.1, 0, 0], at: 200)
        #expect(breath?.beginTime == began)
    }

    @Test func pausingRestsAndEndingHolds() {
        update()
        update(at: 0, .none)
        #expect(breath == nil && scale == 1)
        update()
        #expect(breath != nil && scale == 1)
        update(at: 200, .held)
        let held = scale
        #expect(breath == nil && (0.92...1.08).contains(held))
        update(at: 400, .held)
        #expect(scale == held)
    }

    @Test func onlyADotThatLightsUpEases() throws {
        try inOneTransaction {
            update([0.5, 0, 0])
            #expect(dots.count == 3 && dots.allSatisfy { $0.animationKeys() == nil })
            #expect(abs(dots[0].opacity - 0.65) < 1e-6 && abs(dots[1].opacity - 0.3) < 1e-6)

            update([0.6, 0, 0], at: 200)
            let key = try #require(dots[0].animationKeys()?.first)
            let easing = try #require(dots[0].animation(forKey: key) as? CABasicAnimation)
            #expect(easing.duration == 0.2 && easing.isAdditive && easing.toValue as? Double == 0)
            #expect(abs((easing.fromValue as? Double ?? 0) + 0.07) < 1e-6)
            #expect(dots[1].animationKeys() == nil && dots[2].animationKeys() == nil)

            // Another break without a tick of the clock doesn't ease.
            update([0, 1, 0], at: 200)
            #expect(dots[1].opacity == 1 && dots[1].animationKeys() == nil)
        }
    }

    @Test func theyFollowTheClockWithoutAnotherUpdate() {
        inOneTransaction {
            let clock = PlaybackClock(), length = InstrumentalBreak(nextIndex: 0, start: 10, end: 16.5)
            clock.update(10_000)
            layer.follow(clock, fills: DotFills(length), breath: .running)
            #expect(dots.map(\.opacity) == [0.3, 0.3, 0.3])
            clock.update(13_000)
            #expect(abs(dots[0].opacity - 1) < 1e-6 && abs(dots[1].opacity - 0.65) < 1e-6 && dots[2].opacity == 0.3)
            #expect(dots[0].animationKeys()?.count == 1)
            #expect(breath != nil)
            // Out of sight they wait, and are where they should be as they come back.
            clock.setInSight(false)
            clock.update(16_000)
            #expect(dots[2].opacity == 0.3)
            clock.setInSight(true)
            #expect(dots.allSatisfy { $0.opacity == 1 })
            #expect(!DotFills(length).isEnding(at: 15_999) && DotFills(length).isEnding(at: 16_000))
        }
    }

    @Test func dotsKeepTheirSpacing() {
        update()
        layer.frame = CGRect(x: 0, y: 0, width: 54, height: 12)
        layer.layoutIfNeeded()
        #expect(dots.map(\.frame.minX) == [0, 21, 42])
        #expect(dots.allSatisfy { $0.frame.size == CGSize(width: 12, height: 12) && $0.cornerRadius == 6 })
        #expect(layer.dots.frame == layer.bounds)
    }
}
