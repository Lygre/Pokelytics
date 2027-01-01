"""Correctness and quality checks. Nothing in this module promotes a new baseline."""
import csv
import hashlib
import json
import re
import sys
from collections import Counter
from copy import deepcopy
from pathlib import Path
from audit import DIGEST, KIT, HERE, check_ids, dump, read, require, sha, validate_digest
from generate import generate

BASELINE = HERE / "baseline-v1.json"


def fingerprint(value):
    return hashlib.sha256(json.dumps(value, sort_keys=True, separators=(",",":")).encode()).hexdigest()


def groups(folder, name):
    return {d["id"]:d for d in (read(f) for f in sorted(folder.glob("*."+name+".json")))}


def check_csv(controls):
    with (KIT / "summary.csv").open(newline="") as stream:
        summaries = list(csv.DictReader(stream))
    require(len(summaries) == 36 and len({s["variantID"] for s in summaries}) == 36, "invalid reference CSV")
    for row in summaries:
        name = row["variantID"]
        if name not in controls:
            continue
        x = controls[name]
        for a,b in [("candidateCount","candidateBuilds"),("unrestrictedCount","unrestricted"),
                    ("feasibleCount","feasible"),("bestGainQ","bestGainQ")]:
            require(x[a] == int(row[b]), f"{name} CSV {b}")
        require(len(x["tiedAdditions"]) == int(row["tiedSixes"]), name + " CSV ties")
        picks = x["nextPicks"]
        top = [p for p in picks if p["id"] in x["immediateMaximizers"]]
        require(row["immediateMaximizers"] == " | ".join(p["id"] for p in top), name + " CSV immediate")
        require(row["regretQForEachMaximizer"] == " | ".join(str(p["regretQ"]) for p in top), name + " CSV regret")
        require(row["deadEndBuilds"] == " | ".join(p["id"] for p in picks if p["bestAfterQ"] is None), name + " CSV deaths")


def check_control(ref, control):
    name = ref["id"]
    require(control["id"] == name, "ID mismatch")
    require(not any(control["exactCatalogSets"]), name + " authored match")
    require(control["matchedCatalogForms"] == [sorted(x["sameForm"]) for x in ref["catalogAudit"]], name+" same-form audit")
    blocks = control["kitExport"].split("\n\n")
    require(len(blocks) == ref["members"], "member count")
    for s, block in zip(ref["sets"], blocks):
        header = block.splitlines()[0].split(" @ ")[0]
        form = re.sub(r" \([MF]\)$", "", header)
        require(s["species"] == form, name + " starting form")
        require(s["moves"] == [l[2:] for l in block.splitlines() if l.startswith("- ")], name + " move order")
    for p in control["nextPicks"]:
        gain = p["bestAfterQ"]
        require(p["regretQ"] == (None if gain is None else control["bestGainQ"] - gain), name + " forced regret")
        if gain is not None:
            require(p["id"] in control["continuationExamples"][p["id"]], name + " no continuation")


def check_prefix(source, export, locks):
    got = export.split("\n\n")
    require(len(got) == 6, "wrong team size")
    for i in locks:
        require(source[i] == got[i], f"lock violation slot {i+1}")
    require(source == got[:len(source)], "fixed prefix changed")


def check_goal(export, moves, distinct=False):
    sets = [{re.sub("[^a-z0-9]", "", l[2:].lower()) for l in t.splitlines() if l.startswith("- ")}
            for t in export.split("\n\n")]
    users = [{i for i, group in enumerate(sets) if move in group} for move in moves]
    require(all(users) and (not distinct or len(set.union(*users)) >= 2), "goal violation")


