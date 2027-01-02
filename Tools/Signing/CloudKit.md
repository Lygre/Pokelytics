# Check private iCloud sync on Mac, iPhone and iPad

A clean checkout builds offline. Both apps save locally in SwiftData and rely on the same optional CloudKit transport. The apps exchange saved versions, deletions and unfinished teams in the private `TeamLibraryV2` zone. The Mac has its own local library. Enabling sync on one device leaves the other devices’ choices unchanged. Private Cloud Compute (PCC) stays off.

## Deploy the matchup test schema

Update each device before enabling sync for a library with matchup tests. Existing teams without tests keep schema 1. Saved versions and drafts with tests use schema 2 so older clients can reject unfamiliar data safely. A saved test includes its opponent, conditions and optional loss note.

Create a reusable suite in Development and check that the private zone receives a `MatchupSuiteVersionV1` record with `schema` (Int64), `payload` (Bytes), `suiteID` (String), `parentIDs` (List of String), `date` (Date/Time) and `deleted` (Int64). Deploy the new record type and fields to Production before distribution.

On a second device, copy the suite to a team, edit the original suite offline on both devices, reconnect and resolve the two heads. Check that the team's copy stays unchanged through resolution and library deletion. Verify a saved team and unfinished draft retain their tests after a round trip.

## Development setup

