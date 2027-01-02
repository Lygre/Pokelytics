// Usage: node Tools/check-matchup-damage.cjs [built pokemon-showdown checkout]
const assert = require('node:assert/strict');
const {execFileSync} = require('node:child_process');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const root = path.resolve(__dirname, '..');
const repo = path.resolve(process.argv[2] || path.join(root, '.upstream/pokemon-showdown'));
const revision = execFileSync('git', ['rev-parse', 'HEAD'], {cwd: repo, encoding: 'utf8'}).trim();
assert.equal(revision, '24c80eefdadc02bbcac1d3a3e69c9f89dad244f7', 'Wrong Showdown revision');
const {Battle, Teams, TeamValidator} = require(path.join(repo, 'dist/sim'));
const context = vm.createContext({window: {}});
for (const filename of ['SmogonData.js', 'SmogonCalc.js', 'SmogonBridge.js']) {
    const source = fs.readFileSync(path.join(root, 'Sources/PokelyticsCore/Resources', filename), 'utf8');
    vm.runInContext(source, context, {filename});
}

const team = Teams.import(fs.readFileSync(path.join(root, 'Fixtures/ground-six.txt'), 'utf8'));
const member = name => structuredClone(team.find(set => set.species === name));
const kingambit = member('Kingambit'), primarina = member('Primarina'), dragapult = member('Dragapult');
const dragonite = member('Dragonite'), dancer = member('Dragonite'), iceBeam = member('Primarina');
assert.equal(dragapult.item, 'Choice Specs');
iceBeam.moves[2] = 'Ice Beam';
dancer.nature = 'Jolly';
dancer.evs.spe = 244;

function combatant(pokemon, boosts = {}) {
    const {species, nature, item, ability, evs, ivs} = pokemon.set;
    return {species, nature, item, ability, evs, ivs, level: pokemon.level, maxHP: pokemon.maxhp,
        side: {hp: pokemon.hp, boosts, alliesFainted: 0}};
}

let rangeCount = 0;
let rollCount = 0;
function check(source, target, move, expected, {chip = 0, boosts = {}, defenderTera = false} = {}) {
    assert.ok(source.moves.includes(move), source.species + ' must know ' + move);
    const attackers = [structuredClone(source)];
    if (move === 'Retaliate') attackers.push(member('Primarina'));
    const battle = new Battle({formatid: 'gen9ou', seed: [1, 2, 3, 4],
        p1: {name: 'A', team: attackers}, p2: {name: 'B', team: [structuredClone(target)]}});
    battle.makeChoices('team 1', 'team 1');
    const attacker = battle.p1.active[0], defender = battle.p2.active[0];
    Object.assign(attacker.boosts, boosts);
    defender.hp -= chip;
    // Saved stages and abilities are supplied before Terastallization.
    const defenderInput = combatant(defender);
    if (defenderTera) {
        battle.actions.terastallize(defender);
        defenderInput.tera = defender.terastallized;
    }
    const label = source.species + ' ' + move + ' vs ' + target.species + ' at ' + defender.hp + ' HP';

    // Keep Showdown's damage rounding and modifiers. Supply each possible
    // random draw only inside its randomizer, leaving all other events alone.
    const randomizer = battle.randomizer;
    const randomChance = battle.randomChance.bind(battle);
    const powers = {
        'Fickle Beam': [1, 2], 'Stomping Tantrum': [1, 2], 'Temper Flare': [1, 2],
        'Fury Cutter': [1, 2, 4], 'Echoed Voice': [1, 2, 3, 4, 5], Retaliate: [1, 2],
    };
    const timer = [attacker, defender].find(pokemon => pokemon.ability === 'slowstart');
    const states = timer ? [0, 5] : powers[move] || [1];
    const rolls = states.flatMap(multiplier => Array.from({length: 16}, (_, roll) => {
        if (timer) timer.abilityState.counter = multiplier;
        if (move === 'Fickle Beam') {
            battle.randomChance = (n, d) => n === 3 && d === 10 ? multiplier === 2 : randomChance(n, d);
        } else if (move === 'Stomping Tantrum' || move === 'Temper Flare') {
            attacker.moveLastTurnResult = multiplier === 1;
        } else if (move === 'Fury Cutter') {
            if (!attacker.volatiles.furycutter) attacker.addVolatile('furycutter');
            attacker.volatiles.furycutter.multiplier = multiplier;
        } else if (move === 'Echoed Voice') {
            battle.field.pseudoWeather.echoedvoice = {multiplier};
        } else if (move === 'Retaliate') {
            attacker.side.faintedLastTurn = multiplier === 2 ? attacker.side.pokemon[1] : null;
        }
        battle.randomizer = damage => randomizer.call({
            trunc: battle.trunc,
            random(n) { assert.equal(n, 16); return roll; },
        }, damage);
        const attack = battle.dex.getActiveMove(move);
        attack.willCrit = false;
        const damage = battle.actions.getDamage(attacker, defender, attack, true);
        assert.ok(Number.isInteger(damage) && damage > 0, label + ' invalid Showdown roll ' + roll);
        return damage;
    }));
    const range = [Math.min(...rolls), Math.max(...rolls)];
    assert.deepEqual(range, expected, label + ' changed from the Swift fixture');
    const input = {attacker: combatant(attacker, boosts), defender: defenderInput, move};
    if (move === 'Retaliate') input.attacker.side.alliesFainted = 1;
    const actual = JSON.parse(context.matchupRange(JSON.stringify(input)));
    assert.deepEqual([actual.minimum, actual.maximum], range, label + ' disagrees with Showdown');
    assert.deepEqual(actual.rolls, [...new Set(rolls)].sort((a, b) => a - b), label + ' distinct rolls');
    assert.equal(actual.hp, defender.hp, label);
    assert.equal(actual.maxHP, defender.maxhp, label);
    rangeCount++;
    rollCount += rolls.length;
    console.log(label + ' · ' + range.join('–'));
    battle.destroy();
}

check(iceBeam, dragonite, 'Ice Beam', [212, 250]);
check(iceBeam, dragonite, 'Ice Beam', [424, 500], {chip: 1});
check(dancer, dragapult, 'Ice Spinner', [340, 400], {boosts: {atk: 1, spe: 1}});
check(dragapult, kingambit, 'Shadow Ball', [93, 110]);
check(kingambit, dragapult, 'Kowtow Cleave', [476, 564]);
check(dragapult, primarina, 'Shadow Ball', [96, 114]);
check(primarina, dragapult, 'Moonblast', [422, 498]);

// After Mystical Fire or Snarl, the slower Primarina replies at -1 SpA.
const reply = {species: 'Primarina', ability: 'Torrent', nature: 'Modest', evs: {hp: 252, spa: 252},
    moves: ['Surf', 'Moonblast']};
const fast = {nature: 'Timid', evs: {spa: 252, spe: 252}};
check(reply, {...fast, species: 'Delphox', ability: 'Blaze', moves: ['Mystical Fire']},
    'Surf', [212, 252], {boosts: {spa: -1}});
check(reply, {...fast, species: 'Walking Wake', ability: 'Protosynthesis', moves: ['Snarl']},
    'Moonblast', [260, 308], {boosts: {spa: -1}});
const dragon = {species: 'Dragonite', ability: 'Inner Focus', nature: 'Jolly',
    evs: {atk: 252, spe: 252}, moves: ['Dragon Claw']};
const lu = {species: 'Ting-Lu', ability: 'Vessel of Ruin', nature: 'Careful',
    evs: {hp: 252, spd: 252}, moves: ['Ruination']};
const mice = {...dragon, species: 'Maushold', ability: 'Technician', moves: ['Super Fang']};
for (const set of [lu, mice]) {
    check(set, dragon, set.moves[0], [161, 161]);
    check(set, dragon, set.moves[0], [1, 1], {chip: 322});
}
check({...reply, species: 'Hydrapple', ability: 'Regenerator', moves: ['Fickle Beam']},
    dragon, 'Fickle Beam', [270, 638]);