def plan_status(x, plan):
    q, best = plan["gainQ"], x["bestGainQ"]
    if q is None:
        require(plan["gapQ"] is None and plan["rows"] == 0, "numeric gap on empty search")
        return "missedFeasible" if best is not None else "impossibleRoot"
    require(best is not None and best >= q and plan["gapQ"] == best - q, "plan score out of range")
    identity = sorted(plan["additions"])
    require((identity in x["tiedAdditions"]) == (q == best), "optimal identity / score mismatch")
    require(identity in plan["bestTies"], "selected team absent")
    if plan.get("lostAllPaths"):
        require(plan["skipped"] > 0 and len(plan["prefixesWithResults"]) == plan["retainedCores"]
                and plan["optimalPrefixes"] and not plan["observedOptimalPrefixes"]
                and not set(map(tuple, plan["optimalPrefixes"])).intersection(map(tuple, plan["prefixesWithResults"])),
                "insufficient path evidence")
    return "optimum" if q == best else "shortfall"


def change(old, new):
    """Smaller regret is better. Empty search has no numeric regret."""
    if old == new:
        return "unchanged"
    if new is None:
        return "quality alert: lost feasibility"
    if old is None or new < old:
        return "improvement"
    return "quality alert: larger regret"


def inspect_copies(refs, controls, real, cases):
    result = {}
    def reject(name, action, hint, kind):
        try:
            action()
        except ValueError as e:
            require(hint in str(e), f"wrong detector {name} {e}")
            result[name] = {"classification":kind, "caught":str(e)}
        else:
            raise AssertionError("undetected mutation " + name)
    def classify(name, old, new, expected):
        verdict = change(old, new)
        require(verdict == expected, name + " classification " + verdict)
        result[name] = {"classification":verdict, "beforeGapQ":old, "afterGapQ":new}

    utility = "core-core-utility-b"
    x = controls[utility]
    ids = list(controls)
    reject("absent fixture", lambda:check_ids([controls[k] for k in ids[1:]], set(ids)),
           "invalid fixture roster", "invalid comparison")
    reject("stale catalog", lambda:validate_digest("0"*64), "invalid catalog digest", "invalid comparison")
    control = deepcopy(x)
    control["kitExport"] = control["kitExport"].replace("- Earthquake\n- Toxic","- Toxic\n- Earthquake")
    reject("swapped move order", lambda:check_control(refs[utility],control),"move order","hard failure")
    sun = "core-standard-sun-a"
    form = deepcopy(controls[sun])
    form["kitExport"] = form["kitExport"].replace("Ninetales @", "Ninetales-Alola @", 1)
    reject("regional substitution", lambda:check_control(refs[sun],form),"starting form","hard failure")
    locked = cases["adv-screens-ho-01"]
    bad = locked["plans"][1]["export"].replace("Timid Nature","Modest Nature",1)
    reject("broken favorite", lambda:check_prefix(locked["fields"],bad,locked["locks"]), "lock violation","hard failure")
    copy = x["winnerExports"][0].replace("- Haze", "- Surf")
    reject("lost Haze", lambda:check_goal(copy,["haze"]),"goal violation","hard failure")

    # One maximal continuation witness per committed build. Delete all optimal
    # rosters, regardless of which addition was committed first.
    witnesses = [(p["bestAfterQ"],x["continuationExamples"][p["id"]]) for p in x["nextPicks"] if p["bestAfterQ"] is not None]
    require({tuple(ids) for score,ids in witnesses if score == x["bestGainQ"]}.issubset(
        set(map(tuple,x["tiedAdditions"]))), "unknown optimum")
    witnesses.extend((x["bestGainQ"],w) for w in x["tiedAdditions"])
    survivors = [q for q,ids in witnesses if ids not in x["tiedAdditions"]]
    require(survivors and max(survivors) < x["bestGainQ"], "optimal path survived")
    classify("drop every optimum", 0, x["bestGainQ"]-max(survivors), "quality alert: larger regret")
    first, second = sorted((p for p in x["nextPicks"] if p["id"] in x["immediateMaximizers"]), key=lambda p:p["regretQ"])
    require(first["immediateQ"] == second["immediateQ"], "no immediate tie")
    ranking = deepcopy(real[utility]["display"])
    ranking["visible"][:2] = [second, first]
    classify("worse tied first pick", first["regretQ"], ranking["visible"][0]["regretQ"], "quality alert: larger regret")
    classify("better tied first pick", second["regretQ"], first["regretQ"], "improvement")
    classify("empty bounded result",0,None,"quality alert: lost feasibility")
    tied = deepcopy(real[utility]["plans"][1])
    # Isolated complete-domain double, independent of what a future beam happens to keep.
    tied.update(gainQ=x["bestGainQ"],gapQ=0,rows=len(x["tiedAdditions"]),bestTies=x["tiedAdditions"],lostAllPaths=False)
    for winner in x["tiedAdditions"]:
        tied["additions"] = list(reversed(winner))
        require(plan_status(x, tied) == "optimum", "equal identity rejected")
    result["interchangeable ties"] = {"classification":"pass","orders":len(x["tiedAdditions"])}
    return result


