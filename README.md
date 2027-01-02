# Pokélytics

**Version 1.3 (7)** is a Gen 9 OU singles team builder for Mac, iPhone and iPad. Import a Showdown team, identify a lost role or uncovered opponent, and preview a change to one or more teammates. Save versions for comparison, restore earlier work, or resume a draft as an independent copy. Editing, analysis, search, history and export all work locally. Private iCloud transfer requires a provisioned build and explicit consent on each device.

## Permanent matchup tests

Open **Builder → Matchup tests** or **Coverage → Matchup tests**. Save a test from Speed, Threats or Dependencies, or choose **Add matchup test** and enter the conditions yourself. Give it a name and an optional note about the loss. The preview explains the result even when the current team fails. Saving a known opponent freezes its set, so unpinning the threat or changing a preview leaves the test intact.

| Test | What counts as passing |
|---|---|
| Speed | The selected form acts strictly earlier at equal priority than a number or a known set. A tie fails. Set stages, weather, terrain, status, Tailwind and Trick Room as needed. |
| Role resilience | At least two teammates supply the role, so one provider remains after any single loss. |
| Independent answers | The requested number of distinct teammates each have super-effective coverage, move first and guarantee a KO, or survive the selected attack and guarantee a KO in reply. Select one standard per test. |
| Damage survival | The highest noncritical roll of the selected attack leaves at least 1 HP. Blank starting HP tracks the current maximum. |
| No-Tera endgame | One closer has the required moves and team support, moves first and guarantees the KO in every listed position without using its own Tera. Set boosts already earned for each position. Each position starts independently. |

For example, import [Fault Line](Fixtures/ground-six.txt), save a two-attacker coverage test against Corviknight and add Fire Punch to Dragonite. Check the result in Builder, then undo. The test stays on the team and returns to its previous result. **Changes since save** highlights regressions against the saved version. Normal edits and saves remain available. In a planner, open **Require matchup tests** to restrict that search to passing results. The planner checks the final team, including both members of a pair. Applying only pick five retains the requirement for pick six. A failed or unresolved test cannot qualify.

**Suite library** lets you save a named group, then copy it onto a team. For a missing teammate, reassign the test, skip it, or keep the missing form for later. Team copies evolve independently. Saved versions and drafts retain their own rules. Restoring a version with different rules offers a choice, and restoring as a copy uses the snapshot. Showdown text excludes tests and notes.

Damage checks run offline and assume successful noncritical hits. Survival must hold at the highest roll. A guaranteed knockout must hold at the lowest roll. For **Survive and KO in reply**, the selected opposing attack goes first. The same reply must finish the opponent across the supported outcomes, including changes to HP, held items, stat stages, typing and terrain. For example, a Sitrus Berry can take the responder out of Torrent range. Covert Cloak can prevent a flinch from Fake Out. A stronger incoming hit can sometimes make a reply stronger too.

When a Pokémon holds a matching terrain seed, enter its stat stages **before the seed activates**. For example, give Hawlucha the ability Unburden and a Grassy Seed, then select Grassy Terrain. Leave Defense at zero if it has no other boosts. The test consumes the seed, raises Defense, activates Unburden and gives Acrobatics its full power. If Ice Spinner clears the terrain, the Defense boost stays. Clear Smog removes the boost, and the spent seed cannot activate again.

Choose a hit count for variable multi-hit moves. Loaded Dice allows four or five hits for Scale Shot and four through ten for Population Bomb. Skill Link and fixed-count moves use their own counts. Contact damage can end a sequence early.

**Needs review** means the test cannot establish a result from the saved position. Examples include a missing hit count, the remaining Slow Start turns in a Speed race, and a possible forced switch before a knockout reply. The checks cover individual positions and omit accuracy, random secondary effects, reaching the setup and continuous sweeps. Super-effective coverage uses the starting matchup and is separate from damage checks.

### Verify the matchup engine

