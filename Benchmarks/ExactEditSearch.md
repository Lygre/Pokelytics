# How well does Keep My Six find the best local edit plans?

The default search missed a complete plan on **5 of 46 feasible held-out requests** in this synthetic workload. Quick solved 19 and Deep rescued another 22. Two small controlled examples expose different causes of a miss. A third shows that the beam can find many complete plans and still miss every top-five choice.

These results apply to the local Gen 9 OU catalog, edit vocabulary and comparator. They say nothing about global legality, battle outcomes or how a player would rank teams. All policies beyond the baseline are opt-in benchmark experiments. The app's budget and UI are unchanged.

## Reproduce the measurements

From the repository root, use the SwiftPM executable. The existing modes retain Add, Swap, edit, planning and preference workloads. Only the new subcommands write experiment records. The compact run checks the three controlled examples plus a pair that only Quick should return.

```sh
swift test --jobs 4
POKELYTICS_BENCHMARK_RUNS=1 swift run -c release RecommendationBenchmark
POKELYTICS_BENCHMARK_RUNS=1 swift run -c release RecommendationBenchmark --lookahead
POKELYTICS_BENCHMARK_RUNS=1 swift run -c release RecommendationBenchmark --adaptive

swift run -c release RecommendationBenchmark quality --suite compact --output .build/editbench/compact
swift run -c release RecommendationBenchmark quality --suite anchors --seed 19122026 --output .build/editbench/anchors
swift run -c release RecommendationBenchmark replay --manifest .build/editbench/anchors/manifest.json --output .build/editbench/replay
cmp .build/editbench/anchors/quality.jsonl .build/editbench/replay/quality.jsonl

swift run -c release RecommendationBenchmark quality --suite generated --seed 19122026 --cases 240 --max-leaves 50000 --output .build/editbench/generated
swift run -c release RecommendationBenchmark replay --manifest .build/editbench/generated/manifest.json --only generated-120,generated-240 --max-leaves 120000 --output .build/editbench/broad

POKELYTICS_BENCHMARK_RUNS=30 swift run -c release RecommendationBenchmark timing --suite finalists --seed 19122026 --output .build/editbench/timing
POKELYTICS_BENCHMARK_RUNS=100 swift run -c release RecommendationBenchmark timing --suite finalists --seed 19122026 --output .build/editbench/tail
```

The recorded build used four SwiftPM jobs. All generated output belongs under the ignored `.build` directory. Use the manifest in a failure record with `replay --manifest` for a single request and policy. Optional `--only` selects comma-separated IDs. Raising `--max-leaves` changes the reference proof budget only. Replay reads the saved requests and policies without resampling. A checksum mismatch fails closed.

### What the files mean

| File | Contents |
|---|---|
| `manifest.json` | Versioned fixtures, exact input sets, zero-based field protections, fixed identities, contexts, resolved pools, ordered constraints, template restrictions, per-request policy schedule and SHA-256 checksums |
| `environment.json` | Host, OS, CPU, Swift, configuration, Git revision, tracked change flag, cold catalog load in ms, manifest SHA-256 and selected environment variables |
| `reference.jsonl` | Separate reference times in seconds, traversal proof, counts or observations, both best-five lists and winner provenance. D=4 reruns the solver for each policy |
| `quality.jsonl`, `quality.sha256` | One semantic record per request and policy, including raw section order, analytical union, work, bounds, losses and cut attribution. No clocks or host metadata |
| `trace.jsonl` | Quick trace once per request and Deep trace per policy. Accepted tuples precede the display cut. First and best are one-based evaluation numbers. Within-member and cross-member counters use separate units |
| `summary.csv` | Split, stratum, depth, scope and policy totals for quality, or excluded first trial, warm trial and hit counts and nearest-rank percentiles for timing. Blank means unavailable |
| `failures.jsonl`, `failures/` | One-request, one-policy replay manifests for each correctness failure and representative missing-winner causes per stratum. A correctness error fails the run. Every missing winner has its diagnosis in the quality rows |
| `trials.jsonl`, `cancellation.jsonl`, `memory.jsonl` | Untraced release samples, cancellation after real composition work, and isolated process high-water marks in KiB. Each memory worker writes its own subdirectory |