const gold = {...fast, species: 'Gholdengo', ability: 'Good as Gold', moves: ['Make It Rain']};
for (const [move, expected] of [['Stomping Tantrum', [258, 608]], ['Temper Flare', [172, 406]]]) {
    check({...dragon, species: 'Great Tusk', ability: 'Protosynthesis', moves: [move]}, gold, move, expected);
}
check({...dragon, species: 'Scizor', ability: 'Technician', moves: ['Fury Cutter']}, lu, 'Fury Cutter', [164, 510]);
check({...fast, species: 'Noctowl', ability: 'Tinted Lens', moves: ['Echoed Voice']}, dragon, 'Echoed Voice', [51, 291]);
check({...dragon, species: 'Arcanine', ability: 'Flash Fire', moves: ['Retaliate']}, dragon, 'Retaliate', [71, 167]);
const giant = {...dragon, species: 'Regigigas', ability: 'Slow Start', moves: ['Body Slam']};
const weezing = {...reply, species: 'Weezing', ability: 'Levitate', moves: ['Flamethrower']};
check(giant, weezing, 'Body Slam', [70, 165]);
check({...fast, species: 'Electrode', ability: 'Static', moves: ['Electro Ball']}, giant, 'Electro Ball', [66, 103]);
const mask = {...dragon, species: 'Ogerpon', ability: 'Defiant', teraType: 'Grass', moves: ['Ivy Cudgel']};
const wellspring = {...mask, species: 'Ogerpon-Wellspring', ability: 'Water Absorb', teraType: 'Water', item: 'Wellspring Mask'};
const cornerstone = {...mask, species: 'Ogerpon-Cornerstone', ability: 'Sturdy', teraType: 'Rock', item: 'Cornerstone Mask'};
check(reply, wellspring, 'Surf', [54, 65], {defenderTera: true});
check({...fast, species: 'Dragapult', ability: 'Infiltrator', moves: ['Shadow Ball']},
    wellspring, 'Shadow Ball', [76, 90], {defenderTera: true});
check({...dragon, species: 'Great Tusk', ability: 'Protosynthesis', moves: ['Headlong Rush']},
    cornerstone, 'Headlong Rush', [306, 360], {defenderTera: true});
check({...fast, species: 'Electrode', ability: 'Static', moves: ['Electro Ball']},
    mask, 'Electro Ball', [25, 30], {defenderTera: true});
console.log(rangeCount + ' matchup ranges passed against ' + rollCount + ' Showdown rolls at ' + revision);

// Priority blockers run before the damage formula. Exercise a full turn.
const comfey = {species: 'Comfey', ability: 'Triage', nature: 'Modest', evs: reply.evs, moves: ['Draining Kiss']};
const farigiraf = {species: 'Farigiraf', ability: 'Armor Tail', nature: 'Modest', evs: reply.evs, moves: ['Psychic']};
for (const [target, terrain, blocked] of [[dragapult, 'Psychic', true], [farigiraf, '', true],
    [{...dragapult, item: 'Air Balloon'}, 'Psychic', false]]) {
    const battle = new Battle({formatid: 'gen9ou', seed: [1, 2, 3, 4],
        p1: {name: 'A', team: [structuredClone(comfey)]}, p2: {name: 'B', team: [structuredClone(target)]}});
    battle.makeChoices('team 1', 'team 1');
    const attacker = battle.p1.active[0], defender = battle.p2.active[0];
    if (terrain) battle.field.setTerrain('psychicterrain', attacker);
    const input = {attacker: combatant(attacker), defender: combatant(defender), move: 'Draining Kiss', terrain};
    const hp = defender.hp;
    battle.makeChoices('move 1', 'move 1');
    const damage = hp - defender.hp;
    assert.equal(damage === 0, blocked, target.species);
    const actual = JSON.parse(context.matchupRange(JSON.stringify(input)));
    assert.equal(actual.maximum === 0, blocked, target.species);
    assert.ok(damage >= actual.minimum && damage <= actual.maximum, target.species);
    battle.destroy();
}
console.log('3 Triage turns passed against Showdown');

// Seeded turns check effects that a raw damage range cannot show. Use only
// legal sets and preserve the state before each move for bridge comparisons.
function turn(one, two, verify, seed = [1, 2, 3, 4]) {
    const validator = new TeamValidator('gen9ou');
    for (const set of [one, two]) assert.equal(validator.validateTeam([structuredClone(set)]), null, set.species);
    const battle = new Battle({formatid: 'gen9ou', seed,
        p1: {name: 'A', team: [structuredClone(one)]}, p2: {name: 'B', team: [structuredClone(two)]}});
    try {
        battle.makeChoices('team 1', 'team 1');
        verify(battle, battle.p1.active[0], battle.p2.active[0]);
    } finally {
        battle.destroy();
    }
}

const physical = {nature: 'Jolly', evs: {atk: 252, spe: 252}};
const drill = {...physical, species: 'Excadrill', ability: 'Mold Breaker', item: 'Choice Band',
    nature: 'Adamant', moves: ['Earthquake']};
const golem = {...physical, species: 'Golem', ability: 'Sturdy', moves: ['Rock Slide']};
for (const item of ['Ability Shield', '']) {
    turn(drill, {...golem, item}, (battle, a, d) => {
        const input = {attacker: combatant(a), defender: combatant(d), move: 'Earthquake'};
        const range = JSON.parse(context.matchupRange(JSON.stringify(input)));
        battle.makeChoices('move 1', 'move 1');
        assert.equal(d.hp, item ? 1 : 0);
        assert.equal(range.protected, d.hp === 1, 'Sturdy ' + item);
        assert.equal(Math.max(0, range.hp - range.minimum), d.hp);
    });
}
console.log('Sturdy with and without Ability Shield passed against Showdown');

const wake = {...fast, species: 'Walking Wake', ability: 'Protosynthesis', evs: {spa: 244, spe: 252},
    moves: ['Draco Meteor']};
const treads = {...physical, species: 'Iron Treads', ability: 'Quark Drive', item: 'Booster Energy',
    moves: ['Earthquake']};
const kingdra = {...fast, species: 'Kingdra', ability: 'Swift Swim', nature: 'Modest', moves: ['Dragon Pulse']};
const altaria = {...fast, species: 'Altaria', ability: 'Cloud Nine', moves: ['Dragon Pulse']};
const clear = {...altaria, ability: 'Natural Cure'};
const pult = {...fast, species: 'Dragapult', ability: 'Infiltrator', moves: ['Shadow Ball']};
for (const [own, foe, weather, speeds] of [
    [pult, wake, 'sunnyday', [421, 522]],
    [pult, {...wake, evs: fast.evs}, 'sunnyday', [421, 348]],
    [pult, {...wake, item: 'Utility Umbrella'}, 'sunnyday', [421, 522]],
    [pult, treads, '', [421, 513]],
    [kingdra, altaria, 'raindance', [269, 284]],
    [{...kingdra, item: 'Utility Umbrella'}, clear, 'raindance', [269, 284]],
    [kingdra, {...clear, item: 'Utility Umbrella'}, 'raindance', [538, 284]],
]) {
    turn(own, foe, (battle, a, d) => {
        if (weather) battle.field.setWeather(weather, a);
        assert.deepEqual([a.getActionSpeed(), d.getActionSpeed()], speeds, own.species + ' vs ' + foe.species);
        d.hp = 50;
        battle.makeChoices('move 1', 'move 1');
        const first = battle.log.find(line => line.startsWith('|move|'));
        assert.ok(first.startsWith(speeds[0] > speeds[1] ? '|move|p1a:' : '|move|p2a:'), first);
    });
}
console.log('Automatic Speed boosts and weather suppression passed against Showdown');

const tusk = {...physical, species: 'Great Tusk', ability: 'Protosynthesis', moves: ['Ice Spinner']};
const hawlucha = {...physical, species: 'Hawlucha', ability: 'Limber', moves: ['Sky Attack']};
const solar = {...fast, species: 'Delphox', ability: 'Blaze', moves: ['Solar Beam']};
for (const [set, sun, immediate] of [
    [hawlucha, false, false],
    [{...hawlucha, item: 'Power Herb'}, false, true],
    [{...hawlucha, moves: ['Bounce']}, false, false],
    [{...hawlucha, moves: ['Bounce'], item: 'Power Herb'}, false, true],
    [solar, true, true],
    [{...solar, item: 'Utility Umbrella'}, true, false],
    [{...fast, species: 'Espeon', ability: 'Magic Bounce', moves: ['Future Sight']}, false, false],
    [{...physical, species: 'Ambipom', ability: 'Technician', moves: ['Last Resort']}, false, false],
]) {
    turn(set, tusk, (battle, a, d) => {
        if (sun) battle.field.setWeather('sunnyday', a);
        d.hp = 100;
        battle.makeChoices('move 1', 'move 1');
        assert.ok(!battle.log.some(line => /^\|-(miss\|p1a|crit\|p2a):/.test(line)), 'Check hit assumptions');
        assert.equal(d.hp, immediate ? 0 : 100, set.moves[0] + ' ' + (set.item || ''));
    }, [2, 2, 3, 4]); // Both Power Herb attacks land under this seed.
}
console.log('Charge, delayed and conditional turns passed against Showdown');

