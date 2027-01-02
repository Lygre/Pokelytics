#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
family=${1:-iPhone}
case "$family" in iPhone|iPad) ;; *) echo 'Expected iPhone or iPad' >&2; exit 2;; esac
# Xcode can support a newer simulator runtime than the selected SDK.
# Select only devices that the scheme can actually target.
device=$(xcodebuild -project Pokelytics.xcodeproj -scheme Pokelytics -showdestinations | python3 -c '
import json, re, subprocess, sys
family, requested = sys.argv[1:]
# Display names can be changed independently of the simulated hardware.
# Intersect CoreSimulator device types with the destinations Xcode supports.
inventory = json.loads(subprocess.check_output(["xcrun", "simctl", "list", "devices", "available", "-j"]))
prefix = "com.apple.CoreSimulator.SimDeviceType." + family + "-"
available = {device["udid"].upper() for devices in inventory["devices"].values() for device in devices
             if device.get("isAvailable") and device.get("deviceTypeIdentifier", "").startswith(prefix)}
choices = []
for line in sys.stdin:
    if "Ineligible destinations" in line:
        break
    fields = dict(re.findall(r"(\w+):\s*([^,}]+)", line))
    if fields.get("platform", "").strip() != "iOS Simulator" or "error" in fields:
        continue
    name = fields.get("name", "").strip()
    udid = fields.get("id", "").strip()
    runtime = tuple(map(int, re.findall(r"\d+", fields.get("OS", ""))))
    if requested and requested.upper() != udid.upper():
        continue
    if udid.upper() in available and runtime >= (17,):
        choices.append((runtime, name, udid))
if not choices:
    sys.exit(f"No eligible {family} simulator matches {requested or family} for the Pokelytics scheme.")
runtime, name, device_id = max(choices)
print(f"Testing on {name}, iOS " + ".".join(map(str, runtime)), file=sys.stderr)
print(device_id)
' "$family" "${POKELYTICS_SIMULATOR_ID:-}")
exec Tools/run-journeys.sh "$family" "${2:-full}" "platform=iOS Simulator,id=$device"
