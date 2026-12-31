#!/bin/bash
# Run from a macOS GUI session: process CPU of the big player's position (bar, times, gesture and
# spoken value), or of the mini player's line with "mini". "wide" takes larger steps.
# REV=5904c67 measures another revision in place of the checkout, and RUNS=3 repeats it.
set -eu
cd "$(dirname "$0")/../.."
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
show() { if [ -n "${REV:-}" ]; then git show "$REV:$1" 2>/dev/null || true; else cat "$1"; fi; }
{
    printf 'import Combine\nimport SwiftUI\n'
    show Lyrics/Views/ProgressLayerBar.swift
    show Lyrics/Views/PlaybackTimes.swift
    show Lyrics/Playback/PlaybackCoordinator.swift | sed -n '/^final class PlaybackClock:/,/^}/p'
    show Lyrics/Views/PlaybackViews.swift | sed -n '/^private struct PlayerBar:/,/^}/p; /^struct ProgressAnimation:/,/^}/p; /^struct PlaybackProgressView:/,$p'
    show Lyrics/Views/NowPlayingView.swift | sed -n '/^struct RestsWithControls:/,/^}/p'
    show Lyrics/Views/Shell/MiniPlayer.swift | sed -n '/^struct MiniPlayerProgress:/,/^}/p'
    cat Benchmarks/progress/main.swift
} > "$dir/main.swift"
swiftc -swift-version 5 -j2 -O "$dir/main.swift" -o "$dir/progress"
for _ in $(seq "${RUNS:-1}"); do "$dir/progress" "$@"; done