const boom = {species: 'Rillaboom', nature: 'Adamant', evs: {hp: 252, atk: 252},
    ability: 'Grassy Surge', moves: ['Wood Hammer']};
const spinner = {evs: {hp: 212, atk: 44, spe: 252}, item: ''};
for (const [foe, hp] of [[{...tusk, ...spinner}, 424], [{...treads, ...spinner, moves: ['Steel Roller']}, 220]]) {
    turn(boom, foe, (battle, a, d) => {
        d.hp = hp;
        assert.equal(battle.field.terrain, 'grassyterrain');
        battle.makeChoices('move 1', 'move 1');
        const removed = battle.log.indexOf('|-fieldend|move: Grassy Terrain');
        const replyIndex = battle.log.findIndex(line => line.startsWith('|move|p1a: Rillaboom|Wood Hammer|'));
        assert.ok(removed >= 0 && removed < replyIndex && d.hp > 0, foe.moves[0]);
    });
}
console.log('Ice Spinner and Steel Roller removed terrain before Wood Hammer');

const washer = {species: 'Rotom-Wash', ability: 'Levitate', nature: 'Modest', evs: {hp: 252, spa: 252},
    moves: ['Thunderbolt']};
for (const incoming of ['Smack Down', 'Rock Tomb']) {
    turn(washer, {...physical, species: 'Glimmora', ability: 'Toxic Debris', moves: [incoming]}, (battle, a, d) => {
        battle.field.setTerrain('electricterrain', d);
        const input = {attacker: combatant(d), defender: combatant(a), terrain: 'Electric', move: incoming, forReply: true};
        const hit = JSON.parse(context.matchupRange(JSON.stringify(input)));
        battle.actions.runMove(incoming, d, 1);
        assert.ok(a.hp < a.maxhp);
        assert.equal(!!hit.grounded, !!a.isGrounded(), incoming);
        const reply = {attacker: combatant(a), defender: combatant(d), move: 'Thunderbolt', terrain: 'Electric',
            attackerGrounded: hit.grounded};
        const range = JSON.parse(context.matchupRange(JSON.stringify(reply)));
        const randomizer = battle.randomizer;
        const limits = [15, 0].map(roll => {
            battle.randomizer = damage => randomizer.call({trunc: battle.trunc, random() { return roll; }}, damage);
            const move = battle.dex.getActiveMove('Thunderbolt');
            move.willCrit = false;
            return battle.actions.getDamage(a, d, move, true);
        });
        assert.deepEqual([range.minimum, range.maximum], limits, incoming);
    });
}
console.log('Smack Down and Rock Tomb matched Showdown grounding and Electric Terrain damage');

const fox = {species: 'Delphox', nature: 'Timid', evs: reply.evs, ability: 'Blaze', moves: ['Psychic']};
turn({...reply, item: 'Sitrus Berry'}, fox, (battle, a, d) => {
    a.hp = 222;
    battle.makeChoices('move 1', 'move 1');
    assert.equal(a.hp, 192);
    assert.equal(a.item, '');
    assert.equal(d.hp, 24);
});
turn({...hawlucha, item: 'Sitrus Berry', moves: ['Acrobatics']}, {...tusk, item: 'Choice Scarf'}, (battle, a, d) => {
    d.hp = 200;
    battle.makeChoices('move 1', 'move 1');
    assert.equal(a.hp, 113);
    assert.equal(a.item, '');
    assert.equal(d.hp, 0);
});
console.log('Sitrus Berry changed Torrent and Acrobatics before the reply');

const bomb = {...physical, species: 'Maushold', ability: 'Technician', item: 'Wide Lens', moves: ['Population Bomb']};
const shark = {...physical, species: 'Garchomp', ability: 'Rough Skin', moves: ['Earthquake']};
for (const [item, helmet, hits] of [['Wide Lens', '', 9], ['Wide Lens', 'Rocky Helmet', 4],
                                    ['Protective Pads', 'Rocky Helmet', 10]]) {
    turn({...bomb, item}, {...shark, item: helmet}, (battle, a, d) => {
        const input = {attacker: combatant(a), defender: combatant(d), move: 'Population Bomb', hits: 10};
        const range = JSON.parse(context.matchupRange(JSON.stringify(input)));
        battle.makeChoices('move 1', 'move 1');
        assert.ok(battle.log.some(line => line.startsWith('|-hitcount|') && line.endsWith('|' + hits)));
        assert.equal(range.minimum, 36 * hits);
        assert.equal(range.maximum, 43 * hits);
        assert.equal(a.hp === 0, hits < 10);
    });
}
console.log('Rough Skin, Rocky Helmet and Protective Pads matched the number of possible hits');

const rabbit = {species: 'Azumarill', nature: 'Adamant', evs: {hp: 252, atk: 252, def: 4},
    item: 'Sitrus Berry', ability: 'Huge Power', moves: ['Play Rough']};
for (const roll of [0, 15]) {
    turn(bomb, rabbit, (battle, a, d) => {
        const input = {attacker: combatant(a), defender: combatant(d), move: 'Population Bomb', hits: 10};
        const range = JSON.parse(context.matchupRange(JSON.stringify(input)));
        const randomizer = battle.randomizer;
        battle.randomizer = damage => randomizer.call({trunc: battle.trunc, random() { return roll; }}, damage);
        battle.makeChoices('move 1', 'move 1');
        assert.equal(d.item, '');
        assert.equal(d.hp, roll ? 85 : 15);
        const remaining = range.outcomes.map(outcome => outcome.hp);
        assert.equal(roll ? Math.max(...remaining) : Math.min(...remaining), d.hp);
    });
}
for (const [item, initial, healed] of [['Aguav Berry', 191, 191], ['Oran Berry', 230, 119]]) {
    turn({...reply, item}, fox, (battle, a, d) => {
        a.hp = initial;
        const input = {attacker: combatant(d), defender: combatant(a), move: 'Psychic'};
        const range = JSON.parse(context.matchupRange(JSON.stringify(input)));
        battle.makeChoices('move 1', 'move 1');
        assert.equal(a.hp, healed);
        assert.equal(a.item, '');
        assert.ok(range.outcomes.some(o => o.hp === a.hp && o.consumed), item);
    });
}
console.log('Healing berries matched Showdown between hits and before replies');

const armor = {...reply, species: 'Armarouge', ability: 'Flash Fire', nature: 'Quiet',
    item: 'Life Orb', moves: ['Aura Sphere']};
const cat = {...physical, species: 'Meowscarada', ability: 'Protean', item: 'Choice Scarf', moves: ['Flower Trick']};
const ace = {...physical, species: 'Cinderace', ability: 'Libero', item: 'Choice Band', moves: ['High Jump Kick']};
for (const [user, target, type] of [[cat, armor, 'Grass'], [ace, {...rabbit, item: 'Assault Vest'}, 'Fighting']]) {
    turn(user, target, (battle, a, d) => {
        const input = {attacker: combatant(a), defender: combatant(d), move: user.moves[0]};
        const range = JSON.parse(context.matchupRange(JSON.stringify(input)));
        battle.makeChoices('move 1', 'move 1');
        // Fainting resets temporary types, so inspect the change itself.
        assert.ok(battle.log.some(line => line.includes('|typechange|' + type + '|[from] ability: ' + user.ability)));
        assert.equal(range.attackerType, type);
        const response = {attacker: input.defender, defender: input.attacker, move: target.moves[0],
            defenderType: range.attackerType};
        const result = JSON.parse(context.matchupRange(JSON.stringify(response)));
        assert.equal(result.minimum >= a.maxhp, a.hp === 0, user.ability);
    });
}
console.log('Protean and Libero changed the type hit by the reply');

const fish = {...physical, species: 'Barraskewda', nature: 'Adamant', ability: 'Swift Swim',
    item: 'Choice Band', moves: ['Liquidation']};
const mushroom = {species: 'Amoonguss', nature: 'Bold', ability: 'Regenerator', evs: {hp: 252, def: 252, spd: 4},
    item: 'Rocky Helmet', moves: ['Giga Drain']};
const bird = {...mushroom, species: 'Skarmory', ability: 'Sturdy', item: 'Leftovers', nature: 'Impish',
    moves: ['Brave Bird']};