The input format preserves meaningful order, sorts unordered collections and excludes ephemeral request UUIDs. The candidate checksum covers filtered templates, relevant records, learnsets, aliases and restrictions even when a catalog copy retains the same revision. SHA-256 uses CryptoKit when available and Python 3's standard library otherwise. SplitMix64 uses wrapping 64-bit arithmetic and rejects the incomplete interval before taking a bounded remainder. Sorted populations and seeded Fisher–Yates shuffles make draws independent of hash iteration order.

## Reference and production scopes

1. The small Cartesian reference starts from hand-entered **final sets** including unchanged. It bypasses the generator and the production ranker. The bounded fourth-move tests compare admissible sets before consulting the existing test-only oracle.
2. The generated reference includes each legal atom after the configured Speed guard, including indivisible template bundles of any field count. It extends one-field choices in strictly increasing field order through D=3. It validates each projection independently and preserves extension routes when a product duplicates a bundle. A D=4 experiment has a different solution space.
3. Each changed leaf gets full local validation, a fresh contextual team report, strict improvement and zero hard-constraint gaps. The reference counts distinct providers, uses upper bounds for weaknesses, and reverses strict Speed comparisons in Trick Room. It scores the joint roster, removing lost base roles and adding lost contextual roles exactly once. It minimizes gap, edited members, corrected losses, fields, negative quarter-points and canonical key, in that order.
4. The optional suffix bound uses provider vectors from full single-member substitutions and verifies their additivity. It prunes only when optimistic suffix contributions cannot improve the primary gap or satisfy a constraint. Each retained leaf checks predictions against the full report. The raw product includes unchanged. Visited leaves exclude unchanged and pruned subtrees.
5. The default candidate cap is 100,000 attempted projections and compositions. The default leaf cap is 50,000. A stopped search can prove feasibility with a witness. It cannot certify counts, ranks, partials or top five. Without a witness its status is unknown. Incomplete candidate domains cannot validate returned membership and are excluded from comparisons. Already-met primary goals report any unmet secondary constraints separately.

Quick evaluates all eligible singles and bundles and pairs among each member's first 12 shortlisted choices. Deep excludes **every examined Quick single and pair**, including rejected and undisplayed plans. A changed prefix is evaluated immediately with the remaining roster unchanged. The benchmark validates returned plans via `EditSearch.proposedTeam`, compares full evidence and raw order, and checks the accepted tuples against the examined part of each exhausted reference in both directions.

The app retains **Quick** and **Deep alternatives** separately. Quick is measured against the whole domain and incremental Deep against the domain minus Quick's examined keys. The third scope is a deduplicated reranking of the two returned sections for analysis only. A scope shows partials only when it has no complete result. The favorite regression applies the same all-field protection as `KeepRosterView` and verifies the original member on every returned plan.

### Budgets and metrics

The default states, per-field values, independent fields, per-member builds and beam width are 25,000 / 8 / 3 / 24 / 64. For S states the within-member allowance is `S - min(10000, 2 * floor(S/5))` with unused work rolling forward. For m members and b choices including unchanged, the cross bound sums `b * min(beam, b^i)` over i from 0 through m−1 with saturating arithmetic. Six members give 7,050 cross attempts and at most 22,050 composed states. This bound excludes atom generation, evaluation, sorting and report construction. A local allocation or shortlist can bind far earlier.

For a certified nonempty reference, k is the smaller of five and the complete count. Recall uses the intersection with the exact k IDs divided by k. Ordered match requires the exact list. nDCG gives rank r ≤ k a gain of k+1−r at position i discounted by log₂(i+1), with both indices one-based. Missing slots score zero. A miss has no objective regret. A quarter-point difference is meaningful only after matching all earlier components. The tie-aware winner ignores the canonical key. Boundary ties count additional plans tied with the last ideal slot. Complete-plan coverage counts distinct accepted keys before display truncation.

The CSV pairs each policy with baseline on identical base requests. Differences are policy minus baseline. The approximate 95% intervals use the paired mean ± 1.96 sample standard errors within generated strata. Singletons and constructed stress cases have no interval. These are descriptive intervals for this generator, with small strata and multiple exploratory comparisons. Work is evaluated plans for Quick and composed states for Deep and the union, whose Quick work is constant across policies. A Pareto flag compares higher mean nDCG and lower mean work only among policies covering the same IDs. Work and wall-clock latency are reported separately.

