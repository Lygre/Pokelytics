# Gen 9 OU reference catalog

The app ships a read-only SQLite database. The extraction uses the Gen 9 OU validator's Dex, inherited rule table and English effect descriptions from the official simulator. Team storage is separate. Rebuild from the repository root with Git, Node.js 24.22.3, npm 11.19.1 and Python 3.12.14. npm uses the lockfile in the pinned checkout. The reference build used SQLite 3.53.1 through Python's standard library. SQLite versions can differ in their physical page encoding.

```sh
Tools/Catalog/prepare.sh
python3 Tools/Catalog/check.py
```

The generator verifies commit `24c80eefdadc02bbcac1d3a3e69c9f89dad244f7` and clean tracked inputs, rebuilds the upstream tools, extracts the format, validates each authored set and writes the package resources. The manifest records the expanded rules, counts, quarantined sets with reasons and SHA-256 of canonical, ordered logical rows, excluding the digest itself. Drafts and compiled features can use the stored content revision to detect changes to authored builds even when the upstream commit remains fixed. The release contains 124 builds across 74 national numbers. Of those, 49 have multiple strategies. Full-roster validation requires passing that exact roster to the validator. Passing an individual build provides narrower evidence.

The snapshot contains 1,419 official species and forms through Gen 9, including generated cosmetic formes. Of these, 842 pass the format species check and can start a battle in that forme. It covers 950 moves, 540 items, 311 abilities, all 25 natures and 2,222 aliases into these records. Unavailable and banned records remain identifiable. The 46,803 learnset rows pair a format-permitted move with an eligible species that passes the upstream individual move-source and starting-form checks. The generator probes the validator for starting forms determined by a held item, ability or move. For example, Wellspring Mask makes an Ogerpon set start as Ogerpon-Wellspring. The import preview identifies each such change before confirmation. The learnset checks use the default level and leave complete-set compatibility, transfer restrictions and event conditions to full validation. Type reference tests cover the 324 ordinary attacking/defending pairs. Stellar is a Tera option.

The extraction excludes custom and Create-A-Pokémon entries, future records, invalid reference targets and in-battle forms as starting slots. A move with variable base power or no numeric accuracy has a nullable value. Status, fixed damage, OHKO, variable typing and special-case attacks outside the analysis model do not grant ordinary coverage. The 18-type matrix uses base typing.

## Species picker

The generator writes the IDs of cosmetic forms and members of Showdown’s NFE and LC tiers to `species-picker.json`. This resource controls discovery independently of the catalog’s content revision, validation and exchange. A species with an evolution can still have a regular tier. For example, Chansey and Porygon2 stay visible.