def quality(folder, controls, actual, scenarios):
    generated = {s["id"]:s for s in read(folder/"scenarios.json")}
    rows = {}
    for key,v in sorted({**actual,**scenarios}.items()):
        exact = controls.get(key, v.get("exact"))
        if exact is None:
            swaps = v["swaps"]
            rows[key] = {"exact":fingerprint(swaps["actions"]), "evidence":v["evidence"],
                         "bestQ":swaps["bestFixedDeltaQ"],"metrics":{}, "domain":fingerprint(generated[key])}
            continue
        trials = {}
        for p in v["plans"]:
            trials[str(p["width"] or "finish")] = p.get("structuralGapQ",p["gapQ"])
        greedy = v["greedy"]
        trials.update(first=v["display"]["firstRegretQ"], top3=v["display"]["top3RegretQ"], rollout=greedy["gapQ"])
        if key in actual:
            trials["journey"] = v["journey"]["gapQ"]
        rows[key] = dict(exact=fingerprint({k:exact[k] for k in ("candidateCount","unrestrictedCount","feasibleCount","bestGainQ","tiedAdditions")}),
                         domain=fingerprint(generated.get(key,controls.get(key,{}).get("kitExport"))),
                         evidence=v["display"]["evidence"],bestQ=exact["bestGainQ"], metrics=trials,
                         first=v["display"]["first"], rolloutStatus=greedy["status"])
    return dict(schema=1, catalog=DIGEST, profile="Standard-v1", comparison="structural-v1",
                kit=sha(KIT/"SHA256SUMS"), protocol=sha(HERE/"protocol.md"), rows=rows)


def compare(old, new, partial=False):
    alerts = []
    require({k:v for k,v in old.items() if k != "rows"} == {k:v for k,v in new.items() if k != "rows"},
            "invalid comparison, protocol or inputs changed")
    if not partial:
        require(old["rows"].keys() == new["rows"].keys(), "invalid comparison, fixture set changed")
    for k,v in new["rows"].items():
        before = old["rows"][k]
        require(before["domain"] == v["domain"] and before["evidence"] == v["evidence"], k+" invalid comparison")
        require(before["exact"] == v["exact"] and before["bestQ"] == v["bestQ"], k+" exact discrepancy")
        require(before["metrics"].keys() == v["metrics"].keys(), k+" missing comparison")
        for metric,value in v["metrics"].items():
            prior = before["metrics"][metric]
            verdict = change(prior,value)
            if verdict != "unchanged":
                alerts.append([k,metric,verdict,prior,value])
        for field in ("first","rolloutStatus"):
            if before.get(field) != v.get(field):
                alerts.append([k,field,"review changed behavior",before.get(field),v.get(field)])
    return alerts


