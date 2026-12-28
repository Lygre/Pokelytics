// Usage: node Tools/StatReferences.cjs /path/to/built/pokemon-showdown
const fs = require('node:fs');
const path = require('node:path');
const {execFileSync} = require('node:child_process');
const upstream = path.resolve(process.argv[2] || '.upstream/pokemon-showdown');
const revision = execFileSync('git', ['-C', upstream, 'rev-parse', 'HEAD'], {encoding: 'utf8'}).trim();
if (revision !== '24c80eefdadc02bbcac1d3a3e69c9f89dad244f7') throw Error('Wrong Showdown revision');
const {Battle, Dex} = require(path.join(upstream, 'dist/sim'));
const battle = new Battle({formatid: 'gen9ou'});
const dex = Dex.forFormat('gen9ou');
const evs = {hp: 5, atk: 0, def: 151, spa: 0, spd: 103, spe: 251};
const ivs = {hp: 31, atk: 0, def: 30, spa: 13, spd: 18, spe: 27};
const rows = [];
for (const speciesID of ['rotomheat', 'garchomp', 'shedinja', 'blissey']) {
  const species = dex.species.get(speciesID);
  for (const level of [1, 37, 50, 99, 100]) {
    for (const natureID of ['timid', 'calm', 'serious']) {
      const nature = dex.natures.get(natureID);
      const stats = battle.spreadModify(species.baseStats, {level, evs, ivs, nature: nature.name});
      if (species.maxHP) stats.hp = species.maxHP;
      rows.push({
        species: {id: species.id, name: species.name, num: species.num, types: species.types.map(t => t.toLowerCase()),
          baseStats: species.baseStats, maxHP: species.maxHP, abilities: [], eligible: false},
        nature: {id: nature.id, name: nature.name, plus: nature.plus, minus: nature.minus},
        level, evs, ivs, expected: stats
      });
    }
  }
}
fs.writeFileSync('Tests/PokelyticsCoreTests/Fixtures/stat-references.json', JSON.stringify(rows) + '\n');
