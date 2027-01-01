#!/bin/bash
# Link the unmodified SwiftPM Release objects. The application and project have no new targets.
set -euo pipefail
cd "$(dirname "$0")/../.."
base=.build/discovery-v1
mkdir -p "$base/modules"
export CLANG_MODULE_CACHE_PATH="$PWD/$base/modules"
if [ "$#" = 0 ]; then
  swift build --scratch-path "$base/spm-release" -c release --product RecommendationBenchmark
fi
bin="$base/spm-release/release"
if [ ! -d "$bin" ] && [ "$(uname -s)" = Darwin ]; then bin="$base/spm-release/$(uname -m)-apple-macosx/release"; fi
target=()
if [ "$(uname -s)" = Darwin ]; then target=(-target "$(uname -m)-apple-macosx14.0"); fi
swiftc -parse-as-library -O -whole-module-optimization -swift-version 6 "${target[@]}" \
  -module-cache-path "$base/modules" -I "$bin/Modules" -I Sources/CSQLite \
  Tools/BenchmarkDiscovery/*.swift "$bin"/PokelyticsCore.build/*.o -o "$base/pilot"
