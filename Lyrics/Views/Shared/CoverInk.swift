import SwiftUI

/// The one color a page is written in, taken from its cover: its title, its songs and Play. Light
/// enough to read on the page, which is the same color, dark (`ground`).
struct CoverInk: Codable, Hashable, Sendable {
    /// sRGB, from 0 to 1.
    var red: Double
    var green: Double
    var blue: Double

    /// For covers without a color of their own, and without a cover.
    static let paper = CoverInk(red: 0.95, green: 0.93, blue: 0.89)

    var color: Color { Color(.sRGB, red: red, green: green, blue: blue) }

    /// Every ink is this light, whatever its hue, so none stands out more than another.
    private static let lightness = 0.86
    /// Pale rather than neon: it goes with the cover's color, seen at its strongest behind it.
    private static let mostChroma = 0.125
    /// Less than this, over the whole cover, is a gray one.
    private static let leastColor = 0.012

    /// The page it's written on: the same hue, dark and flat, so that every record has a color of
    /// its own that can be told before a word is read.
    var ground: CoverInk { self == .paper ? .night : shade(lightness: 0.27, chroma: 0.62) }

    /// Behind something on a page that's dark all over: a color of its own there.
    var card: CoverInk { self == .paper ? CoverInk(red: 0.17, green: 0.165, blue: 0.155) : ground }

    /// To write with on paper.
    var pigment: CoverInk { self == .paper ? .night : shade(lightness: 0.56, chroma: 1.25) }

    private func shade(lightness: Double, chroma: Double) -> CoverInk {
        let ink = OKLab(SIMD3(red, green, blue))
        return OKLab(lightness: lightness, a: ink.a * chroma, b: ink.b * chroma).shown
    }

    /// What everything without a cover of its own is on, such as the Library.
    static let night = CoverInk(red: 0.074, green: 0.070, blue: 0.068)

    /// The hue there's the most of on the cover, the vivid parts counting for more: a neon sign on
    /// a dark street rather than the street. `pixels` are sRGB, from 0 to 1.
    static func measure(_ pixels: [SIMD3<Double>]) -> CoverInk {
        guard !pixels.isEmpty else { return paper }
        let bins = 36
        var weights = [Double](repeating: 0, count: bins)
        let colors = pixels.map { pixel -> (a: Double, b: Double, weight: Double) in
            let lab = OKLab(pixel)
            let chroma = hypot(lab.a, lab.b)
            // Nearly black pixels have a hue too, but not one to be seen.
            let light = min(max((lab.lightness - 0.2) / 0.35, 0), 1)
            let weight = pow(chroma, 1.6) * light
            let turn = atan2(lab.b, lab.a) / (2 * .pi)
            weights[Int((turn - turn.rounded(.down)) * Double(bins)) % bins] += weight
            return (lab.a, lab.b, weight)
        }
        // Each hue with its neighbors, as one color on a cover spreads over a few.
        let spread = weights.indices.map { bin in
            (-2...2).map { weights[(bin + $0 + bins) % bins] / Double(1 + abs($0)) }.reduce(0, +)
        }
        guard let best = spread.indices.max(by: { spread[$0] < spread[$1] }) else { return paper }
        let hue = (Double(best) + 0.5) / Double(bins) * 2 * .pi
        // The average color around it.
        var sum = (a: 0.0, b: 0.0, weight: 0.0)
        for color in colors where color.a * cos(hue) + color.b * sin(hue) > 0.86 * hypot(color.a, color.b) {
            sum.a += color.a * color.weight
            sum.b += color.b * color.weight
            sum.weight += color.weight
        }
        guard sum.weight > 0 else { return paper }
        let a = sum.a / sum.weight, b = sum.b / sum.weight
        let chroma = hypot(a, b)
        let amount = colors.reduce(0) { $0 + hypot($1.a, $1.b) } / Double(colors.count)
        guard chroma > 0.02, amount > leastColor else { return paper }
        var strength = min(chroma, mostChroma)
        var ink = OKLab(lightness: lightness, a: a / chroma * strength, b: b / chroma * strength).rgb
        // Paler, until the screen can show it.
        while strength > 0.01, ink.max() > 1 || ink.min() < 0 {
            strength *= 0.94
            ink = OKLab(lightness: lightness, a: a / chroma * strength, b: b / chroma * strength).rgb
        }
        return CoverInk(red: ink.x, green: ink.y, blue: ink.z)
    }

