"""Verify a logging-only build against the measured one, then intersect all admissible optimal routes."""
import itertools
import json
import shlex
import sys
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
from audit import ROOT, HERE, KIT, sha, require, read, dump
from equality import ledger

SOURCE = ROOT/"Sources/PokelyticsCore/BoundedPlanning.swift"
HOOK = "            beam = try PartialCore.retain(next, width: width)"
INSERT = r"""
            let routes = ["before": next.map { $0.generated.map { $0.record.id }.sorted() },
                          "after": beam.map { $0.generated.map { $0.record.id }.sorted() }]
            print(String(decoding: try JSONSerialization.data(withJSONObject: routes, options: .sortedKeys), as: UTF8.self))"""


def prepare(tmp, listing):
    originals = [Path(shlex.split(p)[0]) for p in listing.read_text().splitlines()]
    require(originals.count(SOURCE) == 1, "unexpected SwiftPM target paths")
    old = SOURCE.read_text()
    require(old.count(HOOK) == 1, "retention stage changed, review instrumentation")
    copy = tmp/"BoundedPlanning.swift"
    copy.write_text(old.replace(HOOK, HOOK+INSERT))
    require(copy.read_text().replace(INSERT, "") == old, "instrumentation changed behavior")
    (tmp/"inputs").write_text("\n".join('"'+str(copy.resolve() if p==SOURCE else p)+'"' for p in originals)+"\n")


def analyze(raw, folder, out):
    require(not out.exists(), "choose a fresh trace destination")
    require(ledger(folder)==read(folder/"ledger.json"), "changed replay")
    stamp = read(folder.parent/"inputs.json")
    require(all(sha(ROOT/p)==h for p,h in stamp["inputs"].items() if p.startswith("Sources/PokelyticsCore/")),
            "core source changed")
    refs = {r["id"]:r for r in read(KIT/"reference-cores.json")["rows"]}
    specs = {s["id"]:s for s in read(folder/"scenarios.json") if s["size"]<=3}
    reduced = read(HERE/"reduced-v1.json")
    widths = {k:[1,12,24] for k in list(refs)+list(specs)}
    widths.update({k:v["widths"] for k,v in reduced.items()})
    records, stage = {}, []
    lost, missing = 0,0
    for line in raw.read_text().splitlines():
        event = json.loads(line)
        if "id" not in event:
            stage.append(event)
            continue
        k,w,n = event["id"],event["width"],event["size"]
        label = k+"/"+str(w)
        suffix = "production" if k in refs else "scenario" if k in specs else "reproducer"
        actual = read(folder/(k+"."+suffix+".json"))
        p = next(v for v in actual["plans"] if v["width"]==w)
        require(all(event[field]==p[field] for field in ["width","rows","examined","skipped","retainedCores","gainQ","additions"]),
                label+" diagnostic differs from actual search")
        x = actual["native"] if k in refs else actual["exact"]
        # Form every legal route to every tied six independently. When slot six is
        # constrained, remove assignments which place the last provider too early.
        answers = None
        if k in refs and refs[k]["resist"]:
            ctrl = read(folder/(k+".control.json"))
            answers = set(next(v for u,v in ctrl["remainingProviders"].items() if u.startswith("same-new-member:")))
        routes = {tuple(sorted(lead)) for win in x["tiedAdditions"] for lead in itertools.combinations(win,4-n)
                  if answers is None or (set(win)-set(lead)) & answers}
        require(sorted(routes)==[tuple(u) for u in p.get("optimalPrefixes",[])],label+" legal prefixes")
        require(len(stage)==4-n,label+" missing beam stage")
        first, steps = None,[]
        for level,changes in enumerate(stage,1):
            before,after = [set(map(tuple,changes[s])) for s in ["before","after"]]
            require(len(after)==min(len(before),w) and after<=before, label+" invalid retained core")
            admissible = {t for r in routes for t in itertools.combinations(r,level)}
            considered, kept = before & admissible, after & admissible
            if routes and not kept and first is None:
                require(bool(considered),label+" prefix absent before retention, review earlier filters")
                first = n+level
            if first is not None:
                require(not kept,label+" route revived")
            steps.append(dict(size=n+level,considered=len(before),retained=changes["after"],
                              eligibleOptimalPrefixes=sorted(admissible),consideredOptimal=sorted(considered),
                              retainedOptimal=sorted(kept)))
        require(len(stage[-1]["after"])==event["retainedCores"],label+" retained count")
        require(set(map(tuple,p["prefixesWithResults"]))<=after,label+" unknown returned prefix")
        require((first is not None)==(p["status"] in ["shortfall","missedFeasible"]),label+" unexplained gap")
        if first:
            lost += 1
            missing += p["status"]=="missedFeasible"
        require(label not in records, "duplicate diagnosis")
        records[label] = dict(**event,status=p["status"],firstLostAtSize=first,steps=steps)
        stage = []
    require(not stage and set(records)=={k+"/"+str(w) for k,ws in widths.items() for w in ws}, "trace coverage")
    dump(out,dict(method="Logging only, compared against the uninstrumented Swift run before diagnosis",
                  source=sha(SOURCE),searches=len(records),lostAllRoutes=lost,missedFeasible=missing,records=records))
    print(len(records),"matching searches,",lost,"lost all routes,",missing,"missed feasible")


if __name__=="__main__":
    {"prepare":prepare,"analyze":analyze}[sys.argv[1]](*map(Path,sys.argv[2:]))
