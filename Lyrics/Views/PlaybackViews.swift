import SwiftUI

/// Progress bar and transport controls for the current track, with playback errors. Sessions
/// signed in before playback control existed get a button to grant it instead.
struct PlaybackPanel: View {
    @ObservedObject var coordinator: PlaybackCoordinator
    @ObservedObject var auth: SpotifyAuthService

    var body: some View {
        if let track = coordinator.track {
            VStack(spacing: 14) {
                PlaybackProgressView(
                    clock: coordinator.clock,
                    durationMs: track.durationMs,
                    isPlaying: coordinator.isPlaying,
                    onSeek: auth.canControlPlayback ? { coordinator.seek(to: $0) } : nil
                )
                controls
            }
        }
    }

    private var controls: some View {
        VStack(spacing: 10) {
            if let error = coordinator.playbackError {
                Text(error)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .glassEffect(.regular.tint(.red.opacity(0.35)), in: .capsule)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }

            if auth.canControlPlayback {
                PlaybackControls(
                    isPlaying: coordinator.isPlaying,
                    onPrevious: { coordinator.skipToPrevious() },
                    onPlayPause: { coordinator.togglePlayPause() },
                    onNext: { coordinator.skipToNext() }
                )
            } else {
                // Sessions from before playback control lack the scope; signing in again adds it.
                Button {
                    auth.login()
                } label: {
                    Label("Enable playback controls", systemImage: "playpause.fill")
                        .font(.subheadline.weight(.semibold))
                }
                .buttonStyle(.glass)
                .disabled(auth.isAuthenticating)

                if let error = auth.lastError {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(.white.opacity(0.7))
                        .multilineTextAlignment(.center)
                }
            }
        }
        .animation(.easeInOut(duration: 0.25), value: coordinator.playbackError)
    }
}

struct PlaybackControls: View {
    let isPlaying: Bool
    let onPrevious: @MainActor () -> Void
    let onPlayPause: @MainActor () -> Void
    let onNext: @MainActor () -> Void

    var body: some View {
        HStack(spacing: 24) {
            button("backward.fill", size: 22, label: "Previous", action: onPrevious)
            button(isPlaying ? "pause.fill" : "play.fill", size: 32, label: isPlaying ? "Pause" : "Play", action: onPlayPause)
            button("forward.fill", size: 22, label: "Next", action: onNext)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 4)
        .glassEffect(.regular.interactive(), in: .capsule)
    }

    private func button(
        _ symbol: String,
        size: CGFloat,
        label: String,
        action: @escaping @MainActor () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 52, height: 52)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
        .accessibilityLabel(label)
    }
}

struct PlaybackProgressView: View {
    /// Observed here alone, so the rest of the screen doesn't redraw as the position ticks.
    @ObservedObject var clock: PlaybackClock
    let durationMs: Int
    let isPlaying: Bool
    /// `nil` disables scrubbing.
    let onSeek: ((Int) -> Void)?

    @State private var scrubFraction: Double?

    /// How far each VoiceOver swipe up or down seeks.
    private static let adjustmentMs = 10_000

    private var playedFraction: Double {
        guard durationMs > 0 else { return 0 }
        return min(max(Double(clock.progressMs) / Double(durationMs), 0), 1)
    }

    private var shownFraction: Double { scrubFraction ?? playedFraction }

    private var shownMs: Int {
        scrubFraction.map { Int($0 * Double(durationMs)) } ?? clock.progressMs
    }

    var body: some View {
        // VoiceOver only calls the position adjustable when it can be changed.
        if let onSeek {
            position
                .accessibilityAdjustableAction { direction in
                    let step = direction == .increment ? Self.adjustmentMs : -Self.adjustmentMs
                    onSeek(min(max(0, clock.progressMs + step), durationMs))
                }
        } else {
            position
        }
    }

    /// The bar and times, which VoiceOver reads as one position.
    private var position: some View {
        VStack(spacing: 4) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(.white.opacity(0.2))
                    Capsule()
                        .fill(.white.opacity(scrubFraction == nil ? 0.85 : 1))
                        .frame(width: geo.size.width * shownFraction)
                        .animation(scrubFraction == nil ? .linear(duration: 0.2) : nil, value: shownFraction)
                }
                .frame(height: scrubFraction == nil ? 4 : 8)
                .frame(maxHeight: .infinity)
                .contentShape(.rect)
                .gesture(scrubGesture(width: geo.size.width), including: onSeek == nil ? .none : .all)
                .animation(.easeOut(duration: 0.15), value: scrubFraction == nil)
            }
            .frame(height: 24)

            HStack {
                Text(formatTime(shownMs))
                Spacer()
                Text("-" + formatTime(durationMs - shownMs))
            }
            .overlay {
                if !isPlaying {
                    Label("Paused", systemImage: "pause.fill")
                }
            }
            .font(.caption2.weight(.semibold).monospacedDigit())
            .foregroundStyle(.white.opacity(0.6))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Playback position")
        .accessibilityValue("\(formatTime(shownMs)) of \(formatTime(durationMs))")
        .accessibilityAddTraits(.updatesFrequently)
    }

    /// Drag or tap anywhere on the bar to seek there.
    private func scrubGesture(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                scrubFraction = fraction(at: value.location.x, width: width)
            }
            .onEnded { value in
                onSeek?(Int(fraction(at: value.location.x, width: width) * Double(durationMs)))
                scrubFraction = nil
            }
    }

    private func fraction(at x: CGFloat, width: CGFloat) -> Double {
        min(max(Double(x / max(width, 1)), 0), 1)
    }

    private func formatTime(_ ms: Int) -> String {
        let total = max(0, ms / 1000)
        if total >= 3600 {
            return String(format: "%d:%02d:%02d", total / 3600, total / 60 % 60, total % 60)
        }
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
