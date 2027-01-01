"""Package local evidence from verified replays. No baseline is written here."""
import csv
import json
import shutil
import sys
from collections import defaultdict
from pathlib import Path
from statistics import mean

here = Path(__file__).resolve().parent
sys.path.insert(0, str(here.parent))
from audit import KIT, LOCAL, HERE, ROOT, read, dump, require, sha
from verify import groups
from equality import ledger


def table(file, rows):
    fields = list(dict.fromkeys(k for row in rows for k in row))
    def cell(x):
        if isinstance(x, (list,dict)):
            return json.dumps(x,ensure_ascii=False,separators=(",",":"))
        return x
    with file.open("w",newline="") as stream:
        writer = csv.DictWriter(stream,fieldnames=fields)
        writer.writeheader()
        for row in rows:
            writer.writerow({k:cell(v) for k,v in row.items()})


def vars_for(x):
    return {"candidates":x["candidateCount"],"rosters":x["unrestrictedCount"],"feasible":x["feasibleCount"],
            "bestQ":x["bestGainQ"],"ties":len(x["tiedAdditions"]),"bestAdditions":x["tiedAdditions"]}


def trace(v):
    out = {}
    if "display" in v:
        d,g = v["display"],v["greedy"]
        options = d["visible"]
        out.update(first=d["first"],immediateQ=options[0]["immediateQ"] if options else None,
                   firstStatus=d["status"],firstAfterQ=options[0]["bestAfterQ"] if options else None,
                   firstGapQ=d["firstRegretQ"],top3GapQ=d["top3RegretQ"],top3AfterQ=d["bestVisibleAfterQ"],
                   raw3=d["rawTop3"],visible3=[o["id"] for o in options],
                   visibleRegretQ=[o["regretQ"] for o in options],
                   rollout=g["status"],rolloutQ=g.get("gainQ"),rolloutGapQ=g.get("gapQ"),
                   laterGapQ=g.get("laterGapQ"),firstLossSlot=g.get("firstIrreversibleSlot"),
                   deadEndSlot=g.get("deadEndSlot"),rolloutPicks=g.get("additions",[]))
    for plan in v.get("plans",[]):
        k = "w"+str(plan["width"]) if plan["width"] else "finish"
        reason = "all optimal paths lost at or before four" if plan.get("lostAllPaths") else (
            "no feasible result retained" if plan["status"] == "missedFeasible" else
            "miss, retained prefix evidence incomplete" if plan["status"] == "shortfall" else plan["status"])
        out.update({k+"Q":plan["gainQ"],k+"GapQ":plan.get("structuralGapQ",plan["gapQ"]),
                    k+"Status":plan["status"],k+"Evidence":reason,k+"Examined":plan["examined"],
                    k+"Skipped":plan["skipped"],k+"Retained":plan["retainedCores"],k+"Rows":plan["rows"],
                    k+"Additions":plan["additions"]})
    if "journey" in v:
        j = v["journey"]
        out.update(nativeBestQ=v["native"]["bestGainQ"],nativeFirstGapQ=v["native"]["display"]["firstRegretQ"],
                   nativeChangedNext=len(v["native"]["changedContinuations"]),nativeMoves=j["finishMoves"],
                   nativeMatchup=j["matchup"],nativeOverrides=j["overrides"],nativeSixQ=j["gainQ"],nativeGapQ=j["gapQ"],
                   nativePicks=j["additions"],fourTails=j["finish"][0]["eligible"],fiveTails=j["finish"][1]["eligible"])
    swap = v.get("journey",v).get("swaps")
    if swap:
        out.update(permittedSwaps=swap["allPermitted"],keepQ=swap["keepGainQ"],
                   bestUnrestrictedSwapDeltaQ=swap["bestUnfilteredDeltaQ"],fixedGoalSwaps=swap["fixedAndGoalSwaps"],
                   fixedBestChangeQ=swap["bestFixedDeltaQ"],fixedAfterQ=swap["bestFixedGainQ"],
                   fixedBestActions=swap["bestFixedTies"])
    return out


