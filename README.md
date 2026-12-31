# Lyrics — Spotify

An iPhone, iPad, and Mac app that signs into Spotify, reads the currently playing track, and shows synced lyrics line by line on the colors of the album art. Works in portrait and landscape, and in a Mac window of any shape.

- **Playback control:** play/pause, previous/next, drag or tap the progress bar to seek, and tap a lyric line to jump to it. The lyrics follow your finger along the bar, which marks where your kept lines are.
- **Synced lines:** the line being sung is highlighted. Nothing is highlighted during the intro, or during instrumental breaks and the outro when the lyrics mark where a line ends. An intro or break of 4 seconds or more shows three dots where the next line will be, as in Apple Music: they light up one by one as it plays and shrink away just before the line starts. Lines that share a timestamp (a line and its translation, say) are highlighted together. When LRCLIB only has unsynced lyrics, every line shows clearly with nothing highlighted.
- **Romanization:** from [NetEase Cloud Music](https://music.163.com) when it has the song, which gives Cantonese readings for Cantonese songs. Otherwise it's generated on device: pinyin (Mandarin), romaji (Japanese), Revised Romanization (Korean), BGN (Russian/Ukrainian), and ASCII transliteration for other scripts. Each line is read in its own language, so a J-pop song's English lines are left alone and its kanji-only lines still get Japanese readings. Toggle it from the **Aa** menu, which shows the source in use.
- **Translation:** on-device translation into your device's language with Apple's Translation framework, toggled from the same menu. Each line is translated from its own language, so a song that mixes languages is translated a language at a time, and lines already in your language are left alone. Lines translate starting from the one being sung and appear one by one, with an Apple Intelligence-style shimmer under each line still on its way. Repeated lines (choruses) are translated once. Under **Translation Model**, choose **Fast** (the default: the traditional models, quick but more literal) or **Apple Intelligence** (more natural, noticeably slower; only on devices with Apple Intelligence on). The fast model may ask once to download a language pair; if you decline, the app doesn't ask again for that language until you turn translation off and on or reopen the app. A session that stops partway is started again for the lines still missing. The Simulator can't translate, so there the option shows "Not available on this device"; test it on an iPhone.
- **Saved songs:** lyrics, romanization, and translations are saved on the device, so a song you've played before shows everything instantly. While a song plays, the next one in your Spotify queue is prepared the same way. Saved unsynced lyrics are checked again after a week (someone may have synced them since), and so are ones found while LRCLIB's exact lookup was failing, which may not be the best copy; other synced ones are checked after 90 days. Saved songs live in the app's cache, which the system may clear when storage runs low.
- **When lyrics can't load:** if LRCLIB or the network is having trouble, the app tries a few times, then every 30 seconds while the song plays, and offers **Try Again**.
- **Sources:** the end of the lyrics lists where the lyrics, romanization, and translation came from.
- **Large artwork:** tap the album art to enlarge it in place. Everything slides into its new spot rather than opening a separate screen, and the lyrics keep scrolling in whatever room is left. In portrait the art sits above the lyrics, with the title and controls below them. In landscape the art sits on the left, with the lyrics, title, and controls beside it. Tap the art again to shrink it. Where the large art would leave the queue too little room, as on an iPhone in landscape, in a small Mac window, or at the largest text sizes, it goes back to its usual size while the queue is open.
- **Reading the lyrics:** scroll the lyrics and every line brightens so you can read ahead or back; a few seconds after you let go (or once you press play, if paused) they return to the line being sung.
- **Kept lines:** slide a lyric to the right to keep it, and on down to keep the lines after it too; do the same again, or tap **Undo**, to let it go. Touching and holding a line (Control-click on the Mac) has it in a menu. Kept lines stay on this device, on cards in their song's colors: in **Kept Lines** in the Library, one a day at the top of the Library, under their songs on albums and playlists, and in Search, which finds them by any of their words. Each opens on a page of its own, to play the song from there or share the line as a picture.
- **Just the lyrics:** on an iPhone held upright, Now Playing's controls step aside after 6 seconds without a touch while a song with synced lyrics plays, and the lyrics get their room. Tap anywhere to bring them back. They stay put with VoiceOver, Switch Control and the accessibility text sizes.
- **Paused songs:** Spotify stops reporting a paused song after a while; the app keeps it on screen, lyrics and all, for 5 minutes after the pause before showing "Nothing playing".
- **Podcasts, ads, and local files:** the app says when Spotify is playing a podcast or an ad, which have no lyrics. Songs from your own files show, with lyrics if LRCLIB has them. For a file without an artist tag, that takes a matching title and length, and only one artist with a song like that.
- **Accessibility:** with VoiceOver, swipe up or down on the playback position to seek 10 seconds, and double-tap a lyric line to play from it; the lyrics stop scrolling on their own while VoiceOver is on, so they don't move its focus. Layouts make room for the largest text sizes; on an iPhone in landscape, the title and times in Now Playing stop growing partway through the accessibility sizes, so the controls stay on the screen. The colors taken from album covers are darkened until text on them is readable, and Increase Contrast makes the text on them white and the lyrics around the sung line easier to read. With Reduce Motion, covers and lyrics fade between screens instead of flying.
- **Lock Screen widget:** add **Lyrics** from the Lock Screen widget gallery (circular, rectangular, or inline) to open the app with one tap. iPhone and iPad only.
- **Floating lyrics:** the button beside **Aa** floats the synced lyrics over other apps, with a pause button, skip buttons and, when it's on, the translation. On iPhone and iPad it's a Picture in Picture window, which also comes up by itself when you leave the app from Now Playing; on the Mac it's a small window (⌥⌘L) you can resize, and it comes back the next time you open the app if it was up when you quit. The Simulator has no Picture in Picture on iPhone.
- **On the Mac:** a window at least 720 × 540 points gets the iPad's arrangements, and a smaller one the iPhone's; a window wider than it is tall gets the landscape ones, unless it's narrower than 600 points. An open sidebar doesn't count toward that size, and a narrow window widens when the sidebar opens, so Now Playing's controls fit beside it. Drag the album art left to hide the player, as you'd swipe it on an iPhone. The **Playback** menu plays and pauses with Space and skips with ⌘← and ⌘→. Closing the window quits the app, and while the window is out of sight (minimized, hidden, or covered) the app stops asking Spotify what's playing. While the floating lyrics are up it does neither.

Spotify does not expose lyrics through its public API, so synced lines are loaded from [LRCLIB](https://lrclib.net).

## Browsing Spotify

The app is growing into a Spotify remote: search, your library and playlists, album and artist pages, the queue, and devices. Audio still plays in the Spotify app (or on another Spotify Connect device); this app browses and controls it. **Library** and **Search** are tabs on iPhone, where Now Playing grows out of the mini player and shrinks back into it. On iPad and Mac they're in a sidebar along with **Now Playing** and **Account**. The mini player along the bottom of the sections shows the line being sung, and opens Now Playing. **Account**, which on iPhone opens from the button at the top of the Library, shows who's signed in and has **Log Out**.

Sessions signed in before browsing existed see **Sign in again to enable browsing**; signing in once grants every new permission.

Spotify apps in Development Mode follow the [February 2026 rules](https://developer.spotify.com/documentation/web-api/tutorials/february-2026-migration-guide), so:

- Search returns at most 10 results per type and page.
- Saving, removing and checking saved items goes through `/me/library` with Spotify URIs.
- Only playlists you own or collaborate on show their songs. Other playlists show their details and an **Open in Spotify** button. Spotify's own editorial playlists don't appear.
- There's no top-tracks list on artist pages, no recommendations, and no follower or popularity counts.
- Playback control needs Premium, and at most 5 accounts can use the app (see step 3 of [Spotify setup](#spotify-setup)).

### Album and artist pages

"Go to Album" and "Go to Artist" in any song's menu, and albums on an artist page, open these pages.

- **Album:** the cover, artists, type, year, song count and total time, Play and Shuffle, and the numbered songs, under disc headers when there's more than one disc. Tapping a song plays the album from that song. Albums longer than one page of songs load the rest straight away, one page at a time.
- **Artist:** the picture and genres, Play and Shuffle (the artist's context), Follow, up to ten songs, a **Latest Release** card, and shelves of Albums, Singles and EPs, Compilations and Appears On. Each shelf loads 10 at a time, Spotify's limit, and more as you scroll to its end. The shelves load one after another rather than all at once, to keep the request rate low.
- The songs are the ones Spotify's search puts first for the artist's name. There's no "Popular" section, because Spotify removed the top-tracks endpoint for apps in Development Mode.
- Follow and Unfollow use `PUT` and `DELETE /me/library` with the artist's URI, and `GET /me/library/contains` tells the page which to show. The button is hidden when Spotify won't say.
- An album can't be saved to your library from its page yet.

### Devices

The device button under Now Playing's progress bar, and in the mini player where it has room, opens the Spotify Connect device picker (`GET /me/player/devices`): each device's name, type icon and volume support, with a check on the active one. Tapping a device moves playback there (`PUT /me/player`), keeping it playing or paused as it was. When another device is playing, the button names it, like **Living Room**, and so does the mini player. Which device is "this one" is a guess: on the Mac it's the Spotify device with the computer's name, and on iPhone and iPad it's any phone or tablet, since iOS doesn't share the device's name.

When a play request finds no active device, the app lists the devices. With exactly one it moves playback there and plays; with several it asks which to use; with none it shows **Open Spotify** (the app, or the App Store or web player if it isn't installed) and a **Try Again** button. The device list refreshes at most every 10 seconds, on each new song and every 30 seconds while a device button is on screen.
### Library

The **Library** section switches between **Playlists**, **Albums**, **Artists** and **Podcasts**, with **Liked Songs** and **Kept Lines** first among the playlists, and one of your kept lines and a **Recently Played** shelf above. Lists load 50 at a time as you scroll, sort by **Recents** (Spotify's order) or **Alphabetical** (which loads up to 1,000 items first), and refresh when pulled down (on the Mac, with the **Refresh** button or ⌘R). A list that couldn't load to its end says so, with **Try Again**. Long-press an album, artist or podcast to remove it from your library.

- Tapping a recently played song plays it again from its place in the album or playlist it was played from, or on its own when it came from an artist or nothing.
- Spotify won't play Liked Songs as a context for this app, so **Play** and a tap on a song send a list of up to 100 of the loaded songs (from 10 before the tapped one). **Shuffle** turns shuffle on and plays 100 songs picked at random from your newest 250.
- `LibraryStore.shared` answers "is this saved?" and saves or removes any Spotify URI through `/me/library`, checking 40 URIs per request and caching up to 500 answers. The like button, the swipes and an artist's **Follow** use it. Quick changes to the same song go out one after another, in the order you made them, and one Spotify refuses is put back.
- What you save, remove, create or rename in the app shows in the lists at once, without cutting a long list back to its first page.
- With `-DemoSong`, the library shows made-up playlists, albums, artists, podcasts and songs, and the demo's albums and artists have pages.
### Search

Type in **Search** and results come in about 300 ms after you stop typing, a section each for songs, artists, albums, playlists, podcasts and episodes. **See All** under a section loads more of that type, 10 at a time as you scroll. Tapping a song plays it in its album from that song; artists, albums and playlists open their page; podcasts and episodes play straight away. Kept lines with the words you typed come first. Your last 20 searches stay on this device (touch and hold one to remove it, or **Clear**); before you type, Search also has your kept lines, artists and albums. Swipe a song from the left to add it to the queue, or from the right to add it to Liked Songs; both are in the song's menu too.

### Queue and player controls

Shuffle and repeat (off, all, one song) sit on either side of Now Playing's transport controls. Under those are the volume and the queue. The heart beside the song's title saves it to Liked Songs or removes it. Tap the title for its album, or an artist's name for their page.

- The player polls `GET /me/player` instead of `currently-playing`. It answers the same once a second, plus shuffle, repeat, the device and the context, so the new controls cost no extra requests.
- **Queue** slides up from the controls into the lyrics' place, showing the song playing and `GET /me/player/queue`; tap it again, or the chevron, to slide back to the lyrics, which are still at the current line. With `-DemoSong` it shows a made-up queue. The queue and the coordinator's "get the next song's lyrics ready" share one fetch (`PlayerQueue`). Spotify has no "jump to queue item" call, so tapping a queued song plays it in the album or playlist that's playing, starting at that song, and on its own when it isn't from there (songs queued by hand, artist contexts, local files).
- **Up Next.** Spotify's Web API can add a song to the end of the queue but can't move or remove one, so songs you queue in this app (a swipe, or **Add to Queue**) wait in the app's own Up Next list while a song plays (`UpNext`, saved on the device). In the queue they show first, under **Next Up**: hold one and drag it to a new place, or swipe it from the right to **Remove** it (both iOS and macOS 27, as are the queue's other swipes; **Move Up**, **Move Down** and **Remove** in its menu work everywhere). They stay there while Spotify's part of the queue loads, or if it fails to. The app gives Spotify the top song about 20 seconds before the playing song ends (in time for crossfade), one at a time, and before its own **Next** button skips. While a podcast episode plays the app can't see its end coming, so it gives Spotify one song at once. The rest of the album or playlist stays where Spotify has it, under **After That**. Spotify adds each song it's given to the end of what's queued there, so songs queued in the Spotify app play before yours; the Web API lists them with the album's own, so the queue shows them under **After That** too, or above your songs under **Next Up** once one of yours has gone to Spotify behind them. Podcast episodes can't be held, so queueing one hands Spotify your held songs first and the episode after them; if they can't go yet (offline, say, or while the app checks who signed in), the episode goes on its own, ahead of them. Your songs only show in Spotify's own queue once it's their turn.
  - The list needs the app to keep up with Spotify. The Mac app keeps polling with its window out of sight while it holds songs, and hands Spotify the next one if you quit. iOS suspends the iPhone app soon after it leaves the screen (unless floating lyrics are showing), so it hands Spotify the next song as it leaves; the rest wait until you're back. If a song it gave Spotify starts playing while the app wasn't looking (between polls, or while suspended), it finds it in `GET /me/player/recently-played` and moves on to the next. With nothing loaded in Spotify and nothing held, a queued song goes straight to Spotify as before, and so do local files, which Spotify's queue can't take anyway. Without Premium, once Spotify has said so, new songs go straight to Spotify too (which says it needs Premium), and the held ones wait until you remove them or sign in again. A song Spotify refuses outright (a 400) is dropped with a message; one that fails for another reason (no device, offline, a refusal about the player) goes back on top and is tried again. Those messages show over Now Playing's lyrics as well as in the other sections. Tapping **Next** quickly several times sends one held song per tap. The list belongs to the account it was made with, and nothing goes until the app knows who's signed in, even if the app is quit before it finds out: signing in again to it keeps the list, and logging out or another account clears it (songs queued since signing in stay, as they're the new account's). With `-DemoSong` the list stays in memory and never reaches Spotify.
- **Volume** is dimmed for devices that don't report `supports_volume`; a drag sends at most about three requests a second.
- The heart uses `/me/library/contains` and `PUT`/`DELETE /me/library` with the song's URI. If the check fails, it asks again after 5 seconds, then 15, then every minute while the song plays.

### Playlists

A playlist page shows its cover, owner, visibility and song count, with **Play** and **Shuffle**. Tapping a song plays the playlist from that song. Songs load 50 at a time as you scroll; songs Spotify no longer has keep their place as "Unavailable song". When you come back to the app (from the background on iPhone and iPad, from any other app on the Mac), an open playlist that was changed elsewhere loads again, with as many songs as it had; the Mac also has a **Refresh** button (⌘R). A playlist open in both Library and Search shows the same edits in both. A refresh that fails leaves the songs on screen.

- **Swipes**, as in Search: swipe a song from the left to add it to the queue, or from the right for **Like** (a long swipe likes it) and, in playlists you can edit, **Remove**. A long swipe never removes. Episodes swipe to queue and remove. Local files don't swipe, and their menu has no **Add to Queue**, since Spotify's queue and Liked Songs only take songs Spotify has. Like and Liked show which songs are in Liked Songs: a row whose song isn't known yet asks about itself and up to 39 unknown songs near it (those below it first, then those above), so scrolling either way sends about one request per 40 songs, plus a short one where each loaded page ends, rather than one per row or one for the whole playlist. In **Liked Songs**, songs swipe from the left to queue.
- With `-DemoSong`, your own demo playlists hold made-up songs, an episode, a local file and an unavailable song, and edits (songs and details) aren't sent to Spotify; they last until the page reloads. **New Playlist** makes up an empty playlist that lasts until the app quits, and **Add to Playlist** lists the demo's playlists without adding the song.
- **Your own and collaborative playlists** can be edited: swipe a song and tap **Remove** (Spotify removes every copy of that song), or drag to reorder (tap **Edit** on iPhone and iPad; drag directly on the Mac). Changes show straight away and are sent in order with the playlist's `snapshot_id`, also after you leave the page; if Spotify refuses one, the list is put back and reloaded. Spotify moves songs by their position, so before a move is sent the app checks that the song, and the ones around it, are still where the list shows them. If the playlist was changed somewhere else, nothing is moved, the list reloads and the app says so. Local files can't be removed through the Web API.
- **Your own playlists** can also be renamed, given a new description, and made public or private from **⋯ → Edit Details**. Collaborative playlists stay private, as Spotify requires. If Spotify refuses an empty description, the old one stays and your other changes are still saved.
- **Other people's playlists** show their details, **Play**, and **Open in Spotify** (the Spotify app, or the web page when the app isn't installed), since Spotify doesn't share their songs.
- **Add to Playlist…** in any song's menu opens a sheet with your own and collaborative playlists (in Spotify's order, newest first) and **New Playlist…**, which creates one and adds the song to it.

## Tests

**Product → Test** (⌘U) runs the `LyricsTests` unit tests on an iPhone Simulator or on **My Mac**. They never reach Spotify or LRCLIB: `StubSpotify` answers with canned JSON, and the app shows nothing while it hosts the tests. From the command line:

```bash
xcodebuild test -project Lyrics.xcodeproj -scheme Lyrics -destination 'platform=macOS'
```

The project uses folder-synchronized groups, so a new file under `Lyrics/`, `LyricsWidget/` or `LyricsTests/` joins its target without editing the project file.

## Requirements

- Xcode 27.1+ (for the iPhone Duo layouts) to build; iOS 26+ or macOS 26+ to run
- A free [Spotify Developer](https://developer.spotify.com/dashboard) app
- Spotify Premium is **not** required to see lyrics. It **is** required for playback control, because Spotify only allows Premium accounts to control playback through its Web API.

## Spotify setup

1. Open the [Spotify Developer Dashboard](https://developer.spotify.com/dashboard) and create an app.
2. Under **Settings → Redirect URIs**, add exactly:

   ```text
   lyrics://spotify-callback
   ```

3. Under **Settings → User Management**, add the name and email of every Spotify account that will sign in, including your own. While the app is in Development Mode, any account not on this list gets `403: The user is not registered for this application` and the app shows nothing playing.
4. Copy the **Client ID**.
5. Paste it into [`Lyrics/Resources/Config.plist`](Lyrics/Resources/Config.plist):

   ```xml
   <key>SpotifyClientID</key>
   <string>YOUR_REAL_CLIENT_ID</string>
   ```

## Open & run

1. Open `Lyrics.xcodeproj` in Xcode.
2. Under **Signing & Capabilities**, choose your Team for both the **Lyrics** and **LyricsWidgetExtension** targets. If you aren't the repo's owner, also give both targets bundle identifiers of your own (`lyrics.app` and `lyrics.app.LyricsWidget` are taken; the widget's has to start with the app's), and put your own Client ID in `Config.plist` as in [Spotify setup](#spotify-setup), since the one there belongs to the owner's Spotify app.
3. Run on an iPhone Simulator or device, or on **My Mac**.
4. Tap **Connect with Spotify**, authorize, then play any track in the Spotify app (or another Spotify device on the same account).
5. If you signed in before browsing existed, tap **Sign in again to enable browsing** and approve the new permissions.

To try layouts without Spotify, tick `-DemoSong` under **Product → Scheme → Edit Scheme → Run → Arguments** (Debug builds only). The app then plays a made-up song on a local clock, with no sign-in and no calls to Spotify, LRCLIB, or NetEase, so repeated test launches can't trip Spotify's rate limit. Pause it to watch the paused-song hold: like Spotify, the demo stops reporting the song 10 seconds after a pause, and the app keeps it up for 30 seconds (instead of 5 minutes) before showing "Nothing playing". Ten seconds later the demo starts the song again from the beginning. The song opens with a 6-second intro and has a 10-second instrumental break about 1:35 in, which show the dots, and its last line ends a few seconds before the song does, so the outro, with no line highlighted, shows too.

## How it works

| Piece | Role |
| --- | --- |
| `SpotifyAuthService` | Authorization Code + PKCE via `ASWebAuthenticationSession`; tokens in Keychain |
| `SpotifyPlayerService` | Polls `/v1/me/player` about once per second (song, position, shuffle, repeat, device); sends playback, shuffle, repeat and volume commands |
| `LyricsService` | Fetches synced LRC from LRCLIB (`/api/get`, then `/api/search` when that fails, finds nothing, or only has unsynced lyrics or an instrumental mark). Search prefers the script most copies use, and tries once more without a note like "2012 Remaster" when it finds nothing |
| `PlaybackCoordinator` | Maps interpolated progress → current lyric line; retries lyrics on server errors; forwards playback commands; prepares the next song in `/v1/me/player/queue` |
| `Romanizer` | Detects the lyrics language and romanizes non-Latin lines on device |
| `NetEaseLyricsService` | Finds the song on NetEase and matches its romanized lines to the LRCLIB lyrics by text |
| `LyricsTranslationModifier` | Translates lines with Apple's Translation framework, streaming them in from the current line |
| `LyricsCache` | Saves each song's lyrics, NetEase romanization, and translations (keeps the 500 most recently played) |
| `NowPlayingView` | Portrait and landscape layouts on the cover's colors (`CoverWash`); `NowPlayingLayout` places the pieces for iPhone and iPad (and Mac windows of either size), with the art normal or enlarged |
| `AppShell` | Library and Search as tabs on iPhone, with Now Playing growing out of the mini player (`CoverFlight` carries the cover, title and lyric across), and both with Now Playing and Account in a sidebar on iPad and Mac; the sections share `MiniPlayer` and `AppRoute` navigation |
| `SpotifyAPI` | The Web API transport (`get`, `send`, `nextPage`), shared 429 back-off, and player endpoints; features add theirs in `SpotifyAPI+<Feature>.swift` |
| `SearchModel` | Debounced `GET /search` (a new query cancels the one in flight), recent searches in `SearchHistory`, and "See All" paging in `SearchCategoryLoader` |
| `PlayService` | The one place that starts playback from a browse screen, with the `ActiveDeviceResolver` hook for "no active device" |
| `LibraryView` / `LibraryModel` | The library section: paged lists (`LibraryPager`), Liked Songs, Recently Played, sorting; `LibraryStore` checks, saves and removes any URI through `/me/library` |
| `KeptLines` | The kept lines, saved as a file in Application Support; `LinePull` is the slide that keeps one, `KeptCard` how they look in lists |
| `LyricsWidget` (extension) | Lock Screen launcher widget |

## Privacy / scopes

Requested Spotify scopes:

- `user-read-currently-playing`
- `user-read-playback-state`
- `user-modify-playback-state` (play, pause, skip, seek, play an album or playlist, add to the queue)
- `user-library-read`, `user-library-modify` (Liked Songs, saved albums, and saving or removing them)
- `playlist-read-private`, `playlist-read-collaborative`, `playlist-modify-private`, `playlist-modify-public` (your playlists, and creating or editing them)
- `user-follow-read`, `user-follow-modify` (artists you follow)
- `user-read-recently-played`, `user-top-read` (recently played, and your favourites later on)

The app only changes playback, your library or your playlists when you tap a control.

Third parties that receive data:

- **LRCLIB** gets the title, artist, album, and length of every song you play, and of the next song in your queue, to find their lyrics.
- **NetEase Cloud Music** gets the title and first artist of songs (playing or next in the queue) with a lyric line that isn't in Latin script, to find romanization. Songs all in Latin script are never sent. NetEase's endpoints are public but undocumented, so this can stop working, and the app then falls back to on-device romanization.
- Translation runs entirely on device, with either model.

Kept lines, recent searches and saved lyrics are only on the device. They stay there when you log out, and whoever signs in next sees the kept lines and searches.
