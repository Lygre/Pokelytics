"""Compare deterministic content only. Ignore logs, database bytes, handles, clocks and host metadata."""
from pathlib import Path
import sys
from audit import dump, read, require
from verify import fingerprint


def ledger(directory):
    entries = {p.name:fingerprint(read(p)) for p in sorted(directory.glob("*.json"))
               if not p.name.endswith(".timing.json") and p.name not in ("ledger.json", "inputs.json")}
    require("validator.json" in entries and "observed.json" in entries and "review.json" in entries,
            "incomplete replay")
    return {"schema":1, "files":entries,"digest":fingerprint(entries)}


if __name__ == "__main__":
    previous = None
    for arg in sys.argv[1:]:
        path = Path(arg)
        current = ledger(path)
        file = path / "ledger.json"
        if file.exists():
            require(read(file) == current, f"integrity error {path}")
        else:
            dump(file,current)
        print(path, len(current["files"]), "deterministic JSON records", current["digest"])
        if previous:
            a,b = previous["files"],current["files"]
            diff = [k for k in sorted(set(a)|set(b)) if a.get(k) != b.get(k)]
            require(not diff, "unstable replay " + str(diff))
            print("Deterministic replay matched")
        previous = current
