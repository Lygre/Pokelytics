// Optional observation only. Do not write into a shared test folder or infer actions from labels.
'use strict';
const fs = require('node:fs');
const path = require('node:path');
const assert = require('node:assert/strict');
const {createHash} = require('node:crypto');
const {showdown,coreReferences} = require('../../check-smogon-cores.cjs');
const origins = path.resolve('.build/journeys');
const summary = path.join(origins,'Smogon-Core-Results.json');
const stamp = file => createHash('sha256').update(fs.readFileSync(file)).digest('hex');
const digest = stamp(summary);
const data = JSON.parse(fs.readFileSync(summary,'utf8'));
const refs = coreReferences(showdown());
const records = [], seen = new Map();
function inspect(directory) {
    if (seen.has(directory)) return seen.get(directory);
    const found = new Map();
    const dir = path.join(origins,directory,'attachments');
    assert.equal(path.dirname(path.dirname(dir)),origins);
    function collect(folder) {
        for (const item of fs.readdirSync(folder,{withFileTypes:true})) {
            const filename = path.join(folder,item.name);
            if (item.isDirectory()) { collect(filename); continue; }
            if (!item.isFile() || fs.statSync(filename).size>2_000_000) continue;
            let body;
            try { body = JSON.parse(fs.readFileSync(filename,'utf8')); } catch { continue; }
            if (body?.contract!=='pokelytics-ui-export-v1') continue;
            if (!found.has(body.scenario)) found.set(body.scenario,[]);
            found.get(body.scenario).push(body);
        }
    }
    if (fs.existsSync(dir)) collect(dir);
    seen.set(directory,found);
    return found;
}
for (const [id,targets] of Object.entries(data.matrix)) {
    for (const [device,row] of Object.entries(targets)) {
        if (row.status==='Not run') continue;
        const run = path.dirname(row.report);
        const actual = refs.check(id,inspect(run).get(id) || []);
        records.push({id,device,run,xctest:row.xctest,asReported:row.status,exportRecheck:actual.status,
                      checks:actual.checks,errors:(row.errors || []).map(s=>s.replace(/\/private\/var\/folders\/[^']+?\.app/g,'[temporary build]/PokelyticsMac.app')),
                      validationError:actual.error || null});
        assert.equal(row.validator,actual.status);
    }
}
assert.equal(digest,stamp(summary),'UI report updated while reading it, capture a fresh snapshot');
const recorded = new Date().toISOString();
const snapshot = {recorded,reportDigest:digest,summary:data.summary,records,
                  context:'Concurrent completed tests only. Labels do not establish feature exercise. Excluded from replay equality.'};
fs.writeFileSync(process.argv[2],JSON.stringify(snapshot,null,2)+'\n',{flag:'wx'});
console.log(recorded, data.summary, records.length, 'completed tests rechecked');
