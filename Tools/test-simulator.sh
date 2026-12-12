#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
family=${1:-iPhone}
case "$family" in iPhone|iPad) ;; *) echo 'Expected iPhone or iPad' >&2; exit 2;; esac
# Select an installed runtime. Each test job owns its simulator and result bundle.
device=$(xcrun simctl list devices available -j | python3 -c '
import json, re, sys
family = sys.argv[1]
choices = [(tuple(map(int, re.findall(r"[0-9]+", runtime))), d["name"], d["udid"])
           for runtime, devices in json.load(sys.stdin)["devices"].items() if ".iOS-" in runtime
           for d in devices if d["isAvailable"] and d["name"].startswith(family)]
if not choices:
    sys.exit("Install an iOS simulator runtime and create an " + family + " simulator.")
print(sorted(choices, reverse=True)[0][2])
' "$family")
mkdir -p .build/simulator
run=$(mktemp -d ".build/simulator/${family}-XXXXXX")
xcodebuild -project Pokelytics.xcodeproj -scheme Pokelytics -configuration Debug \
  -destination "platform=iOS Simulator,id=$device" -derivedDataPath DerivedData \
  -parallel-testing-enabled NO -resultBundlePath "$run/Journey.xcresult" CODE_SIGNING_ALLOWED=NO test
xcrun xcresulttool export attachments --path "$run/Journey.xcresult" --output-path "$run/attachments"
node Tools/check-ui-exports.cjs "$run/attachments" .upstream/pokemon-showdown
