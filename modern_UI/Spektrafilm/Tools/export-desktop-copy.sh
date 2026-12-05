#!/bin/bash
set -euo pipefail
tools="$(cd "$(dirname "$0")" && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
compiler="$(xcrun --find swiftc)"
host="$(dirname "$compiler")/../lib/swift/host"
"$compiler" -sdk "$(xcrun --sdk macosx --show-sdk-path)" -module-cache-path "$work/modules" \
  -I "$host" -L "$host" -Xlinker -rpath -Xlinker "$host" "$tools/desktop-l10n-inventory.swift" -o "$work/inventory"
"$work/inventory" "$tools/../Spektrafilm"
