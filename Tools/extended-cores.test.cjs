const assert = require('node:assert/strict');
const {spawnSync} = require('node:child_process');
const test = require('node:test');
const fixtures = require('../Fixtures/SmogonCores/index.json');
const {summarize} = require('./report-extended-cores.cjs');

function invoke(...args) {
    return spawnSync(process.execPath, [require.resolve('./extended-cores.cjs'), ...args], {encoding: 'utf8'});
}

test('each round covers the full feature list with one A and one B per destination', () => {
    const first = {
        Mac: ['core-hazard-stack-a', 'core-grassy-terrain-bo-b'],
        iPhone: ['core-torn-hatt-a', 'core-weezing-g-fwg-b'],
        iPad: ['core-blimax-a', 'core-blissdozo-b'],
    };
    const expected = new Set(Object.values(first).flat());
    const features = new Set(fixtures.flatMap(row => row.features));
    assert.equal(expected.size, 6);
    assert.equal(features.size, 25);
    const visited = new Set();
    let pairs = first;
    for (const round of ['1', '2', '3']) {
        const ids = [];
        for (const [family, pair] of Object.entries(pairs)) {
            const result = invoke(family, round);
            assert.equal(result.status, 0, result.stderr);
            assert.equal(result.stdout, pair.join(' ') + '\n');
            assert.deepEqual(pair.map(id => fixtures.find(row => row.id === id)?.variant), ['A', 'B']);
            for (const id of pair) visited.add(family + '/' + id);
            ids.push(...pair);
        }
        assert.deepEqual(new Set(ids), expected);
        const selected = fixtures.filter(row => ids.includes(row.id));
        assert.deepEqual(new Set(selected.flatMap(row => row.features)), features);
        pairs = {Mac: pairs.iPad, iPhone: pairs.Mac, iPad: pairs.iPhone};
    }
    assert.equal(visited.size, 18);
});

test('missing, malformed and extra arguments fail without emitting selectors', () => {
    for (const args of [[], ['Mac'], ['macOS', '1'], ['Mac', '0'], ['iPhone', '4'], ['iPad', '01'],
        ['Mac', '1extra'], ['Mac', '1', '2']]) {
        const result = invoke(...args);
        assert.equal(result.status, 1, JSON.stringify(args));
        assert.equal(result.stdout, '');
        assert.match(result.stderr, /Usage: /);
    }
});

test('an extended round requires passing XCTest and export results for the same cases', () => {
    const ids = ['core-torn-hatt-a', 'core-weezing-g-fwg-b'];
    const checks = {family: 'iPhone', results: ids.map(id => ({id, status: 'Passed'}))};
    const a = {name: 'test_core_torn_hatt_a()', nodeType: 'Test Case', result: 'Passed', durationInSeconds: 9.81};
    const b = {name: 'test_core_weezing_g_fwg_b()', nodeType: 'Test Case', result: 'Passed', duration: '1m 2s'};
    const run = (...children) => summarize({testNodes: [{children}]}, checks, 'iPhone', ids);
    assert.equal(run(b, a).passed, true);
    assert.deepEqual(run(b, a).rows.map(row => row.duration), ['9.8 s', '1m 2s']);
    for (const exits of [[65, 0], [0, 1]]) {
        const result = summarize({testNodes: [a, b]}, checks, 'iPhone', ids, ...exits);
        assert.equal(result.passed, false);
        assert.equal(result.errors.length, 1);
    }
    for (const cases of [[a], [a, a], [a, b, a], [a, {...b, result: 'Skipped'}], [a, {...b, result: 'Failed'}]]) {
        assert.equal(run(...cases).passed, false);
    }
    checks.results[1].status = 'Failed';
    assert.equal(run(a, b).passed, false);
});