Use [Apple’s CloudKit setup guide](https://developer.apple.com/documentation/cloudkit/enabling-cloudkit-in-your-app) to check the Apple Developer team and the explicit App ID `app.pokelytics.rebuild`. The team must authorize CloudKit and Push Notifications for both platforms and associate the same container, `iCloud.app.pokelytics.rebuild`. Install an Apple Development certificate with its private key and current development provisioning profiles covering the test Mac and physical iPhone or iPad. Each device needs an iCloud account for live sync.

To opt in for local Xcode runs, copy [LocalCloud.example.xcconfig](../../Config/LocalCloud.example.xcconfig) to `Config/LocalCloud.xcconfig` and replace `YOUR_TEAM_ID`. Both schemes read this ignored file. Keep certificates, private keys and provisioning profiles outside the checkout.

For a command-line build, run the following from the repository root. Replace the team ID. The script supplies the overrides itself, so the local file is optional.

```sh
DEVELOPMENT_TEAM=YOUR_TEAM_ID Tools/Signing/build-development.sh both
```

Use `macos` or `ios` in place of `both` to check one platform. The script builds Debug and Release, then verifies each local product. It uses installed signing assets without requesting portal changes, installing the app or accessing iCloud. Products are under `$TMPDIR/PokelyticsCloud-<checkout checksum>/{macos,ios}/Build/Products`.

For individual `xcodebuild` commands, use the **PokelyticsMac** or **Pokelytics** scheme and pass these overrides for both configurations.

```sh
DEVELOPMENT_TEAM="$DEVELOPMENT_TEAM" CODE_SIGN_STYLE=Automatic \
    'CODE_SIGN_IDENTITY=Apple Development' POKELYTICS_PCC=NO \
    POKELYTICS_CLOUDKIT=YES POKELYTICS_CONTAINER=iCloud.app.pokelytics.rebuild \
    POKELYTICS_CLOUD_ENVIRONMENT=Development
```

The signed entitlement determines the CloudKit database. `POKELYTICS_CLOUD_ENVIRONMENT` records the expected environment so the app keeps development and production checkpoints separate. A development-signed Release product still needs `Development`. Remove the local override before creating a distribution archive. Reserve development signing for isolated testing.

## Verify the product

The verifier accepts an ordinary built `.app`. To recheck existing products, use the appropriate command with the paths and expected development team.

```sh
python3 Tools/Signing/verify.py offline-mac "$OFFLINE_APP"
python3 Tools/Signing/verify.py cloud "$MAC_APP" --platform macos --team "$DEVELOPMENT_TEAM"
python3 Tools/Signing/verify.py cloud "$IOS_APP" --platform ios --team "$DEVELOPMENT_TEAM"
python3 -m unittest discover -s Tools/Signing
```

The offline Mac check requires sandboxing and user-selected read/write access, with no iCloud, push or PCC claims. The development checks compare the signed app, identifier, team and unexpired profile. They require the expected container, CloudKit service, development push environment and no signed PCC entitlement. A different provisioned container requires a matching `--container` argument. See [Apple’s provisioning profile guide](https://developer.apple.com/documentation/technotes/tn3125-inside-code-signing-provisioning-profiles) and [macOS push entitlement](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.developer.aps-environment).

| Platform | Embedded profile | Signed App ID key | Push key |
|---|---|---|---|
| Native Mac | `Contents/embedded.provisionprofile` | `com.apple.application-identifier` | `com.apple.developer.aps-environment` |
| iPhone and iPad | `embedded.mobileprovision` | `application-identifier` | `aps-environment` |

Only the iOS Info.plist needs the `remote-notification` background mode. An unsigned CI build can compile against `iCloud.offline.fixture`. Live sync stays disabled on simulators and in unsigned development builds. A passing compile or signature check alone cannot establish a successful exchange.

## Check internal TestFlight exports

Before the first distribution, confirm both App IDs and profiles authorize the same container and push notifications. Review the production schema in CloudKit Console. These scripts do not deploy a schema or enable sync for a tester.

The tagged archive hook creates an ignored `Config/LocalCloud.xcconfig` including [TestFlight.xcconfig](../../Config/TestFlight.xcconfig) and supplying the team ID. Both device and native Mac Release archives compile the transport for `iCloud.app.pokelytics.rebuild` with `Production` checkpoints and PCC disabled. Xcode can sign the archive again on export, so the build phase checks configuration without requiring a distribution profile. The distribution signature must select production [push](https://developer.apple.com/documentation/bundleresources/entitlements/aps-environment) and [CloudKit](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.developer.icloud-container-environment) environments.

Use [TestFlight (Internal Testing Only)](https://developer.apple.com/documentation/xcode/configuring-your-xcode-cloud-workflow-s-actions) for both archive actions. Check the signed exports using the final build numbers. These can differ from the project build number.

```sh
python3 -I Tools/Signing/verify.py testflight "$IOS_EXPORT" --platform ios \
    --team "$DEVELOPMENT_TEAM" --version "$VERSION" --build "$IOS_BUILD"
python3 -I Tools/Signing/verify.py testflight "$MAC_EXPORT" --platform macos \
    --team "$DEVELOPMENT_TEAM" --version "$VERSION" --build "$MAC_BUILD"
```

Pass the exported `.ipa`, `.pkg`, signed `.app` or a directory containing exactly one such export. The command extracts packages without installation and checks the app signature, team, embedded distribution profile, platform entitlements, container and absence of PCC. It rejects development builds and debug access. Use the signed artifact before Apple re-signs the app. The [Xcode Cloud archive path](https://developer.apple.com/documentation/xcode/environment-variable-reference) alone cannot establish which entitlements the exported app carries. Keep the result pending if a signed export is unavailable.

Confirm both builds reach the intended internal group. For live checks, use dedicated tester accounts and synthetic teams. Verify sync starts disabled, then enable it separately on each device and repeat the exchange checks below with **Production** selected. Keep production data separate from development fixtures.

## Verify a development exchange

Use dedicated test libraries with synthetic teams. Enabling sync can upload the entire local saved history, including deleted versions, along with unfinished teams.

1. Run the verified Mac and physical iOS products under the same test iCloud account. Check that both start locally. Create a saved version and a draft on each device before enabling sync.
2. Open **iCloud sync**, confirm **Development** on both, then enable separately. Choose **Sync now** on each. Confirm saved versions and both devices’ drafts appear without replacing the active team. Check pending counts, last completed exchange and the Mac device label.
3. Edit the same saved team independently while offline. Reconnect and sync. Confirm that both versions can be compared. Retire a draft on its source device and check that an older queued update cannot revive it. Relaunch to check recovery and verify that selection, undo, targets and preferences stay local.
4. Pause sync and verify local edits and export still work. A changed account must wait for an explicit decision. Keep unfamiliar records for recovery and leave the remote zone intact. To return to local-only builds, remove the ignored override or pass `POKELYTICS_CLOUDKIT=NO` and rebuild.
