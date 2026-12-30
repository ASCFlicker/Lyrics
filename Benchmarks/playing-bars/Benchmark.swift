import AppKit
import Combine
import QuartzCore
import SwiftUI

/// Headless comparison of the original 30 Hz GeometryReader/ForEach/Capsule bars,
/// a 30 Hz SwiftUI Canvas alternative, and the production Core Animation layer controller.
/// No NSWindow is created or shown.
private final class FrameClock: ObservableObject {
    @Published var time: TimeInterval = 0
}

private struct BaselineBars: View {
    @ObservedObject var clock: FrameClock
    private static let bars: [(still: Double, speed: Double)] = [(0.5, 7.1), (1, 5.3), (0.65, 8.3), (0.85, 6.2)]

    var body: some View {
        let time = clock.time
        GeometryReader { geo in
            HStack(spacing: geo.size.width * 0.12) {
                ForEach(Self.bars.indices, id: \.self) { index in
                    Capsule()
                        .frame(height: geo.size.height * height(of: Self.bars[index], at: time))
                }
            }
            .frame(maxHeight: .infinity)
        }
    }

    private func height(of bar: (still: Double, speed: Double), at time: TimeInterval) -> Double {
        let wave = sin(time * bar.speed + bar.still * 9) * 0.6 + sin(time * bar.speed * 0.47 + bar.still * 4) * 0.4
        return 0.62 + 0.38 * wave
    }
}

private struct CanvasBars: View {
    @ObservedObject var clock: FrameClock

    var body: some View {
        let time = clock.time
        Canvas { context, size in
            guard size.width > 0, size.height > 0 else { return }
            let spacing = size.width * PlayingBarsModel.spacingFraction
            let barWidth = (size.width - spacing * 3) / 4
            for index in 0..<4 {
                let spec = PlayingBarsModel.specs[index]
                let fraction = PlayingBarsModel.heightFraction(still: spec.still, speed: spec.speed, at: time)
                let barHeight = size.height * CGFloat(fraction)
                let rect = CGRect(
                    x: CGFloat(index) * (barWidth + spacing),
                    y: (size.height - barHeight) * 0.5,
                    width: barWidth,
                    height: barHeight
                )
                context.fill(Path(roundedRect: rect, cornerRadius: min(barWidth, barHeight) * 0.5), with: .foreground)
            }
        }
    }
}

private struct RowStack<Content: View>: View {
    let rows: Int
    let content: () -> Content

    var body: some View {
        VStack(spacing: 4) {
            ForEach(0..<rows, id: \.self) { _ in
                content()
                    .foregroundStyle(.white)
                    .frame(width: 20, height: 14)
            }
        }
    }
}

private func threadCPUNs() -> UInt64 {
    clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
}

private func makeBitmapContext(width: Int, height: Int) -> CGContext {
    CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
}

@MainActor
private func benchNSHosting<V: View>(name: String, rows: Int, frames: Int, clock: FrameClock, view: V) {
    let hosting = NSHostingView(rootView: view)
    hosting.frame = NSRect(x: 0, y: 0, width: 24, height: CGFloat(rows * 18))
    let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds)!
    for frame in 0..<10 {
        clock.time = Double(frame) / 30.0
        hosting.layoutSubtreeIfNeeded()
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
    }
    let cpuStart = threadCPUNs()
    let wallStart = ContinuousClock.now
    for frame in 0..<frames {
        clock.time = Double(frame) / 30.0
        hosting.layoutSubtreeIfNeeded()
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
    }
    let wallMs = (ContinuousClock.now - wallStart) / .milliseconds(1)
    let cpuMs = Double(threadCPUNs() - cpuStart) / 1e6
    print(String(format: "%-20s rows=%2d wall=%7.2fms cpu=%7.2fms cpu/frame=%.4fms cpu/row/frame=%.4fms",
                 (name as NSString).utf8String!, rows, wallMs, cpuMs, cpuMs / Double(frames), cpuMs / Double(frames * rows)))
}

@MainActor
private func benchImageRenderer<V: View>(name: String, rows: Int, frames: Int, clock: FrameClock, view: V) {
    let context = makeBitmapContext(width: 48, height: rows * 36)
    let renderer = ImageRenderer(content: view)
    renderer.scale = 2
    for frame in 0..<10 {
        clock.time = Double(frame) / 30.0
        renderer.render { _, draw in draw(context) }
    }
    let cpuStart = threadCPUNs()
    let wallStart = ContinuousClock.now
    for frame in 0..<frames {
        clock.time = Double(frame) / 30.0
        renderer.render { _, draw in draw(context) }
    }
    let wallMs = (ContinuousClock.now - wallStart) / .milliseconds(1)
    let cpuMs = Double(threadCPUNs() - cpuStart) / 1e6
    print(String(format: "%-20s rows=%2d wall=%7.2fms cpu=%7.2fms cpu/frame=%.4fms cpu/row/frame=%.4fms",
                 (name as NSString).utf8String!, rows, wallMs, cpuMs, cpuMs / Double(frames), cpuMs / Double(frames * rows)))
}

