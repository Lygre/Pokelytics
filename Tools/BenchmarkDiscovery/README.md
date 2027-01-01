# Pokélytics benchmark discovery · v1

Local Gen 9 OU singles tests for the recommendation and completion APIs. The accepted comparison is the supplied structural-v1 domain and Standard profile v1. The [protocol](protocol.md) predates the held-out rankings. The original report and run index are local artifacts under `Docs/BenchmarkDiscovery/`. See [Rebuild the local report](#rebuild-the-local-report) for instructions.

## Replay offline

Use the repository containing `Fixtures/SmogonCores/index.json`, its 36 texts, the catalog database and the shared core journey tests. Use macOS 14+ with full Xcode and Swift 6, SwiftData, SQLite and its CLI, Node and Python 3.9+. This run used Swift 6.2.4 on Intel macOS 15, Node 24.24.0 and system Python 3.9.6. The matching Showdown revision must already be built at `.upstream/pokemon-showdown`. The kit must be extracted beside the repository as `../Pokelytics_Reference_Kit` or identified by an absolute `POKELYTICS_KIT`. No network, credentials or cloud store are used.

From the repository root, run the full benchmark with one command.

```sh
Tools/BenchmarkDiscovery/replay.sh
```

Each run prints a fresh directory inside `.build/discovery-v1`. Run the modes serially because they share compiled tools. They leave the kit, existing fixtures, project, source tree, CI and accepted baseline alone. The checks run against the current working copy, including uncommitted changes. Every input that affects numerical evaluation is checked before and after the run. UI helper changes get a separate contextual log.

| Mode | Suggested use | Work |
|---|---|---|
| `quick` | Pull request | All input checks and validator controls, the 12-case pilot plus three controls, both small reproducers, named save/reopen and copied-result failures |
| `full` or no argument | Slower regression | All 36 controls before production, 36 journeys, probes, 100 adversarial cases, six held-out cases, both reproducers and the full baseline |
| `twice` | Determinism check | Two full runs in fresh directories and a canonical comparison |
| `discover` | Reproduce the reductions | Full run plus deterministic chunk and single deletions. Stores the reduced pools and observed search data |
| `timing` | Separate Release measurements | Full run plus one warm-up and three matched trials per method on five cases |

Proposed jobs on a prepared macOS worker, with no CI change made here.

```sh
swift test
Tools/BenchmarkDiscovery/replay.sh quick
# Scheduled or manual checks
swift test -c release
Tools/BenchmarkDiscovery/replay.sh twice
Tools/BenchmarkDiscovery/replay.sh discover
Tools/BenchmarkDiscovery/replay.sh timing
```

Additional independent checks used during the pilot follow. Only the supplied Python reproduction needs NumPy.

```sh
K="${POKELYTICS_KIT:-../Pokelytics_Reference_Kit}"
python3 -B "$K/reference.py" Sources/PokelyticsCore/Resources/catalog.sqlite --check
node Tools/check-smogon-cores.cjs --fixture
node --test Tools/check-smogon-cores.test.cjs
POKELYTICS_BENCHMARK_RUNS=1 swift run -c release RecommendationBenchmark --lookahead
POKELYTICS_BENCHMARK_RUNS=1 swift run -c release RecommendationBenchmark --adaptive
```

## Read the evidence

* `audit.py` checks the pinned Gen 9 OU revision, the database's logical content digest, text bodies, metadata, A/B identities, source grouping and kit checksums. It records the two Ting-Lu move differences. It never edits the originating files. A change in UI helpers during replay is reported separately. Check those before using UI evidence.
* `compile.sh` links the real SwiftPM Release objects into a separate executable. `Common.swift` checks the imported sets field by field. `Exact.swift` uses increasing-index combinations, National Dex uniqueness and independent type masks. It does not use ranking, frontiers, search pruning or a production shortlist. Tails under sixth-slot requirements must admit at least one valid assignment.
* The independent score subtracts four times summed risk. Each type incurs two risk units per weakness after the first, one per fourfold weakness, and the missing answers up to the smaller of two or the weakness count. Each target type gives 4 Q for the first super-effective attacker, 1 for a second and 1 for super-effective STAB. First hazard and removal providers earn 12 and 16 Q respectively. Species-only rows use defense only. All gains subtract the original draft's value.
* `Controls.swift` solves before loading the expected result. It checks every forced score, witness, tie and provider and compares expanded teams with `TeamScorer.compare`. `Production.swift` calls the real search engines with the draft and goals. No expected winner seeds their searches. `Planning.swift` checks visible groups, ungrouped builds, proposals, rankings, tied frontier identities and supported axes. For You has a uniform prior with zero answers and no pins. Missing evidence suppresses personalization.
* `Actions.swift` follows the first Builder row, then independently follows the fixture strategy. Finish runs at four and five for both variants. It also checks the exact single-swap action set plus keep, with a second view preserving the imported core and goal. `Probes.swift` tests goal interpretations, the copied Hydrapple draft, Speed, impossible goals and explicit cancellation. `Storage/Library.swift` opens a local, isolated instance of the real SwiftData store in two processes, with a different active draft.
* `generate.py` seeds distinct scenarios from the build IDs. `Discovery.swift` exercises approved input changes, incomplete evidence, reversals and bounded and exact search. `Shrink.swift` seeks one-deletion minimal inputs. `Replay.swift` re-evaluates frozen inputs even if the original miss disappears. `validate.cjs` checks actual serialized teams in Showdown, selected identities, ordered moves, form policy, Speed and second-setter availability.
* `verify.py` checks the preselected cases, classifications and copied-result mutations. A correctness failure or invalid comparison stops the run. A new loss of feasibility or increased gap exits 2 with `review.json`. Improvements and changed but score-equivalent behavior are review entries. Tied optima are equivalent for recovery. Input identities and exact tie sets remain checked. Neither baseline file is written during replay.
* `equality.py` hashes canonical JSON results. It excludes logs, time measurements, disk store bytes, runtime handles and host metadata. `inputs.json` sits outside the result ledger. The archived observations in `baseline-v1.json` are descriptive. `reduced-v1.json` fixes two smaller input pools and previous gaps. Review changes manually before accepting any successor.

## Rebuild the local report

Pass the directory printed by `twice` and the `a` subdirectories printed by `discover` and `timing`. Use a fresh destination. The final command below is an example with shell variables for the three printed paths.

```sh
Tools/BenchmarkDiscovery/Report/assemble.sh "$TWICE" "$DISCOVERY/a" "$TIMING/a" .build/discovery-v1/report-copy
```

The v1 report verifies the specific case counts and outcomes in this pilot. It declines to package a changed baseline or silently relabel a different result as v1. All report scripts are separate from the benchmark. `trace.sh` adds a logging statement to a temporary copy of the retention loop and checks every observed score, selected sequence, effort count and row count against the unmodified run. `trace.py` intersects each stage with all legal prefixes of every tied optimum. A fifth argument to `assemble.sh` can reuse that diagnostic build's `trace.ndjson`. The actual production results remain authoritative. `fixture.sh` repeats the XCTest application order. `extended.cjs` independently reconstructs the forced witnesses and swap actions with the authored TSV. `check.py` verifies the derived tables, named A/B edits and local links.

To exercise the failure classifications through the real verification command with isolated copies of a completed quick run, use `python3 -B Tools/BenchmarkDiscovery/Report/gates.py "$QUICK/a" .build/discovery-v1/gates-copy.json`. Choose an unused output name. The test confirms that the source records and accepted baseline remain unchanged.

`Report/ui.cjs` optionally rechecks a concurrent task’s already exported attachments, writing only to a new path supplied as its argument. Its timestamped observations are outside equality. A requested feature label alone proves no UI interaction. The pilot does not launch devices or change their running tests.
