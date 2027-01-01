"""Validate the local data package and links independently of its display."""
from html.parser import HTMLParser
from pathlib import Path
from collections import Counter
import csv
import json
import re
import sys
from build import HERE, KIT, read, require, sha, ledger
from generate import generate


class Page(HTMLParser):
    def __init__(self,root):
        super().__init__()
        self.root=root
        self.ids=set()
        self.groups=Counter()
        self.pilot=set()
        self.links=0

    def handle_starttag(self, tag, attrs):
        fields=dict(attrs)
        if tag=="details":
            k=fields["id"]
            require(k not in self.ids,k+" duplicate")
            self.ids.add(k)
            self.groups[fields["data-group"]]+=1
            if fields["data-pilot"]=="1":
                self.pilot.add(k)
        if tag=="a":
            target=fields["href"]
            if not target.startswith("https://pokepast.es/"):
                require((self.root/target).is_file(),"missing "+target)
                self.links+=1
        require("src" not in fields,"view requires a dependency")


def check_choices(row):
    f=row["fixture"]
    if row["id"].endswith("-a"):
        require(f["choices"]=="First listed options" and not f["changesFromA"],"unexpected A edits")
        return
    # Split at each named species. A slash between EVs is part of the same token.
    known={}
    for section in re.split(r" / (?=[^/·]+ · )",f["choices"]):
        who,text=section.split(" · ",1)
        known[re.sub(r" \([MF]\)$","",who)]=text.split(", ")
    for edit in f["changesFromA"]:
        name=f["sets"][edit["member"]-1]["species"]
        field,v=edit["field"],edit["B"]
        want=known[name]
        if field=="moves":
            for left,right in zip(edit["A"],v):
                if left!=right:
                    want.remove(right)
        elif field=="evs":
            evs=next(t for t in want if t.startswith("EVs: "))
            pairs=[z.split() for z in evs[5:].split(" / ")]
            require({stat.lower():int(n) for n,stat in pairs}==v,row["id"]+" EV edits")
            want.remove(evs)
        else:
            want.remove({"item":v,"nature":v+" Nature","teraType":"Tera Type: "+v}[field])
    require(not any(known.values()),row["id"]+" unverified choice "+str(known))


def check(root):
    ev=root/"evidence"
    actual=ledger(ev)
    proof=read(root/"replay-proof.json")
    require(actual==read(ev/"ledger.json") and actual["digest"]==proof["first"]==proof["second"] and
            len(actual["files"])==proof["records"]==198 and proof["review"]==[], "bad proof")
    for file in ["protocol.md","baseline-v1.json","reduced-v1.json"]:
        require(sha(root/file)==sha(HERE/file),file+" changed")
    def rows(name):
        with (root/(name+".csv")).open(newline="") as fh: return list(csv.DictReader(fh))
    refs,other,families,times=map(rows,["references","scenarios","families","timing"])
    require([len(refs),len(other),len(families)]==[36,106,35],"row counts")
    ids={r["id"] for r in refs+other}
    require(set(read(root/"baseline-v1.json")["rows"])==ids==set(read(ev/"observed.json")["rows"]), "baseline coverage")
    require(read(ev/"review.json")==[], "quality changes require explicit review")
    for run in ("a","b"):
        require({r["id"] for r in times if r["run"]==run}==ids and
                all(float(r["milliseconds"])>=0 for r in times), "missing timing data")
    matrix=read(root/"matrix.json")
    require({r["id"] for r in matrix}=={r["id"] for r in refs},"missing fixture identity")
    for item in matrix: check_choices(item)
    require({r["id"] for r in matrix if not r["fixture"]["repositoryEqual"]}==
            {"core-hazard-stack-b"},"review changed fixture delta")
    require(len({r["source"] for r in matrix})==19,"source count")
    scenarios,pilot=generate()
    require(scenarios==read(ev/"scenarios.json") and pilot==read(ev/"pilot.json"),"generator drift")
    require(len({s["family"] for s in scenarios if s["split"]=="holdout"})==2,"holdout count")
    require(len({tuple(read(ev/(s["id"]+".scenario.json"))["fields"])+tuple(sorted(s["pool"])) for s in scenarios})==106,
            "duplicate realized inputs")
    require([sum(k["size"]==n for k in pilot) for n in range(1,7)]==[2,3,4,1,1,1],"pilot sizes")
    for k in read(root/"pilot.json"):
        require((root/k["evidence"]).is_file() and k["baseline"]["id"]==k["id"],"pilot evidence")
    page=Page(root)
    page.feed((root/"compare.html").read_text())
    page.close()
    require(page.ids==ids and page.groups==Counter(active=34,archived=2,adversarial=100,holdout=6) and
            page.pilot=={k["id"] for k in pilot}, "HTML coverage")
    require(all(row["id"] in ids and (row["betterAdditions"] or row["status"]=="impossibleRoot") for row in rows("losses")),
            "missing contrast team")
    require(len(read(ev/"mutations.json"))==11 and len(read(ev/"library.json")["namedSaves"])==108,"missing checks")
    require(len(read(root/"fixture-paths.json"))==37 and len(read(root/"beam-paths.json")["records"])==340,"missing traces")
    require(not read(root/"extended-validation.json")["errors"],"legality errors")
    print("Verified",len(ids),"case IDs,",len(times),"timing rows and",page.links,"local links. All 17 B change lists matched.")


if __name__=="__main__":
    check(Path(sys.argv[1]))
