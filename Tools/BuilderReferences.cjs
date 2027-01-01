// Generate the UI expectations from Showdown, independently of the Swift analyzers.
// Only the ordinary attacks and passive abilities in these fixtures are used.
const assert = require('node:assert/strict');
const {execFileSync} = require('node:child_process');
const fs = require('node:fs');
const path = require('node:path');
const {variants} = require('./MatchupReferences.cjs');
const root = path.resolve(__dirname, '..');
const repo = path.resolve(process.argv[2] || path.join(root, '.upstream/pokemon-showdown'));
const revision = execFileSync('git', ['rev-parse', 'HEAD'], {cwd: repo, encoding: 'utf8'}).trim();
assert.equal(revision, '24c80eefdadc02bbcac1d3a3e69c9f89dad244f7');
const {Dex, Teams, TeamValidator, Battle, toID} = require(path.join(repo, 'dist/sim'));
const dex = Dex.forFormat('gen9ou');
const validator = TeamValidator.get('gen9ou');
const read = name => fs.readFileSync(path.join(root, 'Fixtures', name + '.txt'), 'utf8');
const source = read('ground-six');
const team = Teams.import(source);
const types = dex.types.names().filter(t => t !== 'Stellar' && t !== '???');
assert.equal(types.length, 18);
const result = {};
function multiplier(type, target) {
    return dex.getImmunity(type, target) ? 2 ** dex.getEffectiveness(type, target) : 0;
}
function describe(key, roster) {
    assert.equal(validator.validateTeam(structuredClone(roster)), null, key);
    const sets = roster.map(set => ({
        id: toID(set.species), types: dex.species.get(set.species).types,
        moves: set.moves.map(m => dex.moves.get(m)).filter(m => m.category !== 'Status'),
    }));
    const coverage = {}, weakness = {};
    for (const type of types) {
        coverage[type.toLowerCase()] = sets.filter(s => s.moves.some(m => multiplier(m.type, [type]) > 1)).length;
        const hits = sets.map(s => multiplier(type, s.types));
        const counts = [[hits.filter(x => x >= 2).length, 'weak'], [hits.filter(x => x > 0 && x < 1).length, 'resistant'],
            [hits.filter(x => x === 0).length, 'immune'], [hits.filter(x => x === 1).length, 'neutral']];
        weakness[type.toLowerCase()] = counts.filter(([n]) => n).map(([n, label]) => n + ' ' + label).join(', ');
    }
    const battle = new Battle({formatid: 'gen9ou', seed: [1, 2, 3, 4],
        p1: {name: 'A', team: structuredClone(roster)}, p2: {name: 'B', team: [structuredClone(team[5])]}});
    const speeds = Object.fromEntries(battle.p1.pokemon.map(p => [toID(p.species.name), p.getStat('spe')]));
    const roles = {hazards: 'stealthrock', hazardRemoval: 'rapidspin', phasing: 'roar', screens: 'reflect', teamStatusRemoval: 'healbell'};
    const providers = Object.fromEntries(Object.entries(roles).map(([role, move]) =>
        [role, roster.filter(s => s.moves.map(toID).includes(move)).map(s => toID(s.species))]));
    const corviknight = sets.filter(s => s.moves.some(m => multiplier(m.type, dex.species.get('Corviknight').types) > 1)).map(s => s.id);
    result[key] = {coverage, weakness, providers, speeds, corviknight};
}
for (let n = 1; n <= team.length; ++n) {
    const roster = structuredClone(team.slice(0, n));
    describe('size' + n, roster);
    roster[0].moves[2] = 'Brick Break';
    describe('edit' + n, roster);
}
describe('swap', [...Teams.import(read('rillaboom')), ...team.slice(1)]);
describe('paired', Teams.import(variants(source).paired));
const bulky = structuredClone(team);
bulky[2].evs = {hp: 252, atk: 252, spd: 4};
describe('bulky', bulky);
const fast = structuredClone(team);
fast[2].nature = 'Jolly';
describe('fast', fast);
assert.equal(result.bulky.speeds.dragonite, 196);
assert.equal(result.fast.speeds.dragonite, 284);
assert.equal(result.size6.speeds.dragapult, 421);
assert.deepEqual(result.size6.corviknight, ['dragapult']);
assert.equal(result.paired.corviknight.length, 3);
assert.deepEqual(result.size6.providers.hazards, ['irontreads', 'clefable']);
assert.equal(result.edit1.coverage.ice, 1);
const content = Object.entries(result).map(([name, data]) => '  "' + name + '": {\n' +
    Object.entries(data).map(([key,value]) => '    "' + key + '": ' + JSON.stringify(value)).join(',\n') + '\n  }');
fs.writeFileSync(path.join(root, 'SharedUITests/BuilderReferences.json'), '{\n' + content.join(',\n') + '\n}\n');
