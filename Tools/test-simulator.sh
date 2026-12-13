#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
family=${1:-iPhone}
case "$family" in iPhone|iPad) ;; *) echo 'Expected iPhone or iPad' >&2; exit 2;; esac
# Hosted runners can have devices for an older deployment target or a newer Xcode.
sdk=$(xcrun --sdk iphonesimulator --show-sdk-version)
device=$(xcrun simctl list devices available -j | python3 -c '
import json, re, sys
family, sdk, requested = sys.argv[1:]
def version(text):
    return tuple(map(int, re.findall(r"[0-9]+", text)[:2]))

choices = []
for runtime, devices in json.load(sys.stdin)["devices"].items():
    if ".iOS-" not in runtime or not (17,) <= version(runtime) <= version(sdk):
        continue
    for device in devices:
        if requested and device["udid"] != requested:
            continue
        if device["isAvailable"] and device["name"].startswith(family):
            choices.append((version(runtime), device["name"], device["udid"]))
if not choices:
    sys.exit(f"Install an iOS 17 through {sdk} runtime and create an {family} simulator.")
runtime, name, device_id = max(choices)
print(f"Testing on {name}, iOS {runtime[0]}.{runtime[1]}", file=sys.stderr)
print(device_id)
' "$family" "$sdk" "${POKELYTICS_SIMULATOR_ID:-}")
mkdir -p .build/simulator
run=$(mktemp -d ".build/simulator/${family}-XXXXXX")
xcodebuild -project Pokelytics.xcodeproj -scheme Pokelytics -configuration Debug \
  -destination "platform=iOS Simulator,id=$device" -derivedDataPath DerivedData \
  -jobs 3 -parallel-testing-enabled NO -resultBundlePath "$run/Journey.xcresult" CODE_SIGNING_ALLOWED=NO test
xcrun xcresulttool export attachments --path "$run/Journey.xcresult" --output-path "$run/attachments"
node Tools/check-ui-exports.cjs "$run/attachments" .upstream/pokemon-showdown
