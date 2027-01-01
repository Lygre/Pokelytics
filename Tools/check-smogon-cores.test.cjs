// Synthetic attachments test the checker, never the app's rankings or UI.
const assert = require('node:assert/strict');
const {spawnSync} = require('node:child_process');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const test = require('node:test');
const {showdown, coreReferences} = require('./check-smogon-cores.cjs');
const simulator = showdown();
const {Teams} = simulator;
const {cases, focused, check} = coreReferences(simulator);
const build = require('./check-lookahead.cjs').authoredBuild(Teams);

const screens = 'core-screens-ho-a';
test('the 36 XCTest selectors match their sourced fixture IDs exactly', () => {
    const source = fs.readFileSync(path.join(__dirname, '../SharedUITests/SmogonCoreJourneyTests.swift'), 'utf8');
    const [, matrix, standard] = source.match(/#if POKELYTICS_ALL_CORES([\s\S]*?)#else([\s\S]*)$/);
    assert.match(standard, /func testFocusedCoreJourney\(\) throws/);
    assert.doesNotMatch(standard, /func test_core_/);
    const calls = [...matrix.matchAll(/func\s+(test_core_\w+)\(\)\s+throws\s*\{\s*try journey\("([^"]+)"\)/g)];
    assert.deepEqual(calls.map(m => m[2]).sort(), [...cases.keys()].sort());
    for (const [, selector, id] of calls) {
        assert.equal(selector, 'test_' + id.replaceAll('-', '_'));
        const {row} = cases.get(id);
        assert.match(row.url, /^https:\/\/pokepast\.es\/[0-9a-f]{16}$/);
        assert.equal(row.archived, row.slug === 'standard-rain');
    }
});

const incoming = ['kingambit-endgame', 'blissey-support', 'cresselia-room', 'dragonite-dance'];
function attachment(scenario, ids = incoming) {
    const {core, row} = cases.get(scenario);
    const additions = ids.map(build);
    // The exported sets include implied gender and differ in line order from the paste.
    additions.find(set => set.species === 'Blissey').gender = 'F';
    const text = Teams.export([...core, ...additions]);
    return {scenario, text, imported: Teams.export(core), reimported: text, contract: 'pokelytics-ui-export-v1',
        features: row.features, previews: additions.map(set => Teams.export([set]))};
}

test('exactly three focused routes validate only the features exercised on their destination', () => {
    assert.deepEqual(Object.fromEntries(focused), {Mac: screens, iPhone: 'core-blimax-b', iPad: 'core-standard-sun-a'});
    const routes = {
        Mac: [incoming, ['Required matchup test', 'Live suggestions', 'Apply both', 'Undo and reapply']],
        iPhone: [['irontreads-support', 'blissey-support', 'dragonite-dance'], ['Live suggestions', 'Fifth only']],
        iPad: [['venusaur-sun', 'blissey-support', 'dragonite-dance'], ['Verified set', 'Apply both']],
    };
    for (const [family, id] of focused) {
        const [ids, steps] = routes[family];
        const full = attachment(id, ids);
        const features = ['Import', ...steps, 'Save and reopen', 'Export and reimport'];
        const short = {...full, features};
        const result = check(id, [short], family);
        assert.equal(result.status, 'Passed', result.error);
        assert.deepEqual(result.features, features);
        assert.equal(check(id, [full]).status, 'Passed');
        assert.match(check(id, [full], family).error, /feature coverage/);
        assert.match(check(id, [short]).error, /feature coverage/);
        assert.match(check(id, [short, full], family).error, /Duplicate UI exports/);
        assert.match(check(id, [short], family === 'Mac' ? 'iPad' : 'Mac').error, /Wrong focused core/);
        assert.match(check(id, [{...short, previews: []}], family).error, /Missing or extra preview/);
    }
});

test('ordered imports, authored previews, final roster and reimport must agree', () => {
    const data = attachment(screens);
    const valid = check(screens, [data]);
    assert.equal(valid.status, 'Passed', valid.error);
    assert.deepEqual(valid.incoming, incoming);
    assert.match(check(screens, []).error, /Missing UI export/);
    assert.match(check(screens, [data, data]).error, /Duplicate UI exports/);
    const failure = edit => check(screens, [{...data, ...edit}]).error;
    assert.match(failure({imported: attachment('core-screens-ho-b').imported}), /Import changed slot 2/);
    assert.match(failure({previews: [...data.previews].reverse()}), /changed slot 3/);
    assert.match(failure({text: data.text.replace('Meteor Beam', 'Spore')}), /Gen 9 OU validation/);
    assert.match(failure({reimported: Teams.export(Teams.import(data.text).reverse())}), /App reimport/);
    assert.match(failure({features: []}), /feature/);
    const altered = Teams.import(data.text);
    altered[2].moves.reverse();
    assert.match(failure({text: Teams.export(altered), previews: altered.slice(2).map(s => Teams.export([s]))}),
        /authored build/);
});

test('a legal six can fail move, specific support or slot-six resistance goals', () => {
    const outcome = (id, ids) => check(id, [attachment(id, ids)]);
    const room = 'core-trick-room-a', sand = 'core-standard-sand-b';
    assert.equal(outcome(room).status, 'Passed');
    assert.equal(outcome(sand).status, 'Passed');
    assert.match(outcome(room, incoming.with(2, 'dragapult-specs')).error, /Missing build cresselia-room/);
    assert.match(outcome(sand, incoming.with(3, 'dragapult-specs')).error, /Slot six/);
    assert.match(outcome(screens, incoming.with(0, 'dragapult-specs')).error, /Missing move swordsdance/);
});

function bundle(t) {
    const run = fs.mkdtempDisposableSync(path.join(os.tmpdir(), 'pokelytics-core-check-'));
    t.after(() => run.remove());
    const attachments = path.join(run.path, 'attachments');
    fs.mkdirSync(attachments);
    const write = data => fs.writeFileSync(path.join(attachments, data.scenario + '.json'), JSON.stringify(data));
    const invoke = (...args) => spawnSync(process.execPath, [
        path.join(__dirname, 'check-ui-exports.cjs'), attachments, path.join(__dirname, '../.upstream/pokemon-showdown'),
        'Mac', ...args
    ], {encoding: 'utf8'});
    const report = ext => fs.readFileSync(path.join(run.path, 'smogon-cores.' + ext), 'utf8');
    return {write, invoke, report};
}

test('explicit full-depth selections still require full features and report every missing case', t => {
    const {write, invoke, report} = bundle(t);
    write(attachment(screens));
    const selected = invoke('--only', screens);
    assert.equal(selected.status, 0, selected.stderr);
    assert.match(invoke('--focused-core').stderr, /Unexpected feature coverage/);
    const partial = invoke('--cores');
    assert.notEqual(partial.status, 0);
    assert.match(partial.stderr, /Missing UI export/);
    const result = JSON.parse(report('json'));
    assert.equal(result.passed, 1);
    assert.equal(result.results.length, 36);
    assert.deepEqual(result.results[0].incoming, incoming);
    assert.match(report('md'), /Kowtow Cleave \/ Sucker Punch/);
});

test('an extended pair requires exactly its two complete exports', t => {
    const {write, invoke, report} = bundle(t);
    const hazard = 'core-hazard-stack-a', grassy = 'core-grassy-terrain-bo-b';
    const verify = () => invoke('--only', hazard, grassy);
    write(attachment(hazard, ['gliscor-toxic', 'blissey-support', 'irontreads-support', 'dragonite-dance']));
    assert.match(verify().stderr, /Missing UI export/);
    write(attachment(grassy, ['hawlucha-seed', 'blissey-support', 'dragonite-dance']));
    const ok = verify();
    assert.equal(ok.status, 0, ok.stderr);
    assert.equal(JSON.parse(report('json')).passed, 2);
    write(attachment(screens));
    assert.match(verify().stderr, /All actual UI export attachments are required/);
});

test('the default requires regular exports and one focused core, while --focused-core requires only that core', t => {
    const {write, invoke, report} = bundle(t);
    const features = cases.get(screens).row.focusedFeatures;
    write({...attachment(screens), features});
    const short = invoke('--focused-core');
    assert.equal(short.status, 0, short.stderr);
    const results = JSON.parse(report('json')).results;
    assert.equal(results.length, 1);
    assert.deepEqual(results[0].features, features);
    assert.doesNotMatch(report('md'), /Coverage|Cancel preview|Weakness/);
    assert.match(invoke('--only', screens).stderr, /Unexpected feature coverage/);
    assert.match(invoke().stderr, /All actual UI export attachments are required/);

    const load = file => Teams.import(fs.readFileSync(path.join(__dirname, '../Fixtures', file + '.txt'), 'utf8'));
    const six = load('ground-six');
    const [replacement] = load('rillaboom');
    const {dance, nonTemplate} = require('./check-lookahead.cjs')(Teams, six);
    const analysisPaired = structuredClone(six);
    analysisPaired[2].moves[3] = 'Fire Punch';
    analysisPaired[5].moves[2] = 'Thunderbolt';
    const deepSpeed = structuredClone(six);
    deepSpeed[2].nature = 'Jolly';
    const blissey = {...build('blissey-support'), gender: 'F'};
    const regular = {
        swap: [replacement, ...load('ground-trio').slice(1)], manual: six, fullSwap: [replacement, ...six.slice(1)],
        analysisPaired, deepSpeed, dance, nonTemplate,
        learned: [...dance.slice(0, 4), blissey, build('irontreads-support')],
        earlyFavorite: [build('rotomwash-pivot'), ...dance.slice(1)],
    };
    for (const [scenario, team] of Object.entries(regular)) {
        write({contract: 'pokelytics-ui-export-v1', scenario, text: Teams.export(team)});
    }
    const standard = invoke();
    assert.equal(standard.status, 0, standard.stderr);
    assert.match(invoke('--focused-core').stderr, /All actual UI export attachments are required/);
});