for (const [user, target] of [[fish, mushroom], [bird, armor], [armor, {...rabbit, item: 'Assault Vest'}]]) {
    turn(user, target, (battle, a, d) => {
        const input = {attacker: combatant(a), defender: combatant(d), move: user.moves[0], forReply: true};
        const range = JSON.parse(context.matchupRange(JSON.stringify(input)));
        battle.actions.runMove(user.moves[0], a, 1);
        assert.ok(a.hp < a.maxhp, user.species);
        assert.ok(range.outcomes.some(o => o.attackerHP === a.hp && o.hp === d.hp), user.species);
    });
}
console.log('Rocky Helmet, Brave Bird and Life Orb matched HP on both sides');

const hat = {...bird, species: 'Hatterene', ability: 'Magic Bounce', nature: 'Bold', moves: ['Mystical Fire']};
turn(hat, {...armor, moves: ['Armor Cannon']}, (battle, a, d) => {
    const input = {attacker: combatant(a), defender: combatant(d), move: 'Mystical Fire'};
    const range = JSON.parse(context.matchupRange(JSON.stringify(input)));
    battle.actions.runMove('Mystical Fire', a, 1);
    assert.ok(d.volatiles.flashfire);
    assert.equal(range.absorbedBy, 'Flash Fire');
    battle.actions.runMove('Armor Cannon', d, 1);
    assert.equal(a.hp, 0);
});
turn({...shark, item: 'Loaded Dice', moves: ['Scale Shot']},
    {...tusk, item: 'Booster Energy', moves: ['Headlong Rush']}, (battle, a, d) => {
        battle.actions.runMove('Scale Shot', a, 1);
        assert.equal(a.boosts.def, -1);
        assert.equal(a.boosts.spe, 1);
        battle.actions.runMove('Headlong Rush', d, 1);
        assert.equal(a.hp, 0);
    });
const dozo = {species: 'Dondozo', ability: 'Unaware', nature: 'Careful', evs: {hp: 252, def: 4, spd: 252},
    moves: ['Avalanche']};
turn(shark, dozo, (battle, a, d) => {
    const input = {attacker: combatant(d), defender: combatant(a), move: 'Avalanche'};
    assert.ok(JSON.parse(context.matchupRange(JSON.stringify(input))).maximum < a.hp);
    battle.actions.runMove('Earthquake', a, 1);
    assert.ok(d.hp < d.maxhp);
    assert.ok(JSON.parse(context.matchupRange(JSON.stringify({...input, damagedEarlier: true}))).minimum >= a.hp);
    battle.actions.runMove('Avalanche', d, 1);
    assert.equal(a.hp, 0);
});
console.log('Flash Fire, Scale Shot and Avalanche changed the reply');

const ghost = {...fast, species: 'Gholdengo', ability: 'Good as Gold', item: 'Air Balloon', moves: ['Shadow Ball']};
const fairy = {...fast, species: 'Iron Valiant', ability: 'Quark Drive', item: 'Choice Scarf', moves: ['Moonblast']};
const acrobat = {...hawlucha, moves: ['Acrobatics']};
for (const [source, target, startHP] of [
    [ace, ghost], [rabbit, mushroom, 268], [fairy, {...acrobat, item: 'Focus Sash'}],
    [{...tusk, item: 'Choice Scarf', moves: ['Iron Head']}, {...acrobat, item: 'Air Balloon'}],
]) {
    turn(source, target, (battle, a, d) => {
        if (startHP) a.hp = startHP;
        const input = {attacker: combatant(a), defender: combatant(d), move: source.moves[0], forReply: true};
        const range = JSON.parse(context.matchupRange(JSON.stringify(input)));
        battle.actions.runMove(source.moves[0], a, 1);
        assert.ok(range.outcomes.some(o => o.hp === d.hp && o.attackerHP === a.hp
            && o.consumed === !d.item && !!o.attackerConsumed === !a.item), source.moves[0]);
    });
}
console.log('Crash damage, contact healing, Focus Sash and Air Balloon matched Showdown');

// Eruption gets weaker as HP drops until Blaze activates. The worst reply
// can come from a middle roll, just above one third of the user's max HP.
const eruption = {...fast, species: 'Typhlosion', ability: 'Blaze', moves: ['Eruption']};
const specter = {...fast, species: 'Dragapult', ability: 'Infiltrator', moves: ['Shadow Ball']};
turn(specter, eruption, (battle, a, d) => {
    d.hp = 236;
    const input = {attacker: combatant(a), defender: combatant(d), move: 'Shadow Ball',
        forReply: true, hpDependentReply: true};
    const result = JSON.parse(context.matchupRange(JSON.stringify(input)));
    const randomizer = battle.randomizer;
    const points = new Map();
    for (let i = 0; i < 16; ++i) {
        d.hp = 236;
        const shadow = battle.dex.getActiveMove('Shadow Ball');
        const lava = battle.dex.getActiveMove('Eruption');
        shadow.willCrit = lava.willCrit = false;
        battle.randomizer = damage => randomizer.call({trunc: battle.trunc, random() { return i; }}, damage);
        d.hp -= battle.actions.getDamage(a, d, shadow, true);
        battle.randomizer = damage => randomizer.call({trunc: battle.trunc, random() { return 15; }}, damage);
        points.set(d.hp, battle.actions.getDamage(d, a, lava, true));
    }
    assert.deepEqual([points.get(110), points.get(100), points.get(88)], [51, 46, 60]);
    assert.equal(Math.min(...points.values()), 46);
    assert.deepEqual(new Set(result.outcomes.map(o => o.hp)), new Set(points.keys()));
});
console.log('All attainable HP totals matched around the Blaze threshold');

for (const hp of [10, 1]) {
    const breloom = {...physical, species: 'Breloom', ability: 'Technician', moves: ['False Swipe']};
    turn(breloom, {...rabbit, item: 'Focus Sash'}, (battle, a, d) => {
        d.hp = hp;
        const input = {attacker: combatant(a), defender: combatant(d), move: 'False Swipe'};
        const range = JSON.parse(context.matchupRange(JSON.stringify(input)));
        battle.actions.runMove('False Swipe', a, 1);
        assert.equal(d.hp, 1);
        assert.equal(d.item, 'focussash');
        assert.deepEqual([range.minimum, range.maximum], [hp - 1, hp - 1]);
    });
}
console.log('False Swipe preserved the final HP at 10 and 1 HP');

const tyrant = {species: 'Tyranitar', nature: 'Adamant', evs: {hp: 252, atk: 252}, ability: 'Sand Stream'};
const arcanine = {...fast, species: 'Arcanine', ability: 'Flash Fire', moves: ['Snarl']};
turn({...tyrant, moves: ['Payback']}, specter, (battle, a, d) => {
    battle.field.addPseudoWeather('trickroom', a);
    const input = {attacker: combatant(a), defender: combatant(d), move: 'Payback', actedAfterOpponent: false};
    const range = JSON.parse(context.matchupRange(JSON.stringify(input)));
    battle.makeChoices('move 1', 'move 1');
    assert.ok(battle.log.find(line => line.startsWith('|move|')).includes('|Payback|'));
    assert.ok(d.hp > 0);
    assert.deepEqual([range.minimum, range.maximum], [236, 278]);
});
for (const item of ['', 'Covert Cloak']) {
    turn({...tyrant, item, moves: ['Lash Out']}, arcanine, (battle, a, d) => {
        battle.makeChoices('move 1', 'move 1');
        assert.equal(a.boosts.spa, item ? 0 : -1);
        assert.equal(d.hp === 0, !item);
    });
}
for (const item of ['', 'Life Orb']) {
    turn({...tyrant, moves: ['Assurance']}, {...arcanine, item, moves: ['Flamethrower']}, (battle, a, d) => {
        d.hp = 265;
        battle.makeChoices('move 1', 'move 1');
        assert.equal(d.hp === 0, !!item);
    });
}
console.log('Payback, Lash Out and Assurance used events from the current turn');

