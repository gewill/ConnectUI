#!/bin/bash
# Run after a native macOS Debug build, passing its DerivedData directory.
set -euo pipefail
derived=${1:?Pass the DerivedData directory for the macOS Debug build}
case ${2:-catalog} in
  catalog) suite=CatalogChecks ;;
  demo) suite=DemoChecks ;;
  cache) suite=CacheChecks ;;
  reports) suite=ReportChecks ;;
  reviews) suite=ReviewChecks ;;
  *) echo "Expected catalog, demo, cache, reports or reviews" >&2; exit 2 ;;
esac
products="$derived/Build/Products/Debug"
packages="$derived/SourcePackages/checkouts"
frameworks="$products/ConnectUI.app/Contents/Frameworks"
bin="$products/ConnectUI.app/Contents/MacOS"
scratch=$(mktemp -d "${TMPDIR:-/tmp}/ConnectUIChecks.XXXXXXXX")
trap 'rm -r "$scratch"' EXIT
xcrun swiftc -parse-as-library -I "$products" \
  -I "$packages/realm-swift/include" -I "$packages/realm-core/src" \
  -F "$frameworks" -Xlinker -rpath -Xlinker "$frameworks" \
  -Xlinker -rpath -Xlinker "$bin" "$(dirname "$0")/$suite.swift" \
  "$bin/ConnectUI.debug.dylib" -framework RealmSwift -o "$scratch/checks"
CFFIXED_USER_HOME="$scratch" "$scratch/checks"
