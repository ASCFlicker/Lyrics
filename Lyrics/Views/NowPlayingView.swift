import SwiftUI

struct NowPlayingView: View {
    @ObservedObject var coordinator: PlaybackCoordinator
    @ObservedObject var auth: SpotifyAuthService

    @State private var artwork: UIImage?
    @State private var translated = TranslatedLyrics()
    @State private var translationAvailability = LyricsTranslation.Availability.notNeeded
    @AppStorage("showRomanization") private var showRomanization = true
    @AppStorage("showTranslation") private var showTranslation = false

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
        .onAppear {
            coordinator.start()
        }
    }

    // MARK: Layouts

    private var portrait: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                ArtworkView(image: artwork, cornerRadius: 10)
                    .frame(width: 56, height: 56)
                trackInfo(titleFont: .headline, artistFont: .subheadline, titleLines: 1)
                Spacer(minLength: 8)
                headerButtons
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)

            lyrics

            VStack(spacing: 14) {
                progress
                controls
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 8)
        }
    }

    private func landscape(in size: CGSize) -> some View {
        HStack(spacing: 32) {
            VStack(alignment: .leading, spacing: 14) {
                ArtworkView(image: artwork, cornerRadius: 16)
                    .frame(width: min(size.height * 0.36, size.width * 0.28))
                trackInfo(titleFont: .title3.bold(), artistFont: .body, titleLines: 2)
                progress
                controls
                    .frame(maxWidth: .infinity)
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
                romanized: showRomanization ? coordinator.romanizedLines : [:],
                translated: showsTranslation ? translated.lines : [:],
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

    /// NetEase's romanization isn't always pinyin (Cantonese songs get Cantonese readings).
    private var romanizationTitle: String {
        coordinator.romanizationSource == .onDevice ? Romanizer.name(for: coordinator.lyricsLanguage) : "Romanization"
    }

    private var romanizationSourceText: String {
        switch coordinator.romanizationSource {
        case .onDevice: "On device"
        case .netEase(allLines: true): "From NetEase"
        case .netEase(allLines: false): "From NetEase, some lines on device"
        }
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

    @ViewBuilder
    private var progress: some View {
        if let track = coordinator.track {
            PlaybackProgressView(
                progressMs: coordinator.progressMs,
                durationMs: track.durationMs,
                isPlaying: coordinator.isPlaying,
                onSeek: auth.canControlPlayback ? { coordinator.seek(to: $0) } : nil
            )
        }
    }

    @ViewBuilder
    private var controls: some View {
        if coordinator.track != nil {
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
                }
            }
            .animation(.easeInOut(duration: 0.25), value: coordinator.playbackError)
        }
    }

    private var headerButtons: some View {
        GlassEffectContainer(spacing: 10) {
            HStack(spacing: 10) {
                if !coordinator.romanizedLines.isEmpty || translationAvailability != .notNeeded {
                    lyricsOptionsMenu
                }
                accountMenu
            }
        }
    }

    private var lyricsOptionsMenu: some View {
        Menu {
            if !coordinator.romanizedLines.isEmpty {
                Toggle(isOn: $showRomanization) {
                    Label(romanizationTitle, systemImage: "character.textbox")
                    Text(romanizationSourceText)
                }
            }
            switch translationAvailability {
            case .available:
                Toggle(isOn: $showTranslation) {
                    Label("Translation", systemImage: "translate")
                    Text(LyricsTranslation.targetLanguageName.map { "On device, into \($0)" } ?? "On device")
                }
            case .unavailable:
                // Shown disabled so it's clear translation exists but can't run here.
                Toggle(isOn: .constant(false)) {
                    Label("Translation", systemImage: "translate")
                    Text("Not available on this device")
                }
                .disabled(true)
            case .notNeeded:
                EmptyView()
            }
        } label: {
            Image(systemName: "textformat")
                .font(.body.weight(.semibold))
                .frame(width: 24, height: 24)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .controlSize(.large)
        .accessibilityLabel("Lyrics options")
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

private struct PlaybackControls: View {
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

private struct PlaybackProgressView: View {
    let progressMs: Int
    let durationMs: Int
    let isPlaying: Bool
    /// `nil` disables scrubbing.
    let onSeek: ((Int) -> Void)?

    @State private var scrubFraction: Double?

    private var playedFraction: Double {
        guard durationMs > 0 else { return 0 }
        return min(max(Double(progressMs) / Double(durationMs), 0), 1)
    }

    private var shownFraction: Double { scrubFraction ?? playedFraction }

    private var shownMs: Int {
        scrubFraction.map { Int($0 * Double(durationMs)) } ?? progressMs
    }

    var body: some View {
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
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
