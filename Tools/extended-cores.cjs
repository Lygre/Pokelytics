// Round one pairs, in the order each pair visits the destinations.
const assert = require('node:assert/strict');
const fixtures = require('../Fixtures/SmogonCores/index.json');
const families = ['Mac', 'iPhone', 'iPad'];
const pairs = [
    ['core-hazard-stack-a', 'core-grassy-terrain-bo-b'],
    ['core-torn-hatt-a', 'core-weezing-g-fwg-b'],
    ['core-blimax-a', 'core-blissdozo-b'],
];

const [family, round] = process.argv.slice(2);
const destination = families.indexOf(family);
if (process.argv.length !== 4 || destination === -1 || !['1', '2', '3'].includes(round)) {
    console.error('Usage: node Tools/extended-cores.cjs Mac|iPhone|iPad 1|2|3');
    process.exit(1);
}

// Fail before launching XCTest if the chosen fixtures no longer cover the manifest.
const byID = new Map(fixtures.map(row => [row.id, row]));
assert.equal(byID.size, fixtures.length, 'Duplicate fixture ID');
assert.equal(new Set(pairs.flat()).size, 6, 'Expected six distinct extended journeys');
for (const pair of pairs) {
    assert.deepEqual(pair.map(id => byID.get(id)?.variant), ['A', 'B'], 'Invalid pair: ' + pair.join(' '));
}
const covered = new Set(pairs.flatMap(pair => pair.flatMap(id => byID.get(id).features)));
const missing = new Set(fixtures.flatMap(row => row.features)).difference(covered);
assert.equal(missing.size, 0, 'Uncovered features: ' + [...missing].join(', '));

const start = (destination - (Number(round) - 1) + families.length) % families.length;
console.log(pairs[start].join(' '));
