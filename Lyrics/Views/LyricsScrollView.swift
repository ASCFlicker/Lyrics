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

    @Environment(\.isLargeLayout) private var isLarge

    /// Keeps the sung line a little above center.
    private static let anchor = UnitPoint(x: 0.5, y: 0.38)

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
                            offset: index - currentIndex,
                            isLarge: isLarge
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
            .onChange(of: currentIndex) { scroll(proxy, animated: true) }
            .onChange(of: lines) { scroll(proxy, animated: false) }
            // A resize (rotation, or the iPad artwork growing) moves where the anchor falls.
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { _ in
                scroll(proxy, animated: false)
            }
        }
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
        case ..<0: 0.28
        default: 0.45
        }
    }

    private var blur: CGFloat {
        offset == 0 ? 0 : min(CGFloat(abs(offset)) * 0.4, 1.6)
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
