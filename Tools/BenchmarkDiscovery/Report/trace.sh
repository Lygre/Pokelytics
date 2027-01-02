#!/bin/bash
# Build a separate copy with a single diagnostic statement. Never replace a production source.
set -euo pipefail
cd "$(dirname "$0")/../../.."
H=Tools/BenchmarkDiscovery
D="$H/Report"
B=.build/discovery-v1
bin="$B/spm-release/release"
K="${POKELYTICS_KIT:-../Pokelytics_Reference_Kit}"
export PYTHONDONTWRITEBYTECODE=1
if [[ $# -ne 2 ]]; then echo 'Usage: trace.sh VERIFIED_RUN/a NEW_OUTPUT_JSON' >&2; exit 64; fi
test -s "$1/ledger.json"
test ! -e "$2"
tmp=$(mktemp -d "$B/beam.XXXXXXXX")
echo "Trace directory $tmp"
python3 "$D/trace.py" prepare "$tmp" "$bin/PokelyticsCore.build/sources"
target="$(uname -m)-apple-macosx14.0"
export CLANG_MODULE_CACHE_PATH="$PWD/$tmp/modules"
mkdir -p "$tmp/modules"
swiftc -swift-version 6 -target "$target" -parse-as-library -O -whole-module-optimization -I Sources/CSQLite \
  -module-cache-path "$tmp/modules" -module-name PokelyticsCore -emit-module -emit-module-path "$tmp/PokelyticsCore.swiftmodule" \
  -emit-object @"$tmp/inputs" -o "$tmp/diagnostic.o"
swiftc -swift-version 6 -target "$target" -parse-as-library -O -whole-module-optimization -I Sources/CSQLite -I "$tmp" \
  -module-cache-path "$tmp/modules" "$H"/{Actions,Common,Discovery,Exact,Planning}.swift "$D/Trace.swift" \
  "$tmp/diagnostic.o" -o "$tmp/diagnostic"
"$tmp/diagnostic" "$K" "$1" > "$tmp/trace.ndjson"
python3 "$D/trace.py" analyze "$tmp/trace.ndjson" "$1" "$2"
