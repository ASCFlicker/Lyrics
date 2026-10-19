import SwiftUI

struct NowPlayingView: View {
    @ObservedObject var coordinator: PlaybackCoordinator
    @ObservedObject var auth: SpotifyAuthService

    @State private var artwork: UIImage?
    @State private var translated = TranslatedLyrics()
    /// Models that can translate this song; `nil` when it needs no translation.
    @State private var translationModels: [LyricsTranslation.Model]?
    @AppStorage("showRomanization") private var showRomanization = true
    @AppStorage("showTranslation") private var showTranslation = false
    @AppStorage("translationModel") private var translationModel = LyricsTranslation.Model.fast
    @State private var showsPlayer = false
    @Environment(\.isLargeLayout) private var isLarge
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
            translationModels = await LyricsTranslation.models(from: coordinator.lyricsLanguage)
        }
        .modifier(LyricsTranslationModifier(
            lines: coordinator.lines,
            trackID: coordinator.track?.id,
            language: coordinator.lyricsLanguage,
            model: showTranslation ? activeTranslationModel : nil,
            currentIndex: coordinator.currentIndex,
            translated: $translated
        ))
        .fullScreenCover(isPresented: $showsPlayer) {
            PlayerView(
                coordinator: coordinator,
                auth: auth,
                artwork: artwork,
                romanized: shownRomanization,
                translated: shownTranslation,
                translating: showsTranslation ? translated.pending : [],
                translationModels: translationModels,
                showRomanization: $showRomanization,
                showTranslation: $showTranslation,
                translationModel: $translationModel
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
            HStack(spacing: isLarge ? 18 : 14) {
                artworkButton(cornerRadius: isLarge ? 12 : 10)
                    .frame(width: isLarge ? 76 : 56, height: isLarge ? 76 : 56)
                trackInfo(
                    titleFont: isLarge ? .title2.bold() : .headline,
                    artistFont: isLarge ? .title3 : .subheadline,
                    titleLines: 1
                )
                Spacer(minLength: 8)
                headerButtons
            }
            .padding(.horizontal, isLarge ? 28 : 20)
            .padding(.top, 8)

            // On iPad, keep lines a readable length and the controls from spanning the screen.
            lyrics
                .frame(maxWidth: isLarge ? 760 : .infinity)

            PlaybackPanel(coordinator: coordinator, auth: auth)
                .frame(maxWidth: isLarge ? 600 : .infinity)
                .padding(.horizontal, 24)
            .padding(.bottom, 8)
        }
    }

    private func landscape(in size: CGSize) -> some View {
        let artworkSide = min(size.height * 0.36, size.width * 0.28)
        return HStack(spacing: 32) {
            // On iPad the artwork is centered over the controls, and the title and progress
            // bar take its width, so the column reads as one block. iPhone's artwork is too
            // small for that and stays leading.
            VStack(alignment: isLarge ? .center : .leading, spacing: 14) {
                artworkButton(cornerRadius: 16)
                    .frame(width: artworkSide)
                trackInfo(
                    titleFont: isLarge ? .title.bold() : .title3.bold(),
                    artistFont: isLarge ? .title3 : .body,
                    titleLines: 2
                )
                .frame(maxWidth: isLarge ? artworkSide : .infinity, alignment: .leading)
                PlaybackPanel(coordinator: coordinator, auth: auth)
                    .frame(maxWidth: isLarge ? artworkSide : .infinity)
            }
            .frame(width: size.width * 0.34, alignment: isLarge ? .center : .leading)
            .frame(maxHeight: .infinity)

            // Buttons sit in the layout rather than floating over it, so they stay clear of
            // the iPad status bar.
            VStack(spacing: 0) {
                HStack {
                    Spacer()
                    headerButtons
                }
                .padding(.top, isLarge ? 24 : 12)

                lyrics
            }
        }
        .padding(.horizontal, 24)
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
                translating: showsTranslation ? translated.pending : [],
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
            parts.append(activeTranslationModel == .appleIntelligence ? "Translated on device with Apple Intelligence" : "Translated on device")
        }
        return parts.joined(separator: " · ")
    }

    /// Translation is on, available, and the results belong to the current track.
    private var showsTranslation: Bool {
        showTranslation
            && activeTranslationModel != nil
            && translated.trackID == coordinator.track?.id
    }

    /// The chosen model, or the one that works when this song's language only has one.
    private var activeTranslationModel: LyricsTranslation.Model? {
        guard let models = translationModels, !models.isEmpty else { return nil }
        return models.contains(translationModel) ? translationModel : models[0]
    }

    private var headerButtons: some View {
        GlassEffectContainer(spacing: 10) {
            HStack(spacing: 10) {
                LyricsOptionsMenu(
                    coordinator: coordinator,
                    translationModels: translationModels,
                    showRomanization: $showRomanization,
                    showTranslation: $showTranslation,
                    translationModel: $translationModel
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