For the pinned snapshot, `check.py` compares sorted IDs with fingerprints of the [Showdown client’s teambuilder table](https://github.com/smogon/pokemon-showdown-client/blob/ff6bfb926cc2b8a576300ce286fad4ef7f34aa8b/build-tools/build-indexes#L615-L648). When updating the snapshot, take string IDs from `BattleTeambuilderTable.tiers` from `formatSlices.OU` to `formatSlices.NFE` (455), then from OU through the end (791). Omit section headers and Gigantamax entries. Hash the sorted IDs with a newline after each ID. The remaining 51 eligible cosmetics bring the expanded Builder picker to 842. With the eligibility filter off, the counts are 994 and 1,419.

## Authoring and validation

Schema 2 adds base move priority, named strategies and partner and drawback notes. The TSV header identifies each column. Leave IVs blank for all 31 or use entries such as `0 Atk / 0 Spe`. Each strategy ID describes the build’s job within its national number. Keep an ID stable for edits that preserve the same strategy. Distinct IDs need distinct tactical roles or move and item plans.

Validate a draft file separately before replacing the bundled data.

```sh
node Tools/Catalog/extract.cjs .upstream/pokemon-showdown .build/staging.json --sets-only Tools/Catalog/sets.tsv
```

Inspect the JSON quarantine for rejected lines, original inputs and reasons. The release packager refuses unresolved entries. The extractor checks stat ranges before import, runs full individual Gen 9 OU validation, and rejects duplicates by effective battle form, moves, item, ability, nature, level, EVs, IVs and Tera. Move order is ignored only for duplicate detection and preserved for exchange. Run the repository exchange check after packaging to validate each Swift export.

## Coverage

Run `python3 Tools/Catalog/coverage.py` for the distribution of primary jobs, missing categories, duplicate entries and original IDs. The release check requires 120 distinct builds, 60 national numbers, 30 numbers with different reviewed strategies and move selections, the original 24 IDs, and no unresolved rejections. Forms with the same national number contribute just once to species breadth. The 36-build pilot was followed by four staged batches of 22. The TSV holds original guidance for each, including the reason to choose it, suitable partners and a cost.

For example, Rotom-Wash’s physical pivot uses burns and Pain Split to support repeated entries. The scarf variant trades both tools for Speed and Trick. Excadrill’s Mold Breaker set handles hazards and hits Levitate users, while its Sand Rush variant spends those turns boosting Attack and sweeping in sand. Iron Crown and Raging Bolt use the 20 Attack IVs required by their events.

Primary jobs express intended use. An attacker may also pivot, set weather or carry a priority move. The app filters by both the primary job and the core’s evidence for equipped moves and abilities. Run `swift test --filter DomainTests.testReleaseBuildsAreUsableAndSupplyAllSupportedRoles` for per-role counts and local validation of every record. Each supported mechanical role must have a provider. A conditional role still requires its stated conditions. Neither frequency nor usage is inferred from this curated pool.

## Integrity and test data

`Tools/Catalog/package.py` builds the application snapshot and a small separate database restricted to test species. Its fixture metadata marks it incomplete. `Tools/Catalog/check.py` verifies the manifest, checksums, references, learnset joins, release size and source revision. Running the following command against the test resource must fail.

```sh
python3 Tools/Catalog/check.py --db Tests/PokelyticsCoreTests/Fixtures/fixture.sqlite
```

## Sources and notices

Reference data and English effect descriptions derive from the Pokémon Showdown server. Its MIT terms and attribution are bundled in `Sources/PokelyticsCore/Resources/Showdown-LICENSE.txt`. All competitive sets in `sets.tsv` were authored for this application. The app uses original vector type icons. Pokémon and related names belong to their respective owners. [Pinned upstream source and license](https://github.com/smogon/pokemon-showdown/tree/24c80eefdadc02bbcac1d3a3e69c9f89dad244f7)

## Offline sprites

[Smogon and Pokémon Showdown sprite sources](https://github.com/smogon/sprites/tree/9519e66d5cf998fe4453144cf5119c28113234a2) supply the Pokémon artwork. The [upstream notice](https://github.com/smogon/sprites#license) distinguishes its MIT-licensed code from artwork owned by Nintendo, Game Freak and The Pokémon Company. Confirm the necessary artwork permissions before public distribution.

`App/Sprites.sqlite` has 3,040 transparent WebP images, each at most 192 pixels on its longest side. All 1,419 form IDs have regular and shiny entries. Another 101 have separate female artwork in both palettes. The keys use the exact form ID with independent flags for gender and palette. The source paths are recorded per image. Some forms share the same appearance in the source, including Totem variants. Previews represent appearance only and do not imply that a particular shiny or form is obtainable.

[The compiler](sprites.cjs) reads the Gen 9 previews for 1,411 forms. It uses the matching Champions entry for Greninja-Bond, the HeartGold and SoulSilver sprite for Spiky-eared Pichu, and a static frame from each of six costume Pikachu models. It verifies each input against the pinned Git tree. The app reads the resulting file separately so artwork updates leave saved teams and the battle catalog fingerprint intact.

[The item compiler](items.cjs) packages 540 PNGs by exact catalog ID in `App/HeldItems.json`. Of those, 523 match the pinned [item miniatures](https://github.com/smogon/sprites/tree/9519e66d5cf998fe4453144cf5119c28113234a2/src/minisprites/items) directly. Stick and Leek share the same image. [Original artwork](legacy-items.cjs) covers 16 older items missing from the source. The editor continues to restrict its choices to eligible items. Known restricted items still display when imported.

The committed pack works without a checkout or compiler dependency. To rebuild it, run these commands from the project root with Node 24 and npm. Start with a fresh `.upstream/sprites` directory or reuse the matching checkout.

```sh
git clone --no-checkout --filter=blob:none https://github.com/smogon/sprites.git .upstream/sprites
git -C .upstream/sprites sparse-checkout set --no-cone '/README.md' '/src/README.md' '/src/previews/gen9/*' '/src/minisprites/items/*' '/src/models/spikachu-o*.gif' '/src/sprites/gen4/spichu-ospiky_eared-gh*.png' '/src/champions/sgreninja-obond*.png'
git -C .upstream/sprites checkout --detach 9519e66d5cf998fe4453144cf5119c28113234a2
npm install --prefix .build/sprite-tools --no-save --ignore-scripts sharp@0.34.5
NODE_PATH="$PWD/.build/sprite-tools/node_modules" node Tools/Catalog/sprites.cjs
NODE_PATH="$PWD/.build/sprite-tools/node_modules" node Tools/Catalog/items.cjs
python3 Tools/Catalog/check.py
```

The release check verifies the item IDs and the SHA-256 of the item pack. It compares form IDs with the catalog and verifies the logical checksum over the source paths, variants and encoded images. Review the new images and source changes before updating the expected checksum if you deliberately change the compiler or source revision.
