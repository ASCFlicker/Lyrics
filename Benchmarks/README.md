# Lyrics runtime measurements

The starting revision is `c5d8621`. Each round identifies its control. The changes are on `perf/runtime`, and the fourth pass's on `perf/visible-rows`. Measurements used synthetic data on an Apple M2 Pro with Xcode 27.3. No requests went to music services. These workloads have different units and frequencies, so their speedups cannot be added or multiplied.

The combined macOS test run passed across 112 suites. Swift Testing reported 1,225 tests and marked the opt-in cover transition benchmark skipped. The benchmark was measured separately. Xcode could not acquire a system sleep assertion, so the macOS bundle was built with `build-for-testing` and run directly with Swift Testing. The arm64 iOS Simulator test build also succeeded. No iOS runtime measurements were taken.

## Fourth pass on visible playback

With its window **really visible**, the Mac app now needs about **a nineteenth of the CPU time** it did while a song plays over a still background. The control is `c5d8621`, the app before any of these passes.

| Visible Mac window, median | Before | After | Ratio |
|---|---:|---:|---:|
| Still background, app CPU, % of one core | 26.34 | 1.39 | 18.9× |
| Still background, cycles per second | 807 M | 36 M | 22.6× |
| Still background, instructions per second | 2,589 M | 40 M | 65× |
| Still background, app energy | 661 mW | 15 mW | 44× |
| Moving background, app CPU, % of one core | 28.76 | 9.74 | 3.0× |
| Moving background, cycles per second | 881 M | 250 M | 3.5× |
| Moving background, instructions per second | 2,667 M | 278 M | 9.6× |
| Moving background, app energy | 703 mW | 110 mW | 6.4× |

Three pairs for each background with `Benchmarks/playback.py`, in AB, BA, AB order, on an unlocked M2 Pro with the display on. The window was visible at every check. The still background is a synthetic wash of the kind a loaded cover gives. The moving one is only there without a cover, and is drawn by the app at its original 30 frames per second, which is most of what's left.

The work didn't move to the system. In shorter runs of an almost identical build, two pairs for each background, WindowServer went from about 44% to 29% of a core over the still background and from 44% to 41% over the moving one, against 22–25% without the app. GPU use went from 35% to 28% and from 40% to 36%, against 26–28% without it. Those runs took in more of the hint shown early in the demo, and had the app itself at 2.7% and 11.9%.

On an iPhone 18 Pro **simulator** with the app in front, over the moving background, process CPU went from 21.6 and 22.6% to 10.1 and 10.6% of a core (`Benchmarks/build-simulator.sh`, two pairs). There are no numbers from a real iPhone.

### What changed

- **Lyric rows (Mac).** Core Animation fades and scales the lines (`LayerLook`) and glides the list to the next one (`ScrollGlide`), so the app draws no frames in between. A line change no longer lays the list out again. Only lines within 1.5 screenfuls hold their text views.
- **Progress bar, times (Mac) and instrumental dots.** Layers follow the playback clock themselves. A SwiftUI update of any of them would go through the whole window.
- **Playing bars** move in Core Animation, in the original two waves.
- **iPhone** scrolling, line changes and times are drawn as before. Its bar, dots and playing bars use layers.

### What it looks like

Nothing here is meant to be seen. Captures of the visible Mac window from both builds, once a line had settled, differ by at most 7 of 255 in the lyrics. The only other difference was how far along the progress bar was. Recordings of both on the simulator go through the same lines, fades and dots. Two experiments were dropped for looking or feeling different: a mesh moved as a snapshot, and gliding on the iPhone, where touches would land on lines where they were going to be.

### What got slower

A song's lyrics take slightly longer to change on the Mac. Medians with the window visible, both builds running at the same time:

| Longest update, ms | Before | After |
|---|---:|---:|
| 33 lines go away | 18.0 | 21.2 |
| 33 lines come up | 45.8 | 53.7 |
| The update after that | 8.1 | 4.4 |
| 99 lines go away | 28.5 | 30.5 |
| 99 lines come up | 102.3 | 98.1 |

That's about 7 ms more per song at 33 lines, from the AppKit view that SwiftUI puts around each line. Drawing distant lines without one until they're near avoided some of it, and cost more while playing.

### Not covered

Scrolling, tapping and scrubbing by touch in the simulator: the touch runner couldn't start. The unit tests cover scrubbing the bar. Streaming, artwork loading and Spotify requests aren't part of the demo.

