"""Self-contained local drill-down with no browser requests."""
from pathlib import Path
from html import escape
import json
import sys

def read(path):
    return json.loads(path.read_text())

def esc(value):
    return escape(str(value))

def num(n):
    return "—" if n is None else f"{n:+}" if n else "0"

def gap(n, absent="—"):
    css = "na" if n is None else "ok" if n == 0 else "cost"
    return f'<span class="{css}">{esc(absent if n is None else n)}</span>'

def join(ids):
    return esc(" · ".join(ids or [])) or "—"

def field(title, value):
    return f'<div><h3>{esc(title)}</h3>{value}</div>'

def render(root):
    evidence = root/"evidence"
    matrix = read(root/"matrix.json")
    paths = read(root/"beam-paths.json")["records"]
    pilot = {r["id"] for r in read(root/"pilot.json")}
    items, counts = [], {}
    def add(identifier, title, subtitle, split, x, v, source, text, goal, extra):
        counts[split] = counts.get(split,0) + 1
        best = x.get("bestGainQ")
        display = v.get("display",{})
        first = display.get("first")
        rollout = v.get("greedy",{})
        stop = {"goalMiss":"Miss", "stopped":"Stop", "evidenceBoundary":"Tier"}.get(rollout.get("status"),"—")
        if best is None and not v.get("swaps"):
            stop = "Empty"
        plans = {r["width"]:r for r in v.get("plans",[])}
        columns = gap(display.get("firstRegretQ"),"Dead" if display.get("status")=="deadEnd" else "—")
        columns += gap(display.get("top3RegretQ")) + gap(rollout.get("gapQ"),stop)
        for w in (1,12,24):
            p = plans.get(w,{})
            columns += gap(p.get("gapQ"),"Miss" if p.get("status")=="missedFeasible" else "—")
        late = plans.get(None)
        swaps = v.get("swaps") or v.get("journey",{}).get("swaps")
        if late:
            columns += gap(late["gapQ"])
        elif swaps:
            columns += '<span class="delta">'+num(swaps["bestFixedDeltaQ"])+'</span>'
        else:
            columns += gap(None)
        if v.get("swaps"):
            best = swaps["bestFixedDeltaQ"]
        details = field("Final requirement", goal)
        if x.get("tiedAdditions"):
            details += field(f'{x["feasibleCount"]:,} feasible · {len(x["tiedAdditions"])} tied best',
                             join(x["tiedAdditions"][0]) + '<small>One optimal addition set</small>')
        elif best is None:
            details += field("Empty domain","No qualifying six. Regret is undefined.")
        if display:
            null_gap = "Empty" if best is None else "Dead"
            cells = "".join(f'<tr><td>{esc(o["id"])}</td><td>{num(o["immediateQ"])}</td>'
                           f'<td>{num(o["bestAfterQ"])}</td><td>{gap(o["regretQ"],null_gap)}</td></tr>'
                           for o in display["visible"])
            details += field("Visible choices",'<table><thead><tr><th>Build</th><th>Now</th><th>Best six</th><th>Gap</th></tr></thead><tbody>'+cells+'</tbody></table>')
            if display["rawTop3"]!=[s["id"] for s in display["visible"]]:
                details += field("Before species grouping",join(display["rawTop3"]))
        if rollout.get("steps"):
            steps = "".join('<li>'+esc(s["pick"])+' <b>→ '+num(s["bestRemainingQ"])+'</b></li>' for s in rollout["steps"])
            limit = rollout.get("firstIrreversibleSlot")
            note = f"<small>First loss at slot {limit}.</small>" if limit else ""
            if rollout.get("deadEndSlot") and best is not None:
                note += f'<small>No qualifying finish after slot {rollout["deadEndSlot"]}.</small>'
            details += field("Always first · best gain still reachable","<ol>"+steps+"</ol>"+note)
        if plans:
            lines = []
            for w,p in plans.items():
                beam = paths.get(identifier+"/"+str(w),{})
                lost = beam.get("firstLostAtSize")
                status = ""
                if lost:
                    progress = next(s for s in beam["steps"] if s["size"]==lost)
                    count = len(progress["consideredOptimal"])
                    status = f"At slot {lost}, the planner kept none of the {count} prefixes considered that could reach the best six."
                if p["status"]=="missedFeasible":
                    status += " No six returned on a feasible input."
                method = "Finish" if w is None else f"Width {w}"
                lines.append(f'<p><b>{method} · {num(p["gainQ"])} Q</b><br>{join(p["additions"])}'
                             f'<small>{p["examined"]:,} examined · {p["skipped"]:,} skipped · {p["rows"]:,} results. {status}</small></p>')
            details += field("Planner", "".join(lines))
        if swaps:
            details += field("Single swaps", f'{swaps["allPermitted"]} permitted, {swaps["fixedAndGoalSwaps"]} preserve the fixed core and goal. '
                             f'Best change {num(swaps["bestFixedDeltaQ"])} Q.<small>{join(swaps["bestFixedTies"])}</small>')
        details += extra
        links = f'<a href="evidence/{esc(identifier)}.{"production" if source else "scenario"}.json">Decision trace</a>'
        if source:
            links += f' · <a href="evidence/{esc(identifier)}.control.json">All continuations</a> · <a href="{esc(source)}">Source paste</a>'
        title = esc(title)
        caption = esc(subtitle)
        items.append(f'''<details data-group="{split}" data-pilot="{int(identifier in pilot)}" id="{identifier}">
<summary class="row"><span class="name">{title}<small>{caption}</small></span><strong>{num(best)}</strong>{columns}</summary>
<section><div class="details">{details}</div><aside><h3>{esc(identifier)}</h3><pre>{esc(text)}</pre><p>{links}</p></aside></section>
</details>''')

    for r in matrix:
        key = r["id"]
        x = read(evidence/(key+".control.json"))
        y = read(evidence/(key+".production.json"))
        j = y["journey"]
        rule = r["intent"]["structural"]
        parts = rule["moves"] + (["same addition vs " + "/".join(rule["sameNewMember"])] if rule["sameNewMember"] else [])
        if rule["namedSupport"]: parts.append(rule["namedSupport"])
        goal = esc(r["intent"]["goal"])+'<small>'+join(parts)+'</small>'
        extra = field("Native journey", join(j["additions"]) + f'<small>Gain {num(j["gainQ"])} Q · gap {j["gapQ"]} Q. Finish checked from four and five.</small>')
        if not r["fixture"]["repositoryEqual"]:
            extra += field("Input difference","Ting-Lu’s last two moves are Whirlwind and Spikes in the kit. The local copy has Spikes and Stealth Rock.")
        add(key,r["family"].replace("-"," ").title()+" "+key[-1].upper(),y["display"]["first"],r["partition"],x,y,r["source"],
            x["kitExport"],goal,extra)
    for spec in read(evidence/"scenarios.json"):
        key = spec["id"]
        v = read(evidence/(key+".scenario.json"))
        goal = esc(spec["transform"])+f'<small>{esc(spec["evidence"])} · start size {spec["size"]}</small>'
        if spec["moves"]:
            goal += "<small>Moves · "+join(spec["moves"])+"</small>"
        extra = field("Candidate pool",join(spec["pool"]))
        add(key, key.replace("adv-",""),v.get("display",{}).get("first","Keep or swap"),spec["split"],
            v.get("exact",{}),v,None,"\n\n".join(v["fields"]),goal,extra)
    assert counts == {"active":34,"archived":2,"adversarial":100,"holdout":6}
    page = (Path(__file__).parent/"view.html").read_text()
    totals = read(root/"totals.json")[0]
    assert [totals[k] for k in ["firstExact","top3Exact","w12Exact"]]==[11,22,24]
    (root/"compare.html").write_text(page.replace("<!--RESULTS-->", "\n".join(items)))

if __name__ == "__main__":
    render(Path(sys.argv[1]))
