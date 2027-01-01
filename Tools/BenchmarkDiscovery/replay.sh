#!/bin/bash
# All artifacts go to a new local directory. This never updates accepted quality values.
set -euo pipefail
cd "$(dirname "$0")/../.."
D=Tools/BenchmarkDiscovery
B=.build/discovery-v1
K="${POKELYTICS_KIT:-../Pokelytics_Reference_Kit}"
mode="${1:-full}"
case "$mode" in quick|full|twice|discover|timing) ;; *) echo 'Use quick, full, twice, discover or timing' >&2; exit 64 ;; esac
export PYTHONDONTWRITEBYTECODE=1
mkdir -p "$B"
dir=$(mktemp -d "$B/replay.XXXXXXXX")
echo "Run directory $dir"
python3 "$D/audit.py" "$dir/inputs.json"
node Tools/check-smogon-cores.cjs --fixture
node --test Tools/check-smogon-cores.test.cjs
node "$K/validate.cjs" .upstream/pokemon-showdown > "$dir/kit-validation.json"
python3 - "$K/validation.json" "$dir/kit-validation.json" <<'PY'
import json,sys
a,b = [json.load(open(p)) for p in sys.argv[1:]]
for x in (a,b): x.pop("node",None)
if a != b: raise SystemExit("pinned validator disagrees with supplied data")
PY
"$D/compile.sh"
# The storage check is compiled separately to exercise the unmodified SwiftData model.
execute_pilot() {
  local out="$1" phase=full
  mkdir -p "$out"
  python3 "$D/generate.py" "$out"
  if [ "$mode" = quick ]; then
    phase=quick
    local core=(core-core-utility-b core-standard-sun-a core-hazard-stack-b core-webs-ho-b core-trick-room-a)
    "$B/pilot" "$K" "$out" controls "${core[@]}"
    "$B/pilot" "$K" "$out" production "${core[@]}"
    "$B/pilot" "$K" "$out" adversarial adv-screens-ho-01 adv-darkrai-offense-02 adv-zama-screens-05 \
      adv-hydrapple-fwg-06 adv-core-utility-10 adv-voltturn-07 adv-grassy-terrain-bo-08 adv-hazard-stack-09
    "$B/pilot" "$K" "$out" holdout hold-electric-02 hold-wish-03
  else
    "$B/pilot" "$K" "$out" controls
    "$B/pilot" "$K" "$out" production
    "$B/pilot" "$K" "$out" probes
    "$B/pilot" "$K" "$out" adversarial
    python3 "$D/verify.py" "$out" known
    "$B/pilot" "$K" "$out" holdout
  fi
  "$B/pilot" "$K" "$out" reduced
  if [ "$mode" = discover ]; then "$B/pilot" "$K" "$out" shrink; fi
  if [ "$mode" = timing ]; then "$B/pilot" "$K" "$out" timing; fi
  if [ "$out" = "$dir/a" ]; then
    "$D/storage.sh" "$K" "$out"
  else
    "$B/reopen" "$K" "$out" save
    "$B/reopen" "$K" "$out" reopen
  fi
  node "$D/validate.cjs" "$out" "$K"
  python3 "$D/verify.py" "$out" "$phase"
  python3 "$D/audit.py" "$dir/inputs.json"
  python3 "$D/equality.py" "$out"
}
execute_pilot "$dir/a"
if [ "$mode" = twice ]; then
  execute_pilot "$dir/b"
  python3 "$D/equality.py" "$dir/a" "$dir/b"
fi
echo "Verified $mode in $dir"
