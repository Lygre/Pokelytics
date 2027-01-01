// Cross-check the actual XCTest order against the extra search after slot five.
'use strict';
const fs = require('node:fs');
const path = require('node:path');
const assert = require('node:assert/strict');
const {showdown} = require('../../check-smogon-cores.cjs');
const {Teams, TeamValidator, Dex} = showdown();
const validator = TeamValidator.get('gen9ou'), dex = Dex.forFormat('gen9ou');
const build = require('../../check-lookahead.cjs').authoredBuild(Teams);
const root=process.argv[2], kit=process.argv[3];
const read = p => fs.readFileSync(p,'utf8');
const rows = JSON.parse(read(path.join(root,'fixture-paths.json')));
const refs = JSON.parse(read(path.join(kit,'reference-cores.json'))).rows;
const seen = new Set();
function key(member) {
    const copy = structuredClone(member);
    assert.deepEqual(validator.validateForme(copy), []);
    copy.gender ||= dex.species.get(copy.species).gender;
    return Teams.pack([copy]);
}
for (const r of rows) {
    const index = refs.find(x=>x.id===r.id);
    const local = r.source==='local alternate';
    if (local) assert.equal(r.id,'core-hazard-stack-b');
    const tag = r.id+'/'+r.source;
    assert.ok(!seen.has(tag));
    seen.add(tag);
    const starter = local ? read(path.join('Fixtures/SmogonCores',r.id+'.txt')).split('\n').slice(2).join('\n')
                          : read(path.join(kit,index.showdownFile));
    const result = Teams.import(r.export), expected = [...Teams.import(starter), ...r.additions.map(build)];
    assert.equal(result.length,6);
    assert.deepEqual(result.map(key),expected.map(key));
    assert.equal(validator.validateTeam(structuredClone(result)),null);
    const main = JSON.parse(read(path.join(root,'evidence',r.id+'.production.json')));
    assert.equal(r.split,index.variant==='B');
    assert.equal(r.examined.length,r.split ? 2 : 1);
    if (!local) {
        assert.equal(main.journey.export,r.export);
        assert.deepEqual(main.journey.additions,r.additions);
        assert.equal(main.journey.gainQ,r.gainQ);
        assert.equal(main.display.first,r.earlyFirst[0]);
    }
}
assert.equal(seen.size,37);
assert.ok(refs.every(r=>seen.has(r.id+'/kit')));
console.log('All 36 fixture application paths matched, plus one validated alternate input.');
