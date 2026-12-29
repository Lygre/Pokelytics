# Qualifying a Strategy Review build

For native macOS or iOS development builds with optional library sync, follow [the CloudKit setup and product checks](CloudKit.md). Use [the TestFlight export checks](CloudKit.md#check-internal-testflight-exports) for internal testing. Both keep Private Cloud Compute disabled. The `distribution` command below is specific to the separately provisioned PCC path.

Keep `POKELYTICS_PCC=NO` until eligibility, signing and the review quality checks pass. The app supports iOS and iPadOS 17. The cloud adapter requires the iOS 27 SDK, Swift 6.4 or newer, Foundation Models, a signed device build and a runtime of at least 27. Ordinary Ask stays local.

## Signing variants

[AppCapabilities.xcconfig](../../Config/AppCapabilities.xcconfig) configures both Debug and Release. Use the shared **Pokelytics** scheme, including its **VerifySignature** target. Building the app target alone omits the check that runs after signing.

| CloudKit | PCC | Requested entitlements | Background notifications |
|---|---|---|---|
| NO | NO | None | Off |
| YES | NO | App/Pokelytics.entitlements | On |
| NO | YES | Config/PCC.entitlements | Off |
| YES | YES | Config/CloudKitPCC.entitlements | On |

For either sync configuration set `POKELYTICS_CLOUDKIT=YES` and `POKELYTICS_CONTAINER` to the provisioned private container. Enabling PCC alone leaves sync off.

## Local checks

From the root of the checkout, run the synthetic signing tests and inspect resolved settings. These commands do not send prompts or require PCC provisioning.

```sh
python3 -m unittest discover -s Tools/Signing
for sync in NO YES; do
  for pcc in NO YES; do
    xcodebuild -scheme Pokelytics -project Pokelytics.xcodeproj \
      -destination 'generic/platform=iOS' -showBuildSettings \
      POKELYTICS_CLOUDKIT="$sync" POKELYTICS_PCC="$pcc" \
      POKELYTICS_CONTAINER=iCloud.offline.fixture |
      grep -E 'Build settings for action| (CODE_SIGN_ENTITLEMENTS|SWIFT_ACTIVE_COMPILATION_CONDITIONS|INFOPLIST_FILE) = '
  done
done
xcodebuild -scheme Pokelytics -project Pokelytics.xcodeproj \
  -configuration Debug -destination 'generic/platform=iOS Simulator' \
  CODE_SIGNING_ALLOWED=NO POKELYTICS_PCC=NO \
  SWIFT_ACTIVE_COMPILATION_CONDITIONS='DEBUG POKELYTICS_NO_FOUNDATION_MODELS' build
```

With a current SDK the standard build includes the on-device adapter. The launch argument `-offlineCopilot` disables model access for review in addition to Debug Copilot's manual path. Xcode 16.4 builds should use the default flags. An explicit PCC request on an old SDK, simulator, unsigned target or forced-offline build fails the build check. Never exercise those cases by sending a prompt.

## Before enabling PCC

1. Verify [Apple's eligibility requirements](https://developer.apple.com/private-cloud-compute/) against current account records. Confirm Small Business Program enrollment, fewer than two million first-time App Store downloads per app, and assignment of the managed capability. Verify the exact App ID `app.pokelytics.rebuild` in Certificates, Identifiers & Profiles and obtain new profiles for each intended signing method. Confirm the [PCC entitlement](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.developer.private-cloud-compute) has Boolean value true. An existing profile without this key cannot authorize cloud review.
2. Select the authorized development team and matching provisioning profile. Use a supported physical iPhone or iPad with Apple Intelligence available. Set `POKELYTICS_PCC=YES` for the qualifying build only. Inspect the build log for **Check capability settings**, **CodeSign**, then **Verify signed product**. Only run after all three succeed. Apple warns that [model availability can be true without authorization](https://developer.apple.com/documentation/foundationmodels/detecting-available-apple-foundation-models) and sending the first prompt can terminate the app. The check runs on the Mac because [iOS has no supported SecTask self-check](https://developer.apple.com/forums/thread/776618).
3. Inspect the archive, then export locally and inspect the actual signed payload before distribution. Export can replace both the profile and signature. Unpack the IPA to a temporary directory using Archive Utility or `ditto -x -k`. Pass the expected team ID and add `--container "$POKELYTICS_CONTAINER"` only for sync builds. Do not upload directly from the archive without verifying the exported product.

```sh
python3 Tools/Signing/verify.py distribution \
  "$ARCHIVE/Products/Applications/Pokelytics.app" --team "$DEVELOPMENT_TEAM"
python3 Tools/Signing/verify.py distribution \
  "$UNPACKED/Payload/Pokelytics.app" --team "$DEVELOPMENT_TEAM"
```

These checks use macOS codesign and security tools to validate the signature and compare the claimed entitlements to the exact profile, signed App ID, bundle, team, expiry and cloud settings. A profile is an allowlist. The signed app must actually claim the capability. This check targets local builds and exports before submission. [Store-delivered apps can omit the embedded profile](https://developer.apple.com/documentation/technotes/tn3125-inside-code-signing-provisioning-profiles).

## Device qualification and rollback

Use synthetic questions only. Verify a local comparison opens without a readiness check. Confirm **Send** starts preflight and only an authorized, current turn sends the preview. In Xcode's Run options simulate approaching and exhausted [PCC quota](https://developer.apple.com/documentation/foundationmodels/adding-server-side-intelligence-with-private-cloud-compute). Confirm the inline warning waits for **Continue once**, exhaustion disables sending, unknown reset dates stay unspecified and only a tap presents a supplied limit suggestion. Test loss of connectivity, dismissal and cancellation without retries. Repeat with the other device family. Keep live generation out of ordinary CI.

If eligibility ends, disable PCC in the next build and complete the transition within Apple's six-month notice period. Rebuild with `POKELYTICS_PCC=NO`, keep the existing CloudKit settings and check the final signature has no PCC key. Reviews are session-only and need no migration.