// Loaded Dice removes per-hit accuracy checks. Population Bomb still has
// a variable count, while Triple Axel hits three times on a successful use.
const dice = 'Loaded Dice';
const chinchilla = {...physical, species: 'Cinccino', ability: 'Skill Link', moves: ['Triple Axel']};
for (const [source, count, seed] of [
    [{...shark, moves: ['Scale Shot'], item: dice}, 4, 1],
    [{...mice, moves: ['Population Bomb'], item: dice}, 4, 36],
    [{...physical, species: 'Weavile', ability: 'Pressure', moves: ['Triple Axel'], item: dice}, 3, 1],
    [chinchilla, 3, 1],
    [{...chinchilla, moves: ['Tail Slap']}, 5, 1],
]) {
    const move = source.moves[0];
    turn(source, {...dozo, nature: 'Bold', evs: {hp: 252, def: 252}}, (battle, a, d) => {
        const input = {attacker: combatant(a), defender: combatant(d), move};
        if (count === 4) assert.throws(() => context.matchupRange(JSON.stringify({...input, hits: 3})), /hits/);
        const range = JSON.parse(context.matchupRange(JSON.stringify({...input, hits: count === 4 ? 4 : 1})));
        battle.actions.runMove(move, a, 1);
        assert.ok(!battle.log.some(line => line.startsWith('|-crit|')), move + ' must use noncritical hits');
        assert.ok(battle.log.some(line => line.startsWith('|-hitcount|') && line.endsWith('|' + count)), move);
        const damage = input.defender.side.hp - d.hp;
        assert.ok(damage >= range.minimum && damage <= range.maximum, move + ' ' + damage);
    }, [1, 2, 3, seed]);
}
console.log('Loaded Dice and Skill Link matched attainable hit counts against Showdown');

const golurk = {...physical, species: 'Golurk', ability: 'Klutz', item: 'Lagging Tail', moves: ['High Horsepower']};
for (const ability of ['Levitate', 'Neutralizing Gas']) {
    turn(golurk, {...weezing, ability}, (battle, a, d) => {
        assert.ok(a.getActionSpeed() > d.getActionSpeed());
        battle.makeChoices('move 1', 'move 1');
        const first = battle.log.find(line => line.startsWith('|move|'));
        assert.ok(first.includes(ability === 'Levitate' ? 'Golurk|High Horsepower' : 'Weezing|Flamethrower'));
    });
}
console.log('Neutralizing Gas restored Lagging Tail against Klutz');

const tracingGardevoir = {species: 'Gardevoir', ability: 'Trace', nature: 'Timid',
    evs: {spa: 252, spe: 252}, moves: ['Moonblast']};
const swimKingdra = {species: 'Kingdra', ability: 'Swift Swim', nature: 'Modest',
    evs: {spa: 252, spe: 252}, moves: ['Surf']};
for (const item of ['', 'Ability Shield']) {
    turn({...tracingGardevoir, item}, swimKingdra, (battle, a, d) => {
        battle.field.setWeather('raindance', d);
        assert.equal(a.ability, item ? 'trace' : 'swiftswim');
        assert.deepEqual([a.getActionSpeed(), d.getActionSpeed()], [item ? 284 : 568, 538]);
    });
}
console.log('Trace copied Swift Swim in rain unless blocked by Ability Shield');

for (const [item, hp, target, remaining, stat] of [
    ['Yache Berry', 155, 240, 0], ['Wacan Berry', 26, 240, 114],
    ['Liechi Berry', 26, 340, 0, 'atk'], ['Ganlon Berry', 26, 240, 0, 'def']
]) {
    const bird = {...hawlucha, item, nature: 'Adamant', evs: {hp: 64, atk: 252}, moves: ['Acrobatics']};
    turn(bird, tusk, (battle, a, d) => {
        a.hp = 284;
        d.hp = target;
        const input = {attacker: combatant(d), defender: combatant(a), move: 'Ice Spinner', forReply: true};
        const range = JSON.parse(context.matchupRange(JSON.stringify(input)));
        battle.makeChoices('move 1', 'move 1');
        assert.deepEqual([a.hp, d.hp], [hp, remaining], item);
        assert.equal(range.consumedItem, a.item ? undefined : item, item);
        if (stat) {
            assert.equal(a.boosts[stat], 1);
            assert.deepEqual(range.itemBoost, {stat, stages: 1});
        }
    });
}
console.log('Resistance and pinch berries changed Acrobatics on the activating hit');

const helmetMushroom = {species: 'Amoonguss', ability: 'Regenerator', item: 'Rocky Helmet',
    nature: 'Bold', evs: {hp: 252, def: 152, spa: 104}, moves: ['Pollen Puff']};
for (const [item, remaining] of [['Apicot Berry', 11], ['Liechi Berry', 0]]) {
    const rabbit = {species: 'Azumarill', ability: 'Huge Power', item, nature: 'Adamant',
        evs: {hp: 252, atk: 252, def: 4}, moves: ['Play Rough']};
    turn(helmetMushroom, rabbit, (battle, a, d) => {
        d.hp = 104;
        const input = {attacker: combatant(d), defender: combatant(a), move: 'Play Rough', forReply: true};
        const range = JSON.parse(context.matchupRange(JSON.stringify(input)));
        battle.makeChoices('move 1', 'move 1');
        assert.equal(d.hp, remaining, item);
        assert.ok(range.outcomes.every(o => o.attackerHP === 37 && o.attackerConsumed));
        assert.equal(range.attackerItemBoost.stat, item === 'Apicot Berry' ? 'spd' : 'atk');
    });
}
console.log('Rocky Helmet triggered the attacker’s pinch berry before Pollen Puff');

const quakeDragon = {species: 'Dragonite', nature: 'Adamant', ability: 'Multiscale',
    evs: {hp: 252, atk: 252}, moves: ['Earthquake']};
for (const [tera, dragonHP, mouseHP] of [[null, 290, 99], ['Water', 386, 113], ['Electric', 258, 0]]) {
    const mouse = {...physical, species: 'Pawmot', ability: 'Natural Cure',
        moves: ['Double Shock'], teraType: tera || 'Electric'};
    turn(quakeDragon, mouse, (battle, a, d) => {
        const attacker = combatant(d);
        if (tera) {
            battle.actions.terastallize(d);
            attacker.tera = d.terastallized;
        }
        const input = {attacker, defender: combatant(a), move: 'Double Shock', forReply: true};
        const hit = JSON.parse(context.matchupRange(JSON.stringify(input)));
        battle.actions.runMove('Double Shock', d, 1);
        assert.equal(a.hp, dragonHP);
        assert.ok(a.maxhp - a.hp >= hit.minimum && a.maxhp - a.hp <= hit.maximum);
        assert.equal(hit.attackerType, tera ? undefined : 'Fighting');
        const reply = {attacker: combatant(a), defender: attacker, move: 'Earthquake', defenderType: hit.attackerType};
        const range = JSON.parse(context.matchupRange(JSON.stringify(reply)));
        battle.actions.runMove('Earthquake', a, 1);
        assert.equal(d.hp, mouseHP);
        assert.ok(d.hp >= Math.max(0, d.maxhp - range.maximum) && d.hp <= Math.max(0, d.maxhp - range.minimum));
    });
}
console.log('Double Shock checked the user’s current type and only removed Electric after a successful non-Tera hit');

const gyroBall = {species: 'Forretress', nature: 'Brave', ability: 'Sturdy', ivs: {spe: 0},
    evs: {hp: 252, atk: 252}, moves: ['Gyro Ball']};
for (const [attacker, hp, stage, remaining] of [
    [{...tusk, moves: ['Rapid Spin']}, 150, 1, 0],
    [{...physical, species: 'Metagross', ability: 'Clear Body', moves: ['Hammer Arm']}, 44, -1, 8],
    [{...physical, species: 'Kleavor', ability: 'Sheer Force', moves: ['Trailblaze']}, 270, 0, 0],
]) {
    turn(gyroBall, attacker, (battle, a, d) => {
        d.hp = hp;
        battle.makeChoices('move 1', 'move 1');
        assert.ok(battle.log.some(line => line.includes(': Forretress|Gyro Ball|')));
        assert.equal(d.hp, remaining, attacker.species);
        const changes = battle.log.filter(line => /^\|-(un)?boost\|p2a: .*\|spe\|1/.test(line));
        assert.equal(changes.length, stage ? 1 : 0, attacker.species);
        if (stage) assert.ok(changes[0].startsWith(stage < 0 ? '|-unboost|' : '|-boost|'));
    });
}
console.log('Gyro Ball responded to Speed changes from Rapid Spin and Hammer Arm');

for (const item of ['', 'Covert Cloak', 'Clear Amulet']) {
    const croc = {species: 'Krookodile', nature: 'Adamant', ability: 'Moxie', item,
        evs: {hp: 252, atk: 252}, moves: ['Lash Out']};
    const fox = {species: 'Jolteon', nature: 'Timid', ability: 'Volt Absorb',
        evs: {spa: 252, spe: 252}, moves: ['Mud-Slap']};
    turn(croc, fox, (battle, a, d) => {
        battle.makeChoices('move 1', 'move 1');
        assert.ok(!battle.log.some(line => /^\|-(crit|miss)\|/.test(line)));
        assert.equal(a.boosts.accuracy, item ? 0 : -1);
        assert.equal(d.hp === 0, !item);
    }, [1, 2, 3, 2]);
}
console.log('Mud-Slap activated Lash Out only with an actual drop');

