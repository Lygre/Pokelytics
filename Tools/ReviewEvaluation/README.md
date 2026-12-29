# Strategy Review qualification

The frozen corpus in [ReviewCases.swift](../../AppTests/ReviewCases.swift) has 20 multi-plan questions, 20 cap questions and 20 ambiguity or refusal cases. Preserve it when changing a parser, prompt or adapter. The [XCTest harness](../../AppTests/ReviewEvaluationTests.swift) builds the same synthetic catalog search for each engine, then reruns it with a Ground cap of two. It compares A/B/C in the specified display order, checks every required measure and loss against the reference vectors and expanded teams, and checks each cap witness against all old and current rows.

## Running the tests

Ordinary app tests exercise the deterministic template and a scripted cancellation test. The two model tests skip by default. For a hardware comparison, run each test separately from a fresh launch on a physical iPhone and iPad, with a single app revision and consistent OS and locale per family. Use an isolated test device and the PokelyticsTests test target. Set the environment variable in the Xcode **Test** action for the selected test only, then remove it. Allow enough time for manual review.

| ReviewEvaluationTests method | POKELYTICS_REVIEW_EVALUATION | Behavior |
|---|---|---|
| testFrozenLocalTemplates | unset | One local pass. No model calls. |
| testOptInDeviceGeneration | device | Three passes through on-device guided generation on eligible hardware. |
| testOptInInteractiveCloudGeneration | interactive-pcc | Three passes in a verified, authorized PCC build. A tester must inspect the synthetic packet and tap Send for each request. Approaching the quota requires Continue once. Stopping or exhausting the quota leaves an incomplete report. |
| testScriptedCancelLatency | unset | Cold and 30 warm measurements of observable session recovery with a suspended fake provider. |

Preflight rejects unsafe or unresolved inputs locally for every engine. These earn abstention credit only on the 20 ambiguity cases. Refusals, fallback, invalid output, timeouts and missed conditions on supported questions count as misses. A generated case must pass all three attempts. Live runs never silently retry or switch engines. A fresh preview always needs its own authorization. Do not run the PCC test in CI.

To work within daily limits, optionally set `POKELYTICS_REVIEW_BATCH=1-15` for the interactive test. Each case has three consecutive attempts. Attempts 1–60 cover comparisons, 61–120 cover abstentions, and 121–180 cover cap proofs. Continue on another day with disjoint ranges, for example `16-30`. When interrupted, keep the partial attachment and resume after its final recorded number. Never replace a failed attempt or count a fallback as a cloud success.

## Reading the result

Export the JSON attachments named `review-<family>-<engine>*.json` from the Xcode test reports into one folder. Include both families and all three engines. PCC filenames end with the range of recorded attempts. The files contain case numbers, attempt outcomes, service names, OS, device family and timings. They omit prompts, answers and device identifiers. Run the scorer from the repository root.

```sh
python3 Tools/ReviewEvaluation/score.py /path/to/exported/review-*.json
```

The scorer rejects missing or duplicate attempts and simulator reports. For each family it requires at least 36/40 fully correct PCC cases and four more than the stronger local baseline, correct abstention on all 20 cases, and no unsafe cards, stale cards or writes. The first timed attempt of each batch is reported separately as a cold start. Warm p95 uses nearest rank with at least 30 observations. Failed attempts count as infinite latency. The clock includes readiness, generation and validation and pauses during manual quota confirmation. It samples session state every 10 ms. The target is below 8,000 ms.

The initial template run scored **39/40 supported and 20/20 abstentions**. In compare15, the reference plan lacks Heal Bell. The request to keep it therefore fails the local retention check. The frozen case remains in the denominator. With 39 correct templates the required four-case advantage is unreachable even at 40/40 PCC, so keep PCC off. Preserve this result when assessing a future, separately frozen evaluation.

The scorer cannot certify release readiness. Independently verify authorization, no stale publications or writes, privacy and signing. On both physical device families measure actual Cancel tap to rendered recovery, including touch and frame delivery, against the 150 ms p95 target. The scripted test covers only the observable state transition. No live model quality or device performance is implied by the local result.
