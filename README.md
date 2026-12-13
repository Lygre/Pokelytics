# Pokélytics

An offline iPhone and iPad team builder for Pokémon Showdown Gen 9 OU singles. Import a team into Builder, inspect its equipped moves and base-type matchups, preview a specific add or swap, then apply, undo, save or export it. The app uses native SwiftUI controls, Swift Charts, Observation and a local SwiftData store. The core package reads a separate, bundled SQLite catalog.

## Run from a clean checkout

Use the `feature/pokelytics-rebuild` branch. Open `Pokelytics.xcodeproj`, select the shared **Pokelytics** scheme and an iPhone or iPad simulator, then Run. The deployment target is iOS/iPadOS 17. The project uses Xcode 16's synchronized folders and Swift 6. CI selects Xcode 16.4. The catalog ships in the repository, so normal builds and launches need no upstream checkout, signing account or network service.

```sh
python3 Tools/Catalog/check.py
python3 -m unittest discover -s Tools/Catalog
swift test
xcodebuild -project Pokelytics.xcodeproj -scheme Pokelytics -configuration Release \
  -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build
```

On Linux, use Swift 6.1.2 and the SQLite development headers (`libsqlite3-dev` on Debian/Ubuntu). Only the package and preparation tools run on Linux. The UI suite needs macOS, Xcode and installed simulator devices for both families.

## Reproduce the reference and exercise the app

The only external game-data input is the official Showdown checkout at `24c80eefdadc02bbcac1d3a3e69c9f89dad244f7`. Use Git, Node 24.22.3, npm 11.19.1 and Python 3.12. The generator builds the lockfile-pinned upstream tools under ignored `.upstream/`, resolves inherited format rules, validates each candidate on a copy, and writes a manifest with deterministic logical checksums. The generator checks the bundled license and stages SQLite files outside SwiftPM resources. The release build checks provenance, eligibility counts, inherited rules and catalog integrity before packaging. [Pinned upstream](https://github.com/smogon/pokemon-showdown/tree/24c80eefdadc02bbcac1d3a3e69c9f89dad244f7)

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

### When no change qualifies

From the original trio, lock Kingambit and pin Choice Band Rillaboom in Swap mode. Require fewer Ground weaknesses and hazard removal. Replacing Iron Treads would remove Rapid Spin. Replacing Dragonite would leave two Ground weaknesses. **Change one filter** shows how many choices each adjustment restores. Tap one to rerun the search. Locks, format checks and scoring preferences stay in effect. Releasing the incoming pin lets other builds compete. A priority changes the score only.

## Verification checkpoints

| Milestone | Evidence |
| --- | --- |
| 1 · Catalog and rules | SQLite integrity, manifest, fixture rejection, generated stat cases and all 324 standard type pairs |
| 2 · Exchange | Line diagnostics, transactional preview, ordered semantic round trips, pinned upstream positive and negative legality cases |
| 3 · Builder | Stable member selection, edit and undo, explicitly ordered SwiftData payloads, draft recovery, copy independence and injected storage failure tests |
| 4 · Analysis | Live defensive, offensive and role evidence. The portable beta checks and large-text landscape matrix test passed. |
| 5 · Recommendations | General scorer, request cancellation, pinned and grouped alternatives, filter restoration counts, stale Apply checks, benchmark and scripted device journeys |

Linux CI exercises the SQLite resources, Swift package and pinned simulator code. The macOS jobs build the app and test each device family in a separate simulator. [CI configuration](.github/workflows/verify.yml) · [Device journeys](UITests/JourneyTests.swift)

### Clean-checkout results

On December 13, 2026, the clean checkout passed the unsigned simulator Release build, 35 Swift package tests and two Python catalog tests on Apple silicon with Xcode 27.3 and Swift 6.4.4. The generator reproduced the logical data and left the committed databases and reference JSON unchanged. The release gate rejected the test database. The release codec passed five fixtures in both directions. The pinned validator accepted all 24 exported sets and the restored swap and rejected both negative cases.

[Hosted verification at 1b4fc6f](https://github.com/Lygre/Pokelytics-Rebuild/actions/runs/49131979607) passed on Linux and both iOS 18.5 simulators. The iPhone SE (3rd generation) and iPad mini (A17 Pro) each passed five SwiftData tests and three UI journeys. Those tests also passed locally on iOS 27.3 using an iPhone 17e and iPad mini (A20 Pro). The pinned validator accepted the actual three- and six-member exports from each device with the expected fields and move order.

The matrix test checks accessibility labels through XCTest and attaches a full-screen landscape capture. Manual checks remain for spoken VoiceOver output, external keyboard focus, iPad Split View and a cold launch with the host network disconnected.

On an M1 Mac mini running macOS 27.3, the median of three Release runs measured 47.8 ms for cold catalog loading and feature compilation, 10.5 ms for the first search and 10.1 ms warm. The actual 24 builds across six outgoing slots yielded 108 actions. The repeated 500-build workload yielded 2,244 actions in 205.7 ms. Requiring Ground and Water resistance plus hazard removal yielded 315 actions in 82.9 ms. Median cancellation latency was 0.78 ms and maximum observed process RSS was 50,528 KiB. These are Mac process measurements. Check performance separately on physical iPhones and iPads.

To prepare a new custom build for the same eligibility policy as the bundled pool, add its complete set to `Tools/Catalog/sets.tsv`, regenerate, and inspect the manifest for quarantine reasons. The app can keep, edit and export a custom draft independently of whether the recommender has validation evidence for it.

## Later player evaluation

Hold out a mix of partial and full teams that did not inform set authoring. Record each player's desired outcome and locked members before searching. Present pairs of eligible changes in randomized order and ask which they would use and why. For each team, record how many of the top three are useful, whether the player kept their team, any overlooked last-provider or redundancy loss, and the cause of each empty result. Compare profiles on the same teams and report counts with the number of teams and reviewers. Player review remains pending.
