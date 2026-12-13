"""Offline regression checks. Run with python3 -m unittest discover -s Tools/Catalog."""
import json
import sqlite3
import subprocess
import sys
import tempfile
import unittest
from contextlib import closing
from pathlib import Path
from unittest.mock import patch

import package


class CatalogTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.directory = Path(directory.name)

    def extract_sets(self, lines, *, bad_header=False):
        checkout = package.ROOT / ".upstream/pokemon-showdown"
        if not (checkout / "dist/sim/index.js").is_file():
            self.skipTest("Build pinned Showdown with Tools/Catalog/prepare.sh to test extraction")
        tsv = self.directory / "input.tsv"
        output = self.directory / "sets.json"
        tsv.write_text("\n".join(lines) + "\n")
        result = subprocess.run(["node", Path(__file__).with_name("extract.cjs"), checkout, output,
                                 "--sets-only", tsv], text=True, capture_output=True)
        if bad_header:
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("header", result.stderr)
            return
        self.assertEqual(result.returncode, 0, result.stderr)
        return json.loads(output.read_text())

    def test_release_coverage(self):
        with closing(sqlite3.connect(package.RESOURCES / "catalog.sqlite")) as db:
            entries = [json.loads(row[0]) for row in db.execute("SELECT payload FROM records WHERE kind='set'")]
            numbers = {key: json.loads(value)["num"] for key, value in db.execute(
                "SELECT id,payload FROM records WHERE kind='species'")}
        self.assertGreaterEqual(len(entries), 120)
        self.assertGreaterEqual(len({numbers[r["set"]["species"]] for r in entries}), 60)
        with self.subTest("delivery"):
            import coverage
            report = coverage.summarize(entries, numbers)
            self.assertGreaterEqual(report["multipleStrategies"], 30)
            self.assertEqual(report["gaps"], [])
            self.assertEqual(report["missingOriginals"], [])
            self.assertEqual(report["duplicates"], [])
            self.assertEqual(report["incomplete"], [])
            coverage.require_coverage(report)
            for key, insufficient in [("builds", 119), ("numbers", 59), ("multipleStrategies", 29),
                                      ("gaps", ["Screens"]), ("missingOriginals", ["kingambit-endgame"]),
                                      ("duplicates", ["copy"]), ("incomplete", ["unknown"])]:
                with self.subTest(key=key), self.assertRaisesRegex(SystemExit, key):
                    coverage.require_coverage({**report, key: insufficient})

    def test_distinct_strategies_require_more_than_cosmetics_or_training_tweaks(self):
        import coverage
        with closing(sqlite3.connect(package.RESOURCES / "catalog.sqlite")) as db:
            original = json.loads(db.execute("SELECT payload FROM records WHERE kind='set' AND id='rotomwash-pivot'").fetchone()[0])
        build = original["set"]
        twin = {**original, "id": "twin", "strategyID": "new", "set": {**build, "moves": build["moves"][::-1]}}
        changed = {**original, "id": "training", "strategyID": "tweak",
                   "set": {**build, "evs": {**build["evs"], "hp": 244}}}
        form = {**original, "id": "form", "set": {**build, "species": "rotomheat"}}
        empty = {**original, "id": "empty", "partners": "  "}
        report = coverage.summarize([original, twin, changed, form, empty], {"rotomwash": 479, "rotomheat": 479})
        self.assertEqual(report["numbers"], 1)
        self.assertEqual(report["multipleStrategies"], 0)
        self.assertIn("twin", report["duplicates"])
        self.assertIn("empty", report["incomplete"])
        self.assertIn("kingambit-endgame", report["missingOriginals"])
        self.assertIn("Screens", report["gaps"])

    def test_tsv_requires_a_known_header(self):
        self.extract_sets(["id\tspecies", "bad\tDragonite"], bad_header=True)

    def test_cosmetic_and_effective_forms_do_not_pad_the_library(self):
        header = "id\tspecies\titem\tability\tnature\tevs\ttera\tmoves\trole\tstrategyID\tpartners\tdrawback\tivs\tpurpose"
        west = ("west\tGastrodon\tLeftovers\tStorm Drain\tCalm\t252 HP / 252 SpD\tWater\tSurf / Earth Power / "
                "Recover / Ice Beam\tDefense\tstorm\tFire-types\tSlow\t0 Atk\tAbsorb Water attacks")
        mask = ("mask\tOgerpon\tWellspring Mask\tWater Absorb\tJolly\t252 Atk / 252 Spe\tWater\tIvy Cudgel / "
                "Power Whip / Play Rough / Swords Dance\tSetup\tdance\tScreens\tFixed item\t\tBoost Attack")
        result = self.extract_sets([header, west, west.replace("west\tGastrodon", "east\tGastrodon-East"),
                                    mask, mask.replace("mask\tOgerpon", "form\tOgerpon-Wellspring")])
        self.assertEqual([r["id"] for r in result["records"]["set"]], ["west", "mask"])
        self.assertEqual([r["id"] for r in result["quarantine"]], ["east", "form"])
        for rejected in result["quarantine"]:
            self.assertIn("Duplicate build", rejected["reasons"][0])

    def test_rejected_rows_are_retained_and_never_counted(self):
        header = "id\tpurpose\tspecies\titem\tability\tnature\tevs\ttera\tmoves\trole\tstrategyID\tpartners\tdrawback\tivs"
        good = ("original\tClean up\tDragonite\tHeavy-Duty Boots\tMultiscale\tAdamant\t252 Atk / 252 Spe"
                "\tNormal\tEarthquake / Extreme Speed / Dragon Dance / Ice Spinner\tSetup\tdance\tScreen setter\tBurn\t")
        result = self.extract_sets([
            header, good, good, "short\tbad", good.replace("original", "bad-iv") + "32 Spe",
            good.replace("original", "reordered").replace("Earthquake / Extreme Speed", "Extreme Speed / Earthquake"),
            good.replace("original", "illegal").replace("Earthquake", "Spore"),
        ])
        self.assertEqual([r["id"] for r in result["records"]["set"]], ["original"])
        rejected = {r["id"]: " ".join(r["reasons"]).lower() for r in result["quarantine"]}
        for key, reason in [("original", "duplicate id"), ("short", "column"), ("bad-iv", "iv"),
                            ("reordered", "duplicate build"), ("illegal", "spore")]:
            self.assertIn(reason, rejected[key])

    def test_staging_stays_outside_resources_and_identical_rebuild_keeps_the_file(self):
        path = self.directory / "catalog.sqlite"
        data = {"metadata": {"revision": "first"}, "records": {}, "aliases": [], "learnsets": []}
        digest = package.write_db(path, data)
        original = path.stat().st_ino
        logical_hash = package.logical_hash

        def observe_staging(db):
            self.assertEqual(list(self.directory.rglob("catalog.sqlite")), [path])
            return logical_hash(db)

        with patch.object(package, "logical_hash", side_effect=observe_staging):
            self.assertEqual(package.write_db(path, data), digest)
        self.assertEqual(path.stat().st_ino, original)

        # A stale checksum stored in the existing file must not hide damaged rows.
        with closing(sqlite3.connect(path)) as db:
            db.execute("UPDATE metadata SET value='damaged' WHERE key='revision'")
            db.commit()
        self.assertEqual(package.write_db(path, data), digest)
        with closing(sqlite3.connect(path)) as db:
            self.assertEqual(package.logical_hash(db), digest)

        path.write_bytes(b"broken database")
        data["metadata"]["revision"] = "second"
        self.assertNotEqual(package.write_db(path, data), digest)
        with closing(sqlite3.connect(path)) as db:
            self.assertEqual(db.execute("SELECT value FROM metadata WHERE key='revision'").fetchone(), ("second",))

    def test_manifest_must_describe_the_bundled_format(self):
        manifest = json.loads((package.RESOURCES / "catalog-manifest.json").read_text())
        path = self.directory / "manifest.json"
        for field, value, reason in [
            ("source", "wrong", "manifest provenance"),
            ("quarantined", ["unexpected"], "quarantined builds"),
            ("rules", [], "inherited rules"),
            ("eligible", {}, "eligible record counts"),
        ]:
            with self.subTest(field=field):
                path.write_text(json.dumps({**manifest, field: value}))
                result = subprocess.run([sys.executable, Path(__file__).with_name("check.py"), "--manifest", path],
                                        text=True, capture_output=True)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(reason, result.stderr)