def verify(folder, phase):
    controls, real, cases = [groups(folder,k) for k in ("control","production","scenario")]
    refs = {r["id"]:r for r in read(KIT/"reference-cores.json")["rows"]}
    scenarios, pilot = generate()
    require(read(folder/"scenarios.json") == scenarios and read(folder/"pilot.json") == pilot, "scenario drift")
    quick = phase == "quick"
    required = {x["id"] for x in pilot}
    cids = {"core-core-utility-b","core-standard-sun-a","core-hazard-stack-b"} | (required & set(refs)) if quick else set(refs)
    sids = {x["id"] for x in scenarios if (not quick or x["id"] in required) and
            (phase != "known" or x["split"] == "adversarial")}
    check_ids(list(controls.values()),cids)
    check_ids(list(real.values()),cids)
    check_ids(list(cases.values()),sids)
    check_csv(controls)
    for k,x in controls.items():
        check_control(refs[k],x)
        y = real[k]
        require(y["display"]["first"] in x["immediateMaximizers"], k+" immediate scoring discrepancy")
        require(y["journey"]["status"] == "completed" and [s["size"] for s in y["journey"]["finish"]] == [4,5],
                k+" incomplete native path")
        require([p["width"] for p in y["plans"]] == [1,12,24], "budget missing")
        for p in y["plans"]:
            require(plan_status(y["native"],p) == p["status"], k+" classification")
            if p["additions"]:
                check_prefix(x["kitExport"].split("\n\n"),p["export"],[])
                check_goal(p["export"],refs[k]["moves"])
                if refs[k].get("support"):
                    require(refs[k]["support"] in p["additions"], k+" named partner lost")
        if y["greedy"]["status"] in ("goalMiss","stopped"):
            require(y["greedy"]["gapQ"] is None, "undefined rollout encoded numerically")
    if not quick:
        require(sum(x["unrestrictedCount"] for x in controls.values()) == 158687188, "roster count")
        require(sum(x["feasibleCount"] for x in controls.values()) == 29018506, "qualifying count")
        require(sum(len(x["tiedAdditions"]) for x in controls.values()) == 89, "ties")
        active = [x for x in controls.values() if not x["archived"]]
        require(sum(all(p["regretQ"] > 0 for p in x["nextPicks"] if p["id"] in x["immediateMaximizers"])
                    for x in active) == 23, "immediate maximizer finding")
    for spec in scenarios:
        if spec["id"] not in sids:
            continue
        value = cases[spec["id"]]
        require(all(value[k] == spec[k] for k in ("family","size","evidence","split","seed","locks")), "scenario mix-up")
        if spec["size"] == 6:
            require(value["swaps"]["keepPasses"], "keep absent")
            continue
        exact = value["exact"]
        for p in value["plans"]:
            require(plan_status(exact,p) == p["status"], "wrong status")
            if "export" in p:
                check_prefix(value["fields"],p["export"],spec["locks"])
                check_goal(p["export"],spec["moves"],spec["distinct"])
            if spec["evidence"] != "complete":
                require("export" not in p, "provisional team presented as complete")
                require(p.get("projection",{}).get("forYouNoAnswers") is None, "provisional personalization")
    mutations = inspect_copies(refs,controls,real,cases)
    dump(folder/"mutations.json", mutations)
    current = quality(folder,controls,real,cases)
    dump(folder/"observed.json",current)
    if phase != "known":
        validator = read(folder/"validator.json")
        require(not validator["errors"] and validator["distinct"] > 0, "validation failed")
        require(len(read(folder/"library.json")["namedSaves"]) == 72 + len(real), "incomplete persistence")
        alerts = compare(read(BASELINE), current, quick)
        for key,spec in read(HERE / "reduced-v1.json").items():
            trial = read(folder/(key+".reproducer.json"))
            require(trial["id"] == spec["source"] and trial["exact"] == spec["exact"], key+" reduced exact discrepancy")
            for p,old in zip(trial["plans"],spec["oldGapsQ"]):
                require(plan_status(spec["exact"], p) == p["status"], key+" reduced classification")
                verdict = change(old,p["gapQ"])
                if verdict != "unchanged":
                    alerts.append([key,"reduced "+str(p["width"]),verdict,old,p["gapQ"]])
        dump(folder/"review.json",alerts)
        if alerts:
            print("Quality review required",alerts[:8])
            if any(a[2].startswith("quality alert") for a in alerts):
                raise SystemExit(2)
    print(phase, len(controls), "references", len(cases), "scenarios", len(mutations), "detector checks")


if __name__ == "__main__":
    verify(Path(sys.argv[1]),sys.argv[2])
