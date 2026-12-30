#!/bin/bash
# Run from the repository root. Optionally pass a baseline git revision (default: 75026ad).
set -euo pipefail
cd "$(dirname "$0")/../.."
baseline="${1:-75026ad}"
tmp=$(mktemp -d /tmp/reading-repeat.XXXXXX)
trap 'rm -rf "$tmp"' EXIT
export SWIFT_DETERMINISTIC_HASHING=1

git show "$baseline:Lyrics/Lyrics/Romanizer.swift" \
    | python3 -c 'import re, sys; print(re.sub(r"\bRomanizer\b", "BaseRomanizer", sys.stdin.read()), end="")' \
    > "$tmp/BaseRomanizer.swift"

swiftc -O -j 2 -whole-module-optimization -module-cache-path "$tmp/modules" \
    Lyrics/Lyrics/LyricLine.swift Lyrics/Lyrics/Romanizer.swift \
    "$tmp/BaseRomanizer.swift" Benchmarks/reading-repeat/Benchmark.swift \
    -o "$tmp/bench"
"$tmp/bench"
