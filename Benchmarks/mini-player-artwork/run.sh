#!/bin/bash
# Run from any directory: Benchmarks/mini-player-artwork/run.sh
set -eu
cd "$(dirname "$0")/../.."
tmp=$(mktemp -d /tmp/lyrics-mini-art.XXXXXX)
trap 'rm -rf "$tmp"' EXIT

# Extract the real coverSource method directly from MiniPlayer.swift so the harness tests
# the exact production decision logic without a full Xcode build.
python3 - "$tmp/MiniPlayerCoverSource.swift" <<'PY'
import re, sys

src = open("Lyrics/Views/Shell/MiniPlayer.swift").read()
m = re.search(
    r'(    enum CoverSource \{.*?    static func coverSource\(.*?^    \})',
    src,
    re.DOTALL | re.MULTILINE,
)
assert m, "Could not locate CoverSource/coverSource in MiniPlayer.swift"
out = """import Foundation
import AppKit

@MainActor
enum MiniPlayer {
""" + m.group(1) + "\n}\n"
open(sys.argv[1], "w").write(out)
PY

# Extract Array where Element == SpotifyImage url(fitting:) and Track artworkURL
python3 - "$tmp/ArtworkURLs.swift" <<'PY'
import re, sys

models = open("Lyrics/Spotify/Models.swift").read()
catalog = open("Lyrics/Spotify/Models+Catalog.swift").read()
m1 = re.search(r'(    var artworkURL: URL\? \{.*?\n    \})', models, re.DOTALL)
m2 = re.search(r'(extension Array where Element == SpotifyImage \{.*?\n\})', catalog, re.DOTALL)
m3 = re.search(r'(extension Track \{\n    func artworkURL\(fitting points: CGFloat\) -> URL\? \{.*?\n\})', catalog, re.DOTALL)
assert m1 and m2 and m3, "Could not locate artworkURL helpers"
out = """import Foundation
import CoreGraphics

struct SpotifyImage: Hashable {
    let url: String?
    let width: Int?
    let height: Int?
}

struct Album: Hashable {
    let name: String
    let images: [SpotifyImage]
}

struct Track: Hashable, Identifiable {
    let id: String
    let name: String
    let album: Album
""" + m1.group(1) + "\n}\n\n" + m2.group(1) + "\n\n" + m3.group(1) + "\n"
open(sys.argv[1], "w").write(out)
PY

xcrun swiftc -O -swift-version 5 -j 1 -parse-as-library \
    -module-cache-path "$tmp/module-cache" \
    "$tmp/ArtworkURLs.swift" \
    "$tmp/MiniPlayerCoverSource.swift" \
    Benchmarks/mini-player-artwork/Benchmark.swift \
    -o "$tmp/bench"
"$tmp/bench"
