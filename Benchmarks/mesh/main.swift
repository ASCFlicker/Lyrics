// run.sh puts the production MeshBackdrop above this, so its real points and palettes are drawn.
let width = 160, height = 100

/// The mesh in sRGB floats, so steps smaller than one 8-bit level still show.
@MainActor func pixels(_ colors: [Color], at time: Double) -> [Float] {
    let renderer = ImageRenderer(content: MeshGradient(
        width: 3, height: 3, points: MeshBackdrop.points(at: time), colors: colors
    ).frame(width: CGFloat(width), height: CGFloat(height)))
    renderer.colorMode = .extendedLinear
    let image = renderer.cgImage!
    var out = [Float](repeating: 0, count: width * height * 4)
    out.withUnsafeMutableBytes { bytes in
        let context = CGContext(
            data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 32, bytesPerRow: width * 16,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                | CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        )!
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    }
    return out
}

/// CIELAB, D65.
func lab(_ p: ArraySlice<Float>) -> SIMD3<Double> {
    let c = p.prefix(3).map { v -> Double in
        let v = Double(max(0, v))
        return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
    }
    func f(_ t: Double) -> Double { t > 216.0 / 24389 ? cbrt(t) : (24389.0 / 27 * t + 16) / 116 }
    let x = f((0.4124 * c[0] + 0.3576 * c[1] + 0.1805 * c[2]) / 0.9505)
    let y = f(0.2126 * c[0] + 0.7152 * c[1] + 0.0722 * c[2])
    let z = f((0.0193 * c[0] + 0.1192 * c[1] + 0.9505 * c[2]) / 1.089)
    return [116 * y - 16, 500 * (x - y), 200 * (y - z)]
}

func percentile(_ sorted: [Double], _ p: Double) -> Double { sorted[Int(Double(sorted.count - 1) * p)] }

// Both waves come back together after 2π / 0.01 seconds, so these phases cover the whole drift.
let phases = stride(from: 0.0, to: 2 * .pi / 0.01, by: 4.1).map { $0 }
print("\(phases.count) phases. Step = change from one frame to the next, over every pixel and phase.")
print("At some phases a few pixels jump by up to about 6 levels at any rate, even 8 ms apart, so max can't rank rates.")
print("Movement is the fastest control point, as a share of the view's side.")
MainActor.assumeIsolated {
    for (name, colors) in [("night", MeshBackdrop.night), ("spotify", MeshBackdrop.spotify)] {
        let starts = phases.map { pixels(colors, at: $0) }
        let startLabs = starts.map { s in stride(from: 0, to: s.count, by: 4).map { lab(s[$0..<$0 + 4]) } }
        for fps in [30.0, 20, 15, 12, 10, 6] {
            var levels: [Double] = [], move: Float = 0
            var steps: [Double] = []
            for (i, time) in phases.enumerated() {
                let next = pixels(colors, at: time + 1 / fps)
                for (n, j) in stride(from: 0, to: next.count, by: 4).enumerated() {
                    let d = lab(next[j..<j + 4]) - startLabs[i][n]
                    steps.append((d * d).sum().squareRoot())
                    levels.append(Double((j..<j + 3).map { abs(next[$0] - starts[i][$0]) }.max()!) * 255)
                }
                for (a, b) in zip(MeshBackdrop.points(at: time), MeshBackdrop.points(at: time + 1 / fps)) {
                    move = max(move, abs(a.x - b.x), abs(a.y - b.y))
                }
            }
            steps.sort()
            levels.sort()
            let visible = Double(levels.count { $0 > 1 }) / Double(levels.count)
            print(String(format: "%@ %2.0f fps  move %.3f%%  levels p99.9 %.2f max %.2f, over 1: %.3f%%  ΔE76 median %.3f p99 %.3f p99.9 %.3f",
                         name, fps, move * 100, percentile(levels, 0.999), levels.last!, visible * 100,
                         percentile(steps, 0.5), percentile(steps, 0.99), percentile(steps, 0.999)))
        }
    }
}
