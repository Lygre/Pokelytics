#!/bin/bash
# Inputs are verified replay directories, never the results of an unverified search.
set -euo pipefail
cd "$(dirname "$0")/../../.."
export PYTHONDONTWRITEBYTECODE=1
H=Tools/BenchmarkDiscovery
D="$H/Report"
K="${POKELYTICS_KIT:-../Pokelytics_Reference_Kit}"
if [[ $# -lt 4 || $# -gt 5 ]]; then
    echo 'Usage: assemble.sh TWICE_DIR DISCOVERY_DIR/a TIMING_DIR/a NEW_DIRECTORY [TRACE_NDJSON]' >&2
    exit 64
fi
run=$1
out=$4
test ! -e "$out"
python3 "$H/audit.py" "$run/inputs.json"
python3 "$H/equality.py" "$run/a" "$run/b"
python3 "$D/build.py" "$run" "$out" "$2" "$3"
if [[ $# -eq 5 ]]; then
    python3 "$D/trace.py" analyze "$5" "$run/a" "$out/beam-paths.json"
else
    "$D/trace.sh" "$run/a" "$out/beam-paths.json"
fi
"$D/fixture.sh" "$out/fixture-paths.json"
node "$D/fixture.cjs" "$out" "$K"
node "$D/extended.cjs" "$run/a" "$out/extended-validation.json" "$K"
python3 "$D/diagnose.py" "$out"
python3 "$D/view.py" "$out"
python3 "$D/check.py" "$out"
python3 "$H/audit.py" "$run/inputs.json"
echo "Verified local report in $out"
