# Lyrics runtime measurements

The control is `c5d8621`. The changes are on `perf/runtime`. Measurements used synthetic data on an Apple M2 Pro with Xcode 27.3. No requests went to music services. These workloads have different units and frequencies, so their speedups cannot be added or multiplied.

The combined macOS test run passed across 105 suites. Swift Testing reported 1,183 tests and marked the opt-in cover transition benchmark skipped. The benchmark was measured separately. Xcode could not acquire a system sleep assertion, so the macOS bundle was built with `build-for-testing` and run directly with Swift Testing. The arm64 iOS Simulator test build also succeeded. No iOS runtime measurements were taken.

## Mac playback

Median process CPU fell from **19.56% to 18.56% of one core** during ordinary offline playback, a relative drop of 5.1%. The ranges overlap. Three runs per build are too few to establish a reliable whole-app improvement. Final resident memory was similar.

| Optimized Mac build | CPU samples, % of one core | Median CPU seconds per 21 s | Median final RSS |
|---|---|---:|---:|
| Control | 19.32, 19.89, 19.56 | 4.11 | 101.8 MiB |
| Combined changes | 18.56, 18.42, 19.37 | 3.90 | 101.9 MiB |

Each sample launched a fresh process with `-DemoSong`, skipped the first eight seconds and measured the next six lyric intervals. The order was AB, BA, AB. Both builds used the same debug-only signed-out storage for the demo. The original control blocked on a Keychain read during launch. Its stalled samples were discarded. A process sample confirmed lyric UI work after isolating the demo.

The demo uses 33 built-in lines, a local clock and a moving mesh backdrop. It bypasses network requests, LRC parsing, next-song prefetch and live translation. The process measurement includes the UI but excludes WindowServer and GPU time. It cannot establish battery life, frame rate or performance on a phone.

### Repeat playback on macOS

Run this in Bash from the repository root with a logged-in desktop. Leave the demo windows visible and untouched. The control gets the same demo-only change in SpotifyAuthService as this branch.

```bash
set -eo pipefail
dir=$(mktemp -d)
mkdir "$dir/control"
git archive c5d8621 | tar -x -C "$dir/control"
cp Lyrics/Auth/SpotifyAuthService.swift "$dir/control/Lyrics/Auth/"
build_demo() {
    xcodebuild build -project "$1/Lyrics.xcodeproj" -scheme Lyrics -configuration Release \
        -destination 'platform=macOS,arch=arm64' -jobs 3 ONLY_ACTIVE_ARCH=YES \
        CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= SWIFT_ACTIVE_COMPILATION_CONDITIONS=DEBUG \
        PRODUCT_BUNDLE_IDENTIFIER=local.lyrics.runtimebench -derivedDataPath "$2"
}
build_demo "$dir/control" "$dir/before"
build_demo . "$dir/after"
python3 Benchmarks/playback.py "$dir"/{before,after}/Build/Products/Release/Lyrics.app
```

## Isolated measurements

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

`bash Benchmarks/mesh/run.sh` renders the production mesh offscreen over its whole drift and reports how much it changes from one frame to the next at several rates. Going from 30 to 15 frames a second takes the 99th percentile color step from 0.27 to 0.37 ΔE76 on the login palette and from 0.22 to 0.23 on the player's. It doesn't measure CPU or replace looking at the drift on a display.

## Views redrawn by polls

`Benchmarks/poll-ui/run.sh [revision]` polls the real player 100 times against in-process stub answers and counts `objectWillChange`, each of which redraws every view observing the player. It needs no Xcode build, network, keychain or sign-in.

| 100 polls that change nothing | Before (`75026ad`) | After |
|---|---:|---:|
| Song playing on | 600 | 0 |
| Song paused | 700 | 0 |
| Podcast episode | 700 | 0 |

SwiftUI may merge several announcements into one redraw, so these are not redraw counts, and no CPU time was measured. A poll that finds the position over 500 ms off still announces it.
