#!/usr/bin/env bash
# Use Tools/test-simulator.sh to select the iPhone or iPad destination.
set -euo pipefail
cd "$(dirname "$0")/.."
family=$1
suite=${2:-full}
case "$family" in
  Mac)
    scheme=PokelyticsMac
    destination="platform=macOS,arch=$(uname -m)"
    options=(CODE_SIGN_IDENTITY=-)
    smoke=(-only-testing:PokelyticsMacTests -only-testing:PokelyticsMacUITests/LaunchTests)
    ;;
  iPhone|iPad)
    scheme=Pokelytics
    destination=$3
    options=(CODE_SIGNING_ALLOWED=NO)
    smoke=(-only-testing:PokelyticsTests
           -only-testing:PokelyticsUITests/JourneyTests/testProgressiveMoveInSameEditor
           -only-testing:PokelyticsUITests/JourneyTests/testCompleteStarterFromLibrary
           -only-testing:PokelyticsUITests/JourneyTests/testMalformedImportMustBePreviewedAgainAfterCorrection)
    ;;
  *) echo 'Expected Mac, iPhone or iPad' >&2; exit 2 ;;
esac
validation=()
target="${scheme}UITests/SmogonCoreJourneyTests"
round=${POKELYTICS_CORE_ROUND:-off}
selection=${POKELYTICS_CORE_IDS:-}
if [[ "$suite" == extended-cores ]]; then
  if [[ -n "$selection" ]]; then
    echo 'Choose an extended round or explicit core IDs, not both.' >&2
    exit 2
  fi
  selection=$(node Tools/extended-cores.cjs "$family" "$round")
  [[ -n "$selection" ]] || exit 2
  echo "Extended round $round on $family: $selection"
elif [[ "$round" != off ]]; then
  echo 'An extended round requires extended-cores and cannot be combined with all_smogon_cores.' >&2
  exit 2
fi
case "$suite" in
  smoke) options+=("${smoke[@]}") ;;
  focused-cores)
    options+=("-only-testing:$target/testFocusedCoreJourney")
    validation=(--focused-core)
    ;;
  cores|extended-cores)
    options+=(POKELYTICS_CORE_FLAGS=POKELYTICS_ALL_CORES)
    if [[ -n "$selection" ]]; then
      read -r -a ids <<< "$selection"
      validation=(--only "${ids[@]}")
      for id in "${ids[@]}"; do
        method=$(node -e '
          const id = process.argv[1];
          if (!require("./Fixtures/SmogonCores/index.json").some(row => row.id === id)) throw Error("Unknown core " + id);
          console.log("test_" + id.replaceAll("-", "_"));
        ' "$id")
        options+=("-only-testing:$target/$method")
      done
    else
      options+=("-only-testing:$target")
      validation=(--cores)
    fi ;;
  full) ;;
  *) echo 'Expected smoke, focused-cores, extended-cores, cores or full' >&2; exit 2 ;;
esac
mkdir -p .build/journeys
run=$(mktemp -d ".build/journeys/${family}-XXXXXX")
echo "Running $family $suite tests in $run"
test_status=0
if [[ -n "${POKELYTICS_SETUP_START:-}" ]]; then
  export POKELYTICS_SETUP_SECONDS=$(( $(date +%s) - POKELYTICS_SETUP_START ))
fi
started=$SECONDS
xcodebuild -project Pokelytics.xcodeproj -scheme "$scheme" -configuration Debug \
  -destination "$destination" -derivedDataPath "${POKELYTICS_DERIVED_DATA:-DerivedData}" \
  -jobs 3 -parallel-testing-enabled NO -resultBundlePath "$run/Journey.xcresult" "${options[@]}" test || test_status=$?
elapsed=$((SECONDS - started))
# Keep checking completed exports even if another test failed in this bundle.
if [[ "$suite" != smoke ]]; then
  if [[ ! -d "$run/Journey.xcresult" ]]; then
    echo "Missing XCTest result for $family $suite" >&2
    exit 1
  fi
  xcrun xcresulttool export attachments --path "$run/Journey.xcresult" --output-path "$run/attachments"
  validation_status=0
  node Tools/check-ui-exports.cjs "$run/attachments" .upstream/pokemon-showdown "$family" ${validation[@]+"${validation[@]}"} || validation_status=$?
  if [[ "$suite" == extended-cores ]]; then
    xcrun xcresulttool get test-results tests --path "$run/Journey.xcresult" > "$run/tests.json"
    node Tools/report-extended-cores.cjs "$run" "$family" "$round" "$elapsed" \
      "$test_status" "$validation_status" "${ids[@]}"
  fi
  if (( validation_status != 0 )); then exit "$validation_status"; fi
fi
exit "$test_status"
