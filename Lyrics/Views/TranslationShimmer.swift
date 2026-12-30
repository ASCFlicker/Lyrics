import SwiftUI

/// Stand-in for a translation that's on its way: a soft bar with Apple Intelligence's moving
/// glow, sized like a line of text so nothing shifts when the translation replaces it.
struct TranslationShimmer: View {
    let font: Font
    /// Varies the bar's length from line to line, so a column of them reads like text.
    let seed: Int

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isVisible = false

    /// Apple Intelligence's glow palette.
    static let colors: [Color] = [
        Color(red: 0.64, green: 0.42, blue: 1.00),
        Color(red: 0.30, green: 0.58, blue: 1.00),
        Color(red: 1.00, green: 0.45, blue: 0.80),
        Color(red: 1.00, green: 0.62, blue: 0.30),
        Color(red: 1.00, green: 0.36, blue: 0.45)
    ]
    private static let period: TimeInterval = 2.4

    var body: some View {
        Text(verbatim: "Translating")
            .font(font)
            .hidden()
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .leading) {
                GeometryReader { proxy in
                    TimelineView(.animation(paused: reduceMotion || !isVisible)) { context in
                        bar(size: proxy.size, phase: phase(at: context.date))
                    }
                }
            }
            // The eager lyrics stack keeps offscreen timelines alive. Animate even a sliver
            // of the bar and resume at the same wall-clock phase as its neighbors.
            .onScrollVisibilityChange(threshold: 0.01) { isVisible = $0 }
            .onDisappear { isVisible = false }
            .accessibilityElement()
            .accessibilityLabel("Translating")
    }

    private var lengthFraction: CGFloat {
        0.45 + CGFloat(abs(seed &* 37) % 40) / 100
    }

    /// 0 to 1 over each period.
    private func phase(at date: Date) -> CGFloat {
        CGFloat(date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: Self.period) / Self.period)
    }

    private func bar(size: CGSize, phase: CGFloat) -> some View {
        let width = size.width * lengthFraction
        let height = max(6, size.height * 0.42)
        // Two rounds of the palette over twice the bar's length. Sliding by one round brings it
        // back to where it started, so the loop has no seam.
        let gradient = LinearGradient(
            colors: Self.colors + Self.colors + [Self.colors[0]],
            startPoint: UnitPoint(x: -phase, y: 0.5),
            endPoint: UnitPoint(x: 2 - phase, y: 0.5)
        )
        let shape = Capsule()
        return shape
            .fill(gradient)
            .overlay(alignment: .leading) {
                // A band of light passing over it, like Writing Tools working on text.
                LinearGradient(
                    colors: [.clear, .white.opacity(reduceMotion ? 0 : 0.75), .clear],
                    startPoint: .leading,
                    endPoint: .trailing
                )
                .frame(width: width * 0.35)
                .offset(x: (phase * 1.35 - 0.35) * width)
                .blendMode(.plusLighter)
            }
            .clipShape(shape)
            .frame(width: width, height: height)
            .background {
                shape
                    .fill(gradient)
                    .frame(width: width, height: height)
                    .blur(radius: 10)
                    .blendMode(.plusLighter)
            }
            .opacity(reduceMotion ? 0.9 : 0.8 + 0.2 * sin(phase * 2 * .pi))
            .frame(height: size.height)
    }
}

#Preview {
    ScrollView {
        VStack(alignment: .leading, spacing: 4) {
            Text("너를 사랑해")
                .font(.title.bold())
            TranslationShimmer(font: .title3, seed: 3)
        }
        .padding()
    }
    .foregroundStyle(.white)
    .background(.black)
}
