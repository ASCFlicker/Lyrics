#!/bin/bash
# Compares MeshDrift's fades, as Core Animation draws them, with the exact mesh, and its CPU time
# with a SwiftUI mesh updated 15 times a second. Opens no window.
set -eu
cd "$(dirname "$0")/../.."
dir=$(mktemp -d)
trap 'rm -r "$dir"' EXIT
{
    echo 'import SwiftUI'
    echo 'import AppKit'
    sed -n '/^struct MeshBackdrop:/,/^}/p' Lyrics/Views/Backdrop.swift
} > "$dir/Backdrop.swift"
cp Benchmarks/mesh/drift.swift "$dir/main.swift"
swiftc -O -j 2 "$dir"/*.swift Lyrics/Views/MeshDrift.swift Lyrics/App/MainWindow.swift -o "$dir/drift"
"$dir/drift"
