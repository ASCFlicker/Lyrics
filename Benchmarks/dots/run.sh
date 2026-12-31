#!/bin/bash
# This process's CPU for the production dots over 20 s of a break, with the clock ticking 5 times a second.
# Off screen, frames are driven by hand at 60 a second. Pass "window" from a logged-in macOS session,
# with the window unobscured, for real frames. Compare with REV=<baseline>. The render server isn't counted.
set -euo pipefail
cd "$(dirname "$0")/../.."
dir=$(mktemp -d /tmp/LyricsDots.XXXXXXXX)
trap 'rm -rf "$dir"' EXIT
source() { if [[ -n ${REV:-} ]]; then git show "$REV:$1"; else cat "$1"; fi; }
timeline=
if [[ ${1:-} != window ]]; then timeline='s/TimelineView(\.animation(paused: .*)) {/DrivenTimeline {/'; fi
{
    printf 'import AppKit\nimport Combine\nimport SwiftUI\n'
    source Lyrics/Playback/PlaybackCoordinator.swift |
        sed -n '/^final class PlaybackClock:/,/^}/p; /^struct InstrumentalBreak:/,/^}/p'
    source Lyrics/Views/LyricsScrollView.swift |
        sed -n '/^private struct InstrumentalDots:/,/^\/\/\/ Centered glass card/p' | sed "$timeline"
    cat Benchmarks/dots/main.swift
} > "$dir/main.swift"
swiftc -O -swift-version 5 "$dir/main.swift" -o "$dir/dots"
"$dir/dots" "$@"
