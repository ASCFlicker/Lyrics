import SwiftUI

/// The floating lyrics window's picture: the song at the top, the line being sung large in the
/// middle, and the lines either side of it dimmed. On iPhone it's drawn into frames for Picture
/// in Picture; a Mac mini-window could show it as a live view.
struct LyricsPiPCard: View {
    let frame: LyricsPiPFrame

    /// Frames are drawn at this size in points (16:9, Picture in Picture's usual shape).
    static let size = CGSize(width: 640, height: 360)

    var body: some View {
        VStack(spacing: 0) {
            if !frame.title.isEmpty {
                header
                    .padding(.bottom, 10)
            }
            Spacer(minLength: 0)
            content
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 36)
        .padding(.vertical, 26)
        .frame(width: Self.size.width, height: Self.size.height)
        .background {
            LinearGradient(
                colors: [Color(red: 0.13, green: 0.12, blue: 0.2), Color(red: 0.04, green: 0.04, blue: 0.07)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
        .environment(\.colorScheme, .dark)
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: frame.isPlaying ? "waveform" : "pause.fill")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white.opacity(0.55))
            Text(frame.title)
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(.white.opacity(0.8))
            Text(frame.artist)
                .font(.system(size: 19))
                .foregroundStyle(.white.opacity(0.45))
            Spacer(minLength: 0)
        }
        .lineLimit(1)
    }

    @ViewBuilder
    private var content: some View {
        switch frame.content {
        case let .lyrics(previous, current, next):
            VStack(alignment: .leading, spacing: 12) {
                side(previous)
                if current.isEmpty {
                    Text("♪")
                        .font(.system(size: 38, weight: .bold))
                        .foregroundStyle(.white.opacity(0.7))
                } else {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(current.enumerated()), id: \.offset) { _, line in
                            Text(line.text)
                                .font(.system(size: current.count > 1 ? 30 : 38, weight: .bold))
                                .foregroundStyle(.white)
                                .lineLimit(2)
                                .minimumScaleFactor(0.6)
                            if let romanized = line.romanized {
                                Text(romanized)
                                    .font(.system(size: 20, weight: .medium))
                                    .foregroundStyle(.white.opacity(0.65))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.7)
                            }
                        }
                    }
                }
                side(next)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        case let .instrumental(previous, next, step):
            VStack(alignment: .leading, spacing: 12) {
                side(previous)
                HStack(spacing: 14) {
                    ForEach(Array(LyricsPiPFrame.dotLevels(step: step).enumerated()), id: \.offset) { _, level in
                        Circle()
                            .fill(.white.opacity(0.25 + 0.75 * level))
                            .frame(width: 18, height: 18)
                            .scaleEffect(0.85 + 0.15 * level)
                    }
                }
                .frame(height: 46)
                side(next)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        case let .message(text):
            Text(text)
                .font(.system(size: 26, weight: .semibold))
                .foregroundStyle(.white.opacity(0.7))
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
        }
    }

    @ViewBuilder
    private func side(_ text: String?) -> some View {
        // Kept even when empty, so the line being sung stays in the same place.
        Text(text ?? " ")
            .font(.system(size: 22, weight: .semibold))
            .foregroundStyle(.white.opacity(0.38))
            .lineLimit(1)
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
