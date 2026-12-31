#!/bin/bash
# Run from any directory: Benchmarks/flight-geometry/run.sh [git-revision]
set -eu
cd "$(dirname "$0")/../.."
tmp=$(mktemp -d /tmp/lyrics-flight-geometry.XXXXXX)
trap 'rm -rf "$tmp"' EXIT
src=Lyrics/Views/Shell/CoverFlight.swift
if [ "$#" -gt 0 ]; then git show "$1:$src"; else cat "$src"; fi > "$tmp/original.swift"
# Count the bodies that a move of the line can invalidate.
python3 - "$tmp/original.swift" "$tmp/CoverFlight.swift" <<'PY'
import sys
s = open(sys.argv[1]).read()
a = '    func body(content: Content) -> some View {\n        if copy != nil {'
assert s.count(a) == 1
s = s.replace(a, a.replace('{\n', '{\n        let _ = Counts.add("FlightEnd")\n', 1))
for name in ('FlyingLyric', 'FlyingLine'):
    start = s.index(f'struct {name}: View')
    at = s.index('var body: some View {', start) + len('var body: some View {')
    s = s[:at] + f'\n            let _ = Counts.add("{name}")' + s[at:]
open(sys.argv[2], 'w').write(s)
PY
xcrun swiftc -O -whole-module-optimization -swift-version 5 -j 1 -parse-as-library \
    "$tmp/CoverFlight.swift" Benchmarks/flight-geometry/{Shim,Benchmark}.swift -o "$tmp/bench"
"$tmp/bench"
