#if os(iOS)
import Testing
@testable import Lyrics

/// The window itself needs a device: the simulator has no Picture in Picture.
@MainActor
@Suite("Floating lyrics window", .serialized)
struct LyricsPiPControllerTests {
    /// The window's return button shows the lyrics it was floating, wherever the app was left:
    /// Library under the iPhone's player, or another section on iPad.
    @Test(arguments: [false, true])
    func returningToTheAppShowsNowPlaying(nowPlayingIsTab: Bool) {
        let controller = LyricsPiPController.shared
        let before = controller.onRestore
        defer { controller.onRestore = before }

        let navigation = AppNavigation(nowPlayingIsTab: nowPlayingIsTab)
        navigation.hideNowPlaying()
        navigation.selection = .library
        #expect(!navigation.isNowPlayingShowing)
        controller.onRestore = { [navigation] in navigation.showNowPlaying() }
        controller.restoreInterface()
        #expect(navigation.isNowPlayingShowing)
    }
}
#endif
