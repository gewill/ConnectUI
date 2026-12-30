#!/bin/bash
# Run after a native macOS Debug build, passing its DerivedData directory.
set -euo pipefail
derived=${1:?Pass the DerivedData directory for the macOS Debug build}
products="$derived/Build/Products/Debug"
packages="$derived/SourcePackages/checkouts"
frameworks="$products/ConnectUI.app/Contents/Frameworks"
bin="$products/ConnectUI.app/Contents/MacOS"
scratch=$(mktemp -d "${TMPDIR:-/tmp}/ConnectUIChecks.XXXXXXXX")
trap 'rm -f "$scratch/checks"; rmdir "$scratch"' EXIT
xcrun swiftc -parse-as-library -I "$products" \
  -I "$packages/realm-swift/include" -I "$packages/realm-core/src" \
  -F "$frameworks" -Xlinker -rpath -Xlinker "$frameworks" \
  -Xlinker -rpath -Xlinker "$bin" "$(dirname "$0")/CatalogChecks.swift" \
  "$bin/ConnectUI.debug.dylib" -framework RealmSwift -o "$scratch/checks"
"$scratch/checks"
