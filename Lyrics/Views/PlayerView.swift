import SwiftUI

/// Full-screen player opened from the album art, laid out like Spotify's Now Playing screen:
/// large artwork, the line being sung (with romanization and translation under it), then the
/// track and playback controls. Tapping the lyric or swiping down returns to the full lyrics.
struct PlayerView: View {
    @ObservedObject var coordinator: PlaybackCoordinator
    @ObservedObject var auth: SpotifyAuthService
    let artwork: UIImage?
    let romanized: [Int: String]
    let translated: [Int: String]
    /// Lines whose translation is still coming.
    let translating: Set<Int>
    let translationModels: [LyricsTranslation.Model]?
    @Binding var showRomanization: Bool
    @Binding var showTranslation: Bool
    @Binding var translationModel: LyricsTranslation.Model

    @Environment(\.dismiss) private var dismiss
    @Environment(\.isLargeLayout) private var isLarge

    var body: some View {
        GeometryReader { geo in
            if geo.size.width > geo.size.height {
                landscape(in: geo.size)
            } else {
                portrait(in: geo.size)
            }
        }
        .background { ArtworkBackdrop(image: artwork) }
    }

    // MARK: Layouts

    private func portrait(in size: CGSize) -> some View {
        // Everything below the header lines up with the artwork. On iPhone that's the full
        // width anyway; on iPad it keeps the lyric and controls from running edge to edge.
        let column = min(size.width - 48, size.height * 0.42)
        return VStack(spacing: 0) {
            header(showsTrack: false)

            Spacer(minLength: 12)

            ArtworkView(image: artwork, cornerRadius: 14)
                .frame(width: column)

            Spacer(minLength: 12)

            currentLyric
                .frame(width: column, height: max(120, size.height * 0.22), alignment: .top)

            trackInfo
                .frame(width: column)
                .padding(.bottom, 12)

            PlaybackPanel(coordinator: coordinator, auth: auth)
                .frame(width: column)
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 8)
    }

    @ViewBuilder
    private func landscape(in size: CGSize) -> some View {
        if isLarge {
            // iPad: header across the top, then the artwork and a details column of the same
            // height, centered together so neither side floats on the large screen.
            let side = min(size.height - 140, size.width * 0.4)
            VStack(spacing: 0) {
                header(showsTrack: false)

                HStack(spacing: 48) {
                    ArtworkView(image: artwork, cornerRadius: 14)
                        .frame(width: side)

                    VStack(alignment: .leading, spacing: 12) {
                        currentLyric
                        trackInfo
                        PlaybackPanel(coordinator: coordinator, auth: auth)
                    }
                    .frame(width: min(560, size.width - side - 96), height: side)
                }
                .frame(maxHeight: .infinity)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 12)
        } else {
            HStack(spacing: 32) {
                ArtworkView(image: artwork, cornerRadius: 14)
                    .frame(width: min(size.height - 24, size.width * 0.4))

                // Phone landscape is short, so the title moves into the header to leave room
                // for lyrics.
                VStack(alignment: .leading, spacing: 12) {
                    header(showsTrack: true)
                    currentLyric
                    PlaybackPanel(coordinator: coordinator, auth: auth)
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 12)
        }
    }

    // MARK: Pieces

    private func header(showsTrack: Bool) -> some View {
        HStack(spacing: 12) {
            Button {
                dismiss()
            } label: {
                Image(systemName: "chevron.down")
                    .font(.body.weight(.semibold))
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .controlSize(.large)
            .accessibilityLabel("Close player")

            if showsTrack {
                VStack(alignment: .leading, spacing: 0) {
                    Text(coordinator.track?.name ?? "Nothing playing")
                        .font(.headline)
                        .foregroundStyle(.white)
                    if let artists = coordinator.track?.artistNames {
                        Text(artists)
                            .font(.subheadline)
                            .foregroundStyle(.white.opacity(0.65))
                    }
                }
                .lineLimit(1)
            }

            Spacer(minLength: 8)

            LyricsOptionsMenu(
                coordinator: coordinator,
                translationModels: translationModels,
                showRomanization: $showRomanization,
                showTranslation: $showTranslation,
                translationModel: $translationModel
            )
        }
        .overlay {
            if !showsTrack {
                Text("Now Playing")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.8))
            }
        }
        .padding(.top, 8)
    }

    /// The line being sung and the next one, sliding up as the song moves on.
    private var currentLyric: some View {
        ZStack(alignment: .topLeading) {
            if let line = coordinator.currentLine {
                VStack(alignment: .leading, spacing: 14) {
                    lyricBlock(line, isCurrent: true)
                    if let next = coordinator.nextLine {
                        lyricBlock(next, isCurrent: false)
                    }
                }
                .id(line.id)
                .transition(.asymmetric(
                    insertion: .move(edge: .bottom).combined(with: .opacity),
                    removal: .opacity
                ))
            } else {
                Text(statusText)
                    .font(.headline)
                    .foregroundStyle(.white.opacity(0.7))
            }
        }
        // Fill the space the layout gives, so the fade below only touches text that overflows it.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .animation(.spring(response: 0.5, dampingFraction: 0.9), value: coordinator.currentLine?.id)
        // Long lines fade out at the bottom instead of pushing the controls around.
        .mask {
            LinearGradient(
                stops: [.init(color: .black, location: 0.8), .init(color: .clear, location: 1)],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        .contentShape(.rect)
        .onTapGesture {
            dismiss()
        }
        .accessibilityHint("Shows all lyrics")
    }

    private func lyricBlock(_ line: LyricLine, isCurrent: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(line.text)
                .font(isCurrent ? (isLarge ? .largeTitle.bold() : .title2.bold()) : (isLarge ? .title2.bold() : .headline))
                .lineLimit(isCurrent ? 3 : 2)
            if let romanized = romanized[line.id] {
                Text(romanized)
                    .font(isCurrent ? (isLarge ? .title2.weight(.semibold) : .body.weight(.semibold)) : (isLarge ? .title3 : .subheadline))
                    .opacity(0.75)
                    .lineLimit(2)
            }
            let translationFont: Font = isCurrent ? (isLarge ? .title2 : .body) : (isLarge ? .title3 : .subheadline)
            if let translated = translated[line.id] {
                Text(translated)
                    .font(translationFont)
                    .opacity(0.65)
                    .lineLimit(2)
                    .transition(.opacity.combined(with: .blurReplace))
            } else if translating.contains(line.id) {
                TranslationShimmer(font: translationFont, seed: line.id)
                    .opacity(isCurrent ? 0.9 : 0.5)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.35), value: translated[line.id])
        .foregroundStyle(.white.opacity(isCurrent ? 1 : 0.45))
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var statusText: String {
        if coordinator.track == nil {
            return coordinator.playerStatus ?? "Play a song in Spotify"
        }
        return coordinator.lyricsStatus ?? PlaybackCoordinator.loadingStatus
    }

    private var trackInfo: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(coordinator.track?.name ?? "Nothing playing")
                .font(isLarge ? .title.bold() : .title2.bold())
                .lineLimit(1)
            if let artists = coordinator.track?.artistNames {
                Text(artists)
                    .font(isLarge ? .title3 : .body)
                    .foregroundStyle(.white.opacity(0.65))
                    .lineLimit(1)
            }
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
