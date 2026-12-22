import SwiftUI

/// The playing song along the bottom of the browse sections: art, title, play/pause. Tapping
/// it opens Now Playing.
struct MiniPlayer: View {
    @ObservedObject var coordinator: PlaybackCoordinator
    @ObservedObject var auth: SpotifyAuthService
    @Environment(AppNavigation.self) private var navigation: AppNavigation?

    var body: some View {
        if let track = coordinator.track {
            HStack(spacing: 12) {
                Button {
                    navigation?.showNowPlaying()
                } label: {
                    HStack(spacing: 12) {
                        ArtworkView(url: track.artworkURL(fitting: 44), cornerRadius: 6)
                            .frame(width: 44, height: 44)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(track.name)
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                            Text(track.artistNames)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                // On the button itself: an element of its own would lose the button's press on
                // the Mac.
                .accessibilityLabel("Now playing: \(track.name), \(track.artistNames)")
                .accessibilityHint("Opens Now Playing")

                // Slot for feature 6 (Devices); shows nothing until then.
                DeviceButton()

                if auth.canControlPlayback {
                    Button {
                        coordinator.togglePlayPause()
                    } label: {
                        Image(systemName: coordinator.isPlaying ? "pause.fill" : "play.fill")
                            .font(.title3.weight(.semibold))
                            .contentTransition(.symbolEffect(.replace))
                            .frame(width: 44, height: 44)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(coordinator.isPlaying ? "Pause" : "Play")
                }
            }
            .padding(.leading, 8)
            .padding(.trailing, 4)
            .padding(.vertical, 6)
            .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 18))
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
}
