import CoreImage
import SwiftUI

/// The floating lyrics window's picture: a compact strip over the song's blurred album art, with
/// the line being sung large and the next line dimmed under it. On iPhone it's drawn into frames
/// for Picture in Picture; the Mac's floating window (`LyricsMiniWindow`) shows `LyricsPiPScene` live.
enum LyricsPiPCard {
    /// Frames are drawn at this size in points. Picture in Picture takes the frames' shape, so
    /// this wide 21:9 strip keeps the window short.
    static let size = CGSize(width: 630, height: 270)
}

/// One moment of the window, partway through a transition or at rest (`transition` nil).
struct LyricsPiPScene: View {
    let frame: LyricsPiPFrame
    let backdrop: CGImage?
    var transition: Transition? = nil
    /// The strip's size, or a taller one (the Mac's resized window), where the lines after the
    /// next one show below it.
    var size: CGSize = LyricsPiPCard.size

    struct Transition {
        let from: LyricsPiPFrame
        let fromBackdrop: CGImage?
        let kind: LyricsPiPTransition.Kind
        /// Eased, from 0 to 1.
        let progress: Double
    }

    /// How far lines move as they advance.
    private static let travel: CGFloat = 46

    var body: some View {
        ZStack {
            background
            if let transition, transition.kind != .instant {
                let t = transition.progress
                let moves = transition.kind == .advance
                LyricsPiPLyrics(frame: transition.from, height: size.height)
                    .opacity(1 - t)
                    .offset(y: moves ? -Self.travel * t : 0)
                    .blur(radius: moves ? 6 * t : 0)
                    .scaleEffect(moves ? 1 - 0.06 * t : 1, anchor: .leading)
                LyricsPiPLyrics(frame: frame, height: size.height)
                    .opacity(t)
                    .offset(y: moves ? Self.travel * (1 - t) : 0)
                    .blur(radius: moves ? 4 * (1 - t) : 0)
            } else {
                LyricsPiPLyrics(frame: frame, height: size.height)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipped()
        .environment(\.colorScheme, .dark)
    }

    @ViewBuilder
    private var background: some View {
        if let transition, transition.fromBackdrop !== backdrop {
            ZStack {
                LyricsPiPBackground(backdrop: transition.fromBackdrop, size: size)
                LyricsPiPBackground(backdrop: backdrop, size: size)
                    .opacity(transition.progress)
            }
        } else {
            LyricsPiPBackground(backdrop: backdrop, size: size)
        }
    }
}

/// The song's album art, blurred and darkened enough for white lyrics, or a dusky gradient when
/// there's no art.
private struct LyricsPiPBackground: View {
    let backdrop: CGImage?
    let size: CGSize

    var body: some View {
        ZStack {
            if let backdrop {
                Image(decorative: backdrop, scale: 1)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFill()
                    .frame(width: size.width, height: size.height)
            } else {
                LinearGradient(
                    colors: [Color(red: 0.2, green: 0.12, blue: 0.34), Color(red: 0.05, green: 0.07, blue: 0.16)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            }
            // Darker toward the bottom and left, where the lyrics sit.
            LinearGradient(
                colors: [.black.opacity(0.5), .black.opacity(0.2)],
                startPoint: .leading,
                endPoint: .trailing
            )
            LinearGradient(
                colors: [.black.opacity(0.05), .black.opacity(0.35)],
                startPoint: .top,
                endPoint: .bottom
            )
        }
    }
}

/// The lines themselves, laid out for one frame.
private struct LyricsPiPLyrics: View {
    let frame: LyricsPiPFrame
    var height: CGFloat = LyricsPiPCard.size.height

    /// Whether the window is taller than the strip, with room for the lines after the next.
    private var showsLater: Bool {
        height > LyricsPiPCard.size.height && !frame.later.isEmpty
    }

    var body: some View {
        LyricsPiPColumn {
            content
            if showsLater {
                ForEach(Array(frame.later.enumerated()), id: \.offset) { index, line in
                    Text(line)
                        .font(.system(size: 28, weight: .semibold))
                        .foregroundStyle(.white.opacity(max(0.2, 0.42 - 0.04 * Double(index))))
                        .lineLimit(2)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(.horizontal, 34)
        .mask {
            // Lines cut off at the bottom fade out rather than end in a hard edge.
            if showsLater {
                LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: max(0, 1 - 48 / height)), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom)
            } else {
                Color.black
            }
        }
        .overlay(alignment: .topTrailing) {
            if !frame.isPlaying, !frame.title.isEmpty {
                Image(systemName: "pause.fill")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(.white.opacity(0.75))
                    .frame(width: 38, height: 38)
                    .background(.black.opacity(0.25), in: .circle)
                    .padding(18)
            }
        }
        .shadow(color: .black.opacity(0.35), radius: 10, y: 2)
    }

    @ViewBuilder
    private var content: some View {
        switch frame.content {
        case let .lyrics(_, current, next):
            VStack(alignment: .leading, spacing: 10) {
                if current.isEmpty {
                    Image(systemName: "music.note")
                        .font(.system(size: 38, weight: .bold))
                        .foregroundStyle(.white.opacity(0.8))
                        .frame(height: 52)
                } else {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(current.enumerated()), id: \.offset) { _, line in
                            Text(line.text)
                                .font(.system(size: current.count > 1 ? 34 : 44, weight: .bold))
                                .foregroundStyle(.white)
                                .lineLimit(2)
                                .minimumScaleFactor(0.5)
                            if let romanized = line.romanized {
                                Text(romanized)
                                    .font(.system(size: 24, weight: .medium))
                                    .foregroundStyle(.white.opacity(0.7))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.6)
                            }
                            if let translated = line.translated {
                                Text(translated)
                                    .font(.system(size: 24, weight: .medium))
                                    .foregroundStyle(.white.opacity(0.7))
                                    .lineLimit(current.count > 1 ? 1 : 2)
                                    .minimumScaleFactor(0.6)
                            }
                        }
                    }
                }
                upNext(next)
            }
        case let .instrumental(_, next, step):
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 16) {
                    ForEach(Array(LyricsPiPFrame.dotLevels(step: step).enumerated()), id: \.offset) { _, level in
                        Circle()
                            .fill(.white.opacity(0.3 + 0.7 * level))
                            .frame(width: 20, height: 20)
                            .scaleEffect(0.8 + 0.25 * level)
                            .shadow(color: .white.opacity(0.5 * level), radius: 8 * level)
                    }
                }
                .frame(height: 52)
                upNext(next)
            }
        case let .message(text):
            Text(text)
                .font(.system(size: 30, weight: .semibold))
                .foregroundStyle(.white.opacity(0.75))
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .minimumScaleFactor(0.6)
                .frame(maxWidth: .infinity)
        }
    }

