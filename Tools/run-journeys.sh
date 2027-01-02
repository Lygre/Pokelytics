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
case "$suite" in
  smoke) options+=("${smoke[@]}") ;;
  focused-cores)
    options+=("-only-testing:$target/testFocusedCoreJourney")
    validation=(--focused-core)
    ;;
  cores)
    options+=(POKELYTICS_CORE_FLAGS=POKELYTICS_ALL_CORES)
    if [[ -n "${POKELYTICS_CORE_IDS:-}" ]]; then
      read -r -a ids <<< "$POKELYTICS_CORE_IDS"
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
  *) echo 'Expected smoke, focused-cores, cores or full' >&2; exit 2 ;;
esac
mkdir -p .build/journeys
run=$(mktemp -d ".build/journeys/${family}-XXXXXX")
echo "Running $family $suite tests in $run"
test_status=0
xcodebuild -project Pokelytics.xcodeproj -scheme "$scheme" -configuration Debug \
  -destination "$destination" -derivedDataPath "${POKELYTICS_DERIVED_DATA:-DerivedData}" \
  -jobs 3 -parallel-testing-enabled NO -resultBundlePath "$run/Journey.xcresult" "${options[@]}" test || test_status=$?
# Keep checking completed exports even if another test failed in this bundle.
if [[ "$suite" != smoke && -d "$run/Journey.xcresult" ]]; then
  xcrun xcresulttool export attachments --path "$run/Journey.xcresult" --output-path "$run/attachments"
  node Tools/check-ui-exports.cjs "$run/attachments" .upstream/pokemon-showdown "$family" ${validation[@]+"${validation[@]}"}
fi
exit "$test_status"
