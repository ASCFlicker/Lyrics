#!/bin/bash
# Run from any directory. Optional argument: git revision of the two loaders to measure.
set -eu
cd "$(dirname "$0")/../.."
tmp=$(mktemp -d /tmp/lyrics-paging.XXXXXX)
trap 'rm -rf "$tmp"' EXIT
for src in Lyrics/Spotify/LibraryPager.swift Lyrics/Search/SearchCategoryLoader.swift; do
    if [ "$#" -gt 0 ]; then
        git show "$1:$src" > "$tmp/$(basename "$src")"
    else
        cp "$src" "$tmp/"
    fi
done
swiftc -O -whole-module-optimization -swift-version 5 \
    "$tmp"/*.swift Lyrics/Spotify/{Models,Models+Catalog,SpotifyAPI+Search,Error+Cancellation}.swift \
    Benchmarks/paging/Paging.swift -o "$tmp/paging"
SWIFT_DETERMINISTIC_HASHING=1 "$tmp/paging"
