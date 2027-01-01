"""Make the first irreversible action, failing condition and better team explicit per case."""
import re
from pathlib import Path
import sys
from collections import Counter
from build import table, read, dump, require, ledger


def issues(export, chosen, goal, providers):
    moves = [{re.sub("[^a-z0-9]", "", line[2:].lower()) for line in block.splitlines() if line.startswith("- ")}
             for block in export.split("\n\n")]
    claims = ["missing " + m for m in goal["moves"] if not any(m in s for s in moves)]
    if goal.get("distinct") and sum(bool(s.intersection(goal["moves"])) for s in moves) < 2:
        claims.append("requires two different providers")
    if goal.get("namedSupport") and goal["namedSupport"] not in chosen:
        claims.append("did not add "+goal["namedSupport"])
    for k,v in providers.items():
        if k.startswith("same-new-member:") and not set(chosen).intersection(v):
            claims.append("no "+k)
    return claims


def analyze(root):
    ev = root/"evidence"
    require(ledger(ev)==read(ev/"ledger.json"),"evidence changed")
    extended = read(root/"extended-validation.json")
    require(not extended["errors"],"external validation failed")
    stages = read(root/"beam-paths.json")["records"]
    matrix = {m["id"]:m for m in read(root/"matrix.json")}
    specs = {s["id"]:s for s in read(ev/"scenarios.json")}
    records, metrics = [],{}
    gaps, presence, variants = Counter(),Counter(),Counter()
    width_changes, root_mismatches, prior = [],{},[]
    for key in list(matrix)+list(specs):
        if key in matrix:
            m = matrix[key]
            goal = m["intent"]["structural"]
            split = m["partition"]
            v = read(ev/(key+".production.json"))
            x = read(ev/(key+".control.json"))
            providers = x["remainingProviders"]
            size = len(m["fixture"]["sets"])
            response = v["journey"]
            additions = response["additions"]
            require(not issues(response["export"],additions,goal,providers),key+" journey fails structural goals")
            require(v["native"]["tiedAdditions"]==x["tiedAdditions"],key+" differing optima")
            if v["native"]["changedContinuations"]:
                root_mismatches[key]=len(v["native"]["changedContinuations"])
        else:
            s=specs[key]
            goal = s
            split = s["split"]
            v=read(ev/(key+".scenario.json"))
            size = s["size"]
            if size==6:
                require(len(v["swaps"]["actions"])==extended["cases"][key]["derivedSwaps"],"missing swap")
                continue
            x=v["exact"]
            providers={}
        best = x["bestGainQ"]
        if best is None:
            require(not x["tiedAdditions"] and v["status"]=="impossibleRoot" and size==3 and
                    goal["anchors"]==["toxapex-pool"] and goal["moves"]==["haze"], "unexplained impossible input")
            records.append(dict(id=key,partition=split,method="root",status="impossibleRoot",bestQ=None,
                                observedQ=None,gapQ=None,slot=None,decision=None,betterAdditions=None,
                                cause="Toxapex is fixed without Haze. Species Clause excludes the sole supplier."))
            continue
        winner = x["tiedAdditions"][0].copy()
        if goal.get("sameNewMember"):
            choices = next(set(o) for k,o in providers.items() if k.startswith("same-new-member:"))
            sixth=next(k for k in winner if k in choices)
            winner.remove(sixth)
            winner.append(sixth)
        require(len(winner)==6-size,key+" invalid alternative")
        def log(method,status,gain,slot,pick,why):
            gap = None if gain is None else best-gain
            require(gap is None or gap>0,key+" expected loss "+method)
            records.append(dict(id=key,partition=split,method=method,status=status,bestQ=best,observedQ=gain,
                                gapQ=gap,slot=slot,decision=pick,betterAdditions=winner,cause=why))
        d,g = v["display"],v["greedy"]
        first = d["visible"][0]
        if d["firstRegretQ"] != 0:
            dead = d["status"]=="deadEnd"
            if dead:
                text = "The displayed set takes the only Haze provider's Dex number." if first["id"]=="toxapex-pool" else "No qualifying six contains this pick."
            else:
                text = "The immediate score is maximal. No tied best six contains this exact build."
            log("first",d["status"],first["bestAfterQ"],size+1,first["id"],text)
        if d["top3RegretQ"] != 0:
            log("visible three","noOptimalContinuation",d["bestVisibleAfterQ"],size+1,[s["id"] for s in d["visible"]],
                "No first build in the first three species groups occurs in any tied optimum.")
        if g["status"] in ("goalMiss","shortfall"):
            slot = g["firstIrreversibleSlot"]
            step = next(st for st in g["steps"] if st["slot"]==slot)
            why = "Maximum still reachable at this step is "+str(step["bestRemainingQ"])+" Q." if step["bestRemainingQ"] is not None else "No continuation survives this pick."
            violations = issues(g["export"],g["additions"],goal,providers)
            require(bool(violations)==(g["status"]=="goalMiss"),key+" goal test")
            if violations:
                why += " First dead end at slot "+str(g["deadEndSlot"])+". Final team " + ", ".join(violations)+"."
            else:
                require(g["gapQ"]==d["firstRegretQ"]+g["laterGapQ"],key+" cumulative regret")
            log("rollout",g["status"],g["gainQ"] if not violations else None,slot,step["pick"],why)
        if key in matrix:
            j=v["journey"]
            if j["gapQ"]:
                bad=m["behavior"]["nativeFirstLoss"]
                require(bad and bad["remainingQ"]<best,key+" missing native decision")
                log("native","shortfall",j["gainQ"],bad["slot"],bad["id"],
                    "Early commitment limits the best six to "+str(bad["remainingQ"])+" Q. Both later searches are exact.")
            sw=j["swaps"]
            require(j["gainQ"]==sw["keepGainQ"] and sw["bestFixedGainQ"]<=best,key+" swap ceiling")
            if sw["bestFixedGainQ"]<best:
                log("one swap","remainingGap",sw["bestFixedGainQ"],None,sw["bestFixedTies"],
                    "No single allowed change to the native result reaches any tied optimum.")
            if split=="active":
                a,b = v["plans"][1:]
                require(a["width"]==12 and b["width"]==24 and a["gainQ"] is not None and b["gainQ"] is not None,
                        key+" unavailable widening comparison")
                if a["gainQ"]!=b["gainQ"]:
                    width_changes.append({"id":key,"defaultQ":a["gainQ"],"widerQ":b["gainQ"]})
                prior.append(best-max(a["gainQ"],b["gainQ"]))
                presence["top3GroupsChange"] += d["rawTop3"] != [o["id"] for o in d["visible"]]
                presence["maximaExcludeBestAndRolloutMiss"] += (all(p["regretQ"]>0 for p in x["nextPicks"] if p["id"] in x["immediateMaximizers"]) and g["status"]=="goalMiss")
                presence["laterLossWhenFeasibleQ"] += g["laterGapQ"] or 0
                presence["firstLossWhenFeasibleQ"] += d["firstRegretQ"] if g["gapQ"] is not None else 0
                presence["retainsOptimumWithSwap"] += sw["bestFixedGainQ"]==best
                presence["bestSwapResidualTotalQ"] += best-sw["bestFixedGainQ"]
                presence["improvingProtectedSwap"] += sw["bestFixedDeltaQ"]>0
                presence["bestFromThreeBeatsFirst"] += d["top3RegretQ"]<d["firstRegretQ"]
                for p in v["plans"]:
                    gaps[str(p["width"])]+=p["gapQ"]
                variants[m["family"]]+=int(d["firstRegretQ"]>0)
        for p in v["plans"]:
            if p["status"] not in ("shortfall","missedFeasible"):
                continue
            trace=stages[key+"/"+str(p["width"])]
            slot=trace["firstLostAtSize"]
            step=next(row for row in trace["steps"] if row["size"]==slot)
            require(step["consideredOptimal"] and not step["retainedOptimal"],key+" unproven pruning")
            reason = f"None of {len(step['consideredOptimal'])} considered optimal prefixes survived retention at {slot}. {len(step['retained'])} of {step['considered']} total prefixes survived."
            if p["status"]=="missedFeasible":
                reason += " No eligible tail was returned."
            log("width "+str(p["width"]),p["status"],p["gainQ"],slot,step["consideredOptimal"],reason)
    table(root/"losses.csv",records)
    tr={}
    for variant in ["a","b"]:
        identifier = "core-trick-room-"+variant
        probe = read(ev/(identifier+"-support.probe.json"))
        providers=set(read(ev/"validator.json")["setters"])
        any_setter = probe["anyProvider"]["tiedAdditions"]
        no_setter = probe["finishMoveOnly"]["tiedAdditions"]
        require(all("porygon2-room" in team for team in any_setter) and all(not providers.intersection(team) for team in no_setter),
                "review setter inference")
        tr[identifier] = dict(eligibleNewSetters=sorted(providers),withPorygon2=len(any_setter),noAddedSetter=len(no_setter))
    require(len(prior)==34 and len(variants)==18,"active denominators")
    metrics.update(active=presence,activeFamiliesWithAnyFirstLoss=sum(n>0 for n in variants.values()),
                   widthChange=width_changes,activeTotalGapQ=gaps,firstPickNativeDifferences=root_mismatches,
                   retrospectiveKeepBetter={"cases":len(prior),"exact":prior.count(0),"sumGapQ":sum(prior)},
                   lossesByMethod=Counter(v["method"] for v in records),setterProbe=tr)
    dump(root/"diagnoses.json",metrics)
    print(len(records),"documented decisions or unavailable comparisons")


if __name__=="__main__":
    analyze(Path(sys.argv[1]))