The D=3 grid varies one cap at a time, including the baseline, across beam 16/32/64/96/128, states 5,000/10,000/25,000/50,000, per-member 12/24/32/48/64 and per-field 2/4/8/12. It adds boundary probes, paired changes, separate frontier and final widths, five final slots for fully satisfying solo options, and five frontier slots for promising extendible Speed combinations. The latter two together are called `reservations`. Only SwiftPM benchmark code defines those policies.


## Measured results on 20 December 2026

The existing origin was `Lygre/Pokelytics-Rebuild`. Its live adaptive tip matched the reviewed `e1a911da400fa0cb6359ca012518c58aefc9d464`. Measurements used benchmark commit `21b6f9b60f7af745a9753416c3e68ee24916da80`, Swift 6.4.4, Apple M1 Mac mini (Macmini9,1, eight CPUs), macOS 27.3 (26C60), SwiftPM Release. The catalog source was `24c80eefdadc02bbcac1d3a3e69c9f89dad244f7`, content `10a37449d4ee78445987a9139a31455fb5e2841540e65c7b2ca639a20914d775`, analysis `gen9ou-context-1` and scoring profile v1.

### Historical predictions and observed Swift behavior

The supplied Python model targeted `afe8ee3033d315cbb89728badb49537a9976dade`. The adaptive branch added planning and preference logic, and extracted scoring helpers with unchanged formulas. The edit search, catalog and chart inputs used here did not drift. The historical catalog and chart Git blobs matched `d65b7318945f34d9d7ee9c44eafa905c742e0e13` and `d25eeb421e1dcb9245d81d242b7add24a71d085a`. An independent execution of the supplied script under Python 3.12.16 reproduced the supplied JSON byte for byte. Neither the script nor its output is a Swift dependency.

The two Swift references agreed on the actual sets, complete results, partials and order. All **28** predicted trial rows matched observed Swift work, displayed ranks, recall, nDCG rounded to six places, points, regret, and retained or visited counts. Full Swift IDs include resolved species, zero-based field indices, six three-digit EV values in stat order where applicable, and the fixed UUID. An empty item value removes the item. Edit keys sort before joining with `;`.

| Controlled case | Raw including unchanged | Complete | Best quarter-points | Baseline reached | Shown exact ranks | Composed |
|---|---:|---:|---:|---:|---|---:|
| Iron Treads, three roles | 73 | 24 | +31 | 0 | None | 127 |
| Dragonite, Speed > 420 | 558 | 4 | 0 | 0 | None | 165 |
| Three Grass attackers | 210 | 84 | +32 | 62 | 15–19 | 240 |

- **Iron Treads.** Both validated templates require a move outside the pool. The depth-two frontier keeps 24 of 36 products, dropping the route to rank 1. Sixteen other complete triples are built. The final list of 24 builds retains none. A final width of 64 alone retrieves ranks 3, 4, 7, 8 and 9. Reserving five complete slots does the same in 127 attempts. Raising only the frontier cannot fix the final cut. With both widths at 28 the search still misses, at 29 it shows rank 3, at 48 it reaches 20/24 and shows 1–5. Twelve complete plans score +31 and twelve score +25.
- **Dragonite.** The depth-two frontier keeps 24 of 70 and no surviving extension reaches Speed 426. All four exact answers combine Choice Scarf, 252 Atk / 4 SpD / 252 Spe and Hasty, Jolly, Naive or Timid. With final width 24, increasing only the frontier to 64 or reserving five promising Speed prefixes recovers all four. The reservation uses 150 composed states. Per-field 2 recovers two, while 4, 8 and 12 recover none at width 24. Per-field 8 with both widths at 64 recovers all four.
- **Beam.** No field combinations are needed. At member two, the default beam drops 41 of 105 prefixes, including the path to Ice Punch. The best shown score is +20, losing 12 quarter-points. Fourteen plans tie at +32. Widths 16, 32, 64 and 72 all return ranks 15–19. Width 73 shows 1, 15, 16, 17, 18 (nDCG 0.486764). Width 77 restores the exact five. Widths 96 and 128 reach all 84. At beam 64, narrowing the member list to 12 lets two Ice Punch prefixes survive, returning ranks 1, 2, 15, 16 and 17.
- **Domain boundary.** Adding the singleton Fire Punch pool and Corviknight constraint leaves zero complete plans among 252 D=3 assignments. D=4 has four among 300. The D=4 search recovers all four. The D=3 result follows from the independent field limit.
- **Duplicate prefix.** On the overlap fixture, widening to 32 values and 512 member builds retains all 175 built options yet reaches only 33/37 complete plans. The Ice Spinner + Boots product duplicates an atomic template. Production skips extending that prefix with four Speed natures. The independent solver deduplicates the resulting roster while continuing the product route. The ordinary top five happen to be correct despite the coverage gap.