The Mac suite, 1,283 tests in 116 suites, passed six times out of six. Two tests that raced the clock were made deterministic. Another few gave up after two seconds, which a full run can keep the main thread busy for.

### Repeat it

```bash
set -eo pipefail
dir=$(mktemp -d)
bash Benchmarks/build-playback.sh c5d8621 "$dir/before"
bash Benchmarks/build-playback.sh HEAD "$dir/after"
apps=("$dir"/{before,after}/build/Build/Products/Release/Lyrics.app)
python3 Benchmarks/playback.py --visibility visible --wash "${apps[@]}"
python3 Benchmarks/playback.py --visibility visible "${apps[@]}"
```

With `--visibility visible` the demo's window stays in front of the others. Keep the Mac unlocked and the display on.

## Third pass on hidden Mac playback and lyric updates

The largest measured saving applies when the Mac player **keeps playing while its window is covered**. The first two rounds still sent layout and animation work to this window. The app now pauses its animated background, keeps the playback position and lyric range current for floating lyrics, and defers the main window's display updates until it returns. A break ending still stops the animated dots. The app continues polling according to its existing rules.

| Background and build | Process CPU samples, % of one core | Median CPU seconds per 21 s | Median final RSS |
|---|---|---:|---:|
| Animated, previous | 15.99, 15.84, 15.13 | 3.33 | 101.6 MiB |
| Animated, updated | 0.62, 0.71, 0.62 | 0.13 | 98.5 MiB |
| Static wash, previous | 8.81, 10.75, 10.75 | 2.26 | 100.8 MiB |
| Static wash, updated | 0.67, 0.62, 0.71 | 0.14 | 98.6 MiB |

The updated build used **96.1% less CPU time** with the fallback animation and **93.8% less** with a static wash. The ratios of previous to updated CPU time were 25.6× and 16.1×, respectively. The control here was the previous round's optimized binary from `9390d97`, with identical app sources to `7a866dc`. The updated binary was `ba51bc0`, before the separate mini player image reuse change. The demo has no cover. Both ran on the same Mac, in AB, BA, AB order for each background. Three samples per build and the process timer's 0.01 s resolution limit precision. For this comparison, use `9390d97` in place of `c5d8621` and `ba51bc0` in place of `HEAD` in the macOS playback commands below. Keep `--visibility hidden` and omit the cadence experiment.

The song advances in real time. These reductions measure process CPU during 21 seconds of playback and cannot establish the cost of a visible player or total energy consumption. With no floating lyrics or queued songs, the normal player can stop following playback when hidden. The demo always advances. It did not include the cost of rendering an actual floating panel, streaming, or talking to Spotify.

### Other work in this pass

- **Lyric rows.** In headless SwiftUI tests at 60 and 120 rows, only five rows were rebuilt on each normal line change. Main-thread CPU per change fell from 3.47–3.57 to 2.19–2.35 ms at 60 rows and from 5.29–6.30 to 3.18–3.49 ms at 120. The harness substitutes simpler surroundings for menus and transitions. Run `bash Benchmarks/lyric-rows/run.sh`.
- **Cover transitions.** For 300 changes in the lyric's position at rest, the transition views went from 1,200 body evaluations to zero. The latest coordinates are retained for the next gesture. The headless harness reported noisy CPU times, with medians of 354 and 141 µs per move. Run `bash Benchmarks/flight-geometry/run.sh 7a866dc` and then without the revision.
- **Observation.** Sung-line and break changes now reach only views that read those fields. The hosted tests exercise independent updates and advancing a hidden clock for 105 ticks before the views catch up. The mini progress bar harness measured 45.9 ms of CPU for 1,200 announced ticks and 5.4 ms when hidden, with just one notification on return. Run `bash Benchmarks/hidden-clock/run.sh` to repeat it.
- **Mini player artwork.** A synthetic test of a 44 pt mini cover with a 300 px source avoided a duplicate load when the matching cover was already available. A separate cold thumbnail used 132 px, saving approximately 284 KiB of decoded pixel storage. When all consumers wanted the same URL, they shared a load as before. Run `bash Benchmarks/mini-player-artwork/run.sh`. The harness simulates cache behavior and uses synthetic JPEGs. Actual CDN latency and memory use were not measured.
- **iPhone.** The simulator automation runner timed out, so there are no foreground iPhone runtime numbers. `bash Benchmarks/build-simulator.sh HEAD "$dir/phone" candidate` builds a separate simulator app with a forced offline song, sample timing and SwiftUI body counts. Use a fresh output directory and separate label for each revision. On a working simulator, the app writes `Documents/playback.log` after the first 29 s. Check its timestamp, active state, elapsed time and six lyric transitions before comparing runs. These counters are only in the temporary build.