// Inspect the state immediately after the hit. A KO alone can mask a missed
// ability when both versions of a reply already do enough damage.
function reactionSet(species, ability, move, item = '') {
    return {species, ability, moves: [move], item, nature: 'Modest', evs: {hp: 252, spa: 252}};
}
const surfFrog = reactionSet('Greninja', 'Torrent', 'Surf');
const darkFrog = reactionSet('Greninja', 'Torrent', 'Dark Pulse');
const boltMouse = reactionSet('Raichu', 'Static', 'Thunderbolt');
const fireDog = reactionSet('Arcanine', 'Flash Fire', 'Flamethrower');
const windCotton = reactionSet('Whimsicott', 'Prankster', 'Hurricane');
const leafSnake = reactionSet('Serperior', 'Contrary', 'Leaf Storm');
for (const [user, foe, stat, stages] of [
    [reactionSet('Gastrodon', 'Storm Drain', 'Earth Power'), surfFrog, 'spa', 1],
    [reactionSet('Rhydon', 'Lightning Rod', 'Earth Power'), boltMouse, 'spa', 1],
    [reactionSet('Azumarill', 'Sap Sipper', 'Play Rough'), leafSnake, 'atk', 1],
    [reactionSet('Electivire', 'Motor Drive', 'Electro Ball'), boltMouse, 'spe', 1],
    [reactionSet('Dachsbun', 'Well-Baked Body', 'Body Press'), fireDog, 'def', 2],
    [reactionSet('Brambleghast', 'Wind Rider', 'Power Whip'), windCotton, 'atk', 1],
    [reactionSet('Lucario', 'Justified', 'Earthquake'), darkFrog, 'atk', 1],
    [reactionSet('Dudunsparce', 'Rattled', 'Gyro Ball'), darkFrog, 'spe', 1],
    [reactionSet('Coalossal', 'Steam Engine', 'Gyro Ball'), fireDog, 'spe', 6],
    [reactionSet('Arctibax', 'Thermal Exchange', 'Dragon Claw'), fireDog, 'atk', 1],
    [reactionSet('Palossand', 'Water Compaction', 'Earth Power'),
        reactionSet('Squirtle', 'Torrent', 'Water Gun'), 'def', 2],
    [reactionSet('Jolteon', 'Volt Absorb', 'Thunderbolt'), boltMouse, 'heal'],
    [reactionSet('Vaporeon', 'Water Absorb', 'Flail'), surfFrog, 'heal'],
    [reactionSet('Toxicroak', 'Dry Skin', 'Drain Punch'), surfFrog, 'heal'],
    [reactionSet('Orthworm', 'Earth Eater', 'Body Press'),
        reactionSet('Great Tusk', 'Protosynthesis', 'Earthquake'), 'heal'],
    [reactionSet('Bellibolt', 'Electromorphosis', 'Thunderbolt'), fireDog, 'charge'],
    [reactionSet('Kilowattrel', 'Wind Power', 'Thunderbolt'), windCotton, 'charge'],
]) {
    turn(user, foe, (battle, a, d) => {
        if (stat === 'heal') a.hp = 15;
        const input = {attacker: combatant(d), defender: combatant(a), move: foe.moves[0], forReply: true};
        const hit = JSON.parse(context.matchupRange(JSON.stringify(input)));
        battle.actions.runMove(foe.moves[0], d, 1);
        if (stat === 'heal') {
            assert.equal(a.hp, 15 + Math.floor(a.maxhp / 4), user.ability);
            assert.deepEqual(hit.outcomes.map(o => o.hp), [a.hp]);
        } else if (stat === 'charge') {
            assert.ok(a.volatiles.charge, user.ability);
            assert.equal(hit.charged, true, user.ability);
        } else {
            assert.equal(a.boosts[stat], stages, user.ability);
            assert.deepEqual(hit.abilityBoost, {stat, stages}, user.ability);
        }
    });
}
console.log('17 defensive abilities matched Showdown boosts, recovery and charge');

const seedTree = reactionSet('Arboliva', 'Seed Sower', 'Energy Ball');
for (const [user, source, field, outcome] of [
    [seedTree, reactionSet('Dondozo', 'Unaware', 'Body Press'), 'terrain', 'grassyterrain'],
    [seedTree, reactionSet('Great Tusk', 'Protosynthesis', 'Ice Spinner'), 'terrain', ''],
    [reactionSet('Sandaconda', 'Sand Spit', 'Mud Shot'),
        reactionSet('Glimmora', 'Toxic Debris', 'Power Gem'), 'weather', 'sandstorm'],
]) {
    turn(user, source, (battle, a, d) => {
        const input = {attacker: combatant(d), defender: combatant(a), move: source.moves[0], forReply: true};
        const hit = JSON.parse(context.matchupRange(JSON.stringify(input)));
        battle.actions.runMove(source.moves[0], d, 1);
        assert.equal(battle.field[field], outcome);
        assert.equal(hit.fieldChange, field === 'terrain' ? 'grassyTerrain' : 'sand');
        if (!outcome) assert.ok(battle.log.some(line => line.includes('|-fieldend|move: Grassy Terrain')));
    });
}
console.log('Seed Sower, Ice Spinner and Sand Spit matched Showdown field changes');

const driftingBalloon = {species: 'Drifblim', ability: 'Unburden', item: 'Sitrus Berry',
    nature: 'Brave', evs: {hp: 252, atk: 252}, ivs: {spe: 0}, moves: ['Gyro Ball']};
const shard = {...physical, species: 'Weavile', ability: 'Pressure', moves: ['Ice Shard']};
for (const terrain of ['Electric', 'Grassy', 'Misty', 'Psychic']) {
    const bird = {...physical, species: 'Hawlucha', nature: 'Adamant', item: terrain + ' Seed',
        ability: 'Unburden', moves: ['Acrobatics']};
    turn(bird, {...pult, ...physical, moves: ['Dragon Darts']}, (battle, a, d) => {
        assert.equal(a.getActionSpeed(), 335);
        battle.field.setTerrain(terrain.toLowerCase() + 'terrain', d);
        assert.equal(a.item, '');
        assert.equal(a.boosts[['Electric', 'Grassy'].includes(terrain) ? 'def' : 'spd'], 1);
        assert.deepEqual([a.getActionSpeed(), d.getActionSpeed()], [670, 421]);
        d.hp = 190;
        battle.makeChoices('move 1', 'move 1');
        assert.ok(d.fainted && a.hp === a.maxhp);
    });
}
turn({...driftingBalloon, item: 'Grassy Seed'}, {...shard, moves: ['Ice Spinner']}, (battle, a, d) => {
    battle.field.setTerrain('grassyterrain', d);
    d.hp = 130;
    battle.makeChoices('move 1', 'move 1');
    assert.equal(battle.field.terrain, '');
    assert.equal(a.item, '');
    assert.equal(a.boosts.def, 1);
    assert.equal(a.getActionSpeed(), 296);
    assert.equal(d.hp, 38);
});
console.log('Four terrain seeds activated Unburden and clearing terrain preserved it');
const pressSeed = {item: 'Grassy Seed', nature: 'Impish', evs: {hp: 252, def: 252}, moves: ['Body Press']};
for (const [defender, attacker, stage] of [
    [{...pressSeed, species: 'Corviknight', ability: 'Pressure'},
     {...treads, item: '', moves: ['Ice Spinner']}, 1],
    [{...pressSeed, species: 'Dondozo', ability: 'Unaware'},
     {...physical, species: 'Torkoal', ability: 'White Smoke', moves: ['Clear Smog']}, 0],
]) {
    turn(defender, attacker, (battle, a, d) => {
        battle.field.setTerrain('grassyterrain', d);
        assert.equal(a.boosts.def, 1);
        battle.actions.runMove(attacker.moves[0], d, 1);
        assert.equal(a.item, '');
        assert.equal(a.boosts.def, stage);
    });
}
turn({...treads, item: 'Electric Seed'}, {...tusk, nature: 'Adamant', moves: ['Earthquake']}, (battle, a, d) => {
    battle.field.setTerrain('electricterrain', a);
    assert.equal(a.boosts.def, 1);
    assert.equal(a.volatiles.quarkdrive.bestStat, 'spe');
    assert.equal(a.getActionSpeed(), 513);
    const randomizer = battle.randomizer;
    for (const [roll, damage] of [[15, 206], [0, 246]]) {
        battle.randomizer = value => randomizer.call({trunc: battle.trunc, random() { return roll; }}, value);
        const move = battle.dex.getActiveMove('Earthquake');
        move.willCrit = false;
        assert.equal(battle.actions.getDamage(d, a, move, true), damage);
    }
});
turn({species: 'Arboliva', ability: 'Seed Sower', moves: ['Seed Bomb'],
    nature: 'Adamant', evs: {hp: 252, atk: 252}}, {...treads, item: 'Grassy Seed', moves: ['Ice Spinner']},
    (battle, a, d) => {
        assert.equal(battle.field.terrain, '');
        battle.actions.runMove('Ice Spinner', d, 1);
        assert.equal(battle.field.terrain, '');
        assert.equal(d.item, '');
        assert.equal(d.boosts.def, 1);
    });