Run `swift test --filter Matchup`. The app uses JavaScriptCore to run the bundled [@smogon/calc 0.12.0](https://registry.npmjs.org/@smogon/calc/-/calc-0.12.0.tgz) data and engine. The package files `dist/data/production.min.js` and `dist/production.min.js` are stored as `SmogonData.js` and `SmogonCalc.js` in [Resources](Sources/PokelyticsCore/Resources), alongside the [MIT license](Sources/PokelyticsCore/Resources/SmogonCalc-LICENSE.txt) and the local bridge. With the pinned Showdown checkout built, run `node Tools/check-matchup-damage.cjs` to compare noncritical rolls and seeded turns. The script reports the current range and roll counts and checks priority, item activation, hit counts and changes before the reply.

In Xcode run `MatchupJourneyTests` on Mac. On iPhone and iPad run `JourneyTests/testMatchupSurvivesUnpinPairedEditUndoAndRelaunch` and `JourneyTests/testSpeedConditionsIncludeOtherStagesAndQuickFeetStatus`. The tests use isolated local libraries. See [CloudKit setup](Tools/Signing/CloudKit.md) for schema deployment and a two-device check.

## Adaptive Team Builder

Start in **Builder** or **Insights**. With one to three members, choose **Next teammate** for a single addition or **Plan the remaining slots** for a complete proposal. The latter retains up to 12 four-member cores by default, considers every legal finish for each retained core and reports the skipped branches. **Search wider** increases the budget. A wider search can find other plans. With four or five members, **Finish the Six → Explore finishes** checks every legal completion. At six, **Compare swaps** includes keeping the current team when it qualifies. **Keep My Six** opens the existing edit search with supported weakness and role goals.

**Standard** uses the existing score. **Explore** starts with the highest Standard score on the efficient frontier and picks alternatives that differ across the selected measures. **For you** ranks the same frontier using your stated preferences. On the frontier, improving one measure requires giving up ground on another. Changing **Measures** rebuilds that frontier from every eligible plan. Changing the chart axes only rearranges the view. In **All eligible**, a dominated plan points to a better option and shows where it gains.

The planner uses base typing, confirmed equipped moves, role providers and the second-fastest default Speed. You can add pinned threats when all relevant evidence is available. Incomplete drafts show only supported measures and keep their unfinished fields. These comparisons do not predict win rates, successful turns or damage rolls.

### Adaptive TestFlight walkthrough

1. Add Dragonite. Choose **Build around → Dragon Dance → Use first four**. Check that Primarina, Kingambit and Dragapult join it. Open **Finish the Six → Explore finishes**.
2. Enter “Keep these four. I need Stealth Rock and Rapid Spin on different teammates.” Or choose **Stealth Rock + Rapid Spin** and turn on **Use different teammates**. Check the protected roster and both moves before tapping **Search**. Expect **124 eligible pairs · 19 efficient pairs**.
3. With a fresh preference profile, tap **Help me choose**. Compare lead Iron Treads and Torkoal with Blissey and Tentacruel. Choose **Prefer B**. The new top pair keeps Heal Bell, restores second-fastest Speed from 328 to 342 and adds one Water weakness. Inspect support Iron Treads with Leftovers and Rapid Spin. Open **Why this moved up** and try **Undo answer**. The original four stay put.
4. Ask “Keep Blissey, but what happens if I cap Ground weaknesses at two?” Confirm the support set and refresh. Expect eight eligible pairs and five efficient pairs. All eight already met the cap. **Choose goals manually → Clear additional requirements → Done** restores the move requirements. Refresh and compare two current plans.
5. Choose **Save both as copies**, review both rosters and names, then tap **Save** once. Check that the draft stays selected. Preview and apply one pair, then use **Undo last edit** to recover the four. Reopen each independent copy in **Saved teams**.
6. On a fresh team choose **Start with a favorite** and enter “Build around pivot Rotom-Wash”. Confirm the exact set, choose **Plan the remaining slots**, review the search limits, preview all six, apply and export. Repeat the four-member journey from Insights with an imported draft.

**Privacy and control.** Only **Prefer A** or **Prefer B** teaches the local model. A round offers at most three questions. Skip, saving, applying and dismissing a question leave the ranking alone. **Learned priorities and privacy** offers pause, optional device-only storage and reset. The app asks before including earlier session answers. Each profile retains up to 64 recent answers as ordered differences between the measured features, with event and version metadata. The preference store is excluded from backup and team sync. Turning off saving stops new writes. Reset clears earlier answers. Saved team copies use normal team sync settings.

**Ask Pokélytics** uses the on-device Foundation Models adapter on eligible systems. It has read-only tools, an eight-second turn budget and short-lived references to visible plans. The app validates interpreted requests and supplies the facts. New goals require review, and a request to save or apply only opens a preview. With the model unavailable, use the supported local commands or manual controls. Ordinary Ask stays on this device. Only the separate Strategy Review flow below can send a question to Apple.

### Strategy Review

**Start locally.** Select two rows, open **Discuss this comparison → Strategy Review** and choose the reference for gains and losses. A and B keep their displayed order. Add one current alternative as C, or remove it again. This does not change the planner’s selection. During a live **Help me choose** question the comparison stays neutral. After the question closes, **For you → Strategy Review** reopens its original order with a distinct leader when appropriate. Only the two preference buttons teach the ranking.

**Try the reference comparison.** Follow steps 1–3 above through **Prefer B**. Open **Strategy Review** and tap the example about recovering the first pair’s Speed while keeping Heal Bell and at most two Ground weaknesses. Tap **Preview question and facts → Stay on device**. C matches A at 342 and retains Blissey’s Heal Bell from B. Compared with B, C gains 14 Speed and one coverage point, adds one Water weakness and raises risk from 17 to 18. Tap a result to inspect the exact providers. **Compare B and C** keeps A and B selected in the planner. Preview, save a copy or change goals separately. Search again after changing goals. Applying a finish creates one roster Undo. **Undo answer** only affects the preference model.

**Check the math.** In **Why this moved up**, C minus A has signed differences (+3, −12, +1, 0). Divide by (4, 8, 2, 80) and multiply each result by the corresponding estimated mean weight. Summing gives −0.062500 before the answer and +0.127302 after. The coverage penalty shrinks. Speed stays tied. This describes a ranking change, without assuming a motive.

**Compare searches.** From the 124-pair search with no extra requirements, choose **Choose goals manually → Set Ground cap** with a maximum of two, finish editing and tap **Refresh**. Open **What changed? Compare searches**. The cap removed 33 pairs and seven efficient pairs. Twelve stayed efficient and ten previously eligible pairs became efficient, giving 91 eligible and 22 efficient. The earlier Iron Treads lead and Torkoal beat Glimmora and offensive Great Tusk before the cap. Historical rows only supply evidence. With support Blissey already required, 8 eligible and 5 efficient remain on both sides and no model is needed. Other edits show separate reports.

**Optional models.** The default build keeps PCC disabled. Eligible on-device systems can use a fresh guided model session. A separately provisioned iOS or iPadOS 27 build can also offer **Send to Private Cloud Compute** after preview. Each send is a one-time decision. No app inference server, remote tools or cloud learning are involved. See [privacy and support](STRATEGY_REVIEW.md), [signing and rollback](Tools/Signing/README.md) and [the frozen 60-case evaluation](Tools/ReviewEvaluation/README.md). Do not enable PCC for release until both provisioning and evaluation gates pass.

## Build Around and Finish the Six

Select any eligible Pokémon in Builder and choose **Build around** beside its normal suggestion. **Keep species** lets you review a field-by-field change to the same starting form. **Keep exact set** preserves every field, including empty slots, move order and imported lines. Imported, edited and locked favorites default to exact protection. Changing the editor selection leaves the favorite in place. Use **Change favorite** or **End Build Around** to change that protection. The planner is local to this session and leaves manual locks intact.

**Use my set** shows support ideas from the same ranking as Builder. Blank favorites start with defensive typing. Equipped moves add known coverage and role evidence. A catalog set’s description is advice, separate from the matchup score. Dragonite also has three curated six-member examples. Set the launch environment variable `POKELYTICS_DRAGONITE_EXAMPLES=0` to disable only those examples. They are on by default, including in tests.

| Dragonite’s job | Other members of the first four | Proposed finish |
| --- | --- | --- |
| Dragon Dance · Clean up late | Primarina, Kingambit, Dragapult | Offensive Great Tusk, Clefable |
| Choice Band · Attack immediately | Slowking-Galar, Meowscarada, Gholdengo | Iron Treads, Rotom-Wash |
| Encore · Create a setup turn | Gholdengo, Samurott-Hisui, Iron Valiant | Heatran, offensive Great Tusk |

From **Builder** or **Insights → Add**, open **Finish the Six** with any four or five teammates. Its goals are independent of single-pick filters. You can pin either open slot, specify a resistance or role for that slot, exclude builds, and require up to two exact moves on the final six. A second member carrying either move is enough to split duties with a teammate carrying both. Only confirmed equipped moves qualify. Rapid Spin must hit to remove hazards. Defog can satisfy a removal role but cannot fulfill a Rapid Spin goal.

The solver checks every unordered pair of eligible builds and both slot assignments where applicable. It compares the completed lineup with the original draft at the same evidence level. It shows up to three distinct finishes and keeps the complete sorted list available. **Try as fifth** counts compatible sixth species and builds in this collection. Those counts never affect scores. Saved sets require matching catalog proof. Eligible aliases count once. A result is a draft or a locally checked roster until the exact export passes separate Showdown validation.

### TestFlight walkthrough for the next build

1. Add Dragonite with no moves. Confirm that the typing suggestion remains visible. Open **Build around Dragonite**, preview Choice Band, cancel, then use **Save full plan as copy** for Band and Encore. Inspect the original before opening either copy in **Saved teams**. Choose **Keep as draft** when switching and use **Unfinished teams** to resume a copy.
2. On a fresh Dragonite choose Dragon Dance, review the set differences and tap **Use first four**. Open **Finish the Six** and require Stealth Rock + Rapid Spin. Try Rotom-Wash fifth. Turning on **Use different teammates for these moves** leaves no confirmed sixth. Allowing one provider restores four species.
3. Switch the fifth between bulky and offensive Great Tusk. Choose offensive Great Tusk and pin Clefable with Stealth Rock sixth. Review both sets and the combined score, tap **Apply both**, then **Undo last edit** once. Reapply, save, relaunch and export. **Add fifth only** instead carries your goals into a new one-slot comparison.
4. Repeat with an unrelated imported four via **Insights → Add**. Check the normal single-add suggestion at five, then Swap and Keep My Six at six. Repeat in dark appearance, with larger text, VoiceOver and a hardware keyboard, and in narrow iPad Split View.

The planned study asks six players to create, explain and reopen two different Dragonite teams within five minutes. It has not been run.

### Completion reference

For the Dragon Dance four, the pinned catalog leaves 115 builds after removing the four existing species. The engine tests 6,555 pairs, of which 45 repeat a national number. The independent oracle checks pair identities as well as totals. The current catalog has no additional legality losses at this stage.

| Goals | Build pairs | Species pairs |
| --- | ---: | ---: |
| None | 6,510 | 2,415 |
| Stealth Rock + Rapid Spin | 499 | 306 |
| Different providers | 124 | 102 |

| Fifth pick | Either provider arrangement, species / builds | Different providers, species / builds |
| --- | ---: | ---: |
| Bulky Great Tusk | 69 / 113 | 18 / 19 |
| Offensive Great Tusk | 15 / 16 | 15 / 16 |
| Clefable with Stealth Rock | 7 / 8 | 7 / 8 |
| Rotom-Wash pivot | 4 / 4 | 0 / 0 |

Iron Treads, bulky Great Tusk, Torkoal and Excadrill each carry both moves and can finish the Rotom-Wash team. The reference applies to digest `10a37449d4ee78445987a9139a31455fb5e2841540e65c7b2ca639a20914d775`.

## New in 1.2

- Build 5 suggests teammates as soon as you choose your first species. You can preview and add a build while leaving your own set unfinished.
- Build 4 adds offline icons for all 540 held items. Look for the small item on a teammate’s portrait, or tap **Held item** in the editor to see the 246 eligible choices with their names and effects.
- Add and swap suggestions show signed changes for defense and coverage. Teal means defense improved and rose means it declined. Blue means coverage improved and amber means it declined. A zero stays neutral. The same colors follow each change into the preview and its supporting evidence.
- Builder, Threats and matchup searches start with Showdown’s 455 regular-tier Gen 9 OU choices, including Chansey and Porygon2. When adding or replacing a member in Builder, turn on **Show cosmetic and unevolved forms** to see 336 more Pokémon and 51 cosmetic forms. This resets when the picker closes. Turn off **Gen 9 OU eligible** to preview restricted entries. With both groups visible you can browse all 1,419 sprites. Restricted entries stay unavailable for selection.
- You can still import any supported set, paste an opponent or reuse a saved opponent even if it is hidden from searches.
- Team artwork follows the effective starting form, including form changes caused by items. Known sets use their shiny preference and separate female art where available. Check the lineup at a glance in saved teams, comparisons and version history.
- The 18 battle types and Stellar have individual vector icons. Colored badges keep type names visible, and compact move icons also announce their type to VoiceOver. The matchup grid keeps the incoming type column in view as the team scrolls.

### Try a first pick

In **Builder → Add member**, choose **Kingambit**. The editor suggests a teammate above the set fields. Tap the suggestion to inspect that exact build. **Cancel** leaves Kingambit alone. **Apply** adds the teammate and selects it. **Undo last edit** brings you back to Kingambit. At six members, the suggestion compares a swap against keeping the team. Open **Insights** to compare alternatives or set constraints.

- **Provisional · Types only** scores defensive matchups using starting forms. A suggested build shows its actual moves, but those moves do not affect its rank yet.
- **Provisional · Known moves** adds coverage and roles from equipped moves, including the proposed teammate’s moves. Try adding Iron Head to Kingambit. Clearing the team's last move returns to defensive scoring.
- **Complete sets** appears when every member passes local checks and has four moves. With one to three moves, a locally valid set still participates in scoring, planning, preference learning and saving under **Provisional · Known moves**. Showdown validation remains a separate check.

Manual selection follows Species Clause. Another form with the same Pokédex number counts as a duplicate. You can change the form of the member you are editing. An older draft containing duplicates can still be opened and repaired.

If recommendations stop, look for the named field. For example, replace an unknown move with a legal choice or remove it to keep drafting. Unlock a member to compare swaps on a locked team. If your requirements exclude every build, **Change one filter** in Insights shows which adjustments bring choices back.

## Run from a clean checkout

### Native Mac app

Open `Pokelytics.xcodeproj`, select **PokelyticsMac → My Mac** and choose Run. The native SwiftUI app requires macOS 14 or later. It shares the local catalog, scoring, planners and library format with iOS. Neither an Apple Developer account nor an iCloud account is needed for the offline build. On an Intel Mac the local planner and manual commands work without Apple Intelligence.

Use the sidebar for reports, saved teams, drafts, history and comparisons. In Builder, drag the divider between the roster and the set editor. Select a type in Coverage or Weakness to inspect the evidence for that row. Plan comparisons sit side by side when space permits and stack at smaller widths. Open Settings to customize the roster or check sync availability.

| Shortcut | Action |
| --- | --- |
| ⌘1, ⌘2, ⌘3, ⌘4 | Builder, Coverage, Weakness, Insights |
| ⌘N, ⌘S, ⇧⌘S | New team, save, save a copy |
| ⌘O, ⇧⌘E | Review a Showdown text file for import, review an export and save it as text |
| ⌘Z | Undo typing in a text editor or undo a roster edit |
| ⌘, | Settings |

The following commands launch the local Debug build, run the native tests and check an offline universal Release product. The Mac CI job uses Xcode 26.3. Run the UI tests in a logged-in desktop session with Xcode UI automation enabled. Keep build products outside synced folders.

```sh
script/build_and_run.sh --verify
derived="$(mktemp -d)"
xcodebuild -project Pokelytics.xcodeproj -scheme PokelyticsMac -configuration Debug \
  -destination "platform=macOS,arch=$(uname -m)" -derivedDataPath "$derived" \
  -parallel-testing-enabled NO test
xcodebuild -project Pokelytics.xcodeproj -scheme PokelyticsMac -configuration Release \
  -destination 'generic/platform=macOS' -derivedDataPath "$derived" \
  ONLY_ACTIVE_ARCH=NO CODE_SIGN_IDENTITY=- build
app="$derived/Build/Products/Release/PokelyticsMac.app"
xcrun lipo "$app/Contents/MacOS/PokelyticsMac" -verify_arch arm64 x86_64
python3 Tools/Signing/verify.py offline-mac "$app"
```

This ad hoc signature is for local use. For a shared development container on Mac and iOS, follow the [CloudKit setup and exchange checks](Tools/Signing/CloudKit.md).

### iPhone and iPad

Open `Pokelytics.xcodeproj`, select the shared **Pokelytics** scheme and an iPhone or iPad simulator, then Run. The deployment target is iOS/iPadOS 17. The project uses Xcode 16's synchronized folders and Swift 6. Simulator CI selects Xcode 16.4. The catalog ships in the repository, so normal builds and launches need no upstream checkout, signing account or network service.

```sh
python3 Tools/Catalog/check.py
python3 -m unittest discover -s Tools/Catalog
swift test
xcodebuild -project Pokelytics.xcodeproj -scheme Pokelytics -configuration Release \
  -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build
```

On Linux, use Swift 6.1.2 and the SQLite development headers (`libsqlite3-dev` on Debian/Ubuntu). Only the package and preparation tools run on Linux. The UI suite needs macOS, Xcode and installed simulator devices for both families.

## Reproduce the reference and exercise the app

The battle-data input is the official Showdown checkout at `24c80eefdadc02bbcac1d3a3e69c9f89dad244f7`. Use Git, Node 24.22.3, npm 11.19.1 and Python 3.12. The generator builds the lockfile-pinned upstream tools under ignored `.upstream/`, resolves inherited format rules, validates each candidate on a copy, and writes a manifest with deterministic logical checksums. The generator checks the bundled license and stages SQLite files outside SwiftPM resources. The release build checks provenance, eligibility counts, inherited rules and catalog integrity before packaging. [Pinned upstream](https://github.com/smogon/pokemon-showdown/tree/24c80eefdadc02bbcac1d3a3e69c9f89dad244f7)

```sh
Tools/Catalog/prepare.sh
node Tools/StatReferences.cjs
node Tools/MatchupReferences.cjs
node Tools/BuilderReferences.cjs
python3 Tools/Catalog/check.py
git diff --exit-code -- '*.json'
swift test
swift build -c release --product PokelyticsCodecCheck
node Tools/check-exchange.cjs .upstream/pokemon-showdown \
  .build/release/PokelyticsCodecCheck Sources/PokelyticsCore/Resources/catalog.sqlite
swift run -c release RecommendationBenchmark
# Optional focused benchmark for the same four and their possible finishes
swift run -c release RecommendationBenchmark --lookahead
# Frontier, learning, bounded search, cancellation and held-out comparisons
swift run -c release RecommendationBenchmark --adaptive
# On macOS with the pinned validator prepared
Tools/run-journeys.sh Mac
Tools/test-simulator.sh iPhone
Tools/test-simulator.sh iPad
```

### Team-building verification

Pull requests and default manual workflow runs exercise the regular Mac, iPhone and iPad suites, including one focused Smogon journey on each destination. Pushes to `development`, `testflight` and `main` run the package and app tests, build checks and selected UI smoke tests. For a local smoke run, append `smoke` to any of the three journey commands above. A full run needs the pinned validator. Use `Tools/Catalog/prepare-validator.sh` to prepare it without regenerating the catalog.

Run one local destination at a time in a logged-in desktop session. Use `POKELYTICS_SIMULATOR_ID` to choose a simulator and `POKELYTICS_DERIVED_DATA` to put build products outside a synced folder. The launcher checks the simulator’s device type and the scheme’s eligible destinations, so custom names work. Each run writes its own result bundle under `.build/journeys/`. Full runs extract the actual Showdown text from XCTest attachments and verify every required scenario, ordered moves, Gen 9 OU legality and round-trip import. A missing export fails that destination.

For a focused XCTest rerun, extract its attachments with `xcrun xcresulttool export attachments --path Journey.xcresult --output-path attachments`. Name the exact scenarios you ran, for example `node Tools/check-ui-exports.cjs attachments .upstream/pokemon-showdown Mac --only dance earlyFavorite`. Missing, extra or unknown scenarios fail. The regular suite requires every existing platform export and the destination’s focused core. For a standalone focused core, use `--focused-core`.

| Step | What to check on each platform |
| --- | --- |
| 1. Start or switch | Start empty. With unsaved edits, exercise Cancel, Save, Keep draft and Discard. Reopen the saved and draft versions separately. |
| 2. Choose an entry path | Add a species, choose a verified or saved set, start with a favorite, or preview Showdown text. Try new, append, replace, invalid input, duplicates and overflow. |
| 3. Edit Kingambit | Set ability, item, nature, Tera type, level, EVs, IVs, moves and optional details. Recover from bad inputs, reorder moves, remove the fourth move and undo. |
| 4. Add one at a time | Inspect the proposed set and reasoning, cancel and apply, then compare the selected teammate with the preview. Exercise constraints, locks and recovery. |
| 5. Complete the roster | Enter all six Fault Line sets and 24 moves with the editor. Separately exercise fifth-only and paired finishes, comparison, learning, Undo answer, offline Strategy Review and independent copies. |
| 6. Check the analysis | Compare every type, role provider, Speed and pinned Corviknight count before and after editing each roster size. Reset bench and Tera previews without changing the export. Check Rillaboom and coordinated move changes at six. |
| 7. Save and exchange | Reorder, save, quit, recover a draft, restore history and check that the newer save remains available. Copy the export and import it again. |

The shared UI journeys live in `SharedUITests/`. `Tools/BuilderReferences.cjs` regenerates the per-roster expectations from the pinned Showdown checkout and fixture moves. Review changes to the JSON alongside the matching fixture changes. Only fixed reference teams use exact recommendations.

### Smogon core journeys

[SV OU Good Cores, post 2](https://www.smogon.com/forums/threads/sv-ou-good-cores.3732908/#post-9899282) supplies the 18 featured cores and archived Standard Rain. The [fixture index](Fixtures/SmogonCores/index.json) records the individual PokéPaste links, selections, support goals and feature coverage. All inputs are local to the tests. Each named Showdown fixture imports only the starting two or three members. The completed teams are produced during the run.

The Swift package tests run **72 cases** across 36 starting builds. Each build starts fresh twice. One route adds the final pair together. The other protects an exact favorite, adds the fifth member and searches for the sixth with the same goals. Each checks the previews, intermediate analysis, original core, completed team, legality and ordered reimport. The two routes can produce different valid teams. Run `swift test --filter SmogonCoreTests` for these cases and the Rain, Sand and Hazard Stack regressions. The separate Node fixture check uses pinned Pokémon Showdown.

Use a short UI test when an edit changes a visible result. For example, the shared Glimmora test changes Timid to Modest and undoes it. It checks Speed 298 → 271 → 298 and the count above 285 on the original two-member team. Leaving Coverage clears the temporary benchmark, so the test enters it on each visit.

The regular UI suites run **three focused journeys** across the three platforms. Each imports the fixture, builds to six, compares the ordered sets with the previews, switches away from a named save, relaunches, reopens it and reimports the export.

| Destination | Core | Distinct UI checks |
| --- | --- | --- |
| Mac | Screens HO A | Require a passing Speed matchup, apply a pair, undo and reapply it |
| iPhone | Blimax B | Choose a live suggestion, add only the fifth slot, reopen the planner and check the sixth against the retained goal |
| iPad | Standard Sun A | Choose a verified partner from the set library and apply a pair in the split view |

Run just these journeys locally, one destination at a time. Keep the Mac desktop unlocked during native tests. Putting Derived Data outside a synced project folder avoids signing problems with file metadata.

```sh
Tools/Catalog/prepare-validator.sh
node Tools/check-smogon-cores.cjs --fixture
node --test Tools/check-smogon-cores.test.cjs Tools/extended-cores.test.cjs
export POKELYTICS_DERIVED_DATA="$(mktemp -d "${TMPDIR:-/tmp}/PokelyticsCores.XXXXXXXX")"
Tools/run-journeys.sh Mac focused-cores
Tools/test-simulator.sh iPhone focused-cores
Tools/test-simulator.sh iPad focused-cores
```

#### Manual pre-release check

1. In **Verify rebuild**, choose the candidate branch, leave `all_smogon_cores` unchecked and set `extended_round` to **1**, **2** or **3**. Start with 1 and advance one round for each subsequent check. Reuse the same round for a rerun. The default `off` keeps normal PR and manual coverage.
2. Check that each platform ran its assigned A and B journeys. Each full journey must pass XCTest and independent export validation. Inspect the job summary or `extended-cores.md`, then use `smogon-cores.json` and the XCTest bundle to investigate failures.
3. Record the commit and round with the release notes for testing. Compare per-case UI time separately from xcodebuild wall time (which includes those tests), CI setup and the Swift package test log.

| Round | Mac | iPhone | iPad |
| --- | --- | --- | --- |
| 1 | Hazard Stack A + Grassy Terrain BO B | Torn & Hatt A + Weezing-G FWG B | Blimax A + BlissDozo B |
| 2 | Blimax A + BlissDozo B | Hazard Stack A + Grassy Terrain BO B | Torn & Hatt A + Weezing-G FWG B |
| 3 | Torn & Hatt A + Weezing-G FWG B | Blimax A + BlissDozo B | Hazard Stack A + Grassy Terrain BO B |

For a local round, prepare the validator as above and use the same round on each destination. Leave `POKELYTICS_CORE_IDS` unset.

```sh
POKELYTICS_CORE_ROUND=1 Tools/run-journeys.sh Mac extended-cores
POKELYTICS_CORE_ROUND=1 Tools/test-simulator.sh iPhone extended-cores
POKELYTICS_CORE_ROUND=1 Tools/test-simulator.sh iPad extended-cores
```

The [rotation](Tools/extended-cores.cjs) covers all 25 declared feature categories across six journeys per round. Three rounds exercise all 18 selected fixture and platform combinations. The [selection tests](Tools/extended-cores.test.cjs) check the assignments and feature list. When adding a feature, give it representative coverage or document and test a dedicated regression alongside the selection check. Keep competitive data in the fixture index and device assignments for these rounds in the rotation.

#### Optional full matrix

Use `cores` in place of `focused-cores` on all three commands to run the **108 journeys**. The manual Verify rebuild workflow also offers `all_smogon_cores`. This option enables the 36 individual selectors per destination in the UI test targets. To rerun specific full journeys, use a space-separated list such as `POKELYTICS_CORE_IDS="core-trick-room-a core-trick-room-b" Tools/run-journeys.sh Mac cores`.

The 19 A cases use the first listed options. They cancel a live suggestion, build to four, apply a pair, undo it and reapply. The 17 B cases combine compatible alternatives from the same pastes. They protect a favorite, pin a threat, explore remaining slots, recover from an unsatisfiable goal, and carry the fifth pick’s constraints to the sixth. Hoopa-U Pivot Spam and Torn & Hatt each have one published version. Hazard Stack B gives Ting-Lu Spikes and Stealth Rock. Core Utility B keeps Earthquake and Toxic on Gliscor.

In all routes, Trick Room, sun and Grassy Terrain use a verified partner. Rain reserves Zapdos for Thunder if its other build is suggested. Support goals check team composition, including specific moves, builds and sixth-slot resistances. Each result folder contains the XCTest bundle, extracted attachments and `smogon-cores.json` and `smogon-cores.md` reports. Missing and duplicate exports fail validation.

The checker compares the imported core, each previewed addition, the named save after switching and relaunching, and the reimported six. It checks starting forms and fixed gender, ordered moves, authored builds, competitive goals and Gen 9 OU legality. Keep the fixture text, source record and individually selectable XCTest method together when changing a case.

### Manual checks before release

1. On Mac, press ⌘O and cancel. Verify the roster is unchanged. Repeat with `Fixtures/ground-six.txt`, review all six and cancel before confirming. Open again and confirm. Check the file picker inside Showdown exchange too.
2. Press ⇧⌘E, compare the preview with **Copy team** and choose **Save text file…**. Cancel once, then save to a fresh filename. Reopen the UTF-8 file, confirm the team in a new workspace and check all moves in order. Verify that an invalid UTF-8 file shows an error and preserves the draft.
3. Narrow the Mac window, move the split divider, navigate with Tab and ⌘1–4, and verify ⌘Z in a text field and after a roster change. Check that search, the editor, swap previews and confirmation buttons remain reachable.
4. In both appearances, try large Dynamic Type on iPhone and compact Split View on iPad. Check VoiceOver focus, type counts, provider names, disabled duplicate explanations and keyboard access. Launch offline and repeat a saved-team recovery and Strategy Review without signing in.

## Catalog and legality

| Reference | Bundled | Eligible in isolation |
| --- | ---: | ---: |
| Species and forms | 1,419 | 842 |
| Moves | 950 | 668 |
| Abilities | 311 | 305 |
| Items | 540 | 246 |
| Natures | 25 | 25 |

The catalog also contains 2,222 aliases and 46,803 species–move pairs. The recommendation pool contains **124 original complete builds across 74 national numbers**. Of those, 49 have multiple strategies. All 24 original build IDs remain available. The pinned validator accepted all 124 individually, with no quarantined records. The content digest starts with `10a37449d4ee`. Form, move and equipment records remain browsable outside the recommendation pool. The generator applies Showdown’s starting-form rules to items, abilities and moves, and excludes custom and future records. Its learnset pairs describe individually available moves for eligible starting forms. [Coverage and generator details](Tools/Catalog/README.md) · [Manifest](Sources/PokelyticsCore/Resources/catalog-manifest.json) · [MIT attribution for Showdown](Sources/PokelyticsCore/Resources/Showdown-LICENSE.txt)

The app checks roster size, species numbers across forms, field ranges, distinct moves, eligible equipment and abilities, and known form and learnset restrictions. Combined move sources, event conditions and the full inherited validator require upstream verification of the exact roster. Saved builds can enter a scored search when they match a validated build under the same rules. Changes to the catalog flag older drafts for review. The original type icons and app icon are bundled with [sprites from Smogon and Pokémon Showdown](Tools/Catalog/README.md#offline-sprites). Pokémon names, marks and artwork belong to their respective owners.

## Acceptance walkthrough

1. In Builder, open **Showdown exchange**. Paste `Fixtures/ground-trio.txt`, choose **New team**, review the three members and confirm. In **Weakness**, Ground reads **2 weak, 1 immune**.
2. Open **Insights**, choose **Swap**, and pin the Choice Band Rillaboom build and outgoing Kingambit under **Constraints and preferences**. Open the result. Ground becomes **1 weak, 1 resistant, 1 immune**. Expand the evidence to see the providers, moves and role changes. Cancel and check the original roster.
3. Reopen the result, apply, then use **Undo last edit** in Builder. Apply again, save, relaunch and export from Showdown exchange. Saved teams and the active draft have independent lifecycles.
4. Import `Fixtures/ground-six.txt`. **Swap** and **Keep My Six** are available. Add returns when a slot opens. Select Clefable in the sixth slot, change its fourth move to Protect and immediately copy the export. Save a copy, then edit it and reopen the original.
5. For the numerical regression, run `swift test --filter ScoringTests`. With double Ground weight, the six scores in descending order are +3.00, +2.50, +2.00, −0.75, −1.00 and −2.00. The tests score the separately defined partial fixture and cover all 720 roster permutations. Hard requirements filter actions. Priorities change weights. Score is the change from the original roster in integer quarter-points.

### When no change qualifies

From the original trio, lock Kingambit and pin Choice Band Rillaboom in Swap mode. Require fewer Ground weaknesses and hazard removal. Replacing Iron Treads would remove Rapid Spin. Replacing Dragonite would leave two Ground weaknesses. **Change one filter** shows how many choices each adjustment restores. Tap one to rerun the search. Locks, format checks and scoring preferences stay in effect. Releasing the incoming pin lets other builds compete. A priority changes the score only.

## Read the evidence

- Start in Builder. Choose a concern to see the supporting evidence. Keep the original coverage and weakness summaries available as a baseline. In Coverage, search the grid of 153 distinct type pairs, choose a species or a specific set and pin up to six targets per team. A species alone gives typing. A known set supplies moves, ability and training. Switching from a Levitate Rotom-Wash build to its species removes the assumed ability and Speed.
- Compare base typing with the ability view. Supported immunity sources are Levitate, Earth Eater, Flash Fire, Well-Baked Body, Water Absorb, Storm Drain, Dry Skin, Volt Absorb, Motor Drive, Lightning Rod and Sap Sipper. Mold Breaker, Teravolt and Turboblaze can bypass those abilities. Flying's Ground immunity remains. Scrappy and Mind's Eye affect Normal and Fighting attacks against Ghost. Freeze-Dry and Flying Press have explicit type rules. STAB, including Adaptability, is separate from type effectiveness.
- Inspect role providers and their conditions. Temporarily bench a member to see lost providers and reduced redundancy. In the sample six, benching Iron Treads removes Rapid Spin and leaves Clefable as the remaining Stealth Rock provider. Reset the preview before exporting.
- In Speed, the unmodified sample shows Dragapult 421, Iron Treads 342, Dragonite 259, Primarina and Clefable tied at 156, then Kingambit 136. Dragonite at +1 reaches 388. Stages, held items, Klutz, Tailwind, paralysis, Quick Feet and matching weather abilities affect the comparison. A saved Speed test remembers **With abilities**. Select a status such as Burn to test Quick Feet. Set all five stages when testing Protosynthesis or Quark Drive. Speed must strictly exceed the other four stats for the Speed boost. Sun, Electric Terrain or Booster Energy can activate the corresponding ability automatically. The explicit Speed trigger represents a boost already active and cannot stack with itself. Electric Terrain also doubles Speed for Surge Surfer. Equal-priority comparisons use Showdown’s 13-bit action speed. Under Trick Room, lower Speed usually moves first, but the order wraps between 1,808 and 1,809. The displayed Speed stat stays unchanged. Check move priority and conditions separately.
- Preview one member's Tera and, for a known opposing set, its opposing Tera. Inspect both defensive changes and offensive bonuses. Ogerpon loses its original ability on transformation. Teal Mask gains one capped Speed stage. Other Embody Aspect stat gains and Stellar's turn-dependent bonuses are outside this model. Stellar prevents scenario search. Reset leaves the original export unchanged.

The ordinary hit and provider reports exclude damage rolls, knockout predictions, turn simulation, secondary effects, field-dependent immunities, move conversions and unsupported item or ability interactions. For example, Fling has unconfirmed coverage because its held item must be available and throwable. A resistance alone cannot establish a safe switch. Missing or unsupported inputs appear with limitations. The app does not estimate usage or infer an opponent's build.

## Keep My Six

1. Import [Fault Line](Fixtures/ground-six.txt), pin Corviknight in Coverage, then open **Insights → Keep My Six**. Choose three distinct super-effective attackers and require at least one hazards provider and one removal provider. Protect every field except Dragonite's fourth move and Clefable's third move. The deterministic UI case restricts those two slots to Fire Punch and Thunderbolt. In the full catalog, other permitted choices can rank ahead of them.
2. Quick can replace Ice Spinner and Clefable's Stealth Rock together. The count goes from one to three, terrain removal is lost and Iron Treads becomes the only hazard setter while retaining Rapid Spin. Review the move order, roles, conditions, losses and validation status. Apply both, undo once, reapply, relaunch and export. Replacing both setters instead would violate the requirement. The UI export checker compares the actual three scenarios with the pinned validator.
3. For the Speed example, set Dragonite to Adamant with 252 HP, 252 Attack and 4 Special Defense EVs. Limit changes to its nature and EVs. Require Dragonite to exceed 270 Speed. Jolly alone reaches 215 from 196. Moving the HP investment to Speed alone reaches 259. Together they reach 284, reducing HP from 386 to 323 and Attack from 403 to 367 at level 100 with 31 IVs. The test `testNaturePlusEVsBeat270` removes alternative Dragonite templates to check that independent edits can reach the goal.
4. For a manual choice in the move picker, enable **Preview team impact**. Review changes before applying or cancel to keep editing. A manual draft may still have incomplete fields.

Quick evaluates single edits and eligible same-form bundles, then up to 12 choices per unlocked member for at most 2,160 unordered pairs. Deep adds independent combinations of up to three fields, eight values per field, 24 builds per member, a beam of 64 partial rosters and a total of 25,000 combination steps. Up to 10,000 are initially reserved for combining teammates. It can touch one to six members. Starting Deep also obtains Quick results. Cancel keeps completed Quick results.

The app ranks final rosters by the remaining goal gap, members changed, last providers lost, fields changed, legacy quarter-point delta and a stable tie-break. It checks constraints on the completed roster, including a role repaired by a second edit. Each section shows up to five alternatives. Partial improvements appear if no complete result survives. Expand search details to see counts, limits and rejection reasons. A limited search can miss a valid plan. Try changing a requirement or allowed field explicitly. Locks, form, identities, IVs, Tera, level and unrelated import fields are preserved. Applying rechecks the current request and rebuilt evidence, then writes the whole edit in one transaction.

## Saved teams and recovery

Open **Saved teams → Version history** to compare a saved revision with the current draft. Save the sample, edit Clefable's last move, save again and inspect the changes. Restore the earlier team as a new version, relaunch and compare its export. The later version is still selectable. **Compare teams** also accepts drafts and unrelated saves. It pairs stable identities first, then unambiguous effective forms. Review order, locks, training, preserved import lines, matchup and role changes with **Changes only**.

Local edits autosave, and Undo covers up to 60 edits. First save, changed saves, saved renames, restores and deletion append immutable versions. Opening, selecting, typing and unchanged saves do not add versions. This build retains all versions, including pre-deletion data. **Save a copy** starts a separate history. When switching, protect dirty work by saving a copy or keeping a draft. **Unfinished teams → Resume as copy** creates new team, member and session identities. It preserves order and locks. Only the source device can update or retire the original draft.

Upgrade reads a temporary copy of the V1 SwiftData file and its journal. V2 keeps each original save as one initial version, a separate dirty draft, selection, recoverable unknown records and a migration marker. It reopens and verifies the migrated store before starting transfers. Older catalog revisions require local review. On failure preserve the original files, check storage and retry. Once V2 contains newer edits, recover forward from V2. Replacing it with V1 would discard those edits.

### Optional iCloud

The default build uses local storage. For [development builds on both platforms](Tools/Signing/CloudKit.md), use the same Apple Developer team, provisioned CloudKit container and push capability. Only iOS needs the background remote notification mode. Use `POKELYTICS_CLOUDKIT=YES`, `POKELYTICS_CONTAINER=iCloud.app.pokelytics.rebuild` and `POKELYTICS_CLOUD_ENVIRONMENT=Development` for both Debug and Apple Development-signed Release builds. Keep these settings in the ignored `Config/LocalCloud.xcconfig`. Simulators and unsigned builds keep the live transport disabled.

In **Settings → iCloud** on Mac or **Saved teams → iCloud sync** on iOS, confirm separately on each device before anything transfers. The private `TeamLibraryV2` zone receives saved versions, deletion records and the latest unfinished content for each source session, including confirmed incomplete imports and preserved lines. Sync also includes reusable matchup suites and tests saved with a team, including their opponent sets, conditions and notes. Selection, undo, pins, analysis controls, computed reports and unconfirmed clipboard text stay local. The app persists its queue and [CKSyncEngine](https://developer.apple.com/documentation/cloudkit/cksyncengine-5sie5) state locally. It requests sync after a short idle period, on backgrounding and on return. Pending changes remain queued until acknowledged.

- Check status, pending count and last completed exchange. **Pause sync** keeps local data and existing cloud records. For quota or network errors keep working locally, export important teams, fix the reported condition and use **Sync now** with the same account.
- A changed account pauses transfers. Association with a different account requires a separate decision to upload this library. Unknown records are retained locally for recovery. A missing zone requires explicit rebuilding. Never reset a production zone as a local troubleshooting step.
- Independent offline saves or deletion versus a concurrent edit produce separate heads. The open editor stays intact. **Compare** the heads and choose **Use this version** or **Keep both**. The resolution refers to the competing versions. Saving or discarding an unfinished team retires its source session so delayed records cannot revive it.

### Qualification and remaining checks

Feature PRs target `development`. The [internal release guide](TestFlight/README.md) covers promotion to `testflight`, tagged iOS and Mac archives, production sync and tester approval before a release reaches `main`.

The [verification workflow](.github/workflows/verify.yml) exercises SwiftPM, the pinned catalog and Showdown exchange on Linux, builds and tests each simulator family on macOS, and checks the native Mac app, both Release architectures, signing fixtures and [Mac UI journeys](MacUITests/LaunchTests.swift). [UI tests](UITests/JourneyTests.swift) use separate disk stores and attach actual exports. Check the fresh install, disk upgrade, failed-write recovery, replay, retirement, renamed and deleted versions, concurrent saves, delayed checkpoints and offline first enable in [AppTests](AppTests).

Local verification on 13 December 2026 used Xcode 27.3 and Swift 6.4.4. A clean checkout reproduced the reference JSON and catalog with no tracked changes. All 98 Swift package tests and seven Python checks passed before and after regeneration. The release check rejected the incomplete database. The pinned validator accepted all 124 individual Swift exports and the scripted rosters. Both the unsigned Release simulator app and the unsigned Debug device configuration with the placeholder container reported 1.1 (2). The V1 upgrade check used an on-disk store created by the original writer and confirmed the saved team, separate dirty draft, lock, extra line and selection after reopening.

On iOS 27.3, the iPhone Duo and iPad mini (A20 Pro) each passed 53 app tests and 11 UI journeys across the full runs and targeted reruns. Earlier runs exposed compact navigation controls, a disappearing swap toolbar and swipes that landed inside a text editor or on the action bar. The corrected tests reached Cancel and Apply after scrolling, exercised manual preview and undo, and captured the largest text size in dark landscape mode. The pinned validator accepted the actual swap, six-member and paired exports for both simulators, including the exact move order. These results combine the latest successful run of each case. The complete suite was not repeated as a single run after the last UI test adjustment.

##### Strategy Review

**Start locally.** Select two rows, open **Discuss this comparison → Strategy Review** and choose the reference for gains and losses. A and B keep their displayed order. Add one current alternative as C, or remove it again. This does not change the planner’s selection. During a live **Help me choose** question the comparison stays neutral. After the question closes, **For you → Strategy Review** reopens its original order with a distinct leader when appropriate. Only the two preference buttons teach the ranking.

**Try the reference comparison.** Follow steps 1–3 above through **Prefer B**. Open **Strategy Review** and tap the example about recovering the first pair’s Speed while keeping Heal Bell and at most two Ground weaknesses. Tap **Preview question and facts → Stay on device**. C matches A at 342 and retains Blissey’s Heal Bell from B. Compared with B, C gains 14 Speed and one coverage point, adds one Water weakness and raises risk from 17 to 18. Tap a result to inspect the exact providers. **Compare B and C** keeps A and B selected in the planner. Preview, save a copy or change goals separately. Search again after changing goals. Applying a finish creates one roster Undo. **Undo answer** only affects the preference model.

**Check the math.** In **Why this moved up**, C minus A has signed differences (+3, −12, +1, 0). Divide by (4, 8, 2, 80) and multiply each result by the corresponding estimated mean weight. Summing gives −0.062500 before the answer and +0.127302 after. The coverage penalty shrinks. Speed stays tied. This describes a ranking change, without assuming a motive.

**Compare searches.** From the 124-pair search with no extra requirements, choose **Choose goals manually → Set Ground cap** with a maximum of two, finish editing and tap **Refresh**. Open **What changed? Compare searches**. The cap removed 33 pairs and seven efficient pairs. Twelve stayed efficient and ten previously eligible pairs became efficient, giving 91 eligible and 22 efficient. The earlier Iron Treads lead and Torkoal beat Glimmora and offensive Great Tusk before the cap. Historical rows only supply evidence. With support Blissey already required, 8 eligible and 5 efficient remain on both sides and no model is needed. Other edits show separate reports.

**Optional models.** The default build keeps PCC disabled. Eligible on-device systems can use a fresh guided model session. A separately provisioned iOS or iPadOS 27 build can also offer **Send to Private Cloud Compute** after preview. Each send is a one-time decision. No app inference server, remote tools or cloud learning are involved. See [privacy and support](STRATEGY_REVIEW.md), [signing and rollback](Tools/Signing/README.md) and [the frozen 60-case evaluation](Tools/ReviewEvaluation/README.md). Do not enable PCC for release until both provisioning and evaluation gates pass.

## Build Around and Finish the Six verification

On 16 December 2026, all 125 Swift package tests and 10 Python tests passed. The bundled catalog passed its integrity check. Xcode 27.3 built the unsigned Release simulator app from the committed sources with the original project settings. Node 24.22.3 and the pinned Showdown validator accepted all 124 individual builds and the four new six-member exports. The exchange checks compare packed sets before and after round-trip, including roster and move order, and reject duplicate species.

The iPad mini (A20 Pro) simulator on iPadOS 27.3 passed all 73 app tests and 22 UI journeys in one run. The iPhone 16 Pro simulator on iOS 18.1 passed 73 app tests and 18 of 22 UI journeys. All four remaining journeys passed on iPhone Air with iOS 27.0 after test layout issues and XCTest hierarchy failures on the older runtime. All seven actual exports per device family passed Showdown validation. The [planning journeys](UITests/PlanningJourneyTests.swift) cover independent copies, a protected unfinished favorite, a two-member edit and Undo, and a fifth-only edit with a retained sixth-slot goal.

#### Adaptive planning verification

On 19 December 2026, the catalog integrity check, 10 Python tests, 144 Swift package tests and the Release codec check passed locally. The pinned Showdown checkout accepted the 124 individual builds and all eight scripted sixes, including both initial choices, the learned third option, an unrelated roster and the early favorite. The checks compare the exact ordered moves after round-trip. See [the independent reference](Tests/PokelyticsCoreTests/Fixtures/Adaptive.json), [the vector tests](Tests/PokelyticsCoreTests/AdaptiveEngineTests.swift) and [the preference tests](Tests/PokelyticsCoreTests/PreferenceTests.swift). Fixture values are test data only.

The table combines exact counts with desktop Release times in milliseconds through the first cards. Each row has one first run and 30 warm trials. The host was an eight-core M1 Mac mini running macOS 27.3, Xcode 27.3 and Swift 6.4.4. Initial SQLite load and feature compilation took 98.83 ms separately.

| Dragon Dance four | Eligible pairs | Distinct vectors | Efficient vectors | Efficient pairs | First | Median | p95 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| No goals | 6,510 | 3,558 | 63 | 77 | 51.04 | 33.56 | 50.84 |
| Stealth Rock and Rapid Spin | 499 | 396 | 24 | 27 | 7.58 | 8.45 | 9.50 |
| Different providers | 124 | 118 | 19 | 19 | 5.66 | 6.08 | 8.31 |
| Also cap Ground weaknesses at two | 91 | 86 | 22 | 22 | 7.48 | 6.06 | 8.27 |
| Different providers with pivot Rotom-Wash fifth | 0 | 0 | 0 | 0 | 11.41 | 10.69 | 12.80 |
| Five measures with four unresolved builds excluded | 6,064 | 3,768 | 75 | 92 | 38.95 | 39.29 | 41.75 |

The Ground cap removes some plans that dominated others, so the efficient set grows. The fifth measure in the synthetic timing case uses known threat evidence only. The benchmark explicitly narrows its test pool. The app keeps eligible rows and explains when it cannot offer a measure.

With different providers, the first question wins among 171 comparisons with 0.2350146299 bits of expected information. The starting model gives A a preference probability of 0.6002596340. Choosing B changes the mean defense, coverage, role and Speed weights to 0.3112226112, 0.1649101332, 0.2824998769 and 0.2413673787. The new leader is support Blissey with support Iron Treads. The 19 efficient identities remain unchanged. Undo restores both initial leaders. With more than 24 vectors the selector scores at most 276 comparisons. The slowest cached ranking and question p95 across the workloads was 1.32 ms. Answer, rerank and next question reached 1.49 ms p95.

The pivot Rotom-Wash search retained 12 cores, skipped 2,884 branches and examined 84,124 finishes. It produced 80,284 unique eligible plans, 33,458 vectors, 117 efficient vectors and 153 efficient plans. First eligible discovery took 14.61 / 12.56 / 20.62 ms, full results through cards took 344.78 / 275.93 / 394.25 ms, and stopping after cancellation took 0.084 / 0.060 / 0.072 ms (first / median / p95). The UI waits for complete results. Reusing immutable plan rows and precomputed features reduced process peak RSS from 118,624 KiB in the earlier run to 66,704 KiB in the final run while preserving those counts.

Original Release workloads on the same Mac, median / p95 in ms across 30 warm trials, comparing the full benchmark with base `bf0b805`. Background builds and simulator activity varied between runs. These samples are useful for detecting large regressions. They do not establish a speedup.

| Original workload | Base | Adaptive branch |
| --- | ---: | ---: |
| Single-species Add | 5.67 / 9.09 | 4.62 / 4.87 |
| Catalog Swap | 97.05 / 120.56 | 66.11 / 76.54 |
| Finish unrestricted | 28.79 / 61.72 | 21.49 / 27.08 |
| Finish with separate providers | 7.29 / 13.48 | 7.48 / 12.38 |

**Synthetic preference evaluation.** Eight simulated profiles, including four off-grid profiles, answered three training questions each under consistent and inconsistent labeling. For the latter the second answer was reversed. Evaluation used 64 fresh comparisons on each of three held-out drafts per condition, 3,072 choices per method. A tie earns half credit. Standard uses its score divided by four as a logit. Regret measures lost utility of the top choice. [Method and seeds](Sources/RecommendationBenchmark/PreferenceEvaluation.swift)

| Ranking | Pair accuracy | Log loss in nats | Mean regret |
| --- | ---: | ---: | ---: |
| Standard | 58.6% | 0.834 | 0.481 |
| Balanced | 61.7% | 0.646 | 0.401 |
| Three seeded random questions | 64.4% | 0.623 | 0.356 |
| Three active questions | 68.4% | 0.579 | 0.275 |

This only measures the simulation. For a usability check, ask six players to choose between two plans, explain a cost, undo a preference and reopen an alternative without assistance. No player data has been collected.

**Simulator checks.** The iPhone 18 Pro and iPad Pro 11-inch (M5) simulators on 27.3 each passed 116 app tests and all 25 UI journeys across the full suites and targeted reruns. Corrections included scrolling a roster cell into view, distinguishing the single-copy button from Save both, and bringing changed rankings into view. The focused checks exercised the compact finish cards, chart projection, linked point list, first question and Undo. We validated nine actual UI exports per family, including the learned pair and early favorite, using the pinned Showdown validator. These counts combine the most recent successful run of each case. The full suites were not repeated in one pass after UI refinements.

The committed Xcode project built unsigned for Release on the simulator. The Debug app and tests also compiled with Foundation Models disabled on the current SDK. The following measurements used optimized Release code with testability and Debug test hooks enabled, an already loaded catalog and 30 warm trials after the first. The clock ends when results reach the main actor. It excludes drawing, touch dispatch and model latency.

| Simulator | Unrestricted publication, first / median / p95 in ms | Ask, answer, rerank and next question, first / median / p95 in ms |
| --- | ---: | ---: |
| iPhone 18 Pro | 48.18 / 35.35 / 40.93 | 3.49 / 1.39 / 1.43 |
| iPad Pro 11-inch (M5) | 62.92 / 36.11 / 52.32 | 4.52 / 1.38 / 1.43 |

For the same measurement, set `POKELYTICS_SIMULATOR_ID` to an installed destination from `xcrun simctl list devices available` and run one simulator at a time.

```sh
xcodebuild -project Pokelytics.xcodeproj -scheme Pokelytics -configuration Release \
  -destination "platform=iOS Simulator,id=$POKELYTICS_SIMULATOR_ID" \
  -derivedDataPath .build/PlannerPublication -parallel-testing-enabled NO -jobs 2 \
  CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES ENABLE_TESTABILITY=YES \
  SWIFT_ACTIVE_COMPILATION_CONDITIONS=DEBUG \
  -only-testing:PokelyticsTests/AdaptivePerformanceTests test
```

**Device and toolchain checks**

- The scripted UI journey uses a fake adapter. The offline journey forces the manual path. In a separate real on-device Mac smoke test, the split-provider, explain B, cleric and compare turns took 5.99, 2.13, 2.94 and 3.61 seconds respectively. The model initially repeated tool calls. Restricting tool availability by context and using typed actions yielded a single comparison tool read in the final comparison. These are individual observations on synthetic inputs.
- On an eligible signed iPhone or iPad running iOS 26 or later, enable Apple Intelligence, wait for model availability, use a supported English locale and launch without debug overrides. Repeat the TestFlight walkthrough and “Why did the second pair fall behind?” Inspect the typed goals, response time, comparison and absence of roster writes. Try “the second one” on a question and check it only highlights B. Disable model access or use an iOS 17 device, cold-launch offline and repeat via touch.
- Use a signed Release build on an older supported iPhone and iPad. Record one cold and 30 warm trials in Instruments for Search to visible results, cached comparison and cancellation to completion. Check p95 under 1,000, 100 and 150 ms respectively. Time the first usable Rotom-Wash plan against two seconds and record the whole search and peak memory separately. Repeat with VoiceOver, largest text, Reduce Motion and a hardware keyboard. Check a chart point against its linked list. Rotate and narrow iPad Split View with a plan selected, then confirm the same plan is still selected.
- For the older SDK, select Xcode 16.4 with `DEVELOPER_DIR=/Applications/Xcode_16.4.app/Contents/Developer` exported in the shell and run the unsigned build and both simulator commands above on matching runtimes. On a current toolchain, append `SWIFT_ACTIVE_COMPILATION_CONDITIONS='DEBUG POKELYTICS_NO_FOUNDATION_MODELS'` to a Debug build-for-testing invocation to exercise the compile-time fallback. Use the ordinary current Release build to compile the real adapter. Run `AdaptivePerformanceTests/testPublicationAndCachedQuestion` for main-actor publication timings independent of drawing and model generation.

#### Search measurements

On 13 December 2026 the Release benchmark ran on an Apple M1 Mac mini, macOS 27.3 build 26C60, with catalog `10a37449d4ee` and analysis `gen9ou-context-1`. A cold SQLite load and feature compilation took 57.5 ms. Each row below is in milliseconds. The first run is excluded from the 30 warm trials. Discovery is when the engine found a complete solution. Completion includes ordering and constructing the returned plans. The UI publishes a finished section, so discovery alone cannot measure when a player sees it.

| Workload | First run | Warm median | Warm p95 | Discovery p95 |
|---|---:|---:|---:|---:|
| Original six, Quick | 299.4 | 290.1 | 305.3 | 35.4 |
| Original six, Deep | 1,032.5 | 1,114.2 | 1,237.1 | 768.0 |
| Large learnset, Quick | 23.0 | 23.6 | 25.2 | 21.9 |
| Five locks, Quick | 35.6 | 34.8 | 37.3 | 32.7 |
| Narrow goal, Quick | 1.0 | 0.9 | 1.0 | 0.6 |
| No complete plan, Quick | 1.5 | 1.5 | 1.6 | — |
| Coordinating pair, Quick | 1.2 | 1.2 | 1.3 | 0.9 |
| Same-member combination, Deep | 5.2 | 5.0 | 5.2 | 3.8 |
| Six-member solution, Deep | 4.8 | 4.7 | 5.1 | 4.2 |
| Swap, 124 records | 69.1 | 82.7 | 129.6 | — |
| Swap, 500 records | 351.6 | 287.7 | 444.4 | — |
| Swap, 500 records with constraints | 94.2 | 78.4 | 135.9 | — |

Quick generated 1,582 choices, shortlisted 72 for pairing, evaluated 3,742 plans and cut 1,510 choices from pairing. Deep generated 6,215 choices, shortlisted 144, evaluated 5,206 plans and recorded 16,937 cutoffs across 12,195 combination steps on the original six. Deep cancellation p95 was 0.45 ms. Peak process RSS across the benchmark was 78,304 KiB. The benchmark prints per-workload counts and depths. The same-member and six-member workloads have tightly restricted choices.

The exact search comparisons covered three Quick pools and three Deep pools with pruning. All six reached the goal, recovered the exact first choice and matched all 30 top-five choices in order. Separate tests exercise a three-member hazard handoff, all depths from one to six, rejection of a double role loss, no change, a locked near miss and deterministic cutoffs. These controlled pools establish regression coverage only. The general search is bounded.

#### Finish the Six measurements

The 16 December 2026 Release run used an M1 Mac mini (Macmini9,1), macOS 27.3 (26C60), and the completion reference above. Cold SQLite load plus index compilation took 73.75 ms. Peak resident memory across the full benchmark was 62,704 KiB. Each row uses 30 warm samples. These desktop measurements are diagnostic. The simulator was active during this run.

| Dance workload | Tested | Eligible builds or pairs | Median ms | p95 ms |
| --- | ---: | ---: | ---: | ---: |
| Ordinary single Add | 124 | 115 | 22.60 | 52.46 |
| Unrestricted pair | 6,555 | 6,510 | 18.78 | 27.07 |
| Stealth Rock + Rapid Spin | 6,555 | 499 | 5.65 | 5.83 |
| Different providers | 6,555 | 124 | 4.82 | 5.04 |
| Different providers with offensive Great Tusk fifth | 6,555 | 16 | 4.29 | 4.42 |
| Different providers with Rotom-Wash fifth, including recovery | 6,555 | 0 | 19.21 | 38.92 |
| Sixth after adding offensive Great Tusk | 113 | 16 | 9.89 | 15.07 |
| Cancel unrestricted search | — | — | 0.10 | 0.97 |

The original one-, three- and five-member Add workloads kept their winners and counts. Warm p95 times were 4.84, 8.04 and 9.45 ms, compared with 4.49, 7.48 and 9.14 ms on the earlier run. The six-member swap workload retained 693 qualifying actions. The exchange check uses independent expected rosters for all three curated teams and the first four members of Fault Line plus offensive Great Tusk and Clefable. The UI verifier checks those four exports alongside the original three scenarios.

To qualify the device targets, install a signed Release configuration on an older supported iPhone and iPad. Profile the completion search on the four-member Dance core in Instruments. Measure from request creation to the published results, then from cancelling an in-progress search to task completion, separately from presentation. Collect at least 30 warm trials of each after one cold launch. Check full-result p95 below one second and cancellation p95 below 150 ms on each device.

#### Pending release evidence

- On a signed older supported iPhone and iPad, measure launch and presentation separately. Check p95 Quick within one second, Deep within five seconds and cancellation within 150 ms, responsiveness and memory across 20 consecutive searches. The desktop numbers above do not establish device performance.
- Use an isolated development account on two signed devices. Enable sync, resume each device's draft on the other, then edit the source and verify each copy is unchanged. Save different changes offline on both, reconnect, resolve both heads and repeat with deletion versus edit. Test checkpoint restart before acknowledgement, background delivery, paused sync, re-enabling, delayed draft retirement, account changes, quota errors and fresh installation. Check recovery and signed entitlements before any separately authorized production schema or distribution work.
- Check cold launch offline, dark and light appearance, largest accessibility sizes, spoken VoiceOver labels, Reduce Motion, hardware-keyboard focus and iPad Split View on hardware. Inspect the simulator's attached landscape matrix and preview screenshots.
- Collect three independent reviews of 12 held-out fixable teams and three no-fix controls. Record intent and locks before showing randomized options. Track top-three usefulness, overlooked costs, reasons to keep a team and time to choose. The proposed target is majority approval on at least nine of the 12 fixable cases. No player ratings have been collected.