## Second pass on Mac playback through `9390d97`

The control and optimized apps ran the same offline song while macOS reported the main window **occluded**. Both continued advancing through the lyrics. The display was awake, but neither the demo nor an independent test window reported visible. A run intended to measure visible playback was rejected. These results apply only to this demo workload. The normal player can suspend polling out of sight, and actual visible rendering may cost more.

| Backdrop and build | CPU samples, % of one core | Median | Median CPU seconds per 21 s | Median final RSS |
|---|---|---:|---:|---:|
| Static wash, control | 15.32, 15.23, 15.85 | 15.32% | 3.22 | 101.2 MiB |
| Static wash, optimized | 11.23, 10.90, 10.99 | 10.99% | 2.31 | 100.9 MiB |
| Animated fallback, control | 19.22, 19.61, 19.32 | 19.32% | 4.06 | 102.2 MiB |
| Animated fallback, optimized | 16.75, 17.27, 17.08 | 17.08% | 3.59 | 101.7 MiB |

Median process CPU fell **28.3%** with a static wash and **11.6%** with the animated fallback. A synthetic solid cover color exercises the same `WashView` as a loaded cover. It excludes artwork fetching and decoding. The animated mesh is used while artwork is unavailable. Its requested cadence went from 30 to 15 frames per second. The static comparison excludes that change. These paired results measure all the integrated changes together. They cannot assign savings to an individual change or establish a 10× improvement in the whole app.

Each build ran three times in the order AB, BA, AB. The harness samples process CPU time over six lyric intervals after an eight-second warmup. It checks the window's visibility once per second from six seconds into the song and requires at least 20 matching observations with none in the other state. It excludes WindowServer, GPU time, live translation and network calls. The first pass below predates visibility checks and should be compared only within that round.

A separate ABBA run changed only the requested mesh cadence on the optimized build. At 30 fps the two CPU samples were 17.66% and 18.32% of one core. At 15 fps they were 16.61% and 16.70%. The median fell from 17.99% to 16.66% of one core, about 7.4%. This is a small sample and does not establish how smooth the motion looks on a display. The login screen uses the same backdrop. The offscreen color comparison is described below.

### Repeat playback on macOS

Run in Bash at the repository root. Both temporary builds include the same demo-only signed-out storage, visibility markers and static backdrop option. Choose `hidden` to repeat the occluded measurement or `visible` to measure on-screen playback. Keep the desktop state stable. The script rejects mixed visibility.

```bash
set -eo pipefail
dir=$(mktemp -d)
bash Benchmarks/build-playback.sh c5d8621 "$dir/before"
bash Benchmarks/build-playback.sh HEAD "$dir/after"
apps=("$dir"/{before,after}/build/Build/Products/Release/Lyrics.app)
python3 Benchmarks/playback.py --visibility hidden --wash "${apps[@]}"
python3 Benchmarks/playback.py --visibility hidden "${apps[@]}"

# Compare only the mesh cadence.
bash Benchmarks/build-playback.sh HEAD "$dir/thirty" 30
python3 Benchmarks/playback.py --runs 2 --visibility hidden \
    "$dir"/{thirty,after}/build/Build/Products/Release/Lyrics.app
```

## First pass on macOS through `75026ad`

Median process CPU fell from **19.56% to 18.56% of one core** during offline demo playback with unchecked visibility, a relative drop of 5.1%. The ranges overlap. Three runs per build are too few to establish a reliable whole-app improvement. Final resident memory was similar.

| Optimized Mac build | CPU samples, % of one core | Median CPU seconds per 21 s | Median final RSS |
|---|---|---:|---:|
| Control | 19.32, 19.89, 19.56 | 4.11 | 101.8 MiB |
| Combined changes | 18.56, 18.42, 19.37 | 3.90 | 101.9 MiB |

Each sample launched a fresh process with `-DemoSong`, skipped the first eight seconds and measured the next six lyric intervals. The order was AB, BA, AB. Both builds used the same debug-only signed-out storage for the demo. The original control blocked on a Keychain read during launch. Its stalled samples were discarded. A process sample confirmed lyric UI work after isolating the demo.