console.log('Seed stages matched Ice Spinner, Clear Smog, Seed Sower and Quark Drive in Showdown');
turn(driftingBalloon, shard, (battle, a, d) => {
    a.hp = 465;
    d.hp = 130;
    battle.makeChoices('move 1', 'move 1');
    assert.equal(a.getActionSpeed(), 296);
    assert.equal(d.hp, 38);
    const attacker = {...combatant(a), item: undefined};
    const input = {attacker, defender: combatant(d), move: 'Gyro Ball', attackerAbilityOn: true};
    const hit = JSON.parse(context.matchupRange(JSON.stringify(input)));
    assert.deepEqual([hit.minimum, hit.maximum], [82, 98]);
});
const spikedBall = {...gyroBall, ivs: {}, item: 'Rocky Helmet', nature: 'Relaxed', evs: {hp: 252, def: 252}};
for (const ability of ['Unburden', 'Limber']) {
    const bird = {...hawlucha, ability, item: 'Sitrus Berry', moves: ['Flying Press']};
    turn(spikedBall, bird, (battle, a, d) => {
        d.hp = 160;
        battle.actions.runMove('Flying Press', d, 1);
        const active = ability === 'Unburden';
        assert.equal(d.hp, 185);
        assert.equal(d.getActionSpeed(), active ? 736 : 368);
        const defender = {...combatant(d), item: undefined};
        const input = {attacker: combatant(a), defender, move: 'Gyro Ball', defenderAbilityOn: active};
        const hit = JSON.parse(context.matchupRange(JSON.stringify(input)));
        assert.deepEqual([hit.minimum, hit.maximum], active ? [187, 222] : [111, 132]);
        battle.actions.runMove('Gyro Ball', a, 1);
        assert.equal(d.hp === 0, active);
    });
}
console.log('Unburden changed Gyro Ball after item loss on either side');

// Only the hit is assumed. Showdown still determines whether the secondary
// happens, whether the target is immune and whether it consumes a cure.
const statusFighter = {species: 'Conkeldurr', nature: 'Adamant', evs: {hp: 252, atk: 252},
    ability: 'Guts', moves: ['Facade']};
const statusDragon = {...statusFighter, species: 'Dragonite', ability: 'Multiscale', moves: ['Stone Edge']};
const statusFire = {...reactionSet('Charizard', 'Blaze', 'Inferno'), nature: 'Bold', evs: {hp: 252, def: 252}};
const statusMouse = reactionSet('Raichu', 'Static', 'Nuzzle');
for (const [user, source, before, after, consumed = false, terrain = ''] of [
    [statusDragon, statusFire, '', 'brn', false, 'Misty'],
    [{...statusDragon, item: 'Rawst Berry'}, statusFire, '', '', true],
    [{...statusDragon, item: 'Covert Cloak'}, statusFire, '', ''],
    [statusFighter, statusMouse, '', 'par'],
    [statusFighter, statusMouse, '', '', false, 'Misty'],
    [{...statusFighter, item: 'Lum Berry'}, statusMouse, '', '', true],
    [statusFighter, reactionSet('Magnezone', 'Sturdy', 'Zap Cannon'), '', 'par'],
    [statusFighter, reactionSet('Glimmora', 'Toxic Debris', 'Mortal Spin'), '', 'psn'],
    [statusFighter, reactionSet('Primarina', 'Torrent', 'Sparkling Aria'), 'brn', ''],
    [statusFighter, reactionSet('Milotic', 'Marvel Scale', 'Scald'), 'frz', ''],
    [statusFighter, {...statusFire, moves: ['Flamethrower']}, 'frz', ''],
]) {
    turn(user, source, (battle, a, d) => {
        if (terrain) battle.field.setTerrain('mistyterrain', d);
        if (before) a.setStatus(before);
        const defender = combatant(a);
        defender.side.status = before;
        const move = battle.dex.getActiveMove(source.moves[0]);
        move.accuracy = true;
        move.willCrit = false;
        const input = {attacker: combatant(d), defender, move: move.name, terrain, forReply: true};
        battle.actions.runMove(move, d, 1);
        assert.ok(a.hp > 0, move.name);
        assert.equal(a.status, after, move.name);
        assert.equal(!!a.lastItem, consumed, move.name);
        const hit = JSON.parse(context.matchupRange(JSON.stringify(input)));
        assert.equal(hit.statusAfterHit ?? before, a.status, move.name);
        assert.equal(!!hit.consumedItem, consumed, move.name);
    });
}
console.log('11 guaranteed status changes, cures and prevention checks passed against Showdown');

turn({...physical, species: 'Cinderace', ability: 'Blaze', moves: ['Pyro Ball']},
    {species: 'Corviknight', ability: 'Pressure', moves: ['Brave Bird'], nature: 'Impish', evs: {hp: 252, def: 252}},
    (battle, a, d) => {
        a.setStatus('frz');
        d.hp = 228;
        battle.makeChoices('move 1', 'move 1');
        assert.ok(battle.log.some(line => line.includes('|frz|[from] move: Pyro Ball')));
        assert.equal(a.status, '');
        assert.equal(d.hp, 0);
    });
console.log('Pyro Ball thawed its user before damage');

const crab = {species: 'Klawf', ability: 'Anger Shell', nature: 'Adamant', evs: {atk: 252, spe: 252}, moves: ['Stone Edge']};
const berserkBird = {species: 'Moltres-Galar', ability: 'Berserk', nature: 'Modest', evs: {spa: 252, spe: 252}, moves: ['Fiery Wrath']};
for (const [user, move] of [[{...crab, item: 'Sitrus Berry'}, 'Outrage'], [crab, 'Dragon Claw'],
    [berserkBird, 'Ice Spinner'], [berserkBird, 'Dragon Claw']]) {
    for (const roll of [0, 15]) {
        turn(user, {...physical, species: 'Dragonite', ability: 'Inner Focus', moves: [move]}, (battle, a, d) => {
            const input = {attacker: combatant(d), defender: combatant(a), move, forReply: true};
            const attack = battle.dex.getActiveMove(move);
            attack.willCrit = false;
            battle.randomizer = value => Math.floor(value * (100 - roll) / 100);
            battle.actions.runMove(attack, d, 1);
            battle.eachEvent('Update'); // Allow the berry that waited for Anger Shell.
            const hit = JSON.parse(context.matchupRange(JSON.stringify(input)));
            const state = hit.outcomes?.find(o => o.hp === a.hp && o.consumed === !!a.lastItem);
            assert.ok(state, user.ability + ' HP and held item');
            assert.equal(state.halfHPAbility, a.boosts.spa ? user.ability : undefined, move);
            if (user.ability === 'Anger Shell') {
                assert.deepEqual([a.boosts.atk, a.boosts.spe, a.boosts.def, a.boosts.spd],
                    a.boosts.spa ? [1, 1, -1, -1] : [0, 0, 0, 0]);
            }
        });
    }
}
console.log('Anger Shell and Berserk activated on the same rolls as Showdown');

const stockpiler = {species: 'Drifblim', ability: 'Unburden', nature: 'Modest',
    evs: {spa: 252, spe: 252}, moves: ['Stockpile', 'Spit Up']};
