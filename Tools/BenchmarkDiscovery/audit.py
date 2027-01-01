"""Offline preflight. The kit and the concurrent fixture suite are read-only."""
from pathlib import Path
import hashlib
import importlib.util
import json
import os
import sqlite3
import subprocess
import sys

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
KIT = Path(os.environ.get("POKELYTICS_KIT", ROOT.parent / "Pokelytics_Reference_Kit")).resolve()
LOCAL = ROOT / "Fixtures/SmogonCores"
DB = ROOT / "Sources/PokelyticsCore/Resources/catalog.sqlite"
SHOW = ROOT / ".upstream/pokemon-showdown"
DIGEST = "10a37449d4ee78445987a9139a31455fb5e2841540e65c7b2ca639a20914d775"
REV = "24c80eefdadc02bbcac1d3a3e69c9f89dad244f7"
HISTORICAL = "0965e822338ee3e753c6bc4b7fdd95339c59b50c"
HAZARD = "core-hazard-stack-b"


def read(path):
    return json.loads(path.read_text())


def dump(path, obj, compact=False):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(obj, ensure_ascii=False, sort_keys=True,
                               indent=None if compact else 2, allow_nan=False) + "\n")


def sha(p):
    return hashlib.sha256(p.read_bytes()).hexdigest()


def require(ok, why):
    if not ok:
        raise ValueError(why)


def git(cwd, *args):
    return subprocess.check_output(["git", *args], cwd=cwd, text=True).strip()


def check_ids(rows, ids):
    actual = [row["id"] for row in rows]
    require(len(set(actual)) == len(actual) == len(ids) and set(actual) == set(ids),
            f"invalid fixture roster {sorted(set(actual) ^ set(ids))} or duplicate ID")


def validate_digest(digest):
    require(digest == DIGEST, f"invalid catalog digest {digest} expected {DIGEST}")


