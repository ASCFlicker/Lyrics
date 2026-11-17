import SwiftUI

/// The floating lyrics window's picture: a compact strip with the line being sung, large, and
/// the next line dimmed under it. On iPhone it's drawn into frames for Picture in Picture; a Mac
/// mini-window could show it as a live view.
struct LyricsPiPCard: View {
    let frame: LyricsPiPFrame

    /// Frames are drawn at this size in points. Picture in Picture takes the frames' shape, so
    /// this wide 21:9 strip keeps the window short.
    static let size = CGSize(width: 630, height: 270)

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .padding(.horizontal, 32)
            .padding(.vertical, 22)
            .frame(width: Self.size.width, height: Self.size.height)
            .overlay(alignment: .topTrailing) {
                if !frame.isPlaying, !frame.title.isEmpty {
                    Image(systemName: "pause.fill")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.45))
                        .padding(20)
                }
            }
            .background {
                LinearGradient(
                    colors: [Color(red: 0.13, green: 0.12, blue: 0.2), Color(red: 0.04, green: 0.04, blue: 0.07)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            }
            .environment(\.colorScheme, .dark)
    }

    @ViewBuilder
    private var content: some View {
        switch frame.content {
        case let .lyrics(_, current, next):
            VStack(alignment: .leading, spacing: 10) {
                if current.isEmpty {
                    Text("♪")
                        .font(.system(size: 44, weight: .bold))
                        .foregroundStyle(.white.opacity(0.7))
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
                                    .foregroundStyle(.white.opacity(0.65))
                                    .lineLimit(1)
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
                            .fill(.white.opacity(0.25 + 0.75 * level))
                            .frame(width: 20, height: 20)
                            .scaleEffect(0.85 + 0.15 * level)
                    }
                }
                .frame(height: 52)
                upNext(next)
            }
        case let .message(text):
            Text(text)
                .font(.system(size: 30, weight: .semibold))
                .foregroundStyle(.white.opacity(0.7))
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
                .foregroundStyle(.white.opacity(0.4))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
    }
}

#Preview {
    LyricsPiPCard(frame: LyricsPiPFrame(
        title: "Demo Song",
        artist: "Lyrics Demo",
        content: .lyrics(previous: "Painted shadows on the avenue", current: [.init(text: "I left the window open wide")], next: "So the city could come inside"),
        isPlaying: true
    ))
}
