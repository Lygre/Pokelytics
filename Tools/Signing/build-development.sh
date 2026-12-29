#!/bin/bash
# Use installed Apple Development identities and profiles. Never register
# devices, change capabilities, install an app or access a user's iCloud data.
set -euo pipefail
cd "$(dirname "$0")/../.."
case "${1:-both}" in
    macos|ios) platforms=("$1") ;;
    both) platforms=(macos ios) ;;
    *) echo "Usage: $0 [macos|ios|both]" >&2; exit 2 ;;
esac
: "${DEVELOPMENT_TEAM:?Set DEVELOPMENT_TEAM to your Apple Developer team ID}"
container="${POKELYTICS_CONTAINER:-iCloud.app.pokelytics.rebuild}"

for platform in "${platforms[@]}"; do
    if [[ "$platform" == macos ]]; then
        scheme=PokelyticsMac
        destination='platform=macOS'
        suffix=''
    else
        scheme=Pokelytics
        destination='generic/platform=iOS'
        suffix='-iphoneos'
    fi
    derived="${TMPDIR%/}/PokelyticsCloud-$(pwd | cksum | cut -d' ' -f1)/$platform"
    for config in Debug Release; do
        xcodebuild -project Pokelytics.xcodeproj -scheme "$scheme" \
            -configuration "$config" -destination "$destination" -derivedDataPath "$derived" \
            DEVELOPMENT_TEAM="$DEVELOPMENT_TEAM" CODE_SIGN_STYLE=Automatic \
            'CODE_SIGN_IDENTITY=Apple Development' POKELYTICS_PCC=NO \
            POKELYTICS_CLOUDKIT=YES POKELYTICS_CONTAINER="$container" \
            POKELYTICS_CLOUD_ENVIRONMENT=Development build
        app="$derived/Build/Products/$config$suffix/$scheme.app"
        python3 Tools/Signing/verify.py cloud "$app" --platform "$platform" \
            --team "$DEVELOPMENT_TEAM" --container "$container"
    done
done
