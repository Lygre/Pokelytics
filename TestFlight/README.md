# Pokélytics iOS TestFlight pilot

This installs the iOS profile from [ActionsFlight PR #1](https://github.com/Lygre/ActionsFlight/pull/1), pinned at `391666d0c973cf11fe0cd308899805311810acd6`. The existing rebuild CI stays unchanged.

1. Review and merge this PR. The GitHub manual workflow only appears once it is on the default branch. Confirm that `main` holds the intended app version before any upload; the installation does not change the Xcode marketing version.
2. Add the correct Apple development team ID as the repository secret `APPLE_TEAM_ID`. In GitHub Actions, choose **TestFlight → Run workflow → main → verify**. Verify runs tests and produces a runner-local archive without talking to App Store Connect.
3. For the first signed pilot, use an internal TestFlight group containing only your intended pilot testers, with automatic distribution off. Check other groups for automatic distribution before uploading. Verify the Apple team, app record, bundle ID `app.pokelytics.rebuild`, Xcode cloud-signing rights and existing build numbers. Build numbers are `100 + run number`; adjust the offset only if needed. Use a single uploader per app/version.
4. Protect the `testflight` environment and its release refs (`main` and `gha-tf-*`); restrict who may create those tags. Add `ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_KEY_P8_BASE64`, and `TESTFLIGHT_GROUP` as **environment** secrets using secure GitHub settings. Do not paste the key into chats or commit it. If the private plan does not support protection, keep upload disabled until secure isolation is available.
5. After Verify is green and these checks are complete, set the GitHub repository Actions variable `TESTFLIGHT_RELEASE_ENABLED` to `true`. Choose **release** manually for the first signed pilot. Confirm the exact version/build, notes, active access in the internal group and installation on device before adopting `gha-tf-<version>-beta.<n>` tags.

No public App Store action or external beta is configured. To stop new uploads, unset the release variable and cancel any in-flight release jobs before the upload stage. If Apple has already accepted an upload, inspect the build before retrying.
