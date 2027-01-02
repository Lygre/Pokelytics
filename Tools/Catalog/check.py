"""Fail closed if the release resource, its relations, or the manifest are incomplete."""
import argparse
import base64
import hashlib
import json
import sqlite3
from contextlib import closing
from pathlib import Path

from coverage import summarize, require_coverage
from package import RESOURCES, ROOT, logical_hash

REVISION = "24c80eefdadc02bbcac1d3a3e69c9f89dad244f7"
SPRITE_REVISION = "9519e66d5cf998fe4453144cf5119c28113234a2"
ITEMS_HASH = "44e5b40fa8d93e6fae31e2a197b649b702d795334dbbc1229aa88aac492391f1"
SPRITE_HASH = "1d05531b0f3b995f6a4306d3142e2900d728846bb5f18589a902219ed2d3e9af"


def check(condition, message):
    if not condition:
        raise SystemExit("Catalog check failed: " + message)


def check_sprites(species, path=ROOT / "App/Sprites.sqlite"):
    """Check the actual packaged images independently of the battle-data revision."""
    check(path.is_file(), "missing sprite database")
    with closing(sqlite3.connect(path.resolve().as_uri() + "?mode=ro", uri=True)) as db:
        check(db.execute("PRAGMA integrity_check").fetchall() == [("ok",)], "sprite database integrity")
        check(db.execute("SELECT revision FROM provenance").fetchall() == [(SPRITE_REVISION,)], "sprite source")
        digest = hashlib.sha256()
        variants = {}
        for key, shiny, female, source, image in db.execute(
                "SELECT id, shiny, female, source, image FROM sprites ORDER BY id, shiny, female"):
            check(image[:4] == b"RIFF" and image[8:12] == b"WEBP", "sprite encoding for " + key)
            variants.setdefault((shiny, female), set()).add(key)
            digest.update(f"{key} {shiny} {female} {source}\n".encode() + hashlib.sha256(image).digest())
        check(variants.get((0, 0)) == variants.get((1, 0)) == set(species), "sprite form coverage")
        check(variants.get((0, 1)) == variants.get((1, 1)) and len(variants.get((0, 1), ())) == 101,
              "female sprite coverage")
        check(digest.hexdigest() == SPRITE_HASH, "sprite checksum " + digest.hexdigest())
        print("Verified", sum(map(len, variants.values())), "sprites across", len(species), "forms")


def check_item_icons(items, path=ROOT / "App/HeldItems.json"):
    """Every known item, including restricted imports, needs a verified PNG."""
    check(path.is_file(), "missing held-item artwork")
    raw = path.read_bytes()
    icons = json.loads(raw)
    check(set(icons) == set(items), "held-item coverage")
    for item, encoded in icons.items():
        png = base64.b64decode(encoded, validate=True)
        check(png.startswith(b"\x89PNG\r\n\x1a\n"), "item image encoding for " + item)
    check(hashlib.sha256(raw).hexdigest() == ITEMS_HASH, "held-item checksum")
    print("Verified", len(icons), "held-item icons")


def check_picker(ids):
    groups = json.loads((RESOURCES / "species-picker.json").read_text())
    check({name: len(values) for name, values in groups.items()} == {"cosmetic": 89, "NFE": 110, "LC": 226},
          "picker groups")
    extra = set().union(*groups.values())
    check(len(extra) == sum(map(len, groups.values())) and extra <= ids["species"].keys(), "invalid picker IDs")
    eligible = {key for key, species in ids["species"].items() if species["eligible"]}
    listed = eligible.difference(groups["cosmetic"])
    regular = eligible - extra

    # Independent snapshots of Showdown's BattleTeambuilderTable.tiers (client ff6bfb92).
    # Take the species IDs from formatSlices.OU to the end, or stop at formatSlices.NFE.
    def digest(entries):
        return hashlib.sha256("".join(key + "\n" for key in sorted(entries)).encode()).hexdigest()

    check(len(eligible) == 842 and len(listed) == 791 and
          digest(listed) == "ee9381684db2a375ca61c48ea314b69364a91dd110e5a1018c06a54b1a25e166", "Showdown OU list")
    check(len(regular) == 455 and
          digest(regular) == "e0d800ebdb7e98ad8c3e710c05e4dca31b86b629e57d54e08c0cce4c0a3c5088", "Showdown regular tiers")
    check(all(build["set"]["species"] in regular for build in ids["set"].values()), "hidden suggested species")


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
    check_picker(ids)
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
    check_sprites(ids["species"])
    check_item_icons(ids["item"])
    print("Library", json.dumps(report, sort_keys=True))
    print("Verified", counts, manifest["contentSHA256"])


if __name__ == "__main__":
    main()
