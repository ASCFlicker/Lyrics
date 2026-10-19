import SwiftUI

struct NowPlayingView: View {
    @ObservedObject var coordinator: PlaybackCoordinator
    @ObservedObject var auth: SpotifyAuthService

    @State private var artwork: UIImage?
    @State private var translated = TranslatedLyrics()
    @State private var translationAvailability = LyricsTranslation.Availability.notNeeded
    @AppStorage("showRomanization") private var showRomanization = true
    @AppStorage("showTranslation") private var showTranslation = false
    @State private var showsPlayer = false
    @Namespace private var artworkTransition

    var body: some View {
        GeometryReader { geo in
            if geo.size.width > geo.size.height {
                landscape(in: geo.size)
            } else {
                portrait
            }
        }
        .background { ArtworkBackdrop(image: artwork) }
        .task(id: coordinator.track?.artworkURL) {
            await loadArtwork(from: coordinator.track?.artworkURL)
        }
        .task(id: coordinator.lyricsLanguage) {
            translationAvailability = await LyricsTranslation.availability(from: coordinator.lyricsLanguage)
        }
        .modifier(LyricsTranslationModifier(
            lines: coordinator.lines,
            trackID: coordinator.track?.id,
            language: coordinator.lyricsLanguage,
            isEnabled: showTranslation && translationAvailability == .available,
            translated: $translated
        ))
        .fullScreenCover(isPresented: $showsPlayer) {
            PlayerView(
                coordinator: coordinator,
                auth: auth,
                artwork: artwork,
                romanized: shownRomanization,
                translated: shownTranslation,
                translationAvailability: translationAvailability,
                showRomanization: $showRomanization,
                showTranslation: $showTranslation
            )
            .navigationTransition(.zoom(sourceID: "artwork", in: artworkTransition))
        }
        .onAppear {
            coordinator.start()
        }
    }

    // MARK: Layouts

    private var portrait: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                artworkButton(cornerRadius: 10)
                    .frame(width: 56, height: 56)
                trackInfo(titleFont: .headline, artistFont: .subheadline, titleLines: 1)
                Spacer(minLength: 8)
                headerButtons
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)

            lyrics

            PlaybackPanel(coordinator: coordinator, auth: auth)
                .padding(.horizontal, 24)
            .padding(.bottom, 8)
        }
    }

    private func landscape(in size: CGSize) -> some View {
        HStack(spacing: 32) {
            VStack(alignment: .leading, spacing: 14) {
                artworkButton(cornerRadius: 16)
                    .frame(width: min(size.height * 0.36, size.width * 0.28))
                trackInfo(titleFont: .title3.bold(), artistFont: .body, titleLines: 2)
                PlaybackPanel(coordinator: coordinator, auth: auth)
            }
            .frame(width: size.width * 0.34, alignment: .leading)
            .frame(maxHeight: .infinity)

            lyrics
        }
        .padding(.horizontal, 24)
        .overlay(alignment: .topTrailing) {
            headerButtons
                .padding(.top, 12)
                .padding(.trailing, 8)
        }
    }

    // MARK: Pieces

    /// Tapping the album art opens the full-screen player, zooming out of the artwork.
    private func artworkButton(cornerRadius: CGFloat) -> some View {
        Button {
            showsPlayer = true
        } label: {
            ArtworkView(image: artwork, cornerRadius: cornerRadius)
        }
        .buttonStyle(.plain)
        .matchedTransitionSource(id: "artwork", in: artworkTransition)
        .disabled(coordinator.track == nil)
        .accessibilityLabel("Open player")
    }

    private func trackInfo(titleFont: Font, artistFont: Font, titleLines: Int) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(coordinator.track?.name ?? "Nothing playing")
                .font(titleFont)
                .foregroundStyle(.white)
                .lineLimit(titleLines)
            if let artists = coordinator.track?.artistNames {
                Text(artists)
                    .font(artistFont)
                    .foregroundStyle(.white.opacity(0.65))
                    .lineLimit(1)
            }
        }
        .animation(.easeInOut, value: coordinator.track?.id)
    }

    @ViewBuilder
    private var lyrics: some View {
        if coordinator.track == nil {
            LyricsStatusView(
                symbol: "music.note",
                text: coordinator.playerStatus ?? "Play a song in Spotify"
            )
        } else if coordinator.lines.isEmpty {
            if let status = coordinator.lyricsStatus, status != PlaybackCoordinator.loadingStatus {
                LyricsStatusView(symbol: "text.quote", text: status)
            } else {
                LyricsStatusView(symbol: nil, text: PlaybackCoordinator.loadingStatus)
            }
        } else {
            LyricsScrollView(
                lines: coordinator.lines,
                currentIndex: coordinator.currentIndex,
                romanized: shownRomanization,
                translated: shownTranslation,
                onSelect: auth.canControlPlayback ? { line in
                    // Round up so the tapped line, not the one before it, becomes current.
                    coordinator.seek(to: Int((line.time * 1000).rounded(.up)) + 1)
                } : nil,
                footer: sourcesFooter
            )
            .overlay(alignment: .top) {
                if showsTranslation && translated.failed {
                    Text("Couldn't translate these lyrics")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .glassEffect(.regular, in: .capsule)
                        .padding(.top, 8)
                }
            }
        }
    }

    /// Romanization to show under each line, if it's switched on.
    private var shownRomanization: [Int: String] {
        showRomanization ? coordinator.romanizedLines : [:]
    }

    /// Translation to show under each line, if it's switched on and ready for this track.
    private var shownTranslation: [Int: String] {
        showsTranslation ? translated.lines : [:]
    }

    /// Where everything on screen came from, shown under the last line.
    private var sourcesFooter: String {
        var parts = ["Lyrics from LRCLIB"]
        if showRomanization && !coordinator.romanizedLines.isEmpty {
            parts.append(coordinator.romanizationSource == .onDevice ? "Romanized on device" : "Romanization from NetEase")
        }
        if showsTranslation && !translated.lines.isEmpty {
            parts.append("Translated on device")
        }
        return parts.joined(separator: " · ")
    }

    /// Translation is on, available, and the results belong to the current track.
    private var showsTranslation: Bool {
        showTranslation
            && translationAvailability == .available
            && translated.trackID == coordinator.track?.id
    }

    private var headerButtons: some View {
        GlassEffectContainer(spacing: 10) {
            HStack(spacing: 10) {
                LyricsOptionsMenu(
                    coordinator: coordinator,
                    translationAvailability: translationAvailability,
                    showRomanization: $showRomanization,
                    showTranslation: $showTranslation
                )
                accountMenu
            }
        }
    }

    private var accountMenu: some View {
        Menu {
            if let name = coordinator.accountName {
                Text("Signed in as \(name)")
            }
            Button("Log out", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) {
                coordinator.stop()
                auth.logout()
            }
        } label: {
            Image(systemName: "person.fill")
                .font(.body.weight(.semibold))
                .frame(width: 24, height: 24)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .controlSize(.large)
        .accessibilityLabel("Account")
    }

    private func loadArtwork(from url: URL?) async {
        guard let url else {
            artwork = nil
            return
        }
        guard
            let (data, _) = try? await URLSession.shared.data(from: url),
            let image = UIImage(data: data),
            !Task.isCancelled
        else {
            return
        }
        artwork = image
    }
}