Across the **42 D=3 stress requests**, 36 are feasible, five have no complete plan, and one is already met with a secondary gap. The extra D=4 comparison is separate. Quick alone misses 13/36. Incremental Deep misses 2/24 feasible residuals and rescues 11 Quick misses. The combined list misses 2/36, matches the exact winner and ordered top five on 33/36, and reaches 243/330 complete plans. The two infeasible requests with valid partials both have the correct best partial. All six legacy pools recover their 30 ordered slots. The Quick-only pair is a success with empty Deep alternatives. The five-state relay stops at the global cap, while the five-state mixed case loses its best route at the local allocation but returns rank 4.


### Generated requests

The generator samples distinct unordered rosters from sorted validated builds before running either search. It conditions on the availability of suitable moves, roles or alternative Speed spreads. Five ordinary strata rotate with one holdout round in five. Every 120th request uses three 48-move pools, alternating between splits. At seed 19122026, 190 training and 50 held-out requests had 240 distinct base rosters. The constructed anchors never enter these estimates.

**Proof limits.** The 50,000-leaf run exhausted 238/240 references. The other two had witnesses but unknown total counts and ranks. Each has 49³ = 117,649 assignments. Replaying the two frozen requests with a 120,000-leaf limit exhausted both, with 11,617 complete plans on training request 120 and 18,289 on holdout request 240. Returned sections and discovery counts were identical at the two proof limits. The tables below replace only those two rows per policy with the separate replay evidence.

| Split and scope | Misses / feasible | Exact winner | Winner ignoring key | Exact order | Recall | nDCG | Complete plans reached |
|---|---:|---:|---:|---:|---:|---:|---:|
| Train, Quick | 110/186 | 76/186 | 76/186 | 76/186 | .409 | .409 | 449/13,531 |
| Train, incremental Deep | 22/111 | 87/111 | 88/111 | 75/111 | .738 | .766 | 2,289/13,082 |
| Train, union | 22/186 | 163/186 | 164/186 | 151/186 | .846 | .863 | 2,738/13,531 |
| Holdout, Quick | 27/46 | 19/46 | 19/46 | 19/46 | .413 | .413 | 258/18,783 |
| Holdout, incremental Deep | 5/28 | 21/28 | 22/28 | 17/28 | .711 | .738 | 1,715/18,525 |
| Holdout, union | 5/46 | 40/46 | 41/46 | 36/46 | .846 | .862 | 1,973/18,783 |

Deep rescued 88/110 training misses and 22/27 held-out misses. Four requests in each split had no complete solution. Three of the four held-out cases had a valid partial, and all three returned the best partial. No training case in that group admitted a partial. The broad workloads dominate the plan counts. Without the broad holdout, the union reached 280/494 complete plans. Equal-request metrics give every feasible request equal weight.

**Where baseline loses a winner.** Among held-out Speed cases it missed three of eight feasible requests at the depth-two frontier. It missed two of ten role requests at the final member cut. A third role request (214) returned ranks 2, 4, 5 and 6. Its first plan tied the winner on every numeric objective and differed only by key. Across the 41 held-out successes the quarter-point regret was zero. The five misses have undefined regret. Expanding the state cap alone changed no baseline answers on the generated grid. The failures occur long before the default state ceiling.

