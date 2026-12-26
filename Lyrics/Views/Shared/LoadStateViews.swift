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

    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        ContentUnavailableView {
            Label("Couldn't Load", systemImage: "exclamationmark.triangle")
                .foregroundStyle(.white)
        } description: {
            Text(message)
                .foregroundStyle(PlayerStyle.secondaryText(contrast))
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

    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: systemImage)
                .foregroundStyle(.white)
        } description: {
            if let message {
                Text(message)
                    .foregroundStyle(PlayerStyle.secondaryText(contrast))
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
