#!/bin/bash
# Run from any directory. Optional argument: git revision of the player and Up Next to measure.
set -eu
cd "$(dirname "$0")/../.."
tmp=$(mktemp -d /tmp/lyrics-poll-ui.XXXXXX)
trap 'rm -rf "$tmp"' EXIT
for src in Lyrics/Spotify/SpotifyPlayerService.swift Lyrics/Playback/UpNext.swift; do
    if [ "$#" -gt 0 ]; then
        git show "$1:$src" > "$tmp/$(basename "$src")"
    else
        cp "$src" "$tmp/"
    fi
done
sources=("$tmp"/*.swift Benchmarks/poll-ui/Shim.swift Lyrics/Auth/*.swift Lyrics/App/MainWindow.swift
    Lyrics/App/Sessions.swift Lyrics/Spotify/{Models,Models+Catalog,Models+Devices,Models+Library,Models+Player,Models+Playlists,Error+Cancellation}.swift
    Lyrics/Spotify/{SpotifyAPI,SpotifyAPI+Devices,SpotifyAPI+Library,SpotifyAPI+Player,SpotifyAPI+Playlists,SpotifyAPI+Catalog}.swift
    Lyrics/Playback/{CommandLedger,CommandLanes,MessageTimer,PlayerQueue,ConnectDeviceResolver,DeviceStore,PlayService}.swift)
swiftc -O -whole-module-optimization -swift-version 5 -j 1 -enable-testing -parse-as-library \
    -emit-library -static -emit-module -module-name Lyrics -emit-module-path "$tmp/Lyrics.swiftmodule" \
    "${sources[@]}" -o "$tmp/libLyrics.a"
swiftc -O -swift-version 5 -j 1 -parse-as-library -I "$tmp" \
    Benchmarks/poll-ui/Benchmark.swift LyricsTests/Support/{StubSpotify,MemoryTokenStorage,Fixtures}.swift \
    "$tmp/libLyrics.a" -o "$tmp/poll-ui"
"$tmp/poll-ui"