| Held-out union policy | Misses / feasible | Winner | Ordered | nDCG | Complete plans reached | Mean Deep combinations over 50 |
|---|---:|---:|---:|---:|---:|---:|
| Baseline | 5/46 | 40/46 | 36/46 | .862 | 1,973/18,783 | 181.32 |
| Two values per field | 7/46 | 38/46 | 30/46 | .806 | 1,939/18,783 | 159.34 |
| Five slots for satisfying options and Speed prefixes | 0/46 | 45/46 | 41/46 | .971 | 2,001/18,783 | 181.04 |
| Same reservations and beam 96 | 0/46 | 45/46 | 41/46 | .971 | 2,769/18,783 | 213.68 |
| Member width 64 | 0/46 | 46/46 | 46/46 | 1.000 | 3,706/18,783 | 276.66 |
| Member width 64 and beam 96 | 0/46 | 46/46 | 46/46 | 1.000 | 5,242/18,783 | 324.66 |

The paired nDCG change for reservations was +.399 (approximate 95% interval +.052 to +.747, eight feasible Speed requests) and +.178 (−.057 to +.413, ten role requests). For member width 64 with beam 96 the same changes were +.399 and +.313 (+.071 to +.555 on roles). All four other strata already had perfect baseline union nDCG. Reservations and the wider pair of caps each recovered every baseline success. The two-value probe lost five previously correct canonical winners on holdout despite helping the controlled Dragonite.

The wider pair of caps matched all 36 feasible D=3 stress lists in order. The reservations alone matched 34/36. Both strategies missed some feasible plans before display. In particular, even the wider pair reached only 4,837/18,289 plans on the broad holdout. Widening a budget cannot fix a duplicated template prefix or add a fourth independent field to D=3.

### Desktop latency and work

The untraced release screen used 30 warm trials. The separate tail run used 100, each after one excluded first sample per workload and policy. The seeded block schedule interleaves policies. The first five generated training requests represent wide single, wide pair, trio, roles and Speed in that order. The timing manifest SHA-256 was `940575320e76b8d552c18582502faf1d48647b2ec5196f9149586a26a2af771e`. Cold SQLite load took 60.51 ms in the screen and 60.83 ms in the tail run.

The table shows **median / p95 in ms** from the 100 warm trials. Each search row times fresh Quick followed by Deep in one interval. The cancellation probe uses the original unrestricted six after at least 128 compositions. Every policy cancelled in 100/100 warm attempts.

| Workload | Baseline | Reservations | Member 64, beam 96 | Reservations, beam 96 |
|---|---:|---:|---:|---:|
| Iron Treads | 6.59 / 6.82 | 7.46 / 7.66 | 8.49 / 8.71 | 7.45 / 7.65 |
| Dragonite | 9.96 / 10.15 | 9.66 / 9.88 | 13.22 / 13.71 | 9.67 / 9.85 |
| Beam | 10.13 / 10.30 | 10.14 / 10.28 | 10.99 / 11.13 | 10.99 / 11.15 |
| Mixed fields and members | 10.59 / 10.76 | 10.62 / 10.86 | 10.61 / 10.77 | 10.62 / 10.80 |
| Wide single | 4.49 / 4.63 | 4.49 / 4.57 | 4.49 / 4.59 | 4.49 / 4.58 |
| Wide pair | 7.68 / 7.81 | 7.69 / 7.86 | 7.68 / 7.80 | 7.68 / 7.83 |
| Trio | 16.81 / 17.06 | 16.84 / 17.12 | 19.35 / 19.61 | 19.34 / 19.61 |
| Roles | 3.78 / 3.90 | 3.81 / 3.98 | 3.74 / 3.88 | 3.81 / 3.97 |
| Speed | 7.84 / 8.07 | 7.87 / 8.06 | 9.50 / 9.76 | 7.88 / 8.12 |
| Cancellation | .315 / .331 | .316 / .343 | .315 / .336 | .315 / .331 |
| Isolated worker peak RSS in KiB | 26,944 | 27,920 | 28,320 | 27,952 |

For baseline Iron Treads the first paired run took 7.51 ms. Warm Quick returned at 1.09 / 1.12 ms and incremental Deep at 5.51 / 5.67 ms. Neither discovered a complete plan in any of 100 trials. With reservations Deep discovered one in 100/100 trials at 5.48 / 5.69 ms and returned at 6.37 / 6.60 ms. On the wide pair, baseline Quick discovered a complete plan in 100/100 trials at 1.70 / 1.76 ms. Deep had zero complete discoveries. Discovery is conditional on a hit and precedes section publication. The CSV gives all excluded first runs and section-level denominators. Isolated memory workers ran one excluded and one warm block each. The high-water marks include process setup. Differences of a few hundred KiB are inconclusive.