def summary(split, family, rows):
    answer = dict(partition=split, family=family, rows=len(rows), families=len(set(x["family"] for x in rows)),
                  feasibleRoots=sum(x.get("feasible",0)>0 for x in rows),
                  impossibleRoots=sum(x.get("feasible")==0 for x in rows),
                  swapCases=sum(x["size"]==6 for x in rows), fullGoalMisses=sum(x.get("rollout")=="goalMiss" and x.get("feasible",0)>0 for x in rows),
                  fullDeadEnds=sum(x.get("firstStatus")=="deadEnd" for x in rows))
    answer["tierStops"] = sum(x.get("rollout")=="evidenceBoundary" for x in rows)
    answer["stoppedRuns"] = sum(x.get("rollout")=="stopped" for x in rows)
    answer["singleSwapActions"] = sum(x.get("permittedSwaps",0) for x in rows)
    answer["swapImprovesKeep"] = sum(x.get("fixedBestChangeQ",0)>0 for x in rows)
    for name in ["first","top3","rollout","later","native","w1","w12","w24","finish","fixedAfter"]:
        gaps = [x[name+"GapQ"] for x in rows if x.get(name+"GapQ") is not None]
        answer[name+"Scored"] = len(gaps)
        answer[name+"Exact"] = gaps.count(0)
        answer[name+"MeanGapQ"] = round(mean(gaps),3) if gaps else None
        if name.startswith("w") or name=="finish":
            answer[name+"Examined"] = sum(x.get(name+"Examined",0) for x in rows)
            answer[name+"Skipped"] = sum(x.get(name+"Skipped",0) for x in rows)
            answer[name+"Rows"] = sum(x.get(name+"Rows",0) for x in rows)
            answer[name+"MissedFeasible"] = sum(x.get(name+"Status")=="missedFeasible" for x in rows)
            answer[name+"EligibleRoots"] = sum(x.get(name+"Status") in ("optimum","shortfall","missedFeasible") for x in rows)
    return answer