const slowTarget = reactionSet('Slowbro', 'Regenerator', 'Surf');
turn(stockpiler, slowTarget, (battle, a, d) => {
    const input = {attacker: combatant(a), defender: combatant(d), move: 'Spit Up'};
    const rolls = new Set();
    for (let layers = 1; layers <= 3; ++layers) {
        battle.actions.runMove('Stockpile', a, 1);
        assert.equal(a.volatiles.stockpile.layers, layers);
        for (let roll = 0; roll < 16; ++roll) {
            const move = battle.dex.getActiveMove('Spit Up');
            move.willCrit = false;
            battle.randomizer = value => Math.floor(value * (100 - roll) / 100);
            rolls.add(battle.actions.getDamage(a, d, move, true));
        }
    }
    const hit = JSON.parse(context.matchupRange(JSON.stringify(input)));
    assert.deepEqual(hit.rolls, [...rolls].sort((x, y) => x - y));
});
for (const [species, ability] of [['Smeargle', 'Own Tempo'], ['Morpeko', 'Hunger Switch']]) {
    turn({...physical, species, ability, moves: ['Aura Wheel']}, slowTarget, (battle, a, d) => {
        const input = {attacker: combatant(a), defender: combatant(d), move: 'Aura Wheel'};
        battle.actions.runMove('Aura Wheel', a, 1);
        const hit = JSON.parse(context.matchupRange(JSON.stringify(input)));
        assert.equal(hit.minimum > 0, d.hp < d.maxhp);
    });
}
turn(statusFighter, reactionSet('Azelf', 'Levitate', 'Uproar'), (battle, a, d) => {
    a.setStatus('slp');
    const defender = combatant(a);
    defender.side.status = a.status;
    const input = {attacker: combatant(d), defender, move: 'Uproar', forReply: true};
    battle.actions.runMove('Uproar', d, 1);
    const hit = JSON.parse(context.matchupRange(JSON.stringify(input)));
    assert.equal(a.status, '');
    assert.equal(hit.statusAfterHit, a.status);
});
console.log('Spit Up layers, Aura Wheel users and Uproar matched Showdown');

const itemBird = {species: 'Hawlucha', ability: 'Unburden', nature: 'Adamant',
    evs: {hp: 252, atk: 252}, moves: ['Acrobatics']};
const iceTusk = {...physical, species: 'Great Tusk', ability: 'Protosynthesis', moves: ['Ice Spinner']};
const pulseDuck = {...reactionSet('Golduck', 'Damp', 'Water Pulse'), nature: 'Timid', evs: {spa: 252, spe: 252}};
for (const [item, source, stat] of [
    ['Snowball', iceTusk, 'atk'], ['Cell Battery', {...boltMouse, moves: ['Thunder Shock']}, 'atk'],
    ['Absorb Bulb', pulseDuck, 'spa'], ['Luminous Moss', pulseDuck, 'spd'],
    ['Kee Berry', iceTusk, 'def'], ['Maranga Berry', pulseDuck, 'spd'], ['Enigma Berry', iceTusk],
    ['Jaboca Berry', iceTusk], ['Rowap Berry', pulseDuck],
]) {
    turn({...itemBird, item}, source, (battle, a, d) => {
        const input = {attacker: combatant(d), defender: combatant(a), move: source.moves[0], forReply: true};
        const attack = battle.dex.getActiveMove(source.moves[0]);
        attack.willCrit = false;
        battle.actions.runMove(attack, d, 1);
        battle.eachEvent('Update');
        const hit = JSON.parse(context.matchupRange(JSON.stringify(input)));
        assert.equal(a.item, '', item);
        assert.equal(hit.consumedItem, item);
        assert.ok(hit.outcomes.some(o => o.hp === a.hp && o.consumed && o.attackerHP === d.hp), item);
        if (stat) {
            assert.equal(a.boosts[stat], 1, item);
            assert.deepEqual(hit.itemBoost, {stat, stages: 1});
        }
    });
}
console.log('9 type- and damage-triggered items matched Showdown on both sides');

for (const item of ['Throat Spray', 'Normal Gem', 'Shell Bell']) {
    const sender = {...pulseDuck, species: 'Azelf', ability: 'Levitate', moves: ['Uproar'], item};
    for (const roll of [0, 15]) {
        turn(slowTarget, sender, (battle, a, d) => {
            d.hp = 164;
            const input = {attacker: combatant(d), defender: combatant(a), move: 'Uproar', forReply: true};
            const attack = battle.dex.getActiveMove('Uproar');
            attack.willCrit = false;
            battle.randomizer = value => Math.floor(value * (100 - roll) / 100);
            battle.actions.runMove(attack, d, 1);
            const hit = JSON.parse(context.matchupRange(JSON.stringify(input)));
            const state = hit.outcomes?.find(o => o.hp === a.hp);
            assert.ok(state, item);
            assert.equal(state.attackerConsumed, !d.item, item);
            assert.equal(state.attackerHP, d.hp, item);
            if (item === 'Throat Spray') assert.deepEqual(hit.attackerItemBoost, {stat: 'spa', stages: d.boosts.spa});
        });
    }
}
console.log('Throat Spray, Normal Gem and Shell Bell matched both Showdown damage extremes');

const stickySlug = {species: 'Goodra-Hisui', nature: 'Brave', ability: 'Gooey',
    evs: {hp: 252, atk: 252}, moves: ['Gyro Ball']};
const aromaBoar = {...statusFighter, species: 'Oinkologne', ability: 'Lingering Aroma', moves: ['Body Slam']};
for (const [user, source, items] of [
    [stickySlug, {...shard, moves: ['Ice Spinner']}, ['', 'Protective Pads', 'Clear Amulet']],
    [aromaBoar, {...physical, species: 'Dragonite', ability: 'Multiscale', moves: ['Dragon Claw']},
        ['', 'Protective Pads', 'Ability Shield']],
]) {
    for (const item of items) {
        turn(user, {...source, item}, (battle, a, d) => {
            const input = {attacker: combatant(d), defender: combatant(a), move: source.moves[0], forReply: true};
            battle.actions.runMove(source.moves[0], d, 1);
            const hit = JSON.parse(context.matchupRange(JSON.stringify(input)));
            assert.equal(hit.attackerSpeedChange ?? 0, d.boosts.spe, user.ability);
            assert.equal(hit.attackerAbility ?? source.ability, d.getAbility().name, user.ability);
        });
    }
}
console.log('Gooey and Lingering Aroma matched Showdown with and without protective items');

const monkey = {...physical, species: 'Ambipom', ability: 'Technician', moves: ['Thief']};
const heldBird = {...itemBird, item: 'Leftovers'};
const pocket = {...physical, species: 'Weavile', ability: 'Pickpocket', moves: ['Knock Off']};
const claw = {...physical, species: 'Dragonite', ability: 'Inner Focus', item: 'Leftovers', moves: ['Dragon Claw']};
for (const [user, source, moved] of [
    [heldBird, monkey, true],
    [heldBird, {...monkey, moves: ['Covet']}, true],
    [heldBird, {...monkey, item: 'Choice Scarf'}, false],
    [heldBird, {...pulseDuck, species: 'Delphox', ability: 'Magician', moves: ['Flamethrower']}, true],
    [{...itemBird, item: 'Sticky Barb'}, {...monkey, moves: ['Fire Punch']}, true],
    [{...itemBird, item: 'Sticky Barb'}, {...monkey, moves: ['Swift']}, false],
    [{...physical, species: 'Muk', ability: 'Sticky Hold', item: 'Leftovers', moves: ['Knock Off']}, monkey, false],
    [pocket, claw, true],
    [pocket, {...claw, item: 'Protective Pads'}, true],
    [{...pocket, item: 'Leftovers'}, claw, false],
]) {
    turn(user, source, (battle, a, d) => {
        const input = {attacker: combatant(d), defender: combatant(a), move: source.moves[0], forReply: true};
        const before = [a.item, d.item];
        battle.actions.runMove(source.moves[0], d, 1);
        assert.deepEqual([a.item, d.item], moved ? before.reverse() : before, source.moves[0]);
        const hit = JSON.parse(context.matchupRange(JSON.stringify(input)));
        assert.equal(!!hit.outcomes?.every(o => o.transferred), moved, source.moves[0]);
    });
}
console.log('10 held-item transfer scenarios matched Showdown');
turn(heldBird, {...monkey, item: 'Normal Gem', moves: ['Covet']}, (battle, a, d) => {
    const input = {attacker: combatant(d), defender: combatant(a), move: 'Covet', forReply: true};
    battle.actions.runMove('Covet', d, 1);
    assert.equal(a.item, 'leftovers');
    assert.equal(d.item, '');
    const hit = JSON.parse(context.matchupRange(JSON.stringify(input)));
    assert.ok(hit.outcomes.every(o => o.attackerConsumed && !o.transferred));
});
console.log('Normal Gem prevented Covet theft on its activation turn');
