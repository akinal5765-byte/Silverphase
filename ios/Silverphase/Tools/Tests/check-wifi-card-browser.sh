#!/bin/bash
# Exercise the actual Wi-Fi browser state machine with a synthetic transport.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
temp="$(mktemp -d)"
trap 'rm -rf "$temp"' EXIT
cd "$temp"
{
  printf '%s\n' 'import Foundation' 'import ImageIO' 'import Network'
  sed -n '/^@MainActor$/,$p' "$here/../../Sources/MobileTetherWiFiCardBrowser.swift" |
    sed -n '/^@Observable$/,$p' |
    sed -e '1i\
@MainActor
' -e 's/^private final class MobileTetherWiFiCardState/final class MobileTetherWiFiCardState/' -e '$ { /^#endif$/d; }' -e '/^@Observable$/d' -e 's/@ObservationIgnored //g'
} > CardState.swift
xcrun swiftc -swift-version 6 -D SILVERPHASE_APP -D DEBUG -module-cache-path "$temp/cache" CardState.swift "$here/../../Sources/MobileImportedPhotoMarks.swift" "$here/../../Sources/MobileCameraImportLease.swift" "$here/../../Sources/MobileTetherPhotoFormat.swift" "$here/../../Sources/MobileSonyCardCatalog.swift" "$here/WiFiCardBrowserFlow.swift" -o flow
./flow
