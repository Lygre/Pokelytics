// Verify selected Swift exports against the pinned simulator and independent authored TSV.
'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const {showdown} = require('../check-smogon-cores.cjs');
const {Teams, Dex, TeamValidator, Battle, toID} = showdown();
const dex = Dex.forFormat('gen9ou');
const validator = TeamValidator.get('gen9ou');
const build = require('../check-lookahead.cjs').authoredBuild(Teams);
const read = p => fs.readFileSync(p, 'utf8');
const json = p => JSON.parse(read(p));
const dir = process.argv[2], kit = process.argv[3];
const manifest = json(path.join(kit, 'reference-cores.json'));
const roots = Object.fromEntries(manifest.rows.map(r => [r.id, Teams.import(read(path.join(kit, r.showdownFile)))]));
const catalog = read(path.join(__dirname, '../Catalog/sets.tsv')).trimEnd().split(/\r?\n/).slice(1).map(s => s.split('\t')[0]);
assert.equal(catalog.length, 124);
function key(set) {
    const copy = structuredClone(set);
    assert.deepEqual(validator.validateForme(copy), []);
    copy.gender ||= dex.species.get(copy.species).gender;
    return Teams.pack([copy]);
}
const errors = [], stats = {}, unique = new Set(), perFile = {};
const {execFileSync} = require('node:child_process');
const db = path.resolve(__dirname, '../../Sources/PokelyticsCore/Resources/catalog.sqlite');
const eligible = execFileSync('sqlite3', ['-readonly', db,
    "select id from records where kind='species' and json_extract(payload,'$.eligible')=1 order by id"],
    {encoding:'utf8'}).trim().split('\n');
const audit = {eligible:eligible.length, cosmetic:[], otherNFE:[], exceptions:[], noBuild:[], represented:[]};
const authored = new Set(catalog.map(id => dex.species.get(build(id).species).id));
for (const id of eligible) {
    const form = dex.species.get(id);
    assert.ok(form.exists, id);
    const original = dex.species.get(form.baseSpecies);
    if (original.cosmeticFormes?.includes(form.name)) {
        assert.equal(original.num, form.num);
        audit.cosmetic.push(id);
        continue;
    }
    if (form.nfe && id !== 'porygon2' && id !== 'chansey') {
        audit.otherNFE.push(id);
        continue;
    }
    if (form.nfe) audit.exceptions.push(id);
    (authored.has(id) ? audit.represented : audit.noBuild).push(id);
}
assert.deepEqual(audit.exceptions, ['chansey','porygon2']);
assert.equal(audit.represented.length, authored.size);
const policy = {audit, nfe: [], unavailable: [], cosmeticBuilds: [], exceptions: {}, dexNumbers: []};
for (const id of catalog) {
    const set = build(id);
    const form = dex.species.get(set.species), base = dex.species.get(form.baseSpecies);
    if (form.nfe) policy.nfe.push(id);
    if (base.cosmeticFormes?.includes(form.name)) policy.cosmeticBuilds.push(id);
    if (validator.validateTeam([structuredClone(set)])) policy.unavailable.push(id);
    policy.dexNumbers.push(form.num);
}
policy.numbers = new Set(policy.dexNumbers).size;
delete policy.dexNumbers;
for (const species of ['chansey','porygon2']) {
    const form = dex.species.get(species);
    policy.exceptions[species] = {num: form.num, nfe: form.nfe, builds: catalog.filter(id => dex.species.get(build(id).species).id === species)};
}
assert.deepEqual(policy.nfe, ['porygon2-room']);
assert.deepEqual(policy.unavailable, []);
assert.deepEqual(policy.cosmeticBuilds, []);
assert.equal(policy.exceptions.chansey.builds.length, 0);
function validate(text, label, expected) {
    const team = Teams.import(text);
    assert.ok(team?.length && team.length <= 6, label);
    if (expected) assert.deepEqual(team.map(key), expected.map(key), label + ' order/identity');
    const packed = Teams.pack(team);
    stats[team.length] = (stats[team.length] || 0) + 1;
    if (!unique.has(packed)) {
        const issues = validator.validateTeam(structuredClone(team));
        if (issues) errors.push({label, issues});
        unique.add(packed);
    }
}
function walk(o, label) {
    if (!o || typeof o !== 'object') return;
    for (const [k, v] of Object.entries(o)) {
        if (k === 'export' || k === 'kitExport') validate(v, label + '.' + k);
        else if (k === 'exports' || k === 'winnerExports') v.forEach((t,i) => validate(t, label + '.' + k + '.' + i));
        else if (k !== 'actions') walk(v, label + '.' + k);
    }
}
function count() { return Object.values(stats).reduce((a,b) => a + b, 0); }
for (const file of fs.readdirSync(dir).sort().filter(f => /\.(control|production|scenario|probe|reduction|reproducer)\.json$/.test(f))) {
    const data = json(path.join(dir, file));
    const before = count();
    if (file.endsWith('.control.json')) {
        const root = roots[data.id];
        assert.deepEqual(Teams.import(data.kitExport).map(key), root.map(key), data.id);
        data.winnerExports.forEach((text, i) => {
            const expected = [...root, ...data.tiedAdditions[i].map(build)];
            assert.deepEqual(Teams.import(text).map(key), expected.map(key), file);
        });
    } else if (file.endsWith('.production.json')) {
        const root = roots[data.id];
        const check = (text, ids) => assert.deepEqual(Teams.import(text).map(key), [...root, ...ids.map(build)].map(key), file);
        for (const plan of data.plans) if (plan.additions) check(plan.export, plan.additions);
        const chosen = [];
        for (const step of data.greedy.steps) { chosen.push(step.pick); check(step.export, chosen); }
        if (data.journey.export) {
            check(data.journey.export, data.journey.additions);
            for (const step of data.journey.finish) check(step.export, [...step.committed, ...step.selected]);
        }
    }
    walk(data, file);
    perFile[file] = count() - before;
}
// Independent competitive controls. The two Glimmora sets have the same moves and base typing.
const speeds = {};
for (const id of ['core-screens-ho-a', 'core-screens-ho-b']) {
    const battle = new Battle({formatid: 'gen9ou', seed: [1, 2, 3, 4],
        p1: {name: 'A', team: structuredClone(roots[id])},
        p2: {name: 'B', team: [build('blissey-support')]}});
    speeds[id] = battle.p1.pokemon[1].getStat('spe');
    battle.destroy();
}
assert.deepEqual(Object.values(speeds), [298,271]);
const setters = catalog.filter(id => build(id).moves.map(toID).includes('trickroom') &&
    !roots['core-trick-room-a'].some(s => dex.species.get(s.species).num === dex.species.get(build(id).species).num)).sort();
assert.deepEqual(setters, ['armarouge-room','cresselia-room','porygon2-room']);
for (const id of ['core-trick-room-a','core-trick-room-b']) {
    assert.equal(roots[id].filter(s => s.moves.map(toID).includes('trickroom')).length, 1);
}
const result = {revision: manifest.showdownRevision, scope: 'serialized Swift outputs only',
    perFile, byTeamSize: stats, total: count(), distinct: unique.size, errors, policy, speeds, setters};
fs.writeFileSync(path.join(dir, 'validator.json'), JSON.stringify(result, null, 2) + '\n');
assert.ok(count() > 0);
assert.deepEqual(errors, []);
console.log(count(), 'Swift export occurrences;', unique.size, 'distinct ordered teams validated');
