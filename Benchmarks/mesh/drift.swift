// drift.sh builds this with the production MeshBackdrop and MeshDrift.
import Metal
import QuartzCore
import SwiftUI

let width = 640, height = 400
let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

func cpuSeconds() -> Double {
    var usage = rusage()
    getrusage(RUSAGE_SELF, &usage)
    return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec)
        + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1e6
}

/// Levels out of 255, from the top row.
@MainActor func exact(_ colors: [Color], at time: Double) -> [Float] {
    let renderer = ImageRenderer(content: MeshGradient(
        width: 3, height: 3, points: MeshBackdrop.points(at: time), colors: colors
    ).frame(width: CGFloat(width), height: CGFloat(height)))
    renderer.isOpaque = true
    var out = [UInt8](repeating: 0, count: width * height * 4)
    let context = CGContext(
        data: &out, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
        space: sRGB, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
    )!
    context.draw(renderer.cgImage!, in: CGRect(x: 0, y: 0, width: width, height: height))
    return out.map(Float.init)
}

let device = MTLCreateSystemDefaultDevice()!
let queue = device.makeCommandQueue()!
let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba32Float, width: width, height: height, mipmapped: false)
descriptor.usage = [.renderTarget, .shaderRead]
descriptor.storageMode = .shared
let texture = device.makeTexture(descriptor: descriptor)!
let renderer = CARenderer(mtlTexture: texture, options: [
    kCARendererColorSpace: sRGB, kCARendererMetalCommandQueue: queue
])

/// The layer as Core Animation draws it. Its texture starts at the bottom row.
func composited(at mediaTime: Double) -> [Float] {
    renderer.beginFrame(atTime: mediaTime, timeStamp: nil)
    renderer.addUpdate(renderer.bounds)
    renderer.render()
    renderer.endFrame()
    let buffer = queue.makeCommandBuffer()!
    buffer.commit()
    buffer.waitUntilCompleted()
    var out = [Float](repeating: 0, count: width * height * 4)
    texture.getBytes(&out, bytesPerRow: width * 16, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
    return (0..<height).reversed().flatMap { out[$0 * width * 4..<($0 + 1) * width * 4] }.map { $0 * 255 }
}

/// Without alpha, which would only dilute it.
func difference(_ a: [Float], _ b: [Float]) -> [Float] {
    a.indices.filter { $0 % 4 != 3 }.map { abs(a[$0] - b[$0]) }
}
func report(_ name: String, _ values: [Float]) {
    let sorted = values.sorted()
    print(String(format: "%@: levels mean %.3f p99 %.2f max %.2f", name,
                 sorted.reduce(0) { $0 + Double($1) } / Double(sorted.count),
                 sorted[sorted.count * 99 / 100], sorted.last!))
}

MainActor.assumeIsolated {
    let layer = CALayer()
    layer.frame = CGRect(x: 0, y: 0, width: width, height: height)
    renderer.layer = layer
    renderer.bounds = layer.bounds
    for (name, colors) in [("night", MeshBackdrop.night), ("spotify", MeshBackdrop.spotify)] {
        var fades: [Float] = [], knots: [Float] = [], frozen: [Float] = [], steps: [Float] = []
        for start in [3.0, 40, 111, 300, 500] {
            let drift = MeshDrift(layer: layer)
            drift.update(colors: colors, isRunning: true)
            let now = CACurrentMediaTime()
            drift.advance(at: start, mediaTime: now)
            CATransaction.flush()
            let first = exact(colors, at: start)
            for offset in [0.0, 0.5, 1, 1.5] {
                let mesh = exact(colors, at: start + offset)
                let error = difference(composited(at: now + offset), mesh)
                if offset.truncatingRemainder(dividingBy: 1) == 0 { knots += error } else { fades += error }
                if offset == 1.5 { frozen += difference(first, mesh) }
            }
            steps += difference(first, exact(colors, at: start + MeshBackdrop.frameInterval))
        }
        report("\(name), at a snapshot", knots)
        report("\(name), halfway through a fade", fades)
        report("\(name), exact mesh, one 15 fps frame to the next", steps)
        report("\(name), exact mesh, 1.5 s apart", frozen)
    }

    // What the app does for each second of drift. Neither includes the render server.
    let host = NSHostingView(rootView: MeshGradient(width: 3, height: 3, points: MeshBackdrop.points(at: 0), colors: MeshBackdrop.night))
    host.frame = layer.frame
    host.wantsLayer = true
    let hostWindow = NSWindow(contentRect: layer.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    hostWindow.contentView = host
    let hosted = CALayer()
    hosted.frame = layer.frame
    let drift = MeshDrift(layer: hosted)
    drift.update(colors: MeshBackdrop.night, isRunning: true)
    let seconds = 60
    for round in 0..<4 {
        var start = cpuSeconds()
        for frame in 0..<seconds * 15 {
            host.rootView = MeshGradient(width: 3, height: 3, points: MeshBackdrop.points(at: Double(frame) / 15), colors: MeshBackdrop.night)
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
            CATransaction.flush()
        }
        let swiftUI = cpuSeconds() - start
        start = cpuSeconds()
        for second in 0..<seconds {
            drift.advance(at: Double(round * 1000 + second))
            // The image is drawn when something reads it, as Core Animation does at the commit.
            for image in (hosted.animation(forKey: "drift") as! CAKeyframeAnimation).values! { _ = (image as! CGImage).dataProvider!.data }
            CATransaction.flush()
        }
        let fades = cpuSeconds() - start
        if round > 0 {
            print(String(format: "CPU ms per second of drift: SwiftUI at 15 fps %.2f, fades %.2f",
                         swiftUI / Double(seconds) * 1000, fades / Double(seconds) * 1000))
        }
    }
    let mounted = NSHostingView(rootView: MeshBackdrop().frame(width: 640, height: 400))
    let window = NSWindow(contentRect: layer.frame, styleMask: [.borderless], backing: .buffered, defer: true)
    window.contentView = mounted
    mounted.layoutSubtreeIfNeeded()
    func find(_ view: NSView) -> MeshDriftView.DriftView? {
        (view as? MeshDriftView.DriftView) ?? view.subviews.lazy.compactMap(find).first
    }
    print("Hosted in SwiftUI: draws \(find(mounted)?.layer?.contents != nil), size \(find(mounted)?.frame.size ?? .zero)")
}