    @ViewBuilder
    private func upNext(_ text: String?) -> some View {
        if let text {
            Text(text)
                .font(.system(size: 28, weight: .semibold))
                .foregroundStyle(.white.opacity(0.5))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
    }
}

/// Puts the first view (the sung and next lines) where the strip centers it, and any later
/// lines straight under it, so a taller window adds lines below without moving the top ones.
private struct LyricsPiPColumn: Layout {
    static let padding: CGFloat = 24
    static let spacing: CGFloat = 10

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let first = subviews.first else { return }
        let width = ProposedViewSize(width: bounds.width, height: nil)
        let stripHeight = LyricsPiPCard.size.height
        let firstHeight = min(first.sizeThatFits(width).height, stripHeight - 2 * Self.padding)
        var y = bounds.minY + max(Self.padding, (stripHeight - firstHeight) / 2)
        first.place(at: CGPoint(x: bounds.minX, y: y), proposal: ProposedViewSize(width: bounds.width, height: firstHeight))
        y += firstHeight + Self.spacing
        for line in subviews.dropFirst() {
            let height = line.sizeThatFits(width).height
            line.place(at: CGPoint(x: bounds.minX, y: y), proposal: ProposedViewSize(width: bounds.width, height: height))
            y += height + Self.spacing
        }
    }
}

/// Turns album art into the window's background: shrunk, heavily blurred and a little more
/// saturated, like Now Playing's. Made once per song, so drawing a frame stays cheap.
enum LyricsPiPBackdrop {
    private static let context = CIContext(options: [.cacheIntermediates: false])

    static func make(from artwork: CGImage) -> CGImage? {
        let input = CIImage(cgImage: artwork)
        let longest = max(input.extent.width, input.extent.height)
        guard input.extent.width > 0, input.extent.height > 0, longest.isFinite else { return nil }
        // The blur only needs a small image, which keeps this quick.
        let scale = 120 / longest
        let small = input.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let blurred = small
            .clampedToExtent()
            .applyingGaussianBlur(sigma: 9)
            .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 1.5, kCIInputBrightnessKey: -0.04])
            .cropped(to: small.extent)
        return context.createCGImage(blurred, from: blurred.extent)
    }
}

#Preview {
    LyricsPiPScene(
        frame: LyricsPiPFrame(
            title: "Demo Song",
            artist: "Lyrics Demo",
            content: .lyrics(previous: "Painted shadows on the avenue", current: [.init(text: "I left the window open wide")], next: "So the city could come inside"),
            isPlaying: true
        ),
        backdrop: nil
    )
}
