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
const {Teams, TeamValidator} = require(path.join(repo, 'dist/sim/index.js'));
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
        assert.ok(Object.hasOwn(expected, scenario));
        const actual = Teams.import(text);
        assert.ok(actual, 'Import failed for ' + scenario);
        // Showdown pack applies canonical battle defaults while preserving set and move order.
        assert.equal(Teams.pack(actual), Teams.pack(expected[scenario]), scenario + ' set comparison');
        assert.equal(TeamValidator.get('gen9ou').validateTeam(structuredClone(actual)), null, scenario);
        const roundTrip = Teams.import(Teams.export(structuredClone(actual)));
        assert.equal(Teams.pack(roundTrip), Teams.pack(expected[scenario]), scenario + ' round-trip export');
        found.add(scenario);
    }
}
check(directory);
assert.deepEqual([...found].sort(), Object.keys(expected).sort(), 'All actual UI export attachments are required');
console.log('iOS UI exports preserved sets and move order, and passed Gen 9 OU validation.');
