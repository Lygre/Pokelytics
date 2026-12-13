"""Fail closed if the release resource, its relations, or the manifest are incomplete."""
import argparse
import json
import sqlite3
from pathlib import Path

from coverage import summarize, require_coverage
from package import RESOURCES, logical_hash

REVISION = "24c80eefdadc02bbcac1d3a3e69c9f89dad244f7"


def check(condition, message):
    if not condition:
        raise SystemExit("Catalog check failed: " + message)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--db", type=Path, default=RESOURCES / "catalog.sqlite")
    parser.add_argument("--manifest", type=Path, default=RESOURCES / "catalog-manifest.json")
    args = parser.parse_args()
    manifest = json.loads(args.manifest.read_text())
    db = sqlite3.connect(args.db.resolve().as_uri() + "?mode=ro", uri=True)
    check(db.execute("PRAGMA integrity_check").fetchall() == [("ok",)], "SQLite integrity")
    meta = dict(db.execute("SELECT key,value FROM metadata"))
    check(meta.get("complete") == "true" and meta.get("revision") == REVISION, "fixture or wrong revision")
    check(meta.get("formatID") == "gen9ou" and meta.get("schemaVersion") == "2", "format or schema")
    check(manifest.get("source") == "https://github.com/smogon/pokemon-showdown"
          and manifest["formatID"] == "gen9ou" and manifest["revision"] == REVISION
          and manifest["schemaVersion"] == 2, "manifest provenance")
    check(manifest.get("quarantined") == [], "unexpected quarantined builds")
    check(manifest.get("rules") == json.loads(meta["rules"]), "inherited rules")
    check(logical_hash(db) == meta.get("contentRevision") == manifest["contentSHA256"], "logical checksum")
    counts = dict(db.execute("SELECT kind,count(*) FROM records GROUP BY kind"))
    for table in ("learnsets", "aliases"):
        counts[table] = db.execute(f"SELECT count(*) FROM {table}").fetchone()[0]
    check(counts == manifest["counts"], "record counts")
    floors = dict(species=800, move=600, ability=250, item=300, nature=25, set=120, aliases=900, learnsets=30000)
    check(all(counts[kind] >= floor for kind, floor in floors.items()), "release coverage")
    ids = {}
    for kind, record_id, payload in db.execute("SELECT kind,id,payload FROM records"):
        record = json.loads(payload)
        check(record_id == record["id"], "payload key mismatch")
        ids.setdefault(kind, {})[record_id] = record
    eligible = {kind: sum(row["eligible"] for row in ids[kind].values())
                for kind in ("species", "move", "ability", "item")}
    check(eligible == manifest.get("eligible"), "eligible record counts")
    references = set().union(*(rows.keys() for rows in ids.values()))
    learnsets = set(db.execute("SELECT species,move FROM learnsets"))
    check(all(s in ids["species"] and m in ids["move"] for s, m in learnsets), "orphan learnset")
    check(all(t in references for _, t in db.execute("SELECT alias,target FROM aliases")), "orphan alias")
    for s in ids["species"].values():
        check(all(a in ids["ability"] for a in s["abilities"]), "missing species ability")
        check(s["baseSpecies"] in ids["species"], "missing base species")
        check(all(i in ids["item"] for i in s["requiredItems"]), "missing required item")
        for field, kind in (("requiredMove", "move"), ("requiredAbility", "ability")):
            check(s[field] is None or s[field] in ids[kind], "missing " + field)
        for rule in s.get("formRules", []):
            check(rule["field"] in ("ability", "move", "item") and rule["value"] in ids[rule["field"]],
                  "unknown form trigger")
            target = ids["species"].get(rule["target"])
            check(target and target["num"] == s["num"], "invalid form target")
    check(all(type(m.get("priority")) is int for m in ids["move"].values()), "missing move priority")
    for record in ids["set"].values():
        check(all(record.get(field, "").strip() for field in
                  ("role", "strategyID", "purpose", "partners", "drawback", "source")), "missing set details")
        s = record["set"]
        check(record["validated"] and record["revision"] == REVISION and record["formatID"] == meta["formatID"],
              "unvalidated candidate")
        check(ids["species"][s["species"]]["eligible"] and s["ability"] in ids["species"][s["species"]]["abilities"],
              "invalid candidate species or ability")
        check(s["nature"] in ids["nature"] and (s["item"] is None or s["item"] in ids["item"]), "candidate references")
        check(all((s["species"], m) in learnsets for m in s["moves"]), "candidate learnset mismatch")
    report = summarize(ids["set"].values(), {key: r["num"] for key, r in ids["species"].items()})
    require_coverage(report)
    print("Library", json.dumps(report, sort_keys=True))
    print("Verified", counts, manifest["contentSHA256"])


if __name__ == "__main__":
    main()