The demo uses 33 built-in lines, a local clock and a moving mesh backdrop. It bypasses network requests, LRC parsing, next-song prefetch and live translation. The process measurement includes the UI but excludes WindowServer and GPU time. It cannot establish battery life, frame rate or performance on a phone.

## Isolated measurements through `75026ad`

These comparisons ran sequentially after the concurrent builds finished. Times are medians. The script uses optimized Swift builds and the same fixtures on both revisions.

| Workload | Before | After | What was timed |
|---|---:|---:|---|
| Prepare a prefetched song, 60 mixed-script lines | 15.552 ms | 0.104 ms | Elapsed at playback, after prefetch completed |
| Prepare the same song without prefetch | 15.215 ms | 14.829 ms | Elapsed, language frameworks already warm |
| Prepare a prefetched song, 48 Latin lines | 21.047 ms | 0.111 ms | Elapsed at playback |
| Prepare the Latin song without prefetch | 21.392 ms | 22.254 ms | Elapsed |
| Apply 52 translations to 80 lines | 3.281 ms | 0.190 ms | Total projection and binding updates, excluding inference and drawing |
| Find the sung line, 96 lines | 12.010 µs | 0.291 µs | Thread CPU per tick including published access |
| Scrub through 96 lines | 12.163 µs | 0.297 µs | Thread CPU per lookup |
| Parse 80 ordinary LRC lines | 0.458 ms | 0.249 ms | Process CPU |
| Parse 80 multilingual lines | 0.492 ms | 0.116 ms | Process CPU |
| Match 90 mixed NetEase lines | 1.110 ms | 0.837 ms | Process CPU |
| Match 90 unique exact lines | 0.496 ms | 0.520 ms | Process CPU |
| First write with 500 existing cache files | 26.273 ms | 2.709 ms | Elapsed including pruning one file |
| First write with 1,000 existing files | 80.487 ms | 30.961 ms | Elapsed including deleting excess files |

The cache result at 500 files is the closest to 10×. It occurs once per launch when a write takes the cache over its limit. Reusing a reading only helps when the predicted song starts with the same lyrics. The new code keeps one completed reading and checks the exact text bytes, normalization, timing and track ID. Cold Latin reading and unique exact NetEase matching were slightly slower in this run. A faster lookup saves only about 59 µs of CPU per second at five ticks per second on the 96-line fixture.

Run `bash Benchmarks/compare.sh` from the repository root. The parser, readings and cache harnesses compile each version separately. The translation benchmark checks every incremental output against full projection. The lookup harness compiles the original and current algorithms with the real published line array.

## Additional experiments

The individual branches measured these paths independently. Some runs overlapped other compiler jobs. Use the absolute timings as approximate, especially for UI work.

| Workload | Before | After |
|---|---:|---:|
| Like checks, 1,000 search results, 5 initially cached | 388 requests, 13,245 URIs | 100 requests, 995 URIs |
| Search paging, 100 overlapping pages of 10 | 17.49 ms CPU | 2.01 ms CPU |
| Library paging, 200 overlapping pages of 50 | 350.54 ms CPU | 129.93 ms CPU |
| Playlist append workload, 10,000 rows | 782.84 ms | 393.44 ms |
| Kept-line search miss, 5,000 entries | 59.96 ms | 22.26 ms |
| Repeated daily selection, 5,000 entries | 2.90 ms | 0.0016 ms |
| Unchanged floating translations, 80 lines | 4.20 µs CPU per lookup | 2.37 µs |
| Unchanged floating translations, 1,000 lines | 46.62 µs CPU per lookup | 2.30 µs |
| Offscreen shimmer test, 80 pending rows | 4,605 evaluations/s | 745 evaluations/s |
| Moving lyric, 8 words, forced view rebuild | 80.12 µs | 2.94 µs |
| Full progress bar, 320 pt, 20 ticks | 48.8 ms CPU | 11.1 ms CPU |
| Mini progress bar, 320 pt, 20 ticks | 21.0 ms CPU | 8.7 ms CPU |
| Hidden inactive PiP host, simulated minute | 300 ticks | 0 ticks |

Short search lists had a small timing cost and unchanged request counts. The long-list test restored 500 evicted answers in 13 requests on reverse scroll. Network latency was excluded. The shimmer harness scrolled down and back with 8–9 rows visible. The cover transition benchmark forced construction across 60 positions and excluded drawing. The progress harness reported an occluded window. It measures process CPU, not delivered frames. The bars keep their original animation for steps of at least one physical pixel. The PiP test exercises the scheduling policy only. Visible sources retained 300 ticks per simulated minute. Automatic start, restore and background behavior still need physical-device verification.

