import Foundation
import Testing
@testable import Lyrics

@MainActor
@Suite("Account section")
struct AccountSectionTests {
    @Test func accountIsNotABrowseSection() {
        #expect(AppTab.search.isBrowseSection)
        #expect(AppTab.library.isBrowseSection)
        #expect(!AppTab.nowPlaying.isBrowseSection)
        #expect(!AppTab.account.isBrowseSection)
    }

    @Test func showingAccountKeepsTheLastBrowseSection() {
        let navigation = AppNavigation()
        navigation.selection = .search
        navigation.selection = .account
        #expect(navigation.lastBrowseTab == .search)
    }

    @Test func openingFromAccountGoesToTheLastBrowseSection() {
        let navigation = AppNavigation()
        navigation.selection = .search
        navigation.selection = .account
        navigation.open(.album(id: "al1"))
        #expect(navigation.selection == .search)
        #expect(navigation.searchPath == [.album(id: "al1")])
        #expect(navigation.libraryPath.isEmpty)
    }

    @Test func openingFromAccountDefaultsToLibrary() {
        let navigation = AppNavigation()
        navigation.selection = .account
        navigation.open(.playlist(id: "pl1"))
        #expect(navigation.selection == .library)
        #expect(navigation.libraryPath == [.playlist(id: "pl1")])
    }
}

@Suite("Account summary")
struct AccountSummaryTests {
    @Test func namesTheSignedInAccount() {
        let summary = AccountSummary(name: "jun")
        #expect(summary.title == "jun")
        #expect(summary.subtitle == "Signed in to Spotify")
    }

    @Test(arguments: [nil, "", "   "] as [String?])
    func fallsBackWhileTheNameIsMissing(name: String?) {
        let summary = AccountSummary(name: name)
        #expect(summary.title == "Spotify account")
        #expect(summary.subtitle == "Signed in")
    }

    @Test func trimsTheName() {
        #expect(AccountSummary(name: "  Dana \n").title == "Dana")
    }
}

@Suite("Device button")
struct DeviceButtonTintTests {
    let remote = ConnectDevice(id: "d1", name: "Living Room", type: "Speaker", isActive: true)

    @Test func greenWhileAnotherDevicePlays() {
        #expect(DeviceButton.Tint(style: .glass, remote: remote) == .green)
        #expect(DeviceButton.Tint(style: .plain, remote: remote) == .green)
    }

    @Test func whiteOnNowPlayingsGlass() {
        #expect(DeviceButton.Tint(style: .glass, remote: nil) == .white)
    }

    @Test func toolbarItemIsGreenOnlyWhileAnotherDevicePlays() {
        #expect(DeviceButton.Tint(style: .toolbar, remote: remote) == .green)
        #expect(DeviceButton.Tint(style: .toolbar, remote: remote).color == .green)
        // Otherwise the toolbar's own colour, like the items beside it in iPhone Duo's side bar.
        #expect(DeviceButton.Tint(style: .toolbar, remote: nil) == .white)
        #expect(DeviceButton.Tint(style: .toolbar, remote: nil).color == nil)
    }

    @Test func greyInTheMiniPlayer() {
        #expect(DeviceButton.Tint(style: .plain, remote: nil) == .secondary)
    }

    @Test func defaultsToThePlainStyle() {
        #expect(DeviceButton().style == .plain)
    }

    @Test func iPhoneShowsTheIconWithoutTheName() {
        #expect(DeviceButton.shownName(of: remote, isLargeLayout: false) == nil)
        // Still green, so playing elsewhere shows without the name.
        #expect(DeviceButton.Tint(style: .glass, remote: remote) == .green)
    }

    /// The mini player in a small Mac window: 216 points beside the sidebar, or 360.
    @Test func theMiniPlayerNamesTheDeviceOnlyWithRoomForIt() {
        #expect(!MiniPlayer.Room(width: 216).forDevices)
        #expect(!MiniPlayer.Room(width: 216).forDeviceName)
        #expect(MiniPlayer.Room(width: 320).forDevices)
        #expect(!MiniPlayer.Room(width: 360).forDeviceName)
        #expect(MiniPlayer.Room(width: 700).forDeviceName)
    }

    @Test func iPadAndMacNameTheDevice() {
        #expect(DeviceButton.shownName(of: remote, isLargeLayout: true) == "Living Room")
        #expect(DeviceButton.shownName(of: nil, isLargeLayout: true) == nil)
    }
}
