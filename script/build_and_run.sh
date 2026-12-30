#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mode="${1:-run}"
case "$mode" in
    run|--debug|--logs|--telemetry|--verify) ;;
    *) echo "usage: $0 [run|--debug|--logs|--telemetry|--verify]" >&2; exit 2 ;;
esac
# Keep signed artifacts outside file-provider folders such as iCloud Drive.
derived="${TMPDIR%/}/PokelyticsMac-$(pwd | cksum | cut -d' ' -f1)"
app="$derived/Build/Products/Debug/PokelyticsMac.app"
binary="$app/Contents/MacOS/PokelyticsMac"
xcodebuild -project Pokelytics.xcodeproj -scheme PokelyticsMac -configuration Debug \
    -destination "platform=macOS,arch=$(uname -m)" -derivedDataPath "$derived" build
# Only stop a copy launched from this build directory.
if [[ -x "$binary" ]]; then
    while read -r pid; do
        if [[ "$(ps -p "$pid" -o comm=)" == "$binary" ]]; then kill -TERM "$pid"; fi
    done < <(pgrep -x PokelyticsMac || true)
fi
if [[ "$mode" == --debug ]]; then exec lldb -- "$binary"; fi
open -n "$app"
case "$mode" in
    --logs) exec /usr/bin/log stream --info --style compact --predicate 'process == "PokelyticsMac"' ;;
    --telemetry) exec /usr/bin/log stream --info --style compact --predicate 'subsystem == "app.pokelytics.rebuild"' ;;
    --verify) sleep 3; pgrep -x PokelyticsMac >/dev/null ;;
esac
