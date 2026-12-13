"""Audit the authored build library independently of Swift and Showdown."""
import json
import sqlite3
from collections import Counter, defaultdict
from contextlib import closing

from package import RESOURCES

ORIGINALS = set("""
    kingambit-endgame irontreads-support dragonite-dance primarina-pivot dragapult-specs clefable-rocks
    rillaboom-band rillaboom-dance greattusk-bulky greattusk-offensive corviknight-pivot skarmory-spikes
    tinglu-phaze glimmora-lead ninetalesalola-veil grimmsnarl-screens blissey-support slowkinggalar-pivot
    rotomwash-pivot gholdengo-scarf gholdengo-setup alomomola-wish cinderace-pivot zapdos-bulky
""".split())
CATEGORIES = {"Fast offense", "Defense", "Utility", "Removal", "Setup", "Pivot", "Weather", "Screens", "Slow support"}


def summarize(records, numbers):
    """Numbers group related forms. Reordered attacks and training alone never give a second strategy."""
    keys, accepted, strategies, roles = set(), set(), defaultdict(list), Counter()
    duplicates, incomplete = [], []
    for record in records:
        name, build = record["id"], record["set"]
        if not record["validated"] or not all(record.get(k, "").strip()
                                              for k in ("strategyID", "role", "purpose", "partners", "drawback")):
            incomplete.append(name)
            continue
        number = numbers[build["species"]]
        moves = tuple(sorted(build["moves"]))
        key = (build["species"], build["item"], build["ability"], build["nature"], build["level"],
               tuple(sorted(build["ivs"].items())), tuple(sorted(build["evs"].items())), build["teraType"], moves)
        if key in keys:
            duplicates.append(name)
            continue
        keys.add(key)
        accepted.add(name)
        strategies[number].append((record["strategyID"], moves))
        roles[record["role"]] += 1

    def multiple(variants):
        return any(a != b and x != y for a, x in variants for b, y in variants)

    return {"builds": len(keys), "numbers": len(strategies), "roles": dict(roles),
            "multipleStrategies": sum(map(multiple, strategies.values())),
            "gaps": sorted(CATEGORIES.difference(roles)), "missingOriginals": sorted(ORIGINALS - accepted),
            "duplicates": sorted(duplicates), "incomplete": sorted(incomplete)}


def require_coverage(report):
    failures = [key for key in ("gaps", "missingOriginals", "duplicates", "incomplete") if report[key]]
    for key, minimum in {"builds": 120, "numbers": 60, "multipleStrategies": 30}.items():
        if report[key] < minimum:
            failures.append(key)
    if failures:
        raise SystemExit("Catalog coverage failed for " + ", ".join(failures) + "\n" + json.dumps(report))


if __name__ == "__main__":
    path = RESOURCES / "catalog.sqlite"
    with closing(sqlite3.connect(path.resolve().as_uri() + "?mode=ro", uri=True)) as db:
        rows = [json.loads(r[0]) for r in db.execute("SELECT payload FROM records WHERE kind='set' ORDER BY id")]
        dex = {key: json.loads(value)["num"] for key, value in db.execute(
            "SELECT id,payload FROM records WHERE kind='species'")}
    report = summarize(rows, dex)
    print(json.dumps(report, sort_keys=True, indent=2))
    require_coverage(report)