@MainActor
private func benchCoreAnimation(rows: Int, frames: Int) {
    let root = CALayer()
    root.frame = CGRect(x: 0, y: 0, width: 24, height: CGFloat(rows * 18))
    let white = CGColor(gray: 1, alpha: 1)
    let controllers = (0..<rows).map { index -> PlayingBarsLayerController in
        let holder = CALayer()
        holder.frame = CGRect(x: 2, y: CGFloat(index * 18) + 2, width: 20, height: 14)
        let controller = PlayingBarsLayerController()
        controller.attach(to: holder)
        root.addSublayer(holder)
        return controller
    }

    let setupStart = threadCPUNs()
    for controller in controllers {
        controller.update(isPlaying: true, reduceMotion: false, color: white, now: 1000, mediaTime: 100)
        controller.layout(size: CGSize(width: 20, height: 14), now: 1000, mediaTime: 100)
    }
    let setupMs = Double(threadCPUNs() - setupStart) / 1e6
    print(String(format: "%-20s rows=%2d setup=%7.4fms (%.4fms/row)  per-frame main-thread=0.0000ms (0 ticks)",
                 ("CA setup" as NSString).utf8String!, rows, setupMs, setupMs / Double(rows)))

    // Conservative CPU proxy: force a full software CALayer.render(in:) every frame.
    let context = makeBitmapContext(width: 48, height: rows * 36)
    context.scaleBy(x: 2, y: 2)
    root.render(in: context)
    let cpuStart = threadCPUNs()
    let wallStart = ContinuousClock.now
    for frame in 0..<frames {
        let time = 1000.0 + Double(frame) / 30.0
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for controller in controllers {
            for (index, bar) in controller.bars.enumerated() {
                let fraction = PlayingBarsModel.specs[index].fraction(at: time)
                bar.bounds.size.height = 14 * CGFloat(fraction)
            }
        }
        CATransaction.commit()
        root.render(in: context)
    }
    let wallMs = (ContinuousClock.now - wallStart) / .milliseconds(1)
    let cpuMs = Double(threadCPUNs() - cpuStart) / 1e6
    print(String(format: "%-20s rows=%2d wall=%7.2fms cpu=%7.2fms cpu/frame=%.4fms cpu/row/frame=%.4fms",
                 ("CA sw render proxy" as NSString).utf8String!, rows, wallMs, cpuMs, cpuMs / Double(frames), cpuMs / Double(frames * rows)))
}

