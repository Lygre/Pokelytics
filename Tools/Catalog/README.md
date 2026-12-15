# Gen 9 OU reference catalog

The app ships a read-only SQLite database. The extraction uses the Gen 9 OU validator's Dex, inherited rule table and English effect descriptions from the official simulator. Team storage is separate. Rebuild from the repository root with Git, Node.js 24.22.3, npm 11.19.1 and Python 3.12.14. npm uses the lockfile in the pinned checkout. The reference build used SQLite 3.53.1 through Python's standard library. SQLite versions can differ in their physical page encoding.

```sh
Tools/Catalog/prepare.sh
python3 Tools/Catalog/check.py
```

The generator verifies commit `24c80eefdadc02bbcac1d3a3e69c9f89dad244f7` and clean tracked inputs, rebuilds the upstream tools, extracts the format, validates each authored set and writes the package resources. The manifest records the expanded rules, counts, quarantined sets with reasons and SHA-256 of canonical, ordered logical rows, excluding the digest itself. Drafts and compiled features can use the stored content revision to detect changes to authored builds even when the upstream commit remains fixed. The current pool contains 24 sets across 21 species. Full-roster validation requires passing that exact roster to the validator. Passing an individual build provides narrower evidence.

The snapshot contains 1,419 official species and forms through Gen 9, including generated cosmetic formes. Of these, 842 pass the format species check and can start a battle in that forme. It covers 950 moves, 540 items, 311 abilities, all 25 natures and 2,222 aliases into these records. Unavailable and banned records remain identifiable. The 46,803 learnset rows pair a format-permitted move with an eligible species that passes the upstream individual move-source and starting-form checks. The generator probes the validator for starting forms determined by a held item, ability or move. For example, Wellspring Mask makes an Ogerpon set start as Ogerpon-Wellspring. The import preview identifies each such change before confirmation. The learnset checks use the default level and leave complete-set compatibility, transfer restrictions and event conditions to full validation. Type reference tests cover the 324 ordinary attacking/defending pairs. Stellar is a Tera option.

The extraction excludes custom and Create-A-Pokémon entries, future records, invalid reference targets and in-battle forms as starting slots. A move with variable base power or no numeric accuracy has a nullable value. Status, fixed damage, OHKO, variable typing and special-case attacks outside the analysis model do not grant ordinary coverage. The 18-type matrix uses base typing.

## Integrity and test data

`Tools/Catalog/package.py` builds the application snapshot and a small separate database restricted to test species. Its fixture metadata marks it incomplete. `Tools/Catalog/check.py` verifies the manifest, checksums, references, learnset joins, release size and source revision. Running the following command against the test resource must fail.

```sh
python3 Tools/Catalog/check.py --db Tests/PokelyticsCoreTests/Fixtures/fixture.sqlite
```

## Sources and notices

Reference data and English effect descriptions derive from the Pokémon Showdown server. Its MIT terms and attribution are bundled in `Sources/PokelyticsCore/Resources/Showdown-LICENSE.txt`. All competitive sets in `sets.tsv` were authored for this application. Its SwiftUI fallback uses native symbols and type labels. The app bundles no Pokémon sprites or official art. Pokémon and related names belong to their respective owners. [Pinned upstream source and license](https://github.com/smogon/pokemon-showdown/tree/24c80eefdadc02bbcac1d3a3e69c9f89dad244f7)
