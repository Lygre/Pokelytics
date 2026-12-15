"""The release gate must detect missing art even when the underlying catalog is healthy."""
import json
import sqlite3
import tempfile
import unittest
from contextlib import closing
from pathlib import Path

from check import check_item_icons, check_sprites
from package import RESOURCES, ROOT


class SpriteTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        with closing(sqlite3.connect(RESOURCES / "catalog.sqlite")) as db:
            cls.items = {row[0] for row in db.execute("SELECT id FROM records WHERE kind='item'")}
            cls.forms = {row[0] for row in db.execute("SELECT id FROM records WHERE kind='species'")}

    def test_release_matches_catalog_and_rejects_new_unmapped_form(self):
        check_sprites(self.forms)
        with self.assertRaisesRegex(SystemExit, "sprite form coverage"):
            check_sprites(self.forms | {"missingform"})

    def test_wrong_art_for_a_valid_form_fails_the_checksum(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "sprites.sqlite"
            with closing(sqlite3.connect(ROOT / "App/Sprites.sqlite")) as source, closing(sqlite3.connect(path)) as db:
                source.backup(db)
                db.execute("""UPDATE sprites SET image = (SELECT image FROM sprites
                              WHERE id='rotom' AND shiny=0 AND female=0) WHERE id='rotomwash'""")
                db.commit()
            with self.assertRaisesRegex(SystemExit, "sprite checksum"):
                check_sprites(self.forms, path)

    def test_item_art_covers_imports_and_rejects_wrong_icon(self):
        check_item_icons(self.items)
        with self.assertRaisesRegex(SystemExit, "held-item coverage"):
            check_item_icons(self.items | {"newitem"})
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "HeldItems.json"
            icons = json.loads((ROOT / "App/HeldItems.json").read_bytes())
            icons["leftovers"] = icons["lifeorb"]
            path.write_text(json.dumps(icons, indent=2) + "\n")
            with self.assertRaisesRegex(SystemExit, "held-item checksum"):
                check_item_icons(self.items, path)