def inspect():
    manifest = read(KIT / "reference-cores.json")
    validate_digest(manifest["catalogDigest"])
    require(manifest["catalogRepositoryCommit"] == HISTORICAL and manifest["format"] == "gen9ou"
            and manifest["showdownRevision"] == REV, "reference version drift")
    hashes = {name: digest for digest, name in
              (s.split() for s in (KIT / "SHA256SUMS").read_text().splitlines())}
    require(len(hashes) == 136 and all(sha(KIT / name) == digest for name, digest in hashes.items()),
            "kit checksum mismatch")
    require(read(KIT / "type-chart.json") == read(ROOT / "Tests/PokelyticsCoreTests/Fixtures/type-chart.json"),
            "type chart changed")
    module = importlib.util.spec_from_file_location("catalog_pack", ROOT / "Tools/Catalog/package.py")
    pack = importlib.util.module_from_spec(module)
    module.loader.exec_module(pack)
    with sqlite3.connect(DB.as_uri() + "?mode=ro", uri=True) as db:
        meta = dict(db.execute("SELECT * FROM metadata"))
        validate_digest(pack.logical_hash(db))
        validate_digest(meta["contentRevision"])
        require(meta["revision"] == REV and meta["complete"] == "true" and meta["formatID"] == "gen9ou",
                "incompatible catalog")
    require(git(SHOW, "rev-parse", "HEAD") == REV and not git(SHOW, "status", "--porcelain", "-uno"),
            "Showdown checkout differs from pinned revision")
    local = read(LOCAL / "index.json")
    rows = manifest["rows"]
    ids = {x["id"] for x in rows}
    require(len(ids) == 36 and len({x["url"] for x in rows}) == len({x["slug"] for x in rows}) == 19,
            "invalid reference cardinalities")
    check_ids(rows, ids)
    check_ids(local, ids)
    check_ids(read(KIT / "controls.json"), ids)
    require({p.stem for p in LOCAL.glob("*.txt")} == ids, "unindexed local fixture")
    require([sum(r["members"] == n for r in rows) for n in (2, 3)] == [19, 17], "wrong sizes")
    require({r["id"] for r in rows if r["archived"]} ==
            {"core-standard-rain-a", "core-standard-rain-b"}, "archive change")
    blocks = (KIT / "All_Cores.txt").read_text().strip().split("=== [gen9ou] ")[1:]
    require(len(blocks) == len(rows), "combined kit team count")
    for block,r in zip(blocks, rows):
        header, body = block.split(" ===", 1)
        require(header == r["id"] and body.strip() == (KIT / r["showdownFile"]).read_text().strip(),
                "combined kit text " + r["id"])
    diffs, variants, sources = [], {}, {}
    for r in rows:
        name = r["id"]
        entry = next(x for x in local if x["id"] == name)
        require(name == "core-" + r["slug"] + "-" + r["variant"].lower(), name)
        sources.setdefault(r["slug"], set()).add((r["url"], r["sourceSha256"]))
        variants.setdefault(r["slug"], []).append(r["variant"])
        # The frozen kit predates the focused UI assignments. check-smogon-cores.cjs
        # validates them separately, and the full local index is still hashed below.
        shared_keys = set(entry) - {"focusedPlatform", "focusedFeatures"}
        for key in shared_keys | {"name", "category", "members", "choices", "moves", "resist",
                                 "support", "threat", "features", "goal", "url", "archived"}:
            if entry.get(key) != r.get(key):
                diffs.append([name, key, entry.get(key), r.get(key)])
        text = (LOCAL / (name + ".txt")).read_text()
        require(text.startswith(f"=== [gen9ou] {r['name']} {r['variant']} ===\n\n"), "header " + name)
        team_path = KIT / r["showdownFile"]
        require(sha(team_path) == r["showdownSha256"], "kit import content changed " + name)
        a, b = text.splitlines()[2:], team_path.read_text().splitlines()
        if a != b:
            require(len(a) == len(b), f"{name} line count {len(a)} != {len(b)}")
            for i, (left, right) in enumerate(zip(a, b)):
                if left != right:
                    slot = sum(line.startswith("- ") for line in b[:i+1])
                    diffs.append([name, f"move {slot}", left, right])
    require(all(len(v) == 1 for v in sources.values()), "source family split")
    require(all(sorted(v) == (["A"] if k in ("hoopa-u-pivot-spam", "torn-hatt") else ["A","B"])
                for k, v in variants.items()), "A/B mismatch")
    expected = [[HAZARD, "move 3", "- Spikes", "- Whirlwind"],
                [HAZARD, "move 4", "- Stealth Rock", "- Spikes"]]
    # An owner-approved concurrent correction is acceptable after explicit baseline review.
    require(diffs in (expected, []), f"unexpected local/kit deltas [id, field, local, kit] {diffs}")
    paths = [ROOT / "Package.swift", ROOT / "Tools/Catalog/sets.tsv", ROOT / "Tools/Catalog/package.py",
             ROOT / "Tests/PokelyticsCoreTests/SmogonCoreTests.swift", ROOT / "Tools/check-smogon-cores.cjs"]
    for glob in ["Sources/PokelyticsCore/**/*.swift", "Sources/PokelyticsCore/Resources/*",
                 "Fixtures/SmogonCores/*", "App/BuilderPicks.swift",
                 "App/AdaptivePlanner.swift", "App/PlanModes.swift", "App/InsightsView.swift", "App/PreferenceSession.swift",
                 "App/TeamLibraryStore.swift", "App/LibraryTransport.swift", "Tools/BenchmarkDiscovery/*.swift",
                 "Tools/BenchmarkDiscovery/Storage/*.swift", "Tools/BenchmarkDiscovery/*.cjs",
                 "Tools/BenchmarkDiscovery/*.py", "Tools/BenchmarkDiscovery/*.sh", "Tools/BenchmarkDiscovery/*.json",
                 "Tools/BenchmarkDiscovery/protocol.md"]:
        paths.extend(p for p in ROOT.glob(glob) if p.is_file())
    return dict(revision=REV, catalog=DIGEST, kit=sha(KIT / "SHA256SUMS"), localDifferences=diffs,
                kitCommit=HISTORICAL, checkout=git(ROOT, "rev-parse", "HEAD"),
                branch=git(ROOT, "branch", "--show-current"),
                inputs={str(p.relative_to(ROOT)): sha(p) for p in sorted(set(paths))})


if __name__ == "__main__":
    stamp = inspect()
    file = Path(sys.argv[1])
    # UI test helpers are not compiled into this executable. Keep the contextual
    # observations separate so a concurrent UI change invalidates only its UI evidence.
    ui = {str(p.relative_to(ROOT)):sha(p) for p in sorted((ROOT/"SharedUITests").glob("*.swift"))}
    ui_file = file.with_suffix(".ui.json")
    if not ui_file.exists():
        dump(ui_file,ui)
    elif read(ui_file) != ui:
        prior = read(ui_file)
        changes = {key:{"before":prior.get(key),"after":ui.get(key)} for key in sorted(set(prior)|set(ui))
                   if prior.get(key) != ui.get(key)}
        dump(file.with_suffix(".ui-changes.json"),changes)
        print("UI context changed, review these separately from engine results:",list(changes))
    if file.exists():
        old = read(file)
        changed = sorted(k for k in set(old["inputs"]) | set(stamp["inputs"])
                         if old["inputs"].get(k) != stamp["inputs"].get(k))
        require(old == stamp, f"inputs changed during replay {changed} (also check kit and HEAD)")
    else:
        dump(file, stamp)
    print("Reconciled 36 IDs, 19 sources, 89 appearances.", stamp["localDifferences"])