@MainActor
private func verifyControllerBehavior() {
    let root = CALayer()
    let controller = PlayingBarsLayerController()
    controller.attach(to: root)
    let white = CGColor(gray: 1, alpha: 1)
    let gray = CGColor(gray: 0.5, alpha: 1)

    controller.update(isPlaying: true, reduceMotion: false, color: white, now: 10, mediaTime: 100)
    precondition(controller.bars.allSatisfy { ($0.animationKeys() ?? []).isEmpty })
    precondition(controller.bars.allSatisfy { $0.backgroundColor == white })

    let initial = CGSize(width: 20, height: 14)
    controller.layout(size: initial, now: 10, mediaTime: 100)
    for (index, bar) in controller.bars.enumerated() {
        let spec = PlayingBarsModel.specs[index]
        precondition(spec.keyframes.first == spec.keyframes.last)
        precondition(spec.keyframes.allSatisfy { $0 >= 0.23 && $0 <= 1.0 })
        let wave = bar.animation(forKey: PlayingBarsLayerController.waveKey) as! CAKeyframeAnimation
        precondition(wave.keyPath == "bounds.size.height")
        precondition(wave.repeatCount == .infinity)
        precondition(wave.isRemovedOnCompletion == false)
        precondition(wave.duration == spec.period)
        precondition(wave.beginTime == 100)
        precondition(abs(wave.timeOffset - PlayingBarsModel.phaseOffset(at: 10, period: spec.period)) < 1e-9)
        precondition(bar.animation(forKey: PlayingBarsLayerController.transitionKey) == nil)
        precondition(abs(bar.cornerRadius - bar.bounds.width * 0.5) < 1e-6)
    }

    controller.update(isPlaying: false, reduceMotion: false, color: white, now: 11, mediaTime: 101)
    for bar in controller.bars {
        precondition(bar.animation(forKey: PlayingBarsLayerController.waveKey) == nil)
        precondition(abs(bar.bounds.height - initial.height * 0.22) < 1e-6)
        let ease = bar.animation(forKey: PlayingBarsLayerController.transitionKey) as! CABasicAnimation
        precondition(ease.duration == PlayingBarsModel.transitionDuration)
    }

    controller.update(isPlaying: true, reduceMotion: false, color: gray, now: 12, mediaTime: 102)
    for (index, bar) in controller.bars.enumerated() {
        let spec = PlayingBarsModel.specs[index]
        let offset = PlayingBarsModel.phaseOffset(at: 12 + PlayingBarsModel.transitionDuration, period: spec.period)
        let target = initial.height * CGFloat(spec.fraction(at: offset))
        precondition(bar.backgroundColor == gray)
        precondition(abs(bar.bounds.height - target) < 1e-6)
        let ease = bar.animation(forKey: PlayingBarsLayerController.transitionKey) as! CABasicAnimation
        precondition(abs(((ease.toValue as? CGFloat) ?? -1) - target) < 1e-6)
        let wave = bar.animation(forKey: PlayingBarsLayerController.waveKey) as! CAKeyframeAnimation
        precondition(wave.beginTime == 102 + PlayingBarsModel.transitionDuration)
        precondition(abs(wave.timeOffset - offset) < 1e-9)
    }

    controller.update(isPlaying: true, reduceMotion: true, color: gray, now: 13, mediaTime: 103)
    for (index, bar) in controller.bars.enumerated() {
        precondition((bar.animationKeys() ?? []).isEmpty)
        precondition(abs(bar.bounds.height - initial.height * CGFloat(PlayingBarsModel.specs[index].still)) < 1e-6)
    }

    let bigger = CGSize(width: 40, height: 28)
    controller.layout(size: bigger, now: 14, mediaTime: 104)
    for (index, bar) in controller.bars.enumerated() {
        let expected = PlayingBarsModel.barFrame(in: bigger, index: index, heightFraction: PlayingBarsModel.specs[index].still)
        precondition(abs(bar.bounds.width - expected.width) < 1e-6)
        precondition(abs(bar.bounds.height - expected.height) < 1e-6)
        precondition(abs(bar.position.x - expected.midX) < 1e-6)
        precondition(abs(bar.position.y - bigger.height * 0.5) < 1e-6)
        precondition(abs(bar.cornerRadius - expected.width * 0.5) < 1e-6)
        precondition((bar.animationKeys() ?? []).isEmpty)
    }

    controller.update(isPlaying: true, reduceMotion: false, color: gray, animated: false, now: 15, mediaTime: 105)
    for bar in controller.bars { bar.removeAllAnimations() }
    controller.ensureAnimatingIfNeeded(now: 16, mediaTime: 106)
    for bar in controller.bars {
        let wave = bar.animation(forKey: PlayingBarsLayerController.waveKey) as! CAKeyframeAnimation
        precondition(wave.beginTime == 106)
        precondition(wave.repeatCount == .infinity)
    }
    print("Controller checks passed.")
}

@main
enum PlayingBarsBenchmark {
    @MainActor static func main() {
        verifyControllerBehavior()
        let frames = 300
        for rows in [1, 8, 20] {
            print("--- rows=\(rows), frames=\(frames) (10s @ 30Hz) ---")
            let c1 = FrameClock()
            benchNSHosting(name: "NSHost Baseline", rows: rows, frames: frames, clock: c1, view: RowStack(rows: rows) { BaselineBars(clock: c1) })
            let c2 = FrameClock()
            benchNSHosting(name: "NSHost Canvas", rows: rows, frames: frames, clock: c2, view: RowStack(rows: rows) { CanvasBars(clock: c2) })
            let c3 = FrameClock()
            benchImageRenderer(name: "ImgR Baseline", rows: rows, frames: frames, clock: c3, view: RowStack(rows: rows) { BaselineBars(clock: c3) })
            let c4 = FrameClock()
            benchImageRenderer(name: "ImgR Canvas", rows: rows, frames: frames, clock: c4, view: RowStack(rows: rows) { CanvasBars(clock: c4) })
            benchCoreAnimation(rows: rows, frames: frames)
        }
    }
}
