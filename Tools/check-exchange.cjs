#!/usr/bin/env node
// Run from the repository root after the pinned simulator is built.
const {execFileSync} = require('node:child_process');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const revision = '24c80eefdadc02bbcac1d3a3e69c9f89dad244f7';
const [checkout, binary, database] = process.argv.slice(2);
if (!checkout || (!binary || !database) && binary !== '--upstream-only') {
    throw Error('Usage: node Tools/check-exchange.cjs CHECKOUT SWIFT_BINARY DATABASE (or CHECKOUT --upstream-only)');
}
const root = path.resolve(checkout);
assert.equal(execFileSync('git', ['rev-parse', 'HEAD'], {cwd: root, encoding: 'utf8'}).trim(), revision);
const {Teams, TeamValidator, Dex, toID} = require(path.join(root, 'dist/sim/index.js'));
const validator = TeamValidator.get('gen9ou');
const read = file => fs.readFileSync(path.resolve(__dirname, '../Fixtures', file + '.txt'), 'utf8');
const validate = team => validator.validateTeam(structuredClone(team));
const stats = (values, fallback) => Object.fromEntries(
    ['hp','atk','def','spa','spd','spe'].map(s => [s, values?.[s] ?? fallback])
);
// Mirror the Gen 9 battle defaults only at the comparison boundary. Catalog fields use IDs.
// Nicknames and move/member order are never case-folded or sorted.
function normalize(set) {
    const species = Dex.species.get(set.species);
    return {
        species: species.id, name: set.nickname ?? set.name ?? '', item: toID(set.item),
        ability: toID(set.ability), nature: toID(set.nature || 'Serious'), gender: set.gender || species.gender || '',
        evs: stats(set.evs, 0), ivs: stats(set.ivs, 31), level: set.level ?? 100,
        teraType: toID(set.stellarTera ? 'Stellar' : set.teraType || species.requiredTeraType || species.types[0]),
        shiny: set.shiny ?? false, happiness: set.happiness ?? 255,
        ball: toID(set.pokeball), moves: set.moves.map(toID)
    };
}
function startingForm(original) {
    const set = structuredClone(original);
    assert.deepEqual(validator.validateForme(set), []);
    return normalize(set);
}
const variants = require('./MatchupReferences.cjs').variants(read('ground-six'));
const fixtures = ['ground-trio', 'rillaboom', 'itemless-form', 'starting-forms'];
assert.ok(validate(Teams.import(variants.paired.replace('- Fire Punch', '- Spore')))?.length);
for (const [fixture, input] of [...fixtures.map(f => [f, read(f)]), ...Object.entries(variants)]) {
    const original = Teams.import(input);
    assert.ok(original?.length);
    assert.equal(validate(original), null, fixture + ' failed legality: ' + validate(original));
    const expected = original.map(startingForm);
    const upstreamText = Teams.export(structuredClone(original));
    assert.deepEqual(Teams.import(upstreamText).map(startingForm), expected);
    if (binary !== '--upstream-only') {
        for (const text of [input, upstreamText]) {
            const swift = JSON.parse(execFileSync(binary, [database], {input: text, encoding: 'utf8'}));
            assert.deepEqual(swift.sets.map(normalize), expected, fixture + ' Swift parse');
            const roundTrip = Teams.import(swift.text);
            assert.deepEqual(roundTrip.map(normalize), expected, fixture + ' Swift export');
            assert.equal(validate(roundTrip), null);
        }
    }
    console.log(fixture + ': ' + original.length + ' members passed');
}
const trio = Teams.import(read('ground-trio'));
const incoming = Teams.import(read('rillaboom'))[0];
const swapped = [incoming, ...trio.slice(1)];
assert.equal(validate(swapped), null);
assert.ok(validate([trio[0], trio[0]])?.length, 'Duplicate species should fail');
const invalid = structuredClone(trio);
invalid[0].moves[0] = 'Spore';
assert.ok(validate(invalid)?.length, 'Impossible move should fail');
console.log('Swapped roster and negative legality cases passed at ' + revision);

const plans = require('./check-lookahead.cjs')(Teams, Teams.import(read('ground-six')));
for (const [name, expected] of Object.entries(plans)) {
    assert.equal(expected.length, 6);
    assert.equal(validate(expected), null, name + ' reference should be legal');
}
if (binary !== '--upstream-only') {
    const journey = JSON.parse(execFileSync(binary, [database, '--swap', 'rillaboom-band', '0'],
        {input: read('ground-trio'), encoding: 'utf8'}));
    const applied = Teams.import(journey.text);
    assert.deepEqual(applied.map(normalize), swapped.map(normalize));
    assert.equal(validate(applied), null);
    console.log('Swift preview, apply, undo, reapply and reload exported the expected legal roster');

    const catalog = JSON.parse(execFileSync(binary, [database, '--catalog'], {encoding: 'utf8'}));
    assert.ok(catalog.length);
    for (const build of catalog) {
        const parsed = Teams.import(build.text);
        assert.deepEqual(parsed.map(normalize), build.sets.map(normalize), build.text);
        assert.equal(validate(parsed), null, build.text);
    }
    console.log(catalog.length + ' catalog builds exported and validated');

    // Only provide the imported four. Swift resolves its own templates and
    // searches, previews and applies the pinned finish to the non-template team.
    const core = Teams.export(structuredClone(plans.nonTemplate.slice(0, 4)));
    const exported = JSON.parse(execFileSync(binary, [database, '--plans'], {input: core, encoding: 'utf8'}));
    // Independently check each actual selection against authored sets. Keep
    // Swift's legal slot assignment and compare the moves in their exact order.
    const build = require('./check-lookahead.cjs').authoredBuild(Teams);
    for (const [name, expected] of Object.entries({
        initialA: ['irontreads-lead', 'torkoal-sun'],
        initialB: ['blissey-support', 'tentacruel-spin'],
        learned: ['blissey-support', 'irontreads-support'],
    })) {
        assert.ok(exported[name], 'Missing adaptive export ' + name);
        const ids = exported[name].selectedIDs;
        assert.deepEqual([...ids].sort(), expected, name + ' selected builds');
        plans[name] = [...plans.dance.slice(0, 4), ...ids.map(build)];
    }
    const early = exported.earlyFavorite.selectedIDs;
    assert.equal(early.length, 6);
    assert.equal(early[0], 'rotomwash-pivot');
    plans.earlyFavorite = early.map(build);
    assert.deepEqual(Object.keys(exported).sort(), Object.keys(plans).sort());
    for (const [name, roster] of Object.entries(plans)) {
        const expected = roster.map(normalize);
        const {sets, text} = exported[name];
        assert.deepEqual(sets.map(normalize), expected, name + ' Swift roster');
        const actual = Teams.import(text);
        assert.deepEqual(actual.map(normalize), expected, name + ' Swift export');
        assert.equal(validate(actual), null, name + ' Gen 9 OU validation');
        const roundTrip = Teams.export(structuredClone(actual));
        const reloaded = JSON.parse(execFileSync(binary, [database], {input: roundTrip, encoding: 'utf8'}));
        assert.deepEqual(reloaded.sets.map(normalize), expected, name + ' Swift reimport');
        assert.deepEqual(Teams.import(reloaded.text).map(normalize), expected, name + ' round-trip export');
        console.log(name + ' preserved all six ordered sets and passed Gen 9 OU validation');
    }
}
