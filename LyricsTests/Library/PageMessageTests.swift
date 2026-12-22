#if os(macOS)
import SwiftUI
import Testing
@testable import Lyrics

/// The messages a page shows in place of a list fill it, so what sits under the page, such as
/// the mini player, stays at the bottom of the window.
@MainActor
@Suite("Messages that stand in for a page")
struct PageMessageTests {
    enum Message: CaseIterable {
        case empty, error, loading
    }

    @Test(arguments: Message.allCases)
    func aMessageFillsItsPage(message: Message) async {
        let page = CGSize(width: 500, height: 600)
        var size = CGSize.zero
        let window = await HostedWindow(size: page) {
            NavigationStack {
                Group {
                    switch message {
                    case .empty: EmptyStateView(title: "Search Spotify", systemImage: "magnifyingglass", message: "Find songs.")
                    case .error: ErrorStateView(message: "Offline") {}
                    case .loading: LoadingStateView()
                    }
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                Color.clear.frame(height: 60)
            }
            .onGeometryChange(for: CGSize.self, of: { $0.size }) { size = $0 }
        }
        defer { window.close() }
        #expect(size == page)
    }
}
#endif
