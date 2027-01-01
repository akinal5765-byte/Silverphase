#!/bin/sh
set -eu
here=$(cd "$(dirname "$0")/.." && pwd)
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
xcrun --sdk macosx swiftc "$here/Sources/MobileCameraModalGeometry.swift" \
    "$here/Tests/FoldedCameraModalGeometryChecks.swift" -o "$scratch/check"
"$scratch/check"
