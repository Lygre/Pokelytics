// Verify the actual outputs attached by the native UI tests on each destination.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const {showdown, coreReferences, writeReports} = require('./check-smogon-cores.cjs');

const [directory, upstream, family, ...selection] = process.argv.slice(2);
assert.ok(['iPhone', 'iPad', 'Mac'].includes(family), 'Supply the destination family (iPhone, iPad or Mac)');
if (!directory || !upstream) throw Error('Expected xcresult attachment directory and upstream checkout');
const simulator = showdown(upstream);
const {Teams, TeamValidator, Dex} = simulator;
const load = name => Teams.import(fs.readFileSync(path.join(__dirname, '../Fixtures', name + '.txt'), 'utf8'));
const swapped = load('ground-trio');
swapped[0] = load('rillaboom')[0];
const six = load('ground-six');
six[5].moves[3] = 'Protect';
const paired = load('ground-six');
paired[2].moves[3] = 'Fire Punch';
paired[5].moves[2] = 'Thunderbolt';
const plans = require('./check-lookahead.cjs')(Teams, load('ground-six'));
const fullSwap = load('ground-six');
fullSwap[0] = load('rillaboom')[0];
const deepSpeed = load('ground-six');
deepSpeed[2].nature = 'Jolly';
const expected = {
    swap: swapped, manual: load('ground-six'), fullSwap, analysisPaired: paired, deepSpeed,
    dance: plans.dance, nonTemplate: plans.nonTemplate,
};
if (family !== 'Mac') {
    Object.assign(expected, {six, paired, appendSix: load('ground-six'), band: plans.band, encore: plans.encore});
}
const authoredBuild = require('./check-lookahead.cjs').authoredBuild(Teams);
function build(id) {
    const set = authoredBuild(id);
    // The TSV omits fixed gender. Swift exports it for species such as Blissey.
    const fixed = Dex.species.get(set.species).gender;
    if (fixed === 'M' || fixed === 'F') set.gender = fixed;
    return set;
}
const authored = new Map(fs.readFileSync(path.join(__dirname, 'Catalog/sets.tsv'), 'utf8').trimEnd()
    .split(/\r?\n/).slice(1).map(row => {
        const set = build(row.split('\t')[0]);
        return [Teams.pack([set]), set];
    }));

// Use independent authored moves for every addition. Slot order can change
// without changing a legal finish, so check identities separately from order.
function reference(scenario, actual) {
    if (scenario === 'learned') {
        assert.equal(actual.length, 6);
        const tail = ['blissey-support', 'irontreads-support'].map(build);
        assert.deepEqual(actual.slice(4).map(set => Teams.pack([set])).sort(),
            tail.map(set => Teams.pack([set])).sort(), 'Exact learned pair');
        return [...plans.dance.slice(0, 4), ...actual.slice(4).map(set => authored.get(Teams.pack([set])))];
    }
    if (scenario === 'earlyFavorite') {
        assert.equal(actual.length, 6);
        assert.equal(Teams.pack([actual[0]]), Teams.pack([build('rotomwash-pivot')]), 'Protected pivot');
        return actual.map(set => {
            const match = authored.get(Teams.pack([set]));
            assert.ok(match, 'Every exact incoming set must match an authored build including move order');
            return match;
        });
    }
    assert.ok(Object.hasOwn(expected, scenario));
    return expected[scenario];
}
// The same scenario ID can have a short or full journey. Select the expected
// depth from the invocation, never from features claimed by the attachment.
const cores = coreReferences(simulator);
const regular = [...Object.keys(expected), 'learned', 'earlyFavorite'];
const focused = !selection.length || selection[0] === '--focused-core';
let required;
if (focused) {
    assert.ok(selection.length <= 1, '--focused-core takes no arguments');
    required = [...(selection.length ? [] : regular), cores.focused.get(family)];
} else if (selection[0] === '--cores') {
    assert.equal(selection.length, 1, '--cores takes no arguments');
    required = [...cores.cases.keys()];
} else {
    assert.equal(selection[0], '--only');
    required = selection.slice(1);
    assert.ok(required.length > 0, 'Name every expected scenario after --only');
    assert.equal(new Set(required).size, required.length, 'Name each scenario once');
    for (const scenario of required) {
        assert.ok(regular.includes(scenario) || cores.cases.has(scenario), 'Unknown scenario for ' + family + ': ' + scenario);
    }
}
const found = new Map();
function collect(dir) {
    for (const entry of fs.readdirSync(dir, {withFileTypes: true})) {
        const source = path.join(dir, entry.name);
        if (entry.isDirectory()) {
            collect(source);
            continue;
        }
        if (!entry.isFile() || fs.statSync(source).size > 2_000_000) continue;
        let payload;
        try { payload = JSON.parse(fs.readFileSync(source, 'utf8')); } catch { continue; }
        if (payload?.contract !== 'pokelytics-ui-export-v1') continue;
        const {scenario} = payload;
        if (!found.has(scenario)) found.set(scenario, []);
        found.get(scenario).push(payload);
    }
}
collect(directory);

// Produce a complete per-case report before failing on a missing, extra or invalid export.
const results = required.filter(id => cores.cases.has(id))
    .map(id => cores.check(id, found.get(id) ?? [], focused ? family : null));
if (results.length) writeReports(directory, family, results);
const failures = results.filter(row => row.error).map(row => row.id + ' ' + row.error);
for (const [scenario, exports] of found) {
    if (cores.cases.has(scenario)) continue;
    for (const {text} of exports) {
        assert.equal(typeof text, 'string', scenario);
        const actual = Teams.import(text);
        assert.ok(actual, 'Import failed for ' + scenario);
        // Showdown pack applies canonical battle defaults while preserving set and move order.
        const packed = Teams.pack(reference(scenario, actual));
        assert.equal(Teams.pack(actual), packed, scenario + ' set comparison');
        assert.equal(TeamValidator.get('gen9ou').validateTeam(structuredClone(actual)), null, scenario);
        const roundTrip = Teams.import(Teams.export(structuredClone(actual)));
        assert.equal(Teams.pack(roundTrip), packed, scenario + ' round-trip export');
        console.log(family, scenario, 'passed Gen 9 OU validation and ordered set comparison.');
    }
}
if (failures.length) assert.fail(failures.join('\n'));
assert.deepEqual([...found.keys()].sort(), required.sort(), 'All actual UI export attachments are required');
console.log(family, found.size, 'UI exports preserved sets and move order, and passed Gen 9 OU validation.');
