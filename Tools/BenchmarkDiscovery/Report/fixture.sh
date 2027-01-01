#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../../.."
if [[ $# -ne 1 ]]; then echo 'Usage: fixture.sh NEW_JSON_FILE' >&2; exit 64; fi
B=.build/discovery-v1
H=Tools/BenchmarkDiscovery
bin="$B/spm-release/release"
K="${POKELYTICS_KIT:-../Pokelytics_Reference_Kit}"
export CLANG_MODULE_CACHE_PATH="$PWD/$B/modules"
swiftc -parse-as-library -O -whole-module-optimization -swift-version 6 -target "$(uname -m)-apple-macosx14.0" \
  -module-cache-path "$B/modules" -I "$bin/Modules" -I Sources/CSQLite \
  "$H/Common.swift" "$H/Exact.swift" "$H/Report/FixturePath.swift" "$bin"/PokelyticsCore.build/*.o -o "$B/fixture-order"
"$B/fixture-order" "$K" "$1"