    /// Björn Ottosson's color space, where equal steps look equal and hue stays put as a color
    /// gets lighter.
    fileprivate struct OKLab {
        var lightness: Double
        var a: Double
        var b: Double

        init(lightness: Double, a: Double, b: Double) {
            self.lightness = lightness
            self.a = a
            self.b = b
        }

        init(_ rgb: SIMD3<Double>) {
            let r = ArtworkBrightness.linear(rgb.x), g = ArtworkBrightness.linear(rgb.y), b = ArtworkBrightness.linear(rgb.z)
            let long = cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
            let medium = cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
            let short = cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
            lightness = 0.2104542553 * long + 0.7936177850 * medium - 0.0040720468 * short
            a = 1.9779984951 * long - 2.4285922050 * medium + 0.4505937099 * short
            self.b = 0.0259040371 * long + 0.7827717662 * medium - 0.8086757660 * short
        }

        /// Paler, if the screen can't show it as it is.
        var shown: CoverInk {
            var share = 1.0, shade = rgb
            while share > 0.02, shade.min() < 0 || shade.max() > 1 {
                share *= 0.94
                shade = OKLab(lightness: lightness, a: a * share, b: b * share).rgb
            }
            return CoverInk(red: max(shade.x, 0), green: max(shade.y, 0), blue: max(shade.z, 0))
        }

        var rgb: SIMD3<Double> {
            let long = pow(lightness + 0.3963377774 * a + 0.2158037573 * b, 3)
            let medium = pow(lightness - 0.1055613458 * a - 0.0638541728 * b, 3)
            let short = pow(lightness - 0.0894841775 * a - 1.2914855480 * b, 3)
            let linear = SIMD3(
                4.0767416621 * long - 3.3077115913 * medium + 0.2309699292 * short,
                -1.2684380046 * long + 2.6097574011 * medium - 0.3413193965 * short,
                -0.0041960863 * long - 0.7034186147 * medium + 1.7076147010 * short
            )
            return SIMD3(
                ArtworkBrightness.gray(luminance: linear.x),
                ArtworkBrightness.gray(luminance: linear.y),
                ArtworkBrightness.gray(luminance: linear.z)
            )
        }
    }
}

/// The color a song has wherever it is itself: behind its player, in the bar at the foot of the screen, and
/// under the lines kept from it. The cover's own hue all over, with some of its light and its other colors
/// where it has them (three across, three down), and dark enough for its ink to be read on.
struct CoverWash: Codable, Hashable, Sendable {
    /// Row by row.
    let shades: [CoverInk]

    static let side = 3

    /// One color all over.
    init(_ ink: CoverInk) { shades = Array(repeating: ink, count: Self.side * Self.side) }

