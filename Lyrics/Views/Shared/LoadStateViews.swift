import SwiftUI

/// Where a screen's data stands.
enum LoadState<Value> {
    case idle
    case loading
    case loaded(Value)
    case failed(String)

    var value: Value? {
        if case .loaded(let value) = self { return value }
        return nil
    }

    var failureMessage: String? {
        if case .failed(let message) = self { return message }
        return nil
    }

    var isLoading: Bool {
        if case .loading = self { return true }
        return false
    }
}

extension LoadState: Equatable where Value: Equatable {}

/// Loads `Value` with `load` when it appears (and on pull to refresh), and shows a spinner, an
/// error with Try Again, or `content`.
struct LoadingContent<Value, Content: View>: View {
    let load: () async throws -> Value
    @ViewBuilder let content: (Value) -> Content

    @State private var state = LoadState<Value>.idle

    var body: some View {
        Group {
            switch state {
            case .idle, .loading:
                LoadingStateView()
            case .failed(let message):
                ErrorStateView(message: message) { Task { await reload() } }
            case .loaded(let value):
                content(value)
            }
        }
        .task { if case .idle = state { await reload() } }
        .refreshable { await reload() }
    }

    private func reload() async {
        if state.value == nil { state = .loading }
        do {
            state = .loaded(try await load())
        } catch {
            if error.isCancellation {
                // The view went away: keep what's there, or start over when it's back.
                if state.isLoading { state = .idle }
            } else {
                state = .failed(error.localizedDescription)
            }
        }
    }
}

struct LoadingStateView: View {
    var body: some View {
        ProgressView()
            .controlSize(.large)
            .tint(.white)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityLabel("Loading")
    }
}

struct ErrorStateView: View {
    let message: String
    var retry: (() -> Void)? = nil

    var body: some View {
        ContentUnavailableView {
            Label("Couldn't Load", systemImage: "exclamationmark.triangle")
                .foregroundStyle(.ink)
        } description: {
            Text(message)
                .foregroundStyle(.paleInk)
        } actions: {
            if let retry {
                Button("Try Again", action: retry)
                    .buttonStyle(.glass)
            }
        }
        .fillsPage()
    }
}

struct EmptyStateView: View {
    let title: String
    let systemImage: String
    var message: String? = nil

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: systemImage)
                .foregroundStyle(.ink)
        } description: {
            if let message {
                Text(message)
                    .foregroundStyle(.paleInk)
            }
        }
        .fillsPage()
    }
}

extension View {
    /// Takes all the room there is. On the Mac a page shrinks to a message that doesn't, and
    /// the mini player under it comes up to the middle of the window.
    func fillsPage() -> some View {
        frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Gray stand-ins for a list's rows while it loads, laid out like them, so that nothing moves
/// when they come.
struct RowPlaceholders: View {
    var count = 6
    /// The rows' covers; nil for an album's numbers.
    var cover: CGFloat? = PlayerStyle.rowArtworkSide
    var isRound = false
    var vertical: CGFloat = 8

    /// Titles and names of different lengths, as a list has.
    private static let widths: [(title: CGFloat, name: CGFloat)] = [(148, 92), (112, 76), (176, 104), (128, 64), (96, 88), (160, 72)]

    var body: some View {
        ForEach(0..<count, id: \.self) { index in
            let widths = Self.widths[index % Self.widths.count]
            HStack(spacing: PlayerStyle.artworkGap) {
                if let cover {
                    RoundedRectangle(cornerRadius: isRound ? cover / 2 : PlayerStyle.thumbnailRadius)
                        .frame(width: cover, height: cover)
                } else {
                    Capsule().frame(width: 12, height: 10).frame(width: 28)
                }
                VStack(alignment: .leading, spacing: 9) {
                    Capsule().frame(width: widths.title, height: 11)
                    if cover != nil {
                        Capsule().frame(width: widths.name, height: 9)
                    }
                }
            }
            .foregroundStyle(.white.opacity(0.08))
            .frame(maxWidth: .infinity, minHeight: PlayerStyle.rowArtworkSide, alignment: .leading)
            // Fewer may come than there are of these.
            .opacity(1 - 0.75 * Double(index) / Double(max(count - 1, 1)))
            .accessibilityElement()
            .accessibilityLabel("Loading")
            .accessibilityHidden(index > 0)
            .browseRow(vertical: vertical)
        }
    }
}
