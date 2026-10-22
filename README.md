# Lyrics — Spotify

An iPhone, iPad, and Mac app that signs into Spotify, reads the currently playing track, and shows synced lyrics line by line over the blurred album art. Works in portrait and landscape, and in a Mac window of any shape.

- **Playback control:** play/pause, previous/next, drag or tap the progress bar to seek, and tap a lyric line to jump to it.
- **Synced lines:** the line being sung is highlighted. Nothing is highlighted during the intro, or during instrumental breaks and the outro when the lyrics mark where a line ends. An intro or break of 4 seconds or more shows three dots where the next line will be, as in Apple Music: they light up one by one as it plays and shrink away just before the line starts. Lines that share a timestamp (a line and its translation, say) are highlighted together. When LRCLIB only has unsynced lyrics, every line shows clearly with nothing highlighted.
- **Romanization:** from [NetEase Cloud Music](https://music.163.com) when it has the song, which gives Cantonese readings for Cantonese songs. Otherwise it's generated on device: pinyin (Mandarin), romaji (Japanese), Revised Romanization (Korean), BGN (Russian/Ukrainian), and ASCII transliteration for other scripts. Each line is read in its own language, so a J-pop song's English lines are left alone and its kanji-only lines still get Japanese readings. Toggle it from the **Aa** menu, which shows the source in use.
- **Translation:** on-device translation into your device's language with Apple's Translation framework, toggled from the same menu. Each line is translated from its own language, so a song that mixes languages is translated a language at a time, and lines already in your language are left alone. Lines translate starting from the one being sung and appear one by one, with an Apple Intelligence-style shimmer under each line still on its way. Repeated lines (choruses) are translated once. Under **Translation Model**, choose **Fast** (the default: the traditional models, quick but more literal) or **Apple Intelligence** (more natural, noticeably slower; only on devices with Apple Intelligence on). The fast model may ask once to download a language pair; if you decline, the app doesn't ask again for that language until you turn translation off and on. The Simulator can't translate, so there the option shows "Not available on this device"; test it on an iPhone.
- **Saved songs:** lyrics, romanization, and translations are saved on the device, so a song you've played before shows everything instantly. While a song plays, the next one in your Spotify queue is prepared the same way. Saved unsynced lyrics are checked again after a week (someone may have synced them since) and synced ones after 90 days. Saved songs live in the app's cache, which the system may clear when storage runs low.
- **When lyrics can't load:** if LRCLIB or the network is having trouble, the app tries a few times, then every 30 seconds while the song plays, and offers **Try Again**.
- **Sources:** the end of the lyrics lists where the lyrics, romanization, and translation came from.
- **Large artwork:** tap the album art to enlarge it in place. Everything slides into its new spot rather than opening a separate screen, and the lyrics keep scrolling in whatever room is left. In portrait the art sits above the lyrics, with the title and controls below them. In landscape the art sits on the left, with the lyrics, title, and controls beside it. Tap the art again to shrink it.
- **Reading the lyrics:** scroll the lyrics and every line sharpens so you can read ahead or back; a few seconds after you let go (or once you press play, if paused) they return to the line being sung.
- **Paused songs:** Spotify stops reporting a paused song after a while; the app keeps it on screen, lyrics and all, for 5 minutes after the pause before showing "Nothing playing".
- **Podcasts, ads, and local files:** the app says when Spotify is playing a podcast or an ad, which have no lyrics. Songs from your own files show, with lyrics if LRCLIB has them.
- **Accessibility:** with VoiceOver, swipe up or down on the playback position to seek 10 seconds, and double-tap a lyric line to play from it; the lyrics stop scrolling on their own while VoiceOver is on, so they don't move its focus. Layouts make room for the largest text sizes, and the login screen's moving background holds still with Reduce Motion.
- **Lock Screen widget:** add **Lyrics** from the Lock Screen widget gallery (circular, rectangular, or inline) to open the app with one tap. iPhone and iPad only.
- **On the Mac:** a window at least 720 × 540 points gets the iPad's arrangements, and a smaller one the iPhone's; a window wider than it is tall gets the landscape ones. Drag the album art left to hide the player, as you'd swipe it on an iPhone. The **Playback** menu plays and pauses with Space and skips with ⌘← and ⌘→. Closing the window quits the app, and while the window is out of sight (minimized, hidden, or covered) the app stops asking Spotify what's playing.

Spotify does not expose lyrics through its public API, so synced lines are loaded from [LRCLIB](https://lrclib.net).

## Requirements

- Xcode 26+ / iOS 26+ / macOS 26+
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
5. If you signed in before playback control existed, tap **Enable playback controls** and approve the new permission.

To try layouts without Spotify, tick `-DemoSong` under **Product → Scheme → Edit Scheme → Run → Arguments** (Debug builds only). The app then plays a made-up song on a local clock, with no sign-in and no calls to Spotify, LRCLIB, or NetEase, so repeated test launches can't trip Spotify's rate limit. Pause it to watch the paused-song hold: like Spotify, the demo stops reporting the song 10 seconds after a pause, and the app keeps it up for 30 seconds (instead of 5 minutes) before showing "Nothing playing". Ten seconds later the demo starts the song again from the beginning. The song opens with a 6-second intro and has a 10-second instrumental break about 1:35 in, which show the dots, and its last line ends a few seconds before the song does, so the outro, with no line highlighted, shows too.

## How it works

| Piece | Role |
| --- | --- |
| `SpotifyAuthService` | Authorization Code + PKCE via `ASWebAuthenticationSession`; tokens in Keychain |
| `SpotifyPlayerService` | Polls `/v1/me/player/currently-playing` about once per second |
| `LyricsService` | Fetches synced LRC from LRCLIB (`/api/get`, falling back to `/api/search`, which stays up when `/api/get` is overloaded) |
| `PlaybackCoordinator` | Maps interpolated progress → current lyric line; retries lyrics on server errors; forwards playback commands; prepares the next song in `/v1/me/player/queue` |
| `Romanizer` | Detects the lyrics language and romanizes non-Latin lines on device |
| `NetEaseLyricsService` | Finds the song on NetEase and matches its romanized lines to the LRCLIB lyrics by text |
| `LyricsTranslationModifier` | Translates lines with Apple's Translation framework, streaming them in from the current line |
| `LyricsCache` | Saves each song's lyrics, NetEase romanization, and translations (keeps the 500 most recently played) |
| `NowPlayingView` | Portrait and landscape layouts over `ArtworkBackdrop` (Liquid Glass controls, iOS 26); `NowPlayingLayout` places the pieces for iPhone and iPad (and Mac windows of either size), with the art normal or enlarged |
| `LyricsWidget` (extension) | Lock Screen launcher widget |

## Privacy / scopes

Requested Spotify scopes:

- `user-read-currently-playing`
- `user-read-playback-state`
- `user-modify-playback-state` (play, pause, skip, seek)

The app only changes playback when you tap a control.

Third parties that receive data:

- **LRCLIB** gets the title, artist, album, and length of every song you play, and of the next song in your queue, to find their lyrics.
- **NetEase Cloud Music** gets the title and first artist of songs (playing or next in the queue) whose lyrics aren't in Latin script, to find romanization. English songs are never sent. NetEase's endpoints are public but undocumented, so this can stop working, and the app then falls back to on-device romanization.
- Translation runs entirely on device, with either model.
