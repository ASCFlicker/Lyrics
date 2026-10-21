# Lyrics — Spotify

iOS companion app that signs into Spotify, reads the currently playing track, and shows synced lyrics line by line over the blurred album art. Works in portrait and landscape.

- **Playback control:** play/pause, previous/next, drag or tap the progress bar to seek, and tap a lyric line to jump to it.
- **Romanization:** from [NetEase Cloud Music](https://music.163.com) when it has the song, which gives Cantonese readings for Cantonese songs. Otherwise it's generated on device: pinyin (Mandarin), romaji (Japanese), Revised Romanization (Korean), BGN (Russian/Ukrainian), and ASCII transliteration for other scripts. Toggle it from the **Aa** menu, which shows the source in use.
- **Translation:** on-device translation into your iPhone's language with Apple's Translation framework, toggled from the same menu. Lines translate starting from the one being sung and appear one by one, with an Apple Intelligence-style shimmer under each line still on its way. Repeated lines (choruses) are translated once. Under **Translation Model**, choose **Fast** (the default: the traditional models, quick but more literal) or **Apple Intelligence** (more natural, noticeably slower; only on devices with Apple Intelligence on). The fast model may ask once to download the language pair. The Simulator can't translate, so there the option shows "Not available on this device"; test it on an iPhone.
- **Saved songs:** lyrics, romanization, and translations are saved on the device, so a song you've played before shows everything instantly. While a song plays, the next one in your Spotify queue is prepared the same way. Saved songs live in the app's cache, which iOS may clear when storage runs low.
- **Sources:** the end of the lyrics lists where the lyrics, romanization, and translation came from.
- **Large artwork:** tap the album art to enlarge it in place. Everything slides into its new spot rather than opening a separate screen, and the lyrics keep scrolling in whatever room is left. In portrait the art sits above the lyrics, with the title and controls below them. In landscape the art sits on the left, with the lyrics, title, and controls beside it. Tap the art again to shrink it.
- **Reading the lyrics:** scroll the lyrics and every line sharpens so you can read ahead or back; a few seconds after you let go (or once you press play, if paused) they return to the line being sung.
- **Paused songs:** Spotify stops reporting a paused song after a while; the app keeps it on screen, lyrics and all, for 5 minutes after the pause before showing "Nothing playing".
- **Lock Screen widget:** add **Lyrics** from the Lock Screen widget gallery (circular, rectangular, or inline) to open the app with one tap.

Spotify does not expose lyrics through its public API, so synced lines are loaded from [LRCLIB](https://lrclib.net).

## Requirements

- Xcode 26+ / iOS 26+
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
2. Select the **Lyrics** target → **Signing & Capabilities** → choose your Team.
3. Run on an iPhone Simulator or device.
4. Tap **Connect with Spotify**, authorize, then play any track in the Spotify app (or another Spotify device on the same account).
5. If you signed in before playback control existed, tap **Enable playback controls** and approve the new permission.

To try layouts without Spotify, tick `-DemoSong` under **Product → Scheme → Edit Scheme → Run → Arguments** (Debug builds only). The app then plays a made-up song on a local clock, with no sign-in and no calls to Spotify, LRCLIB, or NetEase, so repeated test launches can't trip Spotify's rate limit. Pause it to watch the paused-song hold: like Spotify, the demo stops reporting the song 10 seconds after a pause, and the app keeps it up for 30 seconds (instead of 5 minutes) before showing "Nothing playing".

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
| `NowPlayingView` | Portrait and landscape layouts over `ArtworkBackdrop` (Liquid Glass controls, iOS 26); `NowPlayingLayout` places the pieces for iPhone and iPad, with the art normal or enlarged |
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
