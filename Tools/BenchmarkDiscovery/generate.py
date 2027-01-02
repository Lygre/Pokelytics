"""Recreate all diagnostic inputs without reading any results or winning builds."""
from pathlib import Path
import csv
import hashlib
import sys
from audit import KIT, ROOT, dump, read, require

SEED = "BD-v1-20261231"
KNOWN = ["screens-ho", "darkrai-offense", "hazard-stack", "core-utility", "zama-screens",
         "hydrapple-fwg", "voltturn", "grassy-terrain-bo", "webs-ho", "blissdozo"]
RESERVED = {"electric": ["pincurchin-terrain", "ironhands-drum", "hawlucha-electric"],
            "wish": ["latias-wish", "empoleon-rocks", "sinistcha-calm"]}
PROTOCOL = [
    (1, "lock a complete anchor", [], []),
    (1, "leave only the starting species", [], []),
    (2, "force one removal move", ["rapidspin"], ["tentacruel-spin", "tsareena-spin"]),
    (2, "protect slot one and keep Haze available", ["haze"], ["toxapex-haze", "toxapex-pool"]),
    (3, "separate hazard and removal providers", ["stealthrock","rapidspin"],
     ["irontreads-support","greattusk-bulky","tentacruel-spin","clefable-rocks"]),
    (3, "remove one nature and preserve known moves", ["knockoff"], ["tentacruel-spin", "meowscarada-scarf"]),
    (4, "recover an exact pair with two moves", ["stealthrock", "rapidspin"],
     ["irontreads-support", "tentacruel-spin", "clefable-rocks"]),
    (5, "reserve the final remover", ["rapidspin"], ["tentacruel-spin", "tsareena-spin"]),
    (6, "lock the source and compare keeping against every swap", [], []),
    (3, "commit the wrong Toxapex before requiring Haze", ["haze"], ["toxapex-haze","toxapex-pool"]),
]
PILOT = [
    ("adv-screens-ho-01", "Glimmora as a locked single anchor, Speed reversal in paired control"),
    ("adv-darkrai-offense-02", "Species-only single, with missing coverage and Speed"),
    ("core-webs-ho-b", "Full catalog, compare widths 12 and 24 and all optimal paths"),
    ("core-trick-room-a", "Full catalog, new setter versus mere move presence"),
    ("hold-electric-02", "Sealed electric core with Volt Switch required"),
    ("adv-zama-screens-05", "Separate providers at three"),
    ("adv-hydrapple-fwg-06", "Remove one nature, require Knock Off, omit Speed"),
    ("adv-core-utility-10", "Same-species Haze dead end at three"),
    ("hold-wish-03", "Sealed Healing Wish core with Defog required"),
    ("adv-voltturn-07", "Exact two-move finish at four"),
    ("adv-grassy-terrain-bo-08", "Last-slot Rapid Spin at five"),
    ("adv-hazard-stack-09", "Keep versus all permitted slot/build swaps at six"),
]


def generate():
    rows = read(KIT / "reference-cores.json")["rows"]
    ref = {r["slug"]: r for r in rows if r["variant"] == "A"}
    with (ROOT / "Tools/Catalog/sets.tsv").open() as f:
        builds = {record["id"]:record["species"] for record in csv.DictReader(f, delimiter="\t")}
    reserved = {builds[b] for group in RESERVED.values() for b in group}
    require(not set(KNOWN).intersection(RESERVED), "holdout leakage")
    require(not reserved.intersection({s["species"] for r in rows for s in r["sets"]}), "holdout reuses a source form")
    cases = []

    def make(name, family, style, size, kind, transform, moves, required, parent=None, anchors=None):
        seed = hashlib.sha256((SEED + "/" + name).encode()).hexdigest()
        ordered = sorted(builds, key=lambda k: hashlib.sha256((seed + "/" + k).encode()).digest())
        imported, roots, occupied = [], list(anchors or []), set()
        if parent:
            r = ref[family]
            imported = list(range(min(len(r["sets"]), size)))
            if family == "screens-ho" and kind == 1:
                imported = [1]
            if kind == 10:
                imported = [0, 1]
                roots.append("toxapex-pool")
            occupied.update(r["sets"][i]["species"] for i in imported)
        occupied.update(builds[k] for k in roots)
        for b in ordered:
            if len(roots) + len(imported) >= size:
                break
            if builds[b] not in occupied | reserved | {builds[k] for k in required}:
                roots.append(b)
                occupied.add(builds[b])
        pool = list(required)
        for b in ordered:
            if len(pool) == 12:
                break
            if b not in pool and builds[b] not in reserved and (size == 6 or builds[b] not in occupied):
                pool.append(b)
        require(len(pool) == len(set(pool)) == 12, name + " pool")
        cases.append(dict(id=name, parent=parent, family=family, style=style, seed=seed, size=size,
                          split="adversarial" if parent else "holdout", transform=transform, moves=moves,
                          distinct=kind == 5, locks=([0] if kind in (1,4) else imported if kind == 9 else []),
                          evidence={2:"typesOnly",6:"knownMoves"}.get(kind,"complete"),
                          imported=imported, anchors=roots, pool=pool))

    for family in KNOWN:
        for i, (n, description, moves, providers) in enumerate(PROTOCOL, 1):
            make(f"adv-{family}-{i:02d}", family, ref[family]["category"], n, i, description, moves, providers,
                 parent=ref[family]["id"])
    for family, roots in RESERVED.items():
        for n in (1,2,3):
            electric = family == "electric"
            make(f"hold-{family}-{n:02d}", family, "Terrain offense" if electric else "Healing Wish balance",
                 n, 0, f"first {n} catalog anchors", ["voltswitch" if electric else "defog"],
                 ["rotomwash-pivot","ironcrown-specs"] if electric else ["corviknight-pivot","mandibuzz-defog"],
                 anchors=roots[:n])
    require(len(set(x["id"] for x in cases)) == len(cases) == 106, "duplicate IDs")
    require(len({(str(x["parent"]),tuple(x["imported"]),tuple(x["anchors"]),tuple(sorted(x["pool"])),
                  tuple(x["moves"]),x["evidence"],tuple(x["locks"])) for x in cases}) == len(cases), "duplicate domain")
    require(len({x["style"] for x in cases if x["parent"]}) >= 4, "Insufficient playstyles")
    require(not {x["family"] for x in cases if x["parent"]} & {x["family"] for x in cases if not x["parent"]},
            "family split")
    byid = {x["id"]:x for x in cases}
    baseline = {r["id"]:r for r in rows}
    pilot = []
    for key, check in PILOT:
        case = byid.get(key)
        pilot.append({"id":key, "check":check, "size":case["size"] if case else baseline[key]["members"],
                      "family":case["family"] if case else baseline[key]["slug"],
                      "partition":case["split"] if case else "known full catalog",
                      "builds":12 if case else 124})
    require(len(pilot) == 12 and all(sum(x["size"] == n for x in pilot) >= (2 if n <= 3 else 1)
                                     for n in range(1,7)), "pilot size coverage")
    return cases, pilot


if __name__ == "__main__":
    folder = Path(sys.argv[1])
    cases, pilot = generate()
    dump(folder / "scenarios.json", cases)
    dump(folder / "pilot.json", pilot)
    print("Generated 100 adversarial and six sealed inputs. Pilot", len(pilot))
