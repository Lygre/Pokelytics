#!/usr/bin/env node
// Build RecommendationBenchmark in release mode after preparing the pinned checkout.
const assert = require('node:assert/strict');
const {execFileSync} = require('node:child_process');
const path = require('node:path');

const [checkout, binary] = process.argv.slice(2);
if (!checkout || !binary) throw Error('Usage: node Tools/check-lookahead.cjs CHECKOUT RECOMMENDATION_BENCHMARK');
const root = path.resolve(checkout);
const revision = '24c80eefdadc02bbcac1d3a3e69c9f89dad244f7';
assert.equal(execFileSync('git', ['rev-parse', 'HEAD'], {cwd: root, encoding: 'utf8'}).trim(), revision);
const {Teams, TeamValidator, Dex} = require(path.join(root, 'dist/sim/index.js'));
const validator = TeamValidator.get('gen9ou');
const exportsByStrategy = JSON.parse(execFileSync(binary, ['--export-lookahead'], {encoding: 'utf8'}));
assert.deepEqual(exportsByStrategy.map(result => result.ids[0]).sort(),
    ['dragonite-band', 'dragonite-dance', 'dragonite-encore']);
for (const result of exportsByStrategy) {
    assert.equal(result.revision, revision);
    const team = Teams.import(result.text);
    assert.equal(team?.length, 6, result.title);
    assert.equal(result.ids.length, team.length, result.title);
    for (const [index, set] of team.entries()) {
        const species = Dex.species.get(set.species);
        assert.ok(species.exists && result.ids[index].startsWith(species.id + '-'), result.ids[index]);
    }
    const issues = validator.validateTeam(structuredClone(team));
    assert.equal(issues, null, result.title + ' failed Gen 9 OU validation: ' + issues);
    console.log(result.title + ' passed Gen 9 OU · ' + result.ids.join(', '));
}