    /// `pixels` are those of a square, row by row, in sRGB from 0 to 1.
    init?(_ pixels: [SIMD3<Double>], ink: CoverInk) {
        let own = CoverInk.OKLab(SIMD3(ink.red, ink.green, ink.blue))
        let width = Int(Double(pixels.count).squareRoot())
        guard width >= Self.side, width * width == pixels.count else { return nil }
        let part = Double(width) / Double(Self.side)
        shades = (0..<Self.side * Self.side).map { index in
            let row = index / Self.side, column = index % Self.side
            var sum = (lightness: 0.0, a: 0.0, b: 0.0, weight: 0.0, count: 0.0)
            for y in Int(Double(row) * part)..<Int(Double(row + 1) * part) {
                for x in Int(Double(column) * part)..<Int(Double(column + 1) * part) {
                    let color = CoverInk.OKLab(pixels[y * width + x])
                    // Vivid parts count for more, or a mix of colors would come out gray.
                    let weight = 0.02 + hypot(color.a, color.b)
                    sum.lightness += color.lightness
                    sum.a += color.a * weight
                    sum.b += color.b * weight
                    sum.weight += weight
                    sum.count += 1
                }
            }
            let a = sum.a / sum.weight, b = sum.b / sum.weight, chroma = max(hypot(a, b), 0.0001)
            let strength = min(chroma * 0.9, Self.mostChroma) / chroma
            return CoverInk.OKLab(
                lightness: Self.darkest + (Self.lightest - Self.darkest) * min(max(sum.lightness / sum.count, 0), 1),
                a: a * strength * (1 - Self.gathering) + own.a * Self.strength * Self.gathering,
                b: b * strength * (1 - Self.gathering) + own.b * Self.strength * Self.gathering
            ).shown
        }
    }

    private static let darkest = 0.27
    private static let lightest = 0.44
    private static let mostChroma = 0.1
    /// How far each color goes over to the ink's: a cover of many would be of none.
    private static let gathering = 0.62
    private static let strength = 0.95
}

/// A cover's colors, running into each other, on the way to another one's.
struct WashView: View {
    let wash: CoverWash
    var next: CoverWash?
    /// How far along that is.
    var share: CGFloat = 0
    @Environment(\.colorSchemeContrast) private var contrast

    private static let points: [SIMD2<Float>] = [
        [0, 0], [0.5, 0], [1, 0], [0, 0.5], [0.56, 0.44], [1, 0.5], [0, 1], [0.44, 1], [1, 1]
    ]

    var body: some View {
        MeshGradient(width: CoverWash.side, height: CoverWash.side, points: Self.points, colors: colors, colorSpace: .perceptual)
            .overlay { if contrast == .increased { Color.black.opacity(0.45) } }
    }

    private var colors: [Color] {
        wash.shades.indices.map { index in
            let color = wash.shades[index].color
            guard share > 0, let next else { return color }
            return color.mix(with: next.shades[index].color, by: share, in: .perceptual)
        }
    }
}

extension EnvironmentValues {
    /// See `CoverInk`: the page's.
    @Entry var ink: Color = CoverInk.paper.color
    /// See `CoverInk.ground`.
    @Entry var ground: Color = CoverInk.night.color
}

/// `.foregroundStyle(.ink)`: the page's ink, and paler for what stands back (`.paleInk`).
struct InkStyle: ShapeStyle {
    var isPale = false

    func resolve(in environment: EnvironmentValues) -> Color {
        isPale ? PlayerStyle.secondary(environment.ink, environment.colorSchemeContrast) : environment.ink
    }
}

extension ShapeStyle where Self == InkStyle {
    static var ink: InkStyle { InkStyle() }
    static var paleInk: InkStyle { InkStyle(isPale: true) }
}

extension View {
    /// Writes in the color of `artwork`'s cover from here on, or in white with Increase Contrast.
    /// Nil for a page without a cover.
    func inked(from artwork: NowPlayingArtwork?) -> some View {
        modifier(InkFromCover(artwork: artwork))
    }
}

/// A view of its own, so that only what uses the ink is updated with it.
private struct InkFromCover: ViewModifier {
    let artwork: NowPlayingArtwork?
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let ink = artwork?.ink
        content
            .environment(\.ink, contrast == .increased ? .white : (ink ?? .paper).color)
            .environment(\.ground, (ink?.ground ?? .night).color)
    }
}

/// The section that's showing, in the bar.
struct InkTint: ViewModifier {
    @Environment(\.ink) private var ink

    func body(content: Content) -> some View {
        content.tint(ink)
    }
}
