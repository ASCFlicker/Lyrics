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
    /// iPad only: the album art was tapped, so it's shown large beside or above the lyrics.
    @State private var artworkEnlarged = false
    @Environment(\.isLargeLayout) private var isLarge
    @Namespace private var artworkTransition

    var body: some View {
        GeometryReader { geo in
            let isLandscape = geo.size.width > geo.size.height
            if isLarge {
                largeLayout(isLandscape: isLandscape)
            } else if isLandscape {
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
        let artworkSide = min(size.height * 0.36, size.width * 0.28)
        return HStack(spacing: 32) {
            VStack(alignment: .leading, spacing: 14) {
                artworkButton(cornerRadius: 16)
                    .frame(width: artworkSide)
                trackInfo(titleFont: .title3.bold(), artistFont: .body, titleLines: 2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                PlaybackPanel(coordinator: coordinator, auth: auth)
                    .frame(maxWidth: .infinity)
            }
            .frame(width: size.width * 0.34, alignment: .leading)
            .frame(maxHeight: .infinity)

            // Buttons sit in the layout rather than floating over it, so they stay clear of
            // the status bar.
            VStack(spacing: 0) {
                HStack {
                    Spacer()
                    headerButtons
                }
                .padding(.top, 12)

                lyrics
            }
        }
        .padding(.horizontal, 24)
    }

    /// iPad: the same five pieces in both modes, placed by `LargeNowPlayingLayout`, so tapping
    /// the art slides and resizes them into place.
    private func largeLayout(isLandscape: Bool) -> some View {
        LargeNowPlayingLayout(artworkEnlarged: artworkEnlarged) {
            artworkButton(cornerRadius: isLandscape || artworkEnlarged ? 16 : 12)
                .layoutValue(key: LargeNowPlayingLayout.PieceKey.self, value: .artwork)
            trackInfo(
                titleFont: isLandscape ? .title.bold() : .title2.bold(),
                artistFont: .title3,
                titleLines: isLandscape ? 2 : 1
            )
            .layoutValue(key: LargeNowPlayingLayout.PieceKey.self, value: .title)
            headerButtons
                .layoutValue(key: LargeNowPlayingLayout.PieceKey.self, value: .buttons)
            lyrics
                .layoutValue(key: LargeNowPlayingLayout.PieceKey.self, value: .lyrics)
            PlaybackPanel(coordinator: coordinator, auth: auth)
                .layoutValue(key: LargeNowPlayingLayout.PieceKey.self, value: .controls)
        }
    }

    // MARK: Pieces

    /// On iPad, tapping the album art enlarges it in place, making room by trimming the lyrics;
    /// tapping it again brings the full lyrics back. On iPhone it opens the full-screen player,
    /// zooming out of the artwork.
    private func artworkButton(cornerRadius: CGFloat) -> some View {
        Button {
            if isLarge {
                withAnimation(.spring(response: 0.55, dampingFraction: 0.88)) {
                    artworkEnlarged.toggle()
                }
            } else {
                showsPlayer = true
            }
        } label: {
            ArtworkView(image: artwork, cornerRadius: cornerRadius)
        }
        .buttonStyle(.plain)
        .matchedTransitionSource(id: "artwork", in: artworkTransition)
        // Large artwork stays tappable when playback stops, so it can always shrink back.
        .disabled(coordinator.track == nil && !(isLarge && artworkEnlarged))
        .accessibilityLabel(isLarge ? (artworkEnlarged ? "Show all lyrics" : "Enlarge artwork") : "Open player")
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

/// Places the iPad Now Playing screen, normally and with the album art enlarged. A layout
/// rather than stacks, so when the art is tapped each piece keeps its identity and glides to
/// its new frame; switching between two stacks would crossfade two copies of every piece,
/// including two lyric lists scrolled to different places.
///
/// Pieces are found by their `PieceKey` rather than by position, because a piece can be absent:
/// the controls have no view until a track loads.
private struct LargeNowPlayingLayout: Layout {
    var artworkEnlarged: Bool

    enum Piece {
        case artwork, title, buttons, lyrics, controls
    }

    struct PieceKey: LayoutValueKey {
        static let defaultValue: Piece? = nil
    }

    /// `LyricsScrollView` pads its lines this much on iPad, so lyrics that line up with a
    /// column get a frame this much wider on each side.
    private static let lyricsInset: CGFloat = 32

    private typealias Pieces = [Piece: LayoutSubview]

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var pieces = Pieces()
        for subview in subviews {
            if let piece = subview[PieceKey.self] {
                pieces[piece] = subview
            }
        }
        let frames = bounds.width > bounds.height ? landscape(in: bounds, pieces) : portrait(in: bounds, pieces)
        for (piece, subview) in pieces {
            if let frame = frames[piece] {
                subview.place(at: frame.origin, proposal: ProposedViewSize(frame.size))
            }
        }
    }

    private func portrait(in bounds: CGRect, _ pieces: Pieces) -> [Piece: CGRect] {
        let inset = Self.lyricsInset
        let headerY = bounds.minY + 8
        let headerHeight: CGFloat = 76
        let buttonsSize = size(of: pieces[.buttons])
        let buttons = CGRect(
            x: bounds.maxX - 28 - buttonsSize.width,
            y: headerY + (headerHeight - buttonsSize.height) / 2,
            width: buttonsSize.width,
            height: buttonsSize.height
        )

        if artworkEnlarged {
            // Large art centered under the buttons, then lyrics, title, and controls in one column.
            let side = min(bounds.width - 96, bounds.height * 0.36)
            let column = min(bounds.width - 96, 640)
            let columnX = bounds.midX - column / 2
            let artwork = CGRect(x: bounds.midX - side / 2, y: headerY + headerHeight + 4, width: side, height: side)
            let controlsHeight = height(of: pieces[.controls], width: column)
            let controls = CGRect(x: columnX, y: bounds.maxY - 8 - controlsHeight, width: column, height: controlsHeight)
            let titleHeight = height(of: pieces[.title], width: column)
            let title = CGRect(x: columnX, y: controls.minY - 12 - titleHeight, width: column, height: titleHeight)
            // A gap under the art, so the faded top line doesn't look tucked beneath it.
            let lyricsTop = artwork.maxY + 16
            let lyrics = CGRect(
                x: columnX - inset,
                y: lyricsTop,
                width: column + inset * 2,
                height: max(0, title.minY - lyricsTop)
            )
            return [.artwork: artwork, .title: title, .buttons: buttons, .lyrics: lyrics, .controls: controls]
        }

        // Header of small art, title, and buttons; lyrics in a readable width; controls at the bottom.
        let artwork = CGRect(x: bounds.minX + 28, y: headerY, width: headerHeight, height: headerHeight)
        let titleX = artwork.maxX + 18
        let titleWidth = max(0, buttons.minX - 8 - titleX)
        let titleHeight = height(of: pieces[.title], width: titleWidth)
        let title = CGRect(x: titleX, y: headerY + (headerHeight - titleHeight) / 2, width: titleWidth, height: titleHeight)
        let controlsWidth = min(600, bounds.width - 48)
        let controlsHeight = height(of: pieces[.controls], width: controlsWidth)
        let controls = CGRect(
            x: bounds.midX - controlsWidth / 2,
            y: bounds.maxY - 8 - controlsHeight,
            width: controlsWidth,
            height: controlsHeight
        )
        let lyricsWidth = min(760, bounds.width)
        let lyrics = CGRect(
            x: bounds.midX - lyricsWidth / 2,
            y: artwork.maxY,
            width: lyricsWidth,
            height: max(0, controls.minY - artwork.maxY)
        )
        return [.artwork: artwork, .title: title, .buttons: buttons, .lyrics: lyrics, .controls: controls]
    }

    private func landscape(in bounds: CGRect, _ pieces: Pieces) -> [Piece: CGRect] {
        let inset = Self.lyricsInset
        // The buttons keep the top right corner, clear of the status bar, in both modes.
        let buttonsSize = size(of: pieces[.buttons])
        let buttons = CGRect(
            x: bounds.maxX - 24 - buttonsSize.width,
            y: bounds.minY + 24,
            width: buttonsSize.width,
            height: buttonsSize.height
        )
        // Below the buttons, even before the first layout pass has sized them.
        let top = bounds.minY + 24 + max(buttonsSize.height, 44)

        if artworkEnlarged {
            // Large art beside a column of lyrics, title, and controls, the controls ending
            // level with the art. The lyrics get all the height above the title.
            let side = min(bounds.maxY - top - 48, bounds.width * 0.4)
            let column = min(640, bounds.width - side - 144)
            let artwork = CGRect(
                x: bounds.midX - (side + 48 + column) / 2,
                y: top + (bounds.maxY - top - side) / 2,
                width: side,
                height: side
            )
            let columnX = artwork.maxX + 48
            let controlsHeight = height(of: pieces[.controls], width: column)
            let controls = CGRect(x: columnX, y: artwork.maxY - controlsHeight, width: column, height: controlsHeight)
            let titleHeight = height(of: pieces[.title], width: column)
            let title = CGRect(x: columnX, y: controls.minY - 16 - titleHeight, width: column, height: titleHeight)
            let lyrics = CGRect(
                x: columnX - inset,
                y: top,
                width: column + inset * 2,
                height: max(0, title.minY - 16 - top)
            )
            return [.artwork: artwork, .title: title, .buttons: buttons, .lyrics: lyrics, .controls: controls]
        }

        // Art, title, and controls centered in a left column as one block; lyrics fill the right.
        let columnWidth = bounds.width * 0.34
        let side = min(bounds.height * 0.36, bounds.width * 0.28)
        let titleHeight = height(of: pieces[.title], width: side)
        let controlsHeight = height(of: pieces[.controls], width: side)
        let x = bounds.minX + 24 + (columnWidth - side) / 2
        let blockTop = bounds.midY - (side + 14 + titleHeight + 14 + controlsHeight) / 2
        let artwork = CGRect(x: x, y: blockTop, width: side, height: side)
        let title = CGRect(x: x, y: artwork.maxY + 14, width: side, height: titleHeight)
        let controls = CGRect(x: x, y: title.maxY + 14, width: side, height: controlsHeight)
        let lyricsX = bounds.minX + 24 + columnWidth + 32
        let lyrics = CGRect(x: lyricsX, y: top, width: bounds.maxX - 24 - lyricsX, height: bounds.maxY - top)
        return [.artwork: artwork, .title: title, .buttons: buttons, .lyrics: lyrics, .controls: controls]
    }

    private func size(of subview: LayoutSubview?) -> CGSize {
        subview?.sizeThatFits(.unspecified) ?? .zero
    }

    /// Height of `subview` at `width`; zero for a piece that isn't there.
    private func height(of subview: LayoutSubview?, width: CGFloat) -> CGFloat {
        subview?.sizeThatFits(ProposedViewSize(width: width, height: nil)).height ?? 0
    }
}
