"""Exercise the real verification entry point on isolated records from a completed quick run."""
from pathlib import Path
from copy import deepcopy
from tempfile import TemporaryDirectory
import shutil
import subprocess
import sys
from build import HERE, ROOT, read, require, dump, sha, ledger
from verify import BASELINE, compare


def run(src,out):
    require(not out.exists(), "choose a fresh result file")
    proof=ledger(src)
    require(proof==read(src/"ledger.json"),"quick evidence changed")
    require(len(read(src/"observed.json")["rows"])==15, "use the quick run's a directory")
    original=sha(BASELINE)
    observed={}
    key="core-core-utility-b"
    production=key+".production.json"
    control=key+".control.json"
    x,y=read(src/control),read(src/production)
    def trial(name, edits, status, expected):
        with TemporaryDirectory(dir=ROOT/".build/discovery-v1") as tmp:
            tmp=Path(tmp)
            for item in src.glob("*.json"):
                if item.name not in ("review.json","ledger.json","observed.json","mutations.json"):
                    if item.name in edits:
                        if edits[item.name] is not None:
                            dump(tmp/item.name,edits[item.name],compact=True)
                    else:
                        shutil.copyfile(item,tmp/item.name)
            result=subprocess.run([sys.executable,"-B",str(HERE/"verify.py"),str(tmp),"quick"],
                                  text=True,stdout=subprocess.PIPE,stderr=subprocess.STDOUT)
            require(result.returncode==status and expected in result.stdout,name+" "+result.stdout[-400:])
            review=read(tmp/"review.json") if (tmp/"review.json").is_file() else None
            observed[name]={"observedExit":result.returncode,"confirmed":expected,"review":review}
            if name=="tied optimum": require(review==[],"equal-quality tie required review")
            require(sha(BASELINE)==original,"baseline was modified")

    trial("removed fixture",{control:None},1,"invalid fixture roster")
    bad=deepcopy(x)
    bad["kitExport"]=bad["kitExport"].replace("- Earthquake\n- Toxic","- Toxic\n- Earthquake")
    trial("move order",{control:bad},1,"move order")
    bad=deepcopy(y)
    bad["plans"][1]["export"]=bad["plans"][1]["export"].replace("- Haze","- Surf")
    trial("missing goal",{production:bad},1,"goal violation")
    name="adv-screens-ho-01.scenario.json"
    locked=read(src/name)
    locked["plans"][1]["export"]=locked["plans"][1]["export"].replace("Timid Nature","Modest Nature",1)
    trial("broken favorite",{name:locked},1,"lock violation")
    worse=deepcopy(y)
    d=worse["display"]
    d["visible"][:2]=d["visible"][:2][::-1]
    d["rawTop3"][:2]=d["rawTop3"][:2][::-1]
    d.update(first=d["visible"][0]["id"],firstRegretQ=d["visible"][0]["regretQ"])
    trial("worse first among immediate ties",{production:worse},2,"quality alert: larger regret")
    # Replace the response at a reviewed width with a real same-domain result
    # that has no surviving optimal prefix. Never alter the engine or its inputs.
    require(y["plans"][0]["lostAllPaths"] and not y["plans"][0]["optimaPresent"],"control did not lose all paths")
    no_best=deepcopy(y)
    no_best["plans"][1]=dict(deepcopy(y["plans"][0]),width=12)
    trial("lost every optimal route",{production:no_best},2,"quality alert: larger regret")
    better=deepcopy(y)
    better["plans"][0]=dict(deepcopy(y["plans"][1]),width=1)
    trial("improved equivalent search",{production:better},0,"improvement")
    tied=deepcopy(y)
    plan=tied["plans"][1]
    second=next(v for v in plan["bestTies"] if v!=sorted(plan["additions"]))
    plan.update(additions=second,export=x["winnerExports"][x["tiedAdditions"].index(second)])
    trial("tied optimum",{production:tied},0,"quick 5 references 10 scenarios")
    stale=read(src/"observed.json")
    stale["catalog"]="0"*64
    try:
        compare(read(BASELINE),stale,partial=True)
    except ValueError as error:
        require("invalid comparison" in str(error),"wrong stale detector")
        observed["stale comparison"]={"confirmed":str(error),"interface":"compare"}
    else:
        raise AssertionError("stale digest accepted")
    require(ledger(src)==proof and sha(BASELINE)==original,"original evidence changed")
    dump(out,{"scope":"Isolated copies of a verified quick run. Labels of substituted responses are test doubles.",
              "quick":proof["digest"],"baselineSHA256":original,"checks":observed})
    print("Verified",len(observed),"gate exercises. Baseline and source records unchanged.")


if __name__=="__main__":
    run(Path(sys.argv[1]),Path(sys.argv[2]))
