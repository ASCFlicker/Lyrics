import SwiftUI

struct LyricsScrollView: View {
    let lines: [LyricLine]
    let currentIndex: Int
    /// Romanized text by line id, shown under each line.
    var romanized: [Int: String] = [:]
    /// Translated text by line id, shown under each line.
    var translated: [Int: String] = [:]
    /// Lines whose translation is still coming, which show a shimmer instead.
    var translating: Set<Int> = []
    /// Called when a synced line is tapped; `nil` disables tapping.
    var onSelect: ((LyricLine) -> Void)?
    /// Source attribution shown after the last line.
    var footer: String?
    /// While paused, lines scrolled to stay clear until playback resumes.
    var isPlaying = true

    @Environment(\.isLargeLayout) private var isLarge
    /// The user scrolled the lyrics to read them: every line shows clearly, and the view stops
    /// following the song until a few seconds after they let go.
    @State private var isBrowsing = false
    @State private var browsingEnd: Task<Void, Never>?
    @State private var position = ScrollPosition(idType: Int.self)
    /// The latest scroll offset, kept in a box so scrolling doesn't redraw the view every frame.
    @State private var offset = Offset()

    private final class Offset {
        var y: CGFloat = 0
    }

    /// Keeps the sung line a little above center.
    private static let anchor = UnitPoint(x: 0.5, y: 0.38)
    /// How long lines stay clear after the user stops scrolling, before the view returns to
    /// the sung line.
    private static let browsingLinger: Duration = .seconds(5)

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: isLarge ? 32 : 24) {
                    ForEach(Array(lines.enumerated()), id: \.element.id) { index, line in
                        LyricLineView(
                            text: line.text,
                            romanized: romanized[line.id],
                            translated: translated[line.id],
                            isTranslating: translating.contains(line.id),
                            seed: line.id,
                            // Plain lyrics have no sung line, so every line shows clearly.
                            offset: line.isSynced ? index - currentIndex : 0,
                            isLarge: isLarge,
                            isBrowsing: isBrowsing
                        )
                        .id(line.id)
                        .contentShape(.rect)
                        .onTapGesture {
                            guard line.isSynced else { return }
                            onSelect?(line)
                        }
                    }

                    if let footer {
                        Text(footer)
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(.white.opacity(0.5))
                            .padding(.top, 24)
                    }
                }
                .padding(.horizontal, isLarge ? 32 : 24)
                .padding(.vertical, 160)
            }
            .scrollIndicators(.hidden)
            .mask(edgeFade)
            .onAppear { scroll(proxy, animated: false) }
            .onChange(of: currentIndex) { follow(proxy) }
            .onChange(of: lines) {
                stopBrowsing(proxy, animated: false)
            }
            .onScrollPhaseChange { _, phase in
                switch phase {
                case .interacting:
                    browsingEnd?.cancel()
                    withAnimation(.easeOut(duration: 0.25)) { isBrowsing = true }
                case .idle where isBrowsing && isPlaying:
                    scheduleBrowsingEnd(proxy)
                default:
                    break
                }
            }
            .onChange(of: isPlaying) {
                if isPlaying && isBrowsing {
                    scheduleBrowsingEnd(proxy)
                } else {
                    browsingEnd?.cancel()
                }
            }
            .scrollPosition($position)
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y } action: { _, y in
                offset.y = y
            }
            // A resize (the album art growing or shrinking, or rotation) keeps the scroll offset,
            // which would leave the sung line at an edge. Scrolling to the line can't fix that
            // mid-animation, since it measures the in-between size, so shift the offset by
            // what keeps the anchor's content at the anchor, gliding along with the resize.
            // Once it settles, scroll to the line itself, which only moves anything when a new
            // width rewrapped the lines.
            .onGeometryChange(for: CGSize.self) { $0.size } action: { old, new in
                guard old.height > 0, old != new else { return }
                withAnimation(.artworkResize) {
                    position.scrollTo(y: max(0, offset.y + Self.anchor.y * (old.height - new.height)))
                } completion: {
                    follow(proxy)
                }
            }
        }
    }

    /// Plain lyrics have no sung line to return to, so they stay wherever the user scrolls them.
    private var isSynced: Bool {
        lines.first?.isSynced ?? true
    }

    /// Keeps the sung line in view, unless the user is reading elsewhere.
    private func follow(_ proxy: ScrollViewProxy) {
        guard !isBrowsing, isSynced else { return }
        scroll(proxy, animated: true)
    }

    private func scheduleBrowsingEnd(_ proxy: ScrollViewProxy) {
        guard isSynced else { return }
        browsingEnd?.cancel()
        browsingEnd = Task {
            try? await Task.sleep(for: Self.browsingLinger)
            guard !Task.isCancelled else { return }
            stopBrowsing(proxy, animated: true)
        }
    }

    private func stopBrowsing(_ proxy: ScrollViewProxy, animated: Bool) {
        browsingEnd?.cancel()
        withAnimation(.easeInOut(duration: 0.4)) { isBrowsing = false }
        scroll(proxy, animated: animated)
    }

    private func scroll(_ proxy: ScrollViewProxy, animated: Bool) {
        guard lines.indices.contains(currentIndex) else { return }
        let id = lines[currentIndex].id
        if animated {
            withAnimation(.spring(response: 0.6, dampingFraction: 0.9)) {
                proxy.scrollTo(id, anchor: Self.anchor)
            }
        } else {
            proxy.scrollTo(id, anchor: Self.anchor)
        }
    }

    private var edgeFade: some View {
        LinearGradient(
            stops: [
                .init(color: .clear, location: 0),
                .init(color: .black, location: 0.14),
                .init(color: .black, location: 0.82),
                .init(color: .clear, location: 1)
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }
}

private struct LyricLineView: View {
    let text: String
    let romanized: String?
    let translated: String?
    let isTranslating: Bool
    /// Varies the shimmer's length between lines.
    let seed: Int
    /// 0 for the line being sung, negative for sung lines, positive for upcoming ones.
    let offset: Int
    /// Bigger type for full-screen iPad.
    let isLarge: Bool
    /// The user is scrolling through the lyrics, so every line is sharp and easy to read.
    let isBrowsing: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(text)
                .font(isLarge ? .largeTitle.weight(.bold) : .title.weight(.bold))
            if let romanized {
                Text(romanized)
                    .font(isLarge ? .title2.weight(.semibold) : .title3.weight(.semibold))
                    .opacity(0.75)
            }
            if let translated {
                Text(translated)
                    .font(isLarge ? .title2 : .title3)
                    .opacity(0.65)
                    .transition(.opacity.combined(with: .blurReplace))
            } else if isTranslating {
                TranslationShimmer(font: isLarge ? .title2 : .title3, seed: seed)
                    .opacity(offset == 0 ? 0.9 : 0.55)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.35), value: translated)
        .foregroundStyle(.white.opacity(opacity))
        .blur(radius: blur)
        .scaleEffect(offset == 0 ? 1 : 0.94, anchor: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(.spring(response: 0.5, dampingFraction: 0.85), value: offset)
    }

    private var opacity: Double {
        switch offset {
        case 0: 1
        case ..<0: isBrowsing ? 0.6 : 0.28
        default: isBrowsing ? 0.75 : 0.45
        }
    }

    private var blur: CGFloat {
        offset == 0 || isBrowsing ? 0 : min(CGFloat(abs(offset)) * 0.4, 1.6)
    }
}

/// Centered glass card for loading, empty, and error states.
struct LyricsStatusView: View {
    /// `nil` shows a spinner.
    let symbol: String?
    let text: String

    var body: some View {
        VStack(spacing: 14) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: 34, weight: .semibold))
            } else {
                ProgressView()
                    .controlSize(.large)
                    .tint(.white)
            }
            Text(text)
                .font(.headline)
                .multilineTextAlignment(.center)
        }
        .foregroundStyle(.white.opacity(0.85))
        .padding(.horizontal, 28)
        .padding(.vertical, 24)
        .frame(maxWidth: 340)
        .glassEffect(.regular, in: .rect(cornerRadius: 28))
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