Run the paired model benchmarks with `bash Benchmarks/<name>/run.sh c5d8621` and then without the revision, for `paging`, `playlist`, `floating`, `kept-lines` and `netease`. Run `bash Benchmarks/pip-visibility/run.sh` for simulated scheduling. The shimmer harness accepts `REV=c5d8621` for the control. The progress harness reads the current checkout and accepts `mini` and `wide`. The opt-in tests in CoverFlightTests and SearchCategoryLikeTests describe their launch flags.

`bash Benchmarks/mesh/run.sh` renders the production mesh offscreen over its whole drift and reports how much it changes from one frame to the next at several rates. The app is back at 30 frames a second. Going from 30 to 15 would take the 99th percentile color step from 0.27 to 0.37 ΔE76 on the login palette and from 0.22 to 0.23 on the player's. It doesn't measure CPU or replace looking at the drift on a display.

## Change notifications from player polls

`Benchmarks/poll-ui/run.sh [revision]` polls the real player 100 times against in-process stub answers and counts `objectWillChange` notifications to views observing the player. It needs no Xcode build, network, keychain or sign-in.

| 100 polls that change nothing | Before (`75026ad`) | After |
|---|---:|---:|
| Song playing on | 600 | 0 |
| Song paused | 700 | 0 |
| Podcast episode | 700 | 0 |

SwiftUI can merge several announcements into one redraw. This test counts notifications only. A poll that finds the playing song over 500 ms off still announces it, and Up Next receives a separate signal even when the poll finds no changes.

## Second pass on individual workloads

These experiments compare against `75026ad`. The selection measurements use process CPU after decoding synthetic search results. They exclude network latency. Reading measurements use warm language frameworks and compare the output bytes. The lyric layout experiment uses headless SwiftUI views and excludes on-screen drawing.

| Workload | Before | After |
|---|---:|---:|
| Choose from 12 synced copies, known non-Latin script, first match | 1.224 ms | 0.147 ms |
| Choose from 3 synced copies, known non-Latin script, first match | 0.480 ms | 0.145 ms |
| Choose from 3 synced copies, majority decided by last copy | 0.620 ms | 0.692 ms |
| Choose from 1 synced copy, known non-Latin script | 0.123 ms | 0.136 ms |
| Prepare 64 Japanese lines with a repeated chorus | 20.665 ms | 13.256 ms |
| Prepare 64 Chinese lines with a repeated chorus | 5.849 ms | 4.097 ms |
| Prepare 60 unique Korean lines | 0.351 ms | 0.374 ms |
| Prepare 600 Japanese lines, 20 unique, stress case | 185.406 ms | 6.733 ms |
| Highlight the next line, 33 rows, main-thread CPU per step | 480.7 µs | 399.4 µs |
| Same layout test in reverse build order | 439.3 µs | 372.3 µs |

The 12-copy case was **8.3× faster**. Selection can stop when later copies cannot change the winner. A single record leaves nothing to skip. Reusing a reading within a song helps when the same language and exact text recur. It adds hashing work for unique lines. The layout test ran 30 transitions in each of seven rounds. During those transitions, repeated word splitting fell from 169 calls to zero. The integrated version also limits each row to eight cached widths during window resizing.

Run `bash Benchmarks/provider-choice/run.sh 75026ad` and then without the revision. Run `bash Benchmarks/reading-repeat/run.sh` for the interleaved reading comparison. The macOS EvenLinesCacheTests compare layout sizes and exercise invalidation.

### Experiments kept on separate local branches

| Commit | Evidence | Reason for keeping separate |
|---|---|---|
| `c3b79f7` | Two overlapping profile requests became one. Mock elapsed time went from 104.2 to 103.8 ms. | Extra cancellation and sign-in coordination for little timing benefit. |
| `cb27519` | Main-thread CPU per playback tick fell from 173.1 to 123.5 µs in a hidden window. | Saves about 0.25 ms per second at five ticks per second. Live scrubbing and VoiceOver remain unverified. |
| `16decff` | Reopening the same 132 px cover reduced color work from 171 to 3.54 µs. Cold measurement rose from 208.5 to 235.8 µs. | The cache requires the exact same image instance and cannot detect every in-place pixel change. |

Those isolated prototypes have individual harnesses on their branches. They were excluded from the integrated builds and tests.
