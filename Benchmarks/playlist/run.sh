#!/bin/bash
# Run from repo root. Pass a git revision to benchmark its PlaylistPageModel with the same fixtures.
#   bash Benchmarks/playlist/run.sh c5d8621
#   bash Benchmarks/playlist/run.sh
set -eu
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
model=Lyrics/Spotify/PlaylistPageModel.swift
if [[ $# -gt 0 ]]; then
    git show "$1:$model" > "$work/Model.swift"
    model="$work/Model.swift"
fi

# Compile the actual loading code and data types without the app, playback or editing services.
{
    echo 'import Combine'
    sed -n '/^enum LoadState/,/^extension LoadState/p' Lyrics/Views/Shared/LoadStateViews.swift
    sed '/MARK: Playing/,$d' "$model"
    sed -n '/private func waitForEdits()/,/^    }/p' "$model"
    echo '}'
    sed -n '/^enum PlaylistJSON/,/^}/p' LyricsTests/Playlists/PlaylistTestSupport.swift
} > "$work/Paging.swift"
swiftc -O -j 3 -module-cache-path "$work/cache" Lyrics/Spotify/Models{,+Catalog,+Playlists}.swift \
    "$work/Paging.swift" Benchmarks/playlist/Run.swift -o "$work/run"
"$work/run"
