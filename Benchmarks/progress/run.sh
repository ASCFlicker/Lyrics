#!/bin/bash
# Run from a macOS GUI session. Pass "mini" for the mini bar and "wide" for larger steps.
set -eu
cd "$(dirname "$0")/../.."
dir=$(mktemp -d)
trap 'rm -f "$dir/main.swift" "$dir/progress"; rmdir "$dir"' EXIT
{
    printf 'import Combine\nimport SwiftUI\n'
    sed -n '/^final class SightGate /,/^}/p; /^final class PlaybackClock:/,/^}/p' Lyrics/Playback/PlaybackCoordinator.swift
    sed -n '/^private struct PlayerBar:/,/^}/p; /^struct ProgressAnimation:/,/^}/p' Lyrics/Views/PlaybackViews.swift
    sed -n '/^struct MiniPlayerProgress:/,/^}/p' Lyrics/Views/Shell/MiniPlayer.swift
    sed '/PRODUCTION_BAR/,$d' Benchmarks/progress/main.swift
    sed -n '/PlayerBar(fraction: shownFraction/,+1p' Lyrics/Views/PlaybackViews.swift
    sed '1,/PRODUCTION_BAR/d' Benchmarks/progress/main.swift
} > "$dir/main.swift"
swiftc -O "$dir/main.swift" -o "$dir/progress"
"$dir/progress" "$@"
