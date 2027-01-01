"""Build the application resource and fast test subset from a pinned extraction."""
import hashlib
import json
import sqlite3
import sys
import tempfile
from contextlib import closing
from itertools import zip_longest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
RESOURCES = ROOT / "Sources/PokelyticsCore/Resources"
FIXTURES = ROOT / "Tests/PokelyticsCoreTests/Fixtures"
TABLES = {
    "metadata": "key TEXT PRIMARY KEY, value TEXT NOT NULL",
    "records": "kind TEXT, id TEXT, payload TEXT NOT NULL, PRIMARY KEY(kind,id)",
    "aliases": "alias TEXT PRIMARY KEY, target TEXT NOT NULL",
    "learnsets": "species TEXT, move TEXT, PRIMARY KEY(species,move)",
}


def compact(record):
    return json.dumps(record, ensure_ascii=False, sort_keys=True, separators=(",", ":"))


def write_json(path, value):
    path.write_text(json.dumps(value, ensure_ascii=False, sort_keys=True, indent=2) + "\n", encoding="utf8")


def rows_for(data):
    records = [(kind, record["id"], compact(record)) for kind, values in data["records"].items() for record in values]
    return {
        "metadata": data["metadata"].items(),
        "records": records,
        "aliases": data["aliases"],
        "learnsets": data["learnsets"],
    }


def logical_hash(db):
    """Hash UTF-8 canonical JSON lines in primary key order; independent of SQLite version."""
    digest = hashlib.sha256()
    for table in sorted(TABLES):
        # Stable ordering even if an implementation uses rowid tables.
        order = "1,2" if table in ("learnsets", "records") else "1"
        # The derived digest cannot include itself.
        predicate = " WHERE key != 'contentRevision'" if table == "metadata" else ""
        for row in db.execute(f"SELECT * FROM {table}{predicate} ORDER BY {order}"):
            digest.update((compact([table, *row]) + "\n").encode("utf8"))
    return digest.hexdigest()


def matches_snapshot(path, generated):
    """Keep a healthy, identical snapshot even when SQLite's writer version differs."""
    if not path.is_file():
        return False
    try:
        with closing(sqlite3.connect(path.resolve().as_uri() + "?mode=ro", uri=True)) as existing:
            if existing.execute("PRAGMA integrity_check").fetchall() != [("ok",)]:
                return False
            # Compare the schema and actual rows, including the stored content digest.
            return all(a == b for a, b in zip_longest(existing.iterdump(), generated.iterdump()))
    except sqlite3.DatabaseError:
        return False


def write_db(path, data):
    # SwiftPM scans resource directories recursively. A second catalog.sqlite there
    # makes a simultaneous app build fail before the atomic replacement happens.
    staging = ROOT / ".upstream"
    staging.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=staging) as directory:
        tmp = Path(directory) / "catalog.sqlite"
        with closing(sqlite3.connect(tmp)) as db:
            with db:
                for name, rows in rows_for(data).items():
                    db.execute(f"CREATE TABLE {name} ({TABLES[name]}) WITHOUT ROWID")
                    fields = "?,?,?" if name == "records" else "?,?"
                    db.executemany(f"INSERT INTO {name} VALUES ({fields})", sorted(rows))
            digest = logical_hash(db)
            with db:
                db.execute("INSERT INTO metadata VALUES ('contentRevision', ?)", (digest,))
            if matches_snapshot(path, db):
                return digest
        tmp.replace(path)
    return digest


def subset(data):
    records = data["records"]
    ids = {"rotomwash", "rotomheat", "rotom", "shedinja", "kingambit", "irontreads", "dragonite",
           "primarina", "dragapult", "clefable", "rillaboom"}
    species = [s for s in records["species"] if s["id"] in ids]
    sets = [r for r in records["set"] if r["set"]["species"] in ids]
    learnsets = [row for row in data["learnsets"] if row[0] in ids]
    moves = {row[1] for row in learnsets}
    abilities = {a for s in species for a in s["abilities"]}
    items = {s["set"]["item"] for s in sets} | {"leftovers", "heavydutyboots", "pokeball"}
    kept = {"species": species, "set": sets, "move": [m for m in records["move"] if m["id"] in moves],
            "ability": [a for a in records["ability"] if a["id"] in abilities],
            "item": [i for i in records["item"] if i["id"] in items], "nature": records["nature"]}
    valid_ids = {r["id"] for rows in kept.values() for r in rows}
    return {"records": kept, "metadata": {**data["metadata"], "complete": "false", "revision": "fixture-2"},
            "aliases": [row for row in data["aliases"] if row[1] in valid_ids], "learnsets": learnsets}


def main():
    data = json.loads(Path(sys.argv[1]).read_text())
    if data["metadata"]["schemaVersion"] != "2" or data["quarantine"]:
        raise SystemExit("Inspect extraction schema and quarantine before replacing bundled data")
    digest = write_db(RESOURCES / "catalog.sqlite", data)
    counts = {kind: len(rows) for kind, rows in data["records"].items()}
    eligible = {kind: sum(r["eligible"] for r in rows) for kind, rows in data["records"].items() if rows and "eligible" in rows[0]}
    manifest = {
        "source": "https://github.com/smogon/pokemon-showdown", "revision": data["metadata"]["revision"],
        "schemaVersion": 2, "formatID": "gen9ou", "contentSHA256": digest,
        "counts": {**counts, "aliases": len(data["aliases"]), "learnsets": len(data["learnsets"])},
        "eligible": eligible, "quarantined": data["quarantine"], "rules": json.loads(data["metadata"]["rules"]),
    }
    write_json(RESOURCES / "catalog-manifest.json", manifest)
    write_json(RESOURCES / "species-picker.json", data["picker"])
    write_db(FIXTURES / "fixture.sqlite", subset(data))
    write_json(FIXTURES / "type-chart.json", data["chart"])
    print("Logical SHA-256", digest)


if __name__ == "__main__":
    main()