def make(folder, out, timing, first):
    require(not out.exists(), "Choose a fresh destination for versioned results")
    a,b = [folder/k for k in ("a","b")]
    require(ledger(a) == ledger(b) == read(a/"ledger.json") == read(b/"ledger.json"), "incomplete replay")
    require(read(a/"review.json") == [], "review changes before packaging")
    out.mkdir(parents=True)
    proof = out/"evidence"
    proof.mkdir()
    for file in a.glob("*.json"):
        if not file.name.endswith(".timing.json"):
            shutil.copyfile(file,proof/file.name)
    # A later UI observation belongs beside the report, outside the measured v1 snapshot.
    for file in [folder/"inputs.json",folder/"inputs.ui.json",folder/"kit-validation.json",HERE/"protocol.md",HERE/"baseline-v1.json",
                 HERE/"reduced-v1.json",timing]:
        shutil.copyfile(file,out/file.name)
    for file in first.glob("*.reduction.json"):
        shutil.copyfile(file,out/file.name)
    controls,observed,scenarios = [groups(a,k) for k in ("control","production","scenario")]
    manifest = read(KIT/"reference-cores.json")
    refs = manifest["rows"]
    expected = {r["id"]:r for r in read(KIT/"controls.json")}
    origins = {r["id"]:r for r in refs if r["variant"]=="A"}
    source = {r["id"]:r for r in refs}
    validator = read(a/"validator.json")
    winners = defaultdict(list)
    for w in read(KIT/"witnesses.json"):
        winners[w["id"]].append(w["file"])
    saves = set(read(a/"library.json")["namedSaves"])
    matrix,comparison,derived = [],[],[]
    for r in refs:
        key = r["id"]
        x,y = controls[key],observed[key]
        classification = "archived" if r["archived"] else "active"
        original = origins["core-"+r["slug"]+"-a"]
        edits = [{"member":i+1,"field":field,"A":s.get(field),"B":t.get(field)}
                 for i,(s,t) in enumerate(zip(original["sets"],r["sets"]))
                 for field in sorted(set(s)|set(t)) if s.get(field)!=t.get(field)]
        confirmed = all(key+" "+suffix in saves for suffix in ["kit","local","six"])
        require(confirmed,"save mismatch "+key)
        reference = expected[key]
        require(all(x[k] == v for k,v in reference.items()),"historical control disagreement "+key)
        values = dict(id=key, family=r["slug"],partition=classification, style=r["category"],size=r["members"],
                      goal=r["goal"], moves=r["moves"], resist=r["resist"],pin=r.get("support"),threatLabel=r["threat"],
                      evidence=y["display"]["evidence"], repositoryMatches=x["repositoryFieldsEqual"],
                      **vars_for(x),**trace(y),expectedQ=reference["bestGainQ"],swiftControlsMatch=True,
                      swiftValidatedExports=validator["perFile"][key+".production.json"],savesReopened=confirmed,
                      source=r["url"],choices=r["choices"],featuresRequested=r["features"])
        comparison.append(values)
        better = x["tiedAdditions"][0]
        fast = y["greedy"]["steps"]
        lost = next((step for step in fast if step["slot"] == values["firstLossSlot"]),None)
        root = x["kitExport"].split("\n\n")
        require(len(root)==r["members"],"size "+key)
        raw = y["display"]["rawTop3"]
        raw_after = max((p["bestAfterQ"] for p in x["nextPicks"] if p["id"] in raw and p["bestAfterQ"] is not None),default=None)
        values["rawTop3GapQ"] = None if raw_after is None else x["bestGainQ"] - raw_after
        values["nativeFirstAfterQ"] = y["native"]["display"]["visible"][0]["bestAfterQ"]
        values["tiedImmediate"] = x["immediateMaximizers"]
        values["firstAfterSameForAllTies"] = len({p["bestAfterQ"] for p in x["nextPicks"] if p["id"] in x["immediateMaximizers"]})<=1
        values["nativeRootSame"] = vars_for(x)==vars_for(y["native"])
        values["fourExamined"],values["fiveExamined"] = [v["examined"] for v in y["journey"]["finish"]]
        values["fixedAfterGapQ"] = x["bestGainQ"]-values["fixedAfterQ"]
        common = dict(id=key,partition=classification,family=r["slug"],source=r["url"],
                      snapshot=manifest["sourcesChecked"],sourceHashAsSupplied=r["sourceSha256"],playstyle=r["category"])
        earlier = y["journey"]["finish"][0]["committed"]
        initial = earlier[0]
        after = {p["id"]:p["bestAfterQ"] for p in x["nextPicks"]}
        after.update({p["id"]:p["bestAfterQ"] for p in y["native"]["changedContinuations"]})
        first_fix = None
        if after[initial] != y["native"]["bestGainQ"]:
            first_fix = {"slot":len(root)+1,"id":initial,"remainingQ":after[initial]}
        elif values["nativeGapQ"] and len(earlier)==2:
            first_fix = {"slot":4,"id":earlier[1],"remainingQ":values["nativeSixQ"]}
        matrix.append({
            **common,
            "fixture": {"origin":"kit manifest and local SmogonCores, compared to Swift import",
                        "sets":r["sets"],"choices":r["choices"],"changesFromA":edits,"clarification":r["clarification"],
                        "sameFormBuilds":x["matchedCatalogForms"],"authoredMatches":x["exactCatalogSets"],
                        "localOrderedMoves":x["repositoryFirstMoves"],"repositoryEqual":x["repositoryFieldsEqual"],
                        "importFileSHA256":r["showdownSha256"],"localSHA256":sha(LOCAL/(key+".txt")),
                        "swiftExport":x["kitExport"],"locks":[False]*r["members"],"evidence":"complete"},
            "validation":{"origin":"pinned Showdown validator and two separate SwiftData processes",
                          "core":"pass","maximizers":winners[key],"selectedOutputOccurrences":values["swiftValidatedExports"],
                          "selectedOutputs":"pass","savesReopened":["local","kit","six"],"textRoundTrip":"pass"},
            "intent":{"origin":"fixture labels","requestedFeatures":r["features"],"threat":r["threat"],"goal":r["goal"],
                      "uiStatus":"not inferred from labels","structural":{"moves":r["moves"],"sameNewMember":r["resist"],
                      "namedSupport":r.get("support")},"native":{"moves":values["nativeMoves"],"sixth":r["resist"],
                      "partner":r.get("support"),"speed":values["nativeMatchup"]}},
            "expectation":{"origin":"supplied controls.json, rechecked independently in Swift",
                           "countsAndWinners":vars_for(reference),"providers":x["remainingProviders"],
                           "allPicksAndConditionedOptima":"evidence/"+key+".control.json","allFieldsAgree":True},
            "behavior":{"origin":"local Release Swift engines and Builder / Insights presentation rules",
                        "actions":trace(y),"actualDisplay":y["display"],"unfilteredFirstLoss":lost,
                        "nativeFirstLoss":first_fix,"exampleBetterOrTied":better,"exampleExport":x["winnerExports"][0],
                        "nativeChangedContinuations":y["native"]["changedContinuations"],
                        "fullTrace":"evidence/"+key+".production.json"}
        })
    specs = read(a/"scenarios.json")
    for s in specs:
        name = s["id"]
        d = scenarios[name]
        row = {k:s[k] for k in ["id","family","size","style","transform","seed","parent","moves","distinct","locks","pool","evidence"]}
        row.update(partition=s["split"],rootStatus=d["status"])
        if s["size"] != 6:
            row.update(vars_for(d["exact"]))
        row.update(trace(d))
        if row["rootStatus"]=="impossibleRoot":
            row.update(rollout="impossibleRoot",rolloutQ=None,deadEndSlot=None)
        if s["size"]==6:
            row["swapOpportunityQ"] = d["swaps"]["bestFixedDeltaQ"]
        derived.append(row)
    allrows = comparison + derived
    byname = {v["id"]:v for v in allrows}
    family = []
    for split in ["active","archived","adversarial","holdout"]:
        members = [v for v in allrows if v["partition"] == split]
        family.append(summary(split,"ALL",members))
        for k in sorted(set(x["family"] for x in members)):
            family.append(summary(split,k,[x for x in members if x["family"] == k]))
    pilot = []
    for row in read(a/"pilot.json"):
        s = byname[row["id"]]
        pilot.append({**row,"input":s.get("transform","unchanged kit reference"),"baseline":s,
                      "evidence":"evidence/"+s["id"]+(".production.json" if s["id"] in source else ".scenario.json")})
    timing_rows = []
    for run in [a,b]:
        for file in sorted(run.glob("*.timing.json")):
            for method,value in sorted(read(file).items()):
                timing_rows.append({"run":run.name,"id":file.name.split(".")[0],"method":method,"milliseconds":value})
    # Member fields and full winner / runner-up identities stay available in JSON.
    require(all(r["nativeRootSame"] for r in comparison), "do not compare different root objectives")
    for row in read(timing):
        primary = observed[row["id"]]
        require(len(row["rawMs"])==3 and sorted(row["rawMs"])[1]==row["medianMs"],"timing design changed")
        sig = row["signature"]
        if row["method"]=="single":
            require(sig==primary["display"]["rawTop3"],"ranking changed since timing")
        else:
            p = next(p for p in primary["plans"] if "width"+str(p["width"])==row["method"])
            require(sig[:3]==[str(p[k]) for k in ("examined","skipped","rows")] and
                    sig[-1]==str(p["gainQ"]) and all(b in sig[3].split("|") or "="+b in sig[3] for b in p["additions"]),
                    "timed search mismatch "+row["id"])
    require(len(read(timing))==20,"timing case count")
    for name,spec in read(HERE/"reduced-v1.json").items():
        m = read(out/(name+".reduction.json"))
        require(m["pool"]==spec["pool"] and m["exact"]==spec["exact"] and m["status"].startswith("one-deletion"),
                name+" reduction changed")
    table(out/"references.csv",comparison)
    table(out/"scenarios.csv",derived)
    table(out/"families.csv",family)
    table(out/"timing.csv",timing_rows)
    dump(out/"matrix.json",matrix)
    dump(out/"pilot.json",pilot)
    dump(out/"totals.json",[r for r in family if r["family"]=="ALL"])
    dump(out/"replay-proof.json", {"first":read(a/"ledger.json")["digest"],"second":read(b/"ledger.json")["digest"],
                                 "records":len(ledger(a)["files"]),"matched":True, "review":read(a/"review.json")})
    print(len(matrix),"references,",len(derived),"scenarios,",len(pilot),"pilot cases")
    return matrix, comparison,derived


if __name__ == "__main__":
    run = Path(sys.argv[1])
    out = Path(sys.argv[2])
    earlier = Path(sys.argv[3])
    timed = Path(sys.argv[4]) if len(sys.argv)>4 else earlier
    make(run,out,timed/"matched.timing.json",earlier)
