# Pokélytics

An offline iPhone and iPad team builder for Pokémon Showdown Gen 9 OU singles. Import a team into Builder, inspect its equipped moves and base-type matchups, preview a specific add or swap, then apply, undo, save or export it. The app uses native SwiftUI controls, Swift Charts, Observation and a local SwiftData store. The core package reads a separate, bundled SQLite catalog.

## Run from a clean checkout

Use the `feature/pokelytics-rebuild` branch. Open `Pokelytics.xcodeproj`, select the shared **Pokelytics** scheme and an iPhone or iPad simulator, then Run. The deployment target is iOS/iPadOS 17. The project uses Xcode 16's synchronized folders and Swift 6. CI selects Xcode 16.4. The catalog ships in the repository, so normal builds and launches need no upstream checkout, signing account or network service.

```sh
python3 Tools/Catalog/check.py
swift test
xcodebuild -project Pokelytics.xcodeproj -scheme Pokelytics -configuration Release \
  -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build
```

On Linux, use Swift 6.1.2 and the SQLite development headers (`libsqlite3-dev` on Debian/Ubuntu). Only the package and preparation tools run on Linux. The UI suite needs macOS, Xcode and installed simulator devices for both families.

## Reproduce the reference and exercise the app

The only external game-data input is the official Showdown checkout at `24c80eefdadc02bbcac1d3a3e69c9f89dad244f7`. Use Git, Node 24.22.3, npm 11.19.1 and Python 3.12. The generator builds the lockfile-pinned upstream tools under ignored `.upstream/`, resolves inherited format rules, validates each candidate on a copy, and writes a manifest with deterministic logical checksums. The release build checks the catalog before packaging. [Pinned upstream](https://github.com/smogon/pokemon-showdown/tree/24c80eefdadc02bbcac1d3a3e69c9f89dad244f7)

```sh
Tools/Catalog/prepare.sh
node Tools/StatReferences.cjs
python3 Tools/Catalog/check.py
git diff --exit-code -- '*.json'
swift test
swift build -c release --product PokelyticsCodecCheck
node Tools/check-exchange.cjs .upstream/pokemon-showdown \
  .build/release/PokelyticsCodecCheck Sources/PokelyticsCore/Resources/catalog.sqlite
swift run -c release RecommendationBenchmark
# On macOS with the pinned validator prepared:
Tools/test-simulator.sh iPhone
Tools/test-simulator.sh iPad
```

The simulator script runs the SwiftData and UI tests unsigned and checks their exported teams with the local Showdown validator. It leaves the result bundle and attachments in `.build/simulator/`. For a cold offline inspection, install the simulator build, quit it, disconnect the Mac's network and launch it again from the simulator. Run the walkthrough in both appearances with enlarged text, then check VoiceOver focus, spoken cell values, hardware-keyboard navigation and iPad Split View.

## Catalog and legality

| Reference | Bundled | Eligible in isolation |
| --- | ---: | ---: |
| Species and forms | 1,419 | 842 |
| Moves | 950 | 668 |
| Abilities | 311 | 305 |
| Items | 540 | 246 |
| Natures | 25 | 25 |

The catalog also contains 2,222 aliases and 46,803 species–move pairs. The recommendation pool contains **24 original complete builds across 21 species**. Each passed the pinned validator individually. Form, move and equipment records remain browsable outside the recommendation pool. The generator applies Showdown’s starting-form rules to items, abilities and moves, and excludes custom and future records. Its learnset pairs describe individually available moves for eligible starting forms. [Coverage and generator details](Tools/Catalog/README.md) · [Manifest](Sources/PokelyticsCore/Resources/catalog-manifest.json) · [MIT attribution for Showdown](Sources/PokelyticsCore/Resources/Showdown-LICENSE.txt)

The app checks roster size, species numbers across forms, field ranges, distinct moves, eligible equipment and abilities, and known form and learnset restrictions. Combined move sources, event conditions and the full inherited validator require upstream verification of the exact roster. Saved builds can enter a scored search when they match a validated build under the same rules. Changes to the catalog flag older drafts for review. No teams leave the device. Artwork uses system symbols and an original app icon. Pokémon names and marks belong to their respective owners.

## Acceptance walkthrough

1. In Builder, open **Showdown exchange**. Paste `Fixtures/ground-trio.txt`, choose **New team**, review the three members and confirm. In **Weakness**, Ground reads **2 weak, 1 immune**.
2. Open **Insights**, choose **Swap**, and pin the Choice Band Rillaboom build and outgoing Kingambit under **Constraints and preferences**. Open the result. Ground becomes **1 weak, 1 resistant, 1 immune**. Expand the evidence to see the providers, moves and role changes. Cancel and check the original roster.
3. Reopen the result, apply, then use **Undo last edit** in Builder. Apply again, save, relaunch and export from Showdown exchange. Saved teams and the active draft have independent lifecycles.
4. Import `Fixtures/ground-six.txt`. Only swaps are available. Select Clefable in the sixth slot, change its fourth move to Protect and immediately copy the export. Save a copy, then edit it and reopen the original.
5. For the numerical regression, run `swift test --filter ScoringTests`. With double Ground weight, the six scores in descending order are +3.00, +2.50, +2.00, −0.75, −1.00 and −2.00. The tests score the separately defined partial fixture and cover all 720 roster permutations. Hard requirements filter actions. Priorities change weights. Score is the change from the original roster in integer quarter-points.

## Verification checkpoints

| Milestone | Evidence |
| --- | --- |
| 1 · Catalog and rules | SQLite integrity, manifest, fixture rejection, generated stat cases and all 324 standard type pairs |
| 2 · Exchange | Line diagnostics, transactional preview, ordered semantic round trips, pinned upstream positive and negative legality cases |
| 3 · Builder | Stable member selection, edit and undo, explicitly ordered SwiftData payloads, draft recovery, copy independence and injected storage failure tests |
| 4 · Analysis | Live defensive, offensive and role evidence. Portable beta checks passed. Apple runtime acceptance is pending. |
| 5 · Recommendations | General scorer, request cancellation, pinned and grouped alternatives, filter restoration counts, stale Apply checks, benchmark and scripted device journeys |

The Linux checks exercise the actual SQLite resources, Swift package and pinned simulator code. Simulator build, UI, persistence, accessibility and personal-device performance require an Apple runner. The CI workflow encodes the Apple checks. [CI configuration](.github/workflows/verify.yml) · [Device journeys](UITests/JourneyTests.swift)

### Clean-checkout results

On December 12, 2026, Swift 6.1.2 on Debian 13 x86_64 passed all 24 package tests. The generator reproduced both SQLite resources byte-for-byte. The release gate rejected the fixture database. The release-built codec passed both exchange directions for five fixtures, including starting forms and nicknames. The pinned validator accepted all 24 exported builds and the restored three-member roster and rejected two invalid teams. The Xcode project file passed property-list validation, and all Swift app and test sources passed syntax parsing. The Apple SDK build and simulator tests are outstanding.

One release benchmark on the shared Linux host (5 reported CPUs) measured 73.3 ms to cold-load the catalog and compile candidate features. The 24-build pool across six outgoing slots took 20.2 ms for the first search and 33.5 ms warm, with 108 eligible actions. Expanding the workload to 500 repeated builds across six slots took 534 ms, with 2,244 eligible actions. Cancellation returned in 5.1 ms. Peak process RSS was 61,468 KiB. These measurements include host scheduling and are specific to this Linux run.

To prepare a new custom build for the same eligibility policy as the bundled pool, add its complete set to `Tools/Catalog/sets.tsv`, regenerate, and inspect the manifest for quarantine reasons. The app can keep, edit and export a custom draft independently of whether the recommender has validation evidence for it.

## Later player evaluation

Hold out a mix of partial and full teams that did not inform set authoring. Record each player's desired outcome and locked members before searching. Present pairs of eligible changes in randomized order and ask which they would use and why. For each team, record how many of the top three are useful, whether the player kept their team, any overlooked last-provider or redundancy loss, and the cause of each empty result. Compare profiles on the same teams and report counts with the number of teams and reviewers. Player review remains pending.
