// Check the offline inputs and real UI exports against the pinned simulator.
// Incoming builds come from the authored TSV, independently of Swift rankings.
const assert = require('node:assert/strict');
const {execFileSync} = require('node:child_process');
const fs = require('node:fs');
const path = require('node:path');

const revision = '24c80eefdadc02bbcac1d3a3e69c9f89dad244f7';
const fixtures = path.join(__dirname, '../Fixtures/SmogonCores');

function showdown(upstream = path.join(__dirname, '../.upstream/pokemon-showdown')) {
    const cwd = path.resolve(upstream);
    assert.equal(execFileSync('git', ['rev-parse', 'HEAD'], {cwd, encoding: 'utf8'}).trim(), revision);
    return require(path.join(cwd, 'dist/sim/index.js'));
}

function coreReferences({Teams, TeamValidator, Dex, toID}) {
    const validator = TeamValidator.get('gen9ou');
    const dex = Dex.forFormat('gen9ou');
    // Form resolution can change the starting species. A fixed gender may
    // be implicit in a paste and explicit in an exported library set.
    function key(set) {
        const copy = structuredClone(set);
        assert.deepEqual(validator.validateForme(copy), []);
        copy.gender ||= dex.species.get(copy.species).gender;
        return Teams.pack([copy]);
    }
    function parse(text, label, count) {
        assert.equal(typeof text, 'string', 'Missing ' + label);
        const team = Teams.import(text);
        assert.equal(team?.length, count, label + ' roster size');
        for (const set of team) {
            assert.ok(set.nature && set.ability && set.moves.length === 4 &&
                new Set(set.moves.map(toID)).size === 4, label + ' incomplete set for ' + set.species);
        }
        const errors = validator.validateTeam(structuredClone(team));
        if (errors) assert.fail(label + ' failed Gen 9 OU validation. ' + errors.join(' '));
        return team;
    }
    function compare(actual, expected, label) {
        assert.equal(actual.length, expected.length, label + ' roster size');
        expected.forEach((set, i) => assert.equal(key(actual[i]), key(set),
            label + ' changed slot ' + (i + 1) + ' (' + set.species + ') or its move order'));
    }
    function roundTrip(team, label) {
        compare(parse(Teams.export(structuredClone(team)), label, team.length), team, label + ' round trip');
    }

    const build = require('./check-lookahead.cjs').authoredBuild(Teams);
    const ids = fs.readFileSync(path.join(__dirname, 'Catalog/sets.tsv'), 'utf8')
        .trimEnd().split(/\r?\n/).slice(1).map(row => row.split('\t')[0]);
    const authored = new Map(ids.map(id => [key(build(id)), id]));
    const cases = new Map(), focused = new Map();
    const manifest = JSON.parse(fs.readFileSync(path.join(fixtures, 'index.json'), 'utf8'));
    assert.deepEqual(fs.readdirSync(fixtures).filter(f => f.endsWith('.txt')).sort(),
        manifest.map(row => row.id + '.txt').sort(), 'Every fixture must have exactly one index entry');
    let total = 0;
    for (const row of manifest) {
        const {id, name, slug, variant, members, moves, resist, support} = row;
        assert.match(slug, /^[a-z0-9-]+$/);
        assert.match(variant, /^[AB]$/);
        assert.equal(id, 'core-' + slug + '-' + variant.toLowerCase());
        assert.match(row.url, /^https:\/\/pokepast\.es\/[a-f0-9]{16}$/, id + ' source');
        assert.ok([2, 3].includes(members), id);
        assert.ok(row.goal && row.features.length && (moves.length || resist.length || support), id + ' missing goals');
        if ('focusedPlatform' in row || 'focusedFeatures' in row) {
            const {focusedPlatform: platform, focusedFeatures: features} = row;
            assert.ok(!focused.has(platform), 'Duplicate focused core for ' + platform);
            assert.ok(Array.isArray(features) && features.length > 0 && features.length < row.features.length &&
                new Set(features).size === features.length && features.every(f => row.features.includes(f)),
                id + ' needs a distinct subset of the full journey features');
            focused.set(platform, id);
        }
        if (support) assert.ok(ids.includes(support), id + ' unknown support set');
        for (const move of moves) {
            const record = dex.moves.get(move);
            assert.ok(record.exists && record.id === move, id + ' invalid move ID ' + move);
        }
        for (const type of resist) assert.ok(dex.types.get(type).exists, id + ' unknown type');
        const text = fs.readFileSync(path.join(fixtures, id + '.txt'), 'utf8');
        assert.deepEqual(text.match(/^===.*$/gm), ['=== [gen9ou] ' + name + ' ' + variant + ' ==='], id + ' header');
        const core = parse(text, id, members);
        roundTrip(core, id);
        cases.set(id, {row, core});
        total += core.length;
    }
    const primary = manifest.filter(row => row.variant === 'A');
    assert.deepEqual([primary.length, cases.size, total], [19, 36, 89], 'Core, variant and starting set counts');
    assert.deepEqual([...focused.keys()].sort(), ['Mac', 'iPad', 'iPhone'], 'One focused core per destination');
    for (const row of primary) {
        const a = cases.get(row.id).core;
        const b = cases.get('core-' + row.slug + '-b');
        if (['hoopa-u-pivot-spam', 'torn-hatt'].includes(row.slug)) {
            assert.ok(!b, row.id + ' has no alternate');
        } else {
            assert.equal(b?.row.url, row.url, row.id + ' missing alternate source');
            assert.deepEqual(b.core.map(s => s.species), a.map(s => s.species), row.id + ' alternate species');
            assert.notDeepEqual(b.core.map(key), a.map(key), row.id + ' duplicated alternate');
        }
    }

    // Collect an outcome for each requested case even if another case failed.
    function check(id, attachments, focusedFamily = null) {
        const {row, core} = cases.get(id);
        const {focusedPlatform, focusedFeatures, ...details} = row;
        const result = {...details, route: focusedFamily ? 'focused' : 'full',
            features: focusedFamily ? focusedFeatures : row.features,
            core: core.map(s => s.species), incoming: [], team: [], checks: []};
        try {
            if (focusedFamily) assert.equal(focusedPlatform, focusedFamily, 'Wrong focused core for ' + focusedFamily);
            if (!attachments.length) assert.fail('Missing UI export. See the test result for ' + id + '.');
            assert.equal(attachments.length, 1, 'Duplicate UI exports');
            const {imported, previews, text, reimported, features} = attachments[0];
            result.team = parse(text, 'Saved team', 6);
            result.checks.push('Gen 9 OU legality');
            compare(parse(imported, 'Import', core.length), core, 'Import');
            compare(result.team.slice(0, core.length), core, 'Saved core');
            result.checks.push('Original ordered core');
            assert.ok(Array.isArray(previews) && previews.length === 6 - core.length, 'Missing or extra preview');
            const additions = previews.map((preview, i) => {
                const [set] = parse(preview, 'Preview ' + (i + 1), 1);
                const selected = authored.get(key(set));
                assert.ok(selected, set.species + ' preview does not match an authored build');
                result.incoming.push(selected);
                return build(selected);
            });
            compare(result.team, [...core, ...additions], 'Preview to saved team');
            result.checks.push('Previewed builds and ordered moves');
            const moves = result.team.flatMap(set => set.moves.map(toID));
            for (const move of row.moves) assert.ok(moves.includes(move), 'Missing move ' + move);
            if (row.support) assert.ok(result.incoming.includes(row.support), 'Missing build ' + row.support);
            const types = dex.species.get(result.team[5].species).types;
            for (const type of row.resist) {
                assert.ok(!dex.getImmunity(type, types) || dex.getEffectiveness(type, types) < 0,
                    'Slot six needs resistance or immunity to ' + type);
            }
            result.checks.push('Team goal');
            compare(parse(reimported, 'Reimport', 6), result.team, 'App reimport');
            roundTrip(result.team, 'Showdown');
            result.checks.push('App and Showdown round trips');
            assert.ok(Array.isArray(features), 'Missing feature list');
            assert.deepEqual([...features].sort(), [...result.features].sort(), 'Unexpected feature coverage');
            result.checks.push('Feature list matches the manifest');
        } catch (error) {
            result.error = error.message;
            // Preserve the supplied team for diagnostics even if legality or the roster size failed.
            if (attachments.length === 1 && !result.team.length) result.failedExport = attachments[0].text;
        }
        result.status = result.error ? 'Failed' : 'Passed';
        return result;
    }
    return {cases, focused, check};
}

