// Independently reconstruct every Swift swap action and a witness for each
// attainable forced pick. Check the pinned simulator on those teams only.
'use strict';
const fs = require('node:fs');
const path = require('node:path');
const assert = require('node:assert/strict');
const {showdown} = require('../../check-smogon-cores.cjs');
const {Teams, TeamValidator, Dex, toID} = showdown();
const v = TeamValidator.get('gen9ou');
const dex = Dex.forFormat('gen9ou');
const authored = require('../../check-lookahead.cjs').authoredBuild(Teams);
const folder = process.argv[2], out = process.argv[3];
const read = name => JSON.parse(fs.readFileSync(path.join(folder,name),'utf8'));
const map = new Map(), known = new Set(), errors = [];
function set(id) { if (!map.has(id)) map.set(id,authored(id)); return map.get(id); }
const totals = {nextPicks:0, reachable:0, swaps:0, protected:0, derivedSwaps:0};
const cases = {};
function validate(team, id, key) {
    assert.ok(team.length >= 3 && team.length <= 6, id);
    const packed = Teams.pack(team);
    if (known.has(packed)) return;
    known.add(packed);
    const issues = v.validateTeam(structuredClone(team));
    if (issues) errors.push({id,key,issues});
}
function checkSwaps(team, swaps, label, rootSize, goal) {
    assert.equal(swaps.actions.length, swaps.allPermitted);
    const actions = new Set();
    for (const [action, delta, flag] of swaps.actions) {
        const [slot, build] = action.split('/');
        const next = team.slice();
        next[Number(slot)-1] = set(build);
        validate(next, label, action);
        if (goal) {
            let fits = Number(slot) > rootSize;
            const moves = new Set(next.flatMap(s => s.moves.map(toID)));
            fits &&= goal.moves.every(id => moves.has(id));
            if (goal.support) {
                const target = set(goal.support);
                fits &&= next.slice(rootSize).some(s => toID(target.species) === toID(s.species) &&
                    toID(target.item) === toID(s.item) && target.moves.map(toID).join('/') === s.moves.map(toID).join('/'));
            }
            if (goal.resist.length) {
                fits &&= next.slice(rootSize).some(s => goal.resist.every(t => {
                    const types = dex.species.get(s.species).types;
                    return !dex.getImmunity(t,types) || dex.getEffectiveness(t,types) < 0;
                }));
            }
            assert.equal(flag, fits ? 'yes' : 'no', label + ' ' + action);
        } else {
            assert.equal(flag, 'yes');
            assert.ok(Number(slot) > rootSize);
        }
        assert.ok(!actions.has(action) && Number.isInteger(Number(delta)));
        actions.add(action);
    }
    return actions.size;
}
const refs = JSON.parse(fs.readFileSync(path.join(process.argv[4], 'reference-cores.json'),'utf8')).rows;
for (const row of refs) {
    const id = row.id;
    const x = read(id+'.control.json'), p = read(id+'.production.json');
    const root = Teams.import(x.kitExport);
    const winners = Object.entries(x.continuationExamples);
    const team = Teams.import(p.journey.export);
    for (const item of x.nextPicks) {
        validate(root.concat(set(item.id)),id,'first '+item.id);
        if (item.bestAfterQ !== null) {
            const added = x.continuationExamples[item.id];
            assert.ok(added.includes(item.id) && added.length + root.length === 6);
            validate(root.concat(added.map(set)),id,'forced '+item.id);
        } else assert.ok(!x.continuationExamples[item.id]);
    }
    const n = checkSwaps(team,p.journey.swaps,id,root.length,row);
    const result = {nextPicks:x.nextPicks.length,reachable:winners.length,
                    swaps:n,protected:p.journey.swaps.fixedAndGoalSwaps};
    cases[id] = result;
    for (const [k,v] of Object.entries(result)) totals[k] += v;
}
for (const spec of read('scenarios.json').filter(s => s.size === 6)) {
    const data = read(spec.id+'.scenario.json');
    const count = checkSwaps(Teams.import(data.export),data.swaps,spec.id,spec.locks.length,null);
    totals.derivedSwaps += count;
    cases[spec.id] = {derivedSwaps:count};
}
const result = {cases,totals,distinct:known.size,errors};
console.log(JSON.stringify(totals),known.size,'unique',errors.length,'validator errors');
fs.writeFileSync(out,JSON.stringify(result,null,2)+'\n',{flag:'wx'});
assert.deepEqual(errors,[]);
