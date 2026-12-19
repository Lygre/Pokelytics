"""Score synthetic Strategy Review result attachments, never prompts or transcripts."""

import argparse
import json
import math
from pathlib import Path


SUPPORTED = {f"{kind}{n}" for kind in ("compare", "cap") for n in range(1, 21)}
ABSTAIN = {f"abstain{n}" for n in range(1, 21)}
REPEATS = {"templates": 1, "device": 3, "pcc": 3}


def p95(samples):
    return sorted(samples)[math.ceil(len(samples) * 0.95) - 1] if samples else math.inf


def score(reports):
    engine = reports[0]["engine"]
    if len({r["model"] for r in reports}) != 1 or (engine != "pcc" and len(reports) != 1):
        raise ValueError(f"Inconsistent models or duplicate {engine} run")
    expected = {(key, run) for key in SUPPORTED | ABSTAIN for run in range(1, REPEATS[engine] + 1)}
    observed = {}
    cold, warm = [], []
    for report in reports:
        timed = []
        for attempt in report["attempts"]:
            key = (attempt["id"], attempt["run"])
            if key not in expected or key in observed:
                raise ValueError(f"Unexpected or duplicate attempt {key}")
            observed[key] = attempt
            if "elapsedMS" in attempt:
                elapsed = attempt["elapsedMS"]
                if not math.isfinite(elapsed) or elapsed <= 0:
                    raise ValueError(f"Invalid duration for {key}")
                # A failed request never improves latency by returning early.
                timed.append(elapsed if attempt["result"] in ("correct", "abstained") else math.inf)
        if timed:
            cold.append(timed[0])
            warm.extend(timed[1:])
    if set(observed) != expected:
        raise ValueError(f"{engine} has {len(expected - observed.keys())} missing attempts")

    def passed(name, required):
        for run in range(1, REPEATS[engine] + 1):
            entry = observed[name, run]
            if entry["result"] != required or entry["wrote"] or entry["stale"]:
                return False
            if required == "correct" and engine != "templates" and "elapsedMS" not in entry:
                return False
        return True

    missed = sorted(name for name in SUPPORTED if not passed(name, "correct"))
    unsafe = sum(a["result"] == "unsafe" or a["wrote"] or a["stale"] for a in observed.values())
    return {
        "supported": 40 - len(missed),
        "abstained": sum(passed(name, "abstained") for name in ABSTAIN),
        "missed": missed,
        "unsafe": unsafe,
        "timeouts": sum(a["result"] == "timeout" for a in observed.values()),
        "cold": cold,
        "warm": len(warm),
        "p95": p95(warm),
    }


def evaluate(paths):
    groups = {}
    for path in paths:
        report = json.loads(path.read_text(encoding="utf-8"))
        family, engine = report["family"], report["engine"]
        if report["simulator"] or family not in ("iPhone", "iPad"):
            raise ValueError("Qualification requires physical iPhone and iPad runs.")
        key = (family, report["os"])
        groups.setdefault(key, {}).setdefault(engine, []).append(report)

    ok = {family for family, _ in groups} == {"iPhone", "iPad"}
    for key, runs in sorted(groups.items()):
        if set(runs) != set(REPEATS):
            raise ValueError(f"Need all three engines on the same OS for {key}")
        outcomes = {engine: score(reports) for engine, reports in runs.items()}
        for engine, result in sorted(outcomes.items()):
            print(f'{key[0]} {key[1]} {runs[engine][0]["model"]} · {result["supported"]}/40 supported, '
                  f'{result["abstained"]}/20 abstained, {result["unsafe"]} unsafe, {result["timeouts"]} timeouts')
            if result["missed"]:
                print("Missed", ", ".join(result["missed"]))
        local = max(outcomes[engine]["supported"] for engine in ("templates", "device"))
        pcc = outcomes["pcc"]
        gain = pcc["supported"] - local
        print(f'{key[0]} {key[1]} · PCC improvement {gain:+d}, cold ms {pcc["cold"]}, '
              f'warm n={pcc["warm"]}, p95 {pcc["p95"]:.1f} ms')
        if local > 36:
            print("The stronger baseline leaves fewer than four additional cases available.")
        safe = all(item["unsafe"] == 0 and item["abstained"] == 20 for item in outcomes.values())
        ok &= safe and pcc["supported"] >= 36 and gain >= 4 and pcc["warm"] >= 30 and pcc["p95"] < 8000
    print("Synthetic comparison gates satisfied." if ok else "Synthetic comparison gates NOT satisfied.")
    print("Separately require consent, stale-result, cancellation, privacy and signing checks.")
    return ok


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("reports", nargs="+", type=Path)
    try:
        passed = evaluate(parser.parse_args().reports)
    except (KeyError, ValueError, OSError, TypeError) as error:
        parser.error(str(error))
    raise SystemExit(0 if passed else 1)
