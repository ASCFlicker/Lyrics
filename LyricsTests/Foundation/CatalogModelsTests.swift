import Foundation
import Testing
@testable import Lyrics

@Suite("Catalogue models")
struct CatalogModelsTests {
    @Test func simplifiedPlaylistsDecodeOldAndNewItemCounts() throws {
        let page = try Fixtures.decode(Page<SimplifiedPlaylist>.self, from: "playlists_page")
        let roadTrip = page.items[0]
        let shared = page.items[1]

        #expect(roadTrip.itemCount == 42)
        #expect(roadTrip.owner?.displayName == "Test User")
        #expect(roadTrip.isPublic == false)
        #expect(roadTrip.images.count == 3)
        // `images: null`, an empty description and the pre-2026 `tracks` reference.
        #expect(shared.images.isEmpty)
        #expect(shared.description == nil)
        #expect(shared.itemCount == 7)
        #expect(shared.isPublic == nil)
    }

    @Test func playlistEditability() throws {
        let page = try Fixtures.decode(Page<SimplifiedPlaylist>.self, from: "playlists_page")
        #expect(page.items[0].isEditable(byUserID: "me"))
        #expect(!page.items[0].isEditable(byUserID: "someone"))
        #expect(!page.items[0].isEditable(byUserID: nil))
        // Collaborative playlists are editable by anyone who can see them.
        #expect(page.items[1].isEditable(byUserID: "me"))
    }

    @Test func fullAlbumFillsInItsTracksAlbum() throws {
        let album = try Fixtures.decode(FullAlbum.self, from: "album")

        #expect(album.album.name == "Night Drive")
        #expect(album.album.releaseYear == "2024")
        #expect(album.album.artistNames == "The Testers")
        #expect(album.tracks.total == 3)
        #expect(album.tracks.hasMore)

        let tracks = album.tracksWithAlbum
        #expect(tracks.map(\.name) == ["Opening", "Second Song"])
        #expect(tracks.allSatisfy { $0.album.id == "al1" && $0.album.name == "Night Drive" })
        #expect(tracks[1].explicit)
        #expect(tracks[1].trackNumber == 2)
        #expect(tracks[1].artists.compactMap(\.id) == ["ar1", "ar2"])
        #expect(tracks[0].playURI == "spotify:track:tr1")
    }

    @Test func fullArtistIgnoresRemovedFields() throws {
        let artist = try Fixtures.decode(FullArtist.self, from: "artist")
        #expect(artist.name == "The Testers")
        #expect(artist.genres == ["indie pop", "dream pop"])
        #expect(artist.uri == "spotify:artist:ar1")
    }

    @Test func ownedPlaylistItemsMixTracksEpisodesAndGaps() throws {
        let playlist = try Fixtures.decode(Playlist.self, from: "playlist_owned")
        let items = try #require(playlist.items).items

        #expect(items.count == 4)
        #expect(items[0].track?.name == "Opening")
        #expect(items[0].addedAt == Date(timeIntervalSince1970: 1_769_940_000))
        if case .episode(let episode) = items[1].item {
            #expect(episode.name == "Episode One")
            #expect(episode.show?.name == "The Show")
            #expect(episode.durationMs == 1_800_000)
        } else {
            Issue.record("Expected an episode")
        }
        #expect(items[1].item?.uri == "spotify:episode:ep1")
        // A removed song stays in the list, with nothing to play.
        #expect(items[2].item == nil)
        // A local file under the old `track` key, with no ID.
        #expect(items[3].isLocal)
        #expect(items[3].track?.id == "spotify:local:Me:Demos:Home+Recording:120")
    }

    @Test func playlistTheUserDoesntOwnHasNoItems() throws {
        let playlist = try Fixtures.decode(Playlist.self, from: "playlist_not_owned")
        #expect(playlist.playlist.name == "Their Playlist")
        #expect(playlist.items == nil)
        #expect(playlist.playlist.images.first?.width == nil)
    }

    @Test func savedTracksAndAlbums() throws {
        let tracks = try Fixtures.decode(Page<SavedTrack>.self, from: "saved_tracks")
        #expect(tracks.items.first?.track.name == "Second Song")
        #expect(tracks.items.first?.addedAt != nil)

        let albums = try Fixtures.decode(Page<SavedAlbum>.self, from: "saved_albums")
        let album = try #require(albums.items.first?.album)
        #expect(album.album.albumType == "single")
        #expect(album.album.releaseYear == "2025")
        #expect(album.tracksWithAlbum.first?.album.id == "al2")
    }

    @Test func cursorPagedFollowedArtists() throws {
        struct Wrapper: Decodable { let artists: Page<FullArtist> }
        let page = try Fixtures.decode(Wrapper.self, from: "followed_artists").artists
        #expect(page.items.map(\.name) == ["The Testers"])
        #expect(page.cursors?.after == "ar1")
        #expect(page.offset == nil)
        #expect(page.hasMore)
    }

    @Test func oneBadItemDoesntSinkThePage() throws {
        let json = #"{"items": [{"id": "a1", "name": "Good"}, {"name": "No ID"}, 5], "next": null}"#
        let page = try JSONDecoder().decode(Page<SimplifiedAlbum>.self, from: Data(json.utf8))
        #expect(page.items.map(\.id) == ["a1"])
        #expect(page.items[0].uri == "spotify:album:a1")
        #expect(!page.hasMore)
    }

    @Test func playerTrackStillNeedsItsCoreFields() {
        // Now Playing relies on these failing for podcast episodes in the queue.
        let episode = #"{"id": "ep1", "name": "Talk", "duration_ms": 1, "type": "episode"}"#
        #expect(throws: (any Error).self) {
            try JSONDecoder().decode(Track.self, from: Data(episode.utf8))
        }
    }

    @Test(arguments: [
        (CGFloat(20), "https://i.scdn.co/image/pl1-60"),
        (CGFloat(44), "https://i.scdn.co/image/pl1-300"),
        (CGFloat(220), "https://i.scdn.co/image/pl1-640"),
        (CGFloat(1000), "https://i.scdn.co/image/pl1-640")
    ])
    func imagePickedForSize(points: CGFloat, expected: String) throws {
        let page = try Fixtures.decode(Page<SimplifiedPlaylist>.self, from: "playlists_page")
        #expect(page.items[0].images.url(fitting: points)?.absoluteString == expected)
    }
}