Independent checks matched section IDs and work to the quality run for all 4,752 timed rows including the excluded blocks, and recomputed every reported percentile. Exact reference elapsed times in the proof files are diagnostic only. Some quality collection overlapped the unsigned build. The release timing processes ran separately after the builds and tests.

**Decision.** Keep the shipped policy unchanged. The paired evidence shows where additional width or reservations help, and where the extra work buys no ordered improvement. The small synthetic holdout, remaining coverage blind spots and unavailable physical devices leave a production choice open. No signed iPhone or iPad was reachable for the existing Quick, Deep and cancellation checks. The desktop samples do not measure device publication or certify those goals.

### Verification

- The full Swift run passed 144 existing tests and 21 benchmark tests. The unsigned Release iOS Simulator build succeeded. Its dependency graph included the app, the Core product and target, resources and CSQLite. The benchmark support target was absent.
- The no-argument, lookahead and adaptive release modes passed one warm run each before and after the implementation. Their outputs matched after removing clocks and memory, including all search counters and the synthetic preference results. Each preference strategy made 3,072 predictions. Active accuracy remained .684, log loss .579 and regret .275. The unrestricted six still generated 1,582 Quick choices, evaluated 3,742 Quick plans, and composed 12,195 Deep states with 5,206 Deep evaluations.
- Across 982 anchor rows and 5,520 generated rows there were zero correctness failures. A separate process replayed the anchors with byte-identical manifest, quality JSONL, trace JSONL and summary CSV. A separate five-case generation reproduced the first five requests and all 115 associated quality rows. The reduced Iron Treads failure replay reproduced its original baseline record.
- The table lists SHA-256 digests from the command sequence above. The reference file has separate elapsed times and the environment file has host data, so neither enters the semantic quality digest.

| Suite | Manifest SHA-256 | Quality JSONL SHA-256 |
|---|---|---|
| Anchors | `4746f8389046891eccd9d5047f8d5ad03e452897aaca83963e3e64839c71e1e1` | `22d28cc2e5504a2f56c4241db22558e626fbc5b6624cb3f92515584668d57660` |
| Generated at 50,000 leaves | `e19108427dc7a838f58a71d35cafacb675aca1a36a2c2020977323c29b815dcc` | `9aaf0cbcce2db49556785646e84dc2329f0da52fdba7b78aba7399bc24699587` |
| Two broad requests at 120,000 leaves | `ef2cfd7ab3e1f84df8b28fb96a5cdfa8107b9827c5895df2727d320d10c90cb6` | `2e64ccc640ff4d0ef0ea52a02e7b017de71e24b81421598aa764fa1607387003` |


### Code and review map

| Commit | Files and purpose |
|---|---|
| `9e0ae03` | `Package.swift`, Core `EditCandidates.swift`, support `Fixture.swift`, `Fixtures.swift`, `FixturesGenerated.swift`, `FixturesRegressions.swift`, `Reference.swift`, `ReferenceDomain.swift`, `ReferenceEvidence.swift` and `StableJSON.swift`. Tests in `FixturesTests.swift`, `ReferenceTests.swift` and a test-only relative link to `EditSearchOracle.swift`. |
| `fda2e1d` | Core `EditDiagnostics.swift`, `EditSearch.swift` and `DeepEditSearch.swift` provide observation and shortlist hooks. Support `Trace.swift` and `Experiments.swift` collect diagnostics and implement policies. Tests in `TraceTests.swift`. |
| `11a4e07` | `Sources/RecommendationBenchmark/Benchmark.swift` dispatches opt-in commands. Support `EditBench.swift`, `Records.swift`, `Quality.swift`, `Retrieval.swift`, `Summary.swift` and `Timing.swift` implement them. Tests in `ManifestTests.swift` and `RetrievalTests.swift`. |
| `21b6f9b` | Tightens catalog fingerprints, pairs only matching workloads, includes sampled timing cases and replays selected rows with a new leaf cap. |

Core lives under `Sources/PokelyticsCore`. The two new directories are `Sources/EditBenchmarkSupport` and `Tests/EditBenchmarkSupportTests`. The only documentation changes are this report and its link in the root README.
