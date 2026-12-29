# Internal releases

Open feature and bug-fix PRs against `development`. Squash one PR at a time after its reviews and checks pass. When a PR depends on a parent PR, record its original base and head SHAs. After the parent lands, replay only the child's work with `git rebase --no-update-refs -S --onto origin/development <original-parent-sha> <feature-branch>`. Compare the new diff with the original, update that feature branch with an exact lease, retarget the child to `development` and wait for fresh checks. Never force-push the three shared branches.

## Configure once

1. In GitHub, target the main ruleset at `main` explicitly before making `development` the default. Protect all three branches against deletion, force pushes and unsigned commits. Keep squash-only PRs and resolved reviews on `development`. Require `package`, `simulator (iPhone)`, `simulator (iPad)` and, once the Mac job lands, `macos`. On `main`, require a merge commit via PR, resolved conversations, one fresh approval and the GitHub Actions check `Release integrity`. Leave the up-to-date requirement off. This check compares the proposed merge tree with the tested tree, including after previous release merges.
2. Limit updates of `testflight` and creation of `tf-*` tags to the release maintainer. Separately prevent tag updates and deletions with no bypass. Reject additional upload workflows and disable distribution from ordinary branch builds.
3. In App Store Connect, verify that iOS and native macOS belong to the same app record for `app.pokelytics.rebuild`. Confirm the signing team, [production CloudKit configuration](../Tools/Signing/CloudKit.md), export compliance and internal tester group. Set the next Xcode Cloud build number above every used build number on both platforms.
4. Create a clean [Xcode Cloud workflow](https://developer.apple.com/documentation/xcode/creating-a-workflow-that-builds-your-app-for-distribution) named **TestFlight Release**. Restrict editing. Use only Tag Changes beginning with `tf-`. Set `CLOUDFLIGHT_RELEASE=1`. Add separate Release archives for `Pokelytics` (iOS, including iPad) and `PokelyticsMac` (macOS), both set to **TestFlight (Internal Testing Only)**. Select only the intended internal group in the TestFlight Internal Testing post-action. Require both actions to succeed. Confirm no external or App Store submission action is selected.
5. Rehearse compilation and signing with distribution disabled. Run `python3 -m unittest discover -s ci_scripts` and `python3 -m unittest discover -s Tools/Signing`. The archive hooks reject branches, manual rebuilds, incorrect schemes, failed development verification, stale tags and mismatched versions. Guard files in Git alone cannot configure the Apple workflow. Keep creation of release tags restricted even if the hooks are installed.

## Qualify a candidate

Use only synthetic libraries on dedicated test accounts. Validate the schema in Development first. Review the exact additive changes in CloudKit Console before deploying to Production. Production record types and fields cannot be removed.

- **Benchmark and Mac milestone** — Verify `TeamVersionV1` and `DraftV1` in the shared private container `iCloud.app.pokelytics.rebuild`, zone `TeamLibraryV2`. Check Quick and Deep correctness, byte-identical replay, import/export, signed Mac launch, and [pinning Corviknight](https://github.com/Lygre/Pokelytics/issues/17).
- **Matchup milestone** — After the first release reaches main, verify and deploy `MatchupSuiteVersionV1` before distribution. Refresh the [tester notes](WhatToTest.en-US.txt) through development. Pause sync on all devices before upgrading. Update every device before syncing schema 2 records. Test legacy decoding, reusable suite copies, history, conflicting edits, deletion and recovery. Check that older readers preserve unknown records and recover after upgrade. After writing schema 2, ship a compatible fix forward. Never downgrade a library or reset the cloud zone.

For each milestone, complete the platform checks and update tester notes on `development`. Do not move `testflight` while a previous release is awaiting approval unless it is being superseded by a fix. Keep the exact approved SHA for the candidate. The promotion command only advances the branch if rebasing would preserve that SHA.

```sh
git fetch origin --tags
candidate=$(git rev-parse origin/development)
python3 ci_scripts/release.py promote "$candidate"
```

Review the candidate and its successful GitHub Actions push run. The following command updates the remote branch without creating a tag.

```sh
python3 ci_scripts/release.py promote "$candidate" --publish
```

Wait for verification on `testflight`. Confirm the production schema, app record and tester group are ready. Create a new signed tag matching the marketing version, for example `tf-1.3-beta.1`. **Pushing the tag starts internal distribution.** Never reuse a number or move a tag. The beta sequence and Xcode Cloud build numbers are independent.

```sh
tag=tf-1.3-beta.1
git tag -s "$tag" "$candidate" -m "Pokélytics internal $tag"
git push origin "refs/tags/$tag"
```

## Approve the release

Confirm both exports have the correct [signatures and production entitlements](../Tools/Signing/CloudKit.md#check-internal-testflight-exports) and are available to the internal group. On physical iPhone, iPad and Mac, confirm local-only operation before consent, then opt in separately. Check draft exchange, concurrent offline edits, relaunch, deletion, pause, account changes and recovery. Record [older-device performance](https://github.com/Lygre/Pokelytics/issues/18) and any missed targets. Keep Private Cloud Compute disabled.

After tester approval, open a PR from `testflight` to `main` with these five plain-text lines. Substitute the actual tag, full commit SHA, final build numbers and a link to the tester's confirmation. Include a concise summary of results and known issues. Never put private library contents in a public issue or PR.

```text
Tag: <release tag>
Commit: <40-character tagged commit SHA>
iOS build: <number>
macOS build: <number>
Tester sign-off: <link to this repository's issue, PR or comment>
```

The integrity check validates the evidence format, source, live tag, merge parents and tree. The approving reviewer must read the evidence and verify the tested builds. Merge using a signed merge commit. Confirm the tag is an ancestor of main and its tree equals the resulting main tree. A main merge does not submit an App Store release.

For failed testing, pause promotion. Fix the problem through development and repeat with a fresh tag. If only one platform processed, record the partial distribution and withhold approval until both have been qualified together.
