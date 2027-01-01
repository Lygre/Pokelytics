#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
base=.build/discovery-v1
bin="$base/spm-release/release"
tool=Tools/BenchmarkDiscovery
export CLANG_MODULE_CACHE_PATH="$PWD/$base/modules"
swiftc -parse-as-library -swift-version 6 -target "$(uname -m)-apple-macosx14.0" \
  -I "$bin/Modules" -I Sources/CSQLite -module-cache-path "$base/modules" \
  "$tool/Common.swift" "$tool/Storage/Library.swift" App/TeamLibraryStore.swift App/LibraryTransport.swift \
  "$bin"/PokelyticsCore.build/*.o -o "$base/reopen"
"$base/reopen" "$1" "$2" save
"$base/reopen" "$1" "$2" reopen
