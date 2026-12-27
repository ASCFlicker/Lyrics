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

    @Test func theSongsColorInTheMiniPlayerWhileAnotherDevicePlays() {
        #expect(DeviceButton.Tint(style: .plain, remote: remote) == .ink)
    }

    @Test func whiteOnNowPlayingsGlass() {
        #expect(DeviceButton.Tint(style: .glass, remote: nil) == .white)
        #expect(DeviceButton.Tint(style: .glass, remote: remote) == .white)
    }

    @Test func greyInTheMiniPlayer() {
        #expect(DeviceButton.Tint(style: .plain, remote: nil) == .secondary)
    }

    @Test func defaultsToThePlainStyle() {
        #expect(DeviceButton().style == .plain)
    }

    @Test func iPhoneShowsTheIconWithoutTheName() {
        #expect(DeviceButton.shownName(of: remote, isLargeLayout: false) == nil)
    }

    /// The mini player in a small Mac window, 216 points beside the sidebar, on an iPhone (402),
    /// a large one (440) and an open iPhone Duo.
    @Test func theMiniPlayerNamesTheDeviceOnlyWithRoomForIt() {
        #expect(!MiniPlayer.Room(width: 216).forDevices)
        #expect(!MiniPlayer.Room(width: 216).forDeviceName)
        #expect(!MiniPlayer.Room(width: 402).forDevices)
        #expect(MiniPlayer.Room(width: 440).forDevices)
        #expect(!MiniPlayer.Room(width: 440).forDeviceName)
        #expect(MiniPlayer.Room(width: 700).forDeviceName)
    }

    @Test func iPadAndMacNameTheDevice() {
        #expect(DeviceButton.shownName(of: remote, isLargeLayout: true) == "Living Room")
        #expect(DeviceButton.shownName(of: nil, isLargeLayout: true) == nil)
    }
}
