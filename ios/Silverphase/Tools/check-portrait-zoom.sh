#!/bin/sh
# Host-only depth-range arithmetic regressions, no device or simulator needed.
set -eu
here=$(cd "$(dirname "$0")/.." && pwd)
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
xcrun --sdk macosx swiftc \
    "$here/Sources/MobilePortraitZoomPolicy.swift" "$here/Tests/PortraitZoomPolicyChecks.swift" \
    -o "$scratch/check"
"$scratch/check"
