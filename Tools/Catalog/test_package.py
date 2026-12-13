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

    def test_tsv_requires_a_known_header(self):
        self.extract_sets(["id\tspecies", "bad\tDragonite"], bad_header=True)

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
            ("rules", [], "inherited rules"),
            ("eligible", {}, "eligible record counts"),
        ]:
            with self.subTest(field=field):
                path.write_text(json.dumps({**manifest, field: value}))
                result = subprocess.run([sys.executable, Path(__file__).with_name("check.py"), "--manifest", path],
                                        text=True, capture_output=True)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(reason, result.stderr)
