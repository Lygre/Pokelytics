// Verify the actual outputs attached by the iOS UI tests on each destination.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const {execFileSync} = require('node:child_process');

const [directory, upstream] = process.argv.slice(2);
if (!directory || !upstream) throw Error('Expected xcresult attachment directory and upstream checkout');
const repo = path.resolve(upstream);
const revision = execFileSync('git', ['rev-parse', 'HEAD'], {cwd: repo, encoding: 'utf8'}).trim();
assert.equal(revision, '24c80eefdadc02bbcac1d3a3e69c9f89dad244f7');
const {Teams, TeamValidator, Dex} = require(path.join(repo, 'dist/sim/index.js'));
const load = name => Teams.import(fs.readFileSync(path.join(__dirname, '../Fixtures', name + '.txt'), 'utf8'));
const swapped = load('ground-trio');
swapped[0] = load('rillaboom')[0];
const six = load('ground-six');
six[5].moves[3] = 'Protect';
const paired = load('ground-six');
paired[2].moves[3] = 'Fire Punch';
paired[5].moves[2] = 'Thunderbolt';
const plans = require('./check-lookahead.cjs')(Teams, load('ground-six'));
const expected = {swap: swapped, six, paired, ...plans};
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
const found = new Set();
function check(dir) {
    for (const entry of fs.readdirSync(dir, {withFileTypes: true})) {
        const source = path.join(dir, entry.name);
        if (entry.isDirectory()) {
            check(source);
            continue;
        }
        if (!entry.isFile() || fs.statSync(source).size > 2_000_000) continue;
        let payload;
        try { payload = JSON.parse(fs.readFileSync(source, 'utf8')); } catch { continue; }
        if (payload?.contract !== 'pokelytics-ui-export-v1') continue;
        const {scenario, text} = payload;
        const actual = Teams.import(text);
        assert.ok(actual, 'Import failed for ' + scenario);
        // Showdown pack applies canonical battle defaults while preserving set and move order.
        const packed = Teams.pack(reference(scenario, actual));
        assert.equal(Teams.pack(actual), packed, scenario + ' set comparison');
        assert.equal(TeamValidator.get('gen9ou').validateTeam(structuredClone(actual)), null, scenario);
        const roundTrip = Teams.import(Teams.export(structuredClone(actual)));
        assert.equal(Teams.pack(roundTrip), packed, scenario + ' round-trip export');
        found.add(scenario);
    }
}
check(directory);
assert.deepEqual([...found].sort(), [...Object.keys(expected), 'learned', 'earlyFavorite'].sort(), 'All actual UI export attachments are required');
console.log('iOS UI exports preserved sets and move order, and passed Gen 9 OU validation.');