function writeReports(directory, family, results) {
    const passed = results.filter(r => !r.error).length;
    const prefix = path.join(path.dirname(path.resolve(directory)), 'smogon-cores');
    fs.writeFileSync(prefix + '.json', JSON.stringify({family, revision, passed, results}, null, 2) + '\n');
    const lines = ['# Smogon core journeys on ' + family, '',
        '**' + passed + ' of ' + results.length + ' passed** against Gen 9 OU at Showdown `' + revision + '`.', ''];
    for (const row of results) {
        lines.push('## [' + row.name + ' ' + row.variant + '](' + row.url + ') · ' + row.route + ' · ' + row.status, '',
            row.category + (row.archived ? ' (archived)' : '') + ' · ' + row.goal, '',
            '**Core** ' + row.core.join(' / '), '');
        if (row.error) lines.push('**Failure** ' + row.error, '');
        if (row.team.length) {
            lines.push('| Slot | Pokémon | Item | Core or preview | Moves in order |', '| --- | --- | --- | --- | --- |');
            row.team.forEach((set, i) => {
                const source = i < row.members ? 'Core' : row.incoming[i - row.members] ?? 'Unverified';
                lines.push('| ' + [i + 1, set.species, set.item || 'None', source, set.moves.join(' / ')].join(' | ') + ' |');
            });
            lines.push('');
        }
        lines.push((row.error ? '**Planned features** ' : '**Tested features** ') + row.features.join(', '), '',
            '**Verified** ' + (row.checks.join(', ') || 'None'), '');
    }
    fs.writeFileSync(prefix + '.md', lines.join('\n'));
    console.log('Core results written to', prefix + '.json', 'and', prefix + '.md');
}

module.exports = {showdown, coreReferences, writeReports};
if (require.main === module) {
    const [mode, upstream, ...extra] = process.argv.slice(2);
    assert.ok(mode === '--fixture' && !extra.length, 'Usage: node Tools/check-smogon-cores.cjs --fixture [UPSTREAM]');
    const {cases} = coreReferences(showdown(upstream));
    console.log(cases.size, 'Smogon fixtures passed Gen 9 OU validation and ordered round trips at', revision);
}
