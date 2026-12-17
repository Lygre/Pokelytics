// Independent oracle. Only run against the built, pinned checkout, never on device.
const assert = require('node:assert/strict');
const {execFileSync} = require('node:child_process');
const fs = require('node:fs');
const path = require('node:path');

function variants(input) {
    const bolt = input.replace(/(Clefable @[^]*?)- Stealth Rock/, '$1- Thunderbolt');
    const punch = text => text.replace('- Ice Spinner', '- Fire Punch');
    return {original: input, punch: punch(input), bolt, paired: punch(bolt),
        noHazards: bolt.replace('- Stealth Rock', '- Volt Switch')};
}
module.exports = {variants};

if (require.main === module) {
    const upstream = path.resolve(process.argv[2] || '.upstream/pokemon-showdown');
    const revision = execFileSync('git', ['-C', upstream, 'rev-parse', 'HEAD'], {encoding: 'utf8'}).trim();
    assert.equal(revision, '24c80eefdadc02bbcac1d3a3e69c9f89dad244f7');
    const {Battle, Dex, Teams, TeamValidator, toID} = require(path.join(upstream, 'dist/sim'));
    const dex = Dex.forFormat('gen9ou'), validator = TeamValidator.get('gen9ou');
    const input = fs.readFileSync('Fixtures/ground-six.txt', 'utf8');
    const team = Teams.import(input), dragon = team[2];
    function active(set) {
        const battle = new Battle({formatid: 'gen9ou', seed: [1, 2, 3, 4],
            p1: {name: 'A', team: [structuredClone(set)]}, p2: {name: 'B', team: [structuredClone(team[5])]}});
        battle.makeChoices('team 1', 'team 1');
        return battle.p1.active[0];
    }
    function hit(target, name) {
        const move = dex.getActiveMove(name);
        return move.category !== 'Status' && target.runImmunity(move) ? 2 ** target.runEffectiveness(move) : 0;
    }
    const actors = {}, hazards = {};
    const corviknight = active({...dragon, species: 'Corviknight', ability: 'Pressure'});
    for (const [id, text] of Object.entries(variants(input))) {
        const roster = Teams.import(text);
        assert.equal(validator.validateTeam(structuredClone(roster)), null, id);
        actors[id] = roster.filter(s => s.moves.some(m => hit(corviknight, m) > 1)).map(s => toID(s.species));
        hazards[id] = roster.filter(s => s.moves.includes('Stealth Rock')).length;
    }
    const speeds = Object.fromEntries(team.map(s => [toID(s.species), active(s).getStat('spe')]));
    const hp = {hp: 252, atk: 252, def: 0, spa: 0, spd: 4, spe: 0};
    const training = {};
    for (const nature of ['Adamant', 'Jolly']) {
        for (const fast of [false, true]) {
            const set = {...dragon, nature, evs: fast ? dragon.evs : hp};
            const id = nature.toLowerCase() + (fast ? 'Fast' : 'Bulky');
            assert.equal(validator.validateTeam([structuredClone(set)]), null);
            const mon = active(set);
            speeds[id] = mon.getStat('spe');
            training[id] = {nature, evs: set.evs, hp: mon.maxhp, attack: mon.getStat('atk')};
        }
    }
    const target = active(dragon);
    target.boosts.spe = 1;
    speeds.plusOne = target.getStat('spe');
    speeds.level50IV27 = active({...dragon, level: 50, ivs: {...dragon.ivs, spe: 27}}).getStat('spe');
    const scarf = active({...team[4], species: 'Gholdengo', ability: 'Good as Gold', item: 'Choice Scarf'});
    speeds.scarf = scarf.getStat('spe');
    scarf.boosts.spe = 1;
    scarf.side.addSideCondition('tailwind', scarf);
    scarf.setStatus('par', scarf);
    speeds.scarfPlusOneTailwindParalyzed = scarf.getStat('spe');

    const effects = {ground: hit(target, 'earthquake'), ice: hit(target, 'icebeam'),
        freezeDry: hit(active({...dragon, species: 'Quagsire', ability: 'Unaware'}), 'freezedry'),
        flyingPress: hit(active(team[4]), 'flyingpress'),
        levitate: hit(active({...dragon, species: 'Rotom-Wash', ability: 'Levitate'}), 'earthquake')};
    target.battle.actions.terastallize(target);
    effects.teraNormalGround = hit(target, 'earthquake');
    effects.teraNormalIce = hit(target, 'icebeam');
    const priority = Object.fromEntries(['extremespeed', 'suckerpunch', 'rapidspin'].map(m => [m, dex.moves.get(m).priority]));
    const forms = Teams.import(fs.readFileSync('Fixtures/starting-forms.txt', 'utf8')).map(set => {
        const from = set.species;
        assert.deepEqual(validator.validateForme(set), []);
        return {from, item: set.item, to: set.species};
    });
    const fixture = {revision, format: 'gen9ou', input, assumptions: 'No field or attacker bypass unless named. Normal Dragonite Tera. Level 100 Timid Scarf Gholdengo with 252 Speed EVs.', forms, training, speeds, priority, effects, actors, hazards};
    fs.writeFileSync('Tests/PokelyticsCoreTests/Fixtures/matchup-references.json', JSON.stringify(fixture, null, 2) + '\n');
}
