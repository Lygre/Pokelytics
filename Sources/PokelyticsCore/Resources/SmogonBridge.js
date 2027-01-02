// Shared JavaScriptCore / Node entry point for the bundled @smogon/calc 0.12.0.
// Only typed data crosses the bridge. No network, user scripts or UI globals.
function matchupRange(json) {
    'use strict';
    const input = JSON.parse(json);
    const calc = window.calc;
    const gen = calc.Generations.get(9);
    function lookup(collection, name) {
        const value = collection.get(calc.toID(name));
        if (!value) throw Error("Unrecognized calculator input: " + name);
        return value;
    }
    function build(set, currentType, abilityOn = false, currentAbility) {
        const side = set.side;
        // The input describes the starting form. The calculator applies
        // the one-stage boost itself when given the transformed ability.
        const mask = set.tera && ({
            ogerpon: 'Teal', ogerponwellspring: 'Wellspring',
            ogerponcornerstone: 'Cornerstone', ogerponhearthflame: 'Hearthflame'
        })[calc.toID(set.species)];
        const options = {
            level: set.level, nature: lookup(gen.natures, set.nature).name,
            item: set.item ? lookup(gen.items, set.item).name : undefined,
            ability: lookup(gen.abilities, currentAbility || (mask ? 'Embody Aspect (' + mask + ')' : set.ability)).name,
            abilityOn,
            gender: set.gender, evs: set.evs, ivs: set.ivs, boosts: side.boosts,
            status: side.paralyzed ? 'par' : side.status, curHP: side.hp,
            teraType: set.tera, alliesFainted: side.alliesFainted,
            // 'auto' lets the calculator check the field or Booster Energy
            // and compare staged stats. An explicit trigger is already active.
            boostedStat: set.quarkStat || (side.speedBoost ? 'spe' : 'auto')
        };
        // calc merges type arrays by index. Explicitly clear the old
        // secondary type when Protean or Libero made the user monotype.
        if (currentType && !set.tera) options.overrides = {types: [currentType, null]};
        const pokemon = new calc.Pokemon(gen, lookup(gen.species, set.species).name, options);
        if (pokemon.maxHP() !== set.maxHP || (side.hp != null && side.hp !== pokemon.curHP())) {
            throw Error('Review HP and training for ' + set.species);
        }
        return pokemon;
    }
    const a = build(input.attacker, undefined, input.attackerAbilityOn);
    const d = build(input.defender, input.defenderType, input.defenderAbilityOn, input.defenderAbility);
    const data = lookup(gen.moves, input.move);
    if (data.category === 'Status') throw Error("Choose a damaging move.");
    const shock = data.name === 'Double Shock';
    // This check uses current typing, even though a Tera user can still
    // receive the original type's STAB on ordinary attacks.
    const form = calc.toID(input.attacker.species);
    if ((shock && !a.hasType('Electric')) ||
        (data.name === 'Aura Wheel' && !['morpeko', 'morpekohangry'].includes(form)) ||
        (data.name === 'Hyperspace Fury' && form !== 'hoopaunbound')) {
        return JSON.stringify({minimum: 0, maximum: 0, hp: d.curHP(), maxHP: d.maxHP(), protected: false});
    }
    if (d.ability === 'Disguise' || (d.ability === 'Ice Face' && data.category === 'Physical')) {
        throw Error('Check whether ' + d.ability + ' can absorb this hit.');
    }
    const aAbility = d.ability === 'Neutralizing Gas' && a.item !== 'Ability Shield' ? '' : a.ability;
    const dAbility = a.ability === 'Neutralizing Gas' && d.item !== 'Ability Shield' ? '' : d.ability;
    const aItem = aAbility === 'Klutz' ? '' : a.item;
    const dItem = dAbility === 'Klutz' ? '' : d.item;
    const hits = matchupHits(data, input.hits, aAbility, aItem);
    // The calculator checks priority immunities before it applies Triage.
    // Seed the cloned move with the same priority used for turn order.
    // Standalone Node fixtures omit Swift's priority field.
    const triage = aAbility === 'Triage' && data.drain;
    const priority = input.priority ?? ((data.priority || 0) + (triage ? 3 : 0));
    const halfHP = data.name === 'Super Fang' || data.name === 'Ruination';
    function attack(overrides) {
        return new calc.Move(gen, data.name, {ability: a.ability, item: a.item, hits, overrides: {priority, ...overrides}});
    }
    // These moves have no ordinary base power. Run the normal immunity
    // checks with positive power before substituting their fixed damage.
    // Resolve these conditions from this turn. A local name override keeps
    // calc from guessing Payback's order from Speed or reapplying a boost.
    const overrides = {};
    if (halfHP) overrides.basePower = 1;
    if (data.name === 'Spit Up') overrides.basePower = 100;
    if (data.name === 'Avalanche' && input.damagedEarlier) overrides.basePower = 120;
    if (data.name === 'Payback') {
        overrides.name = 'Payback (resolved)';
        overrides.basePower = input.actedAfterOpponent ? 100 : 50;
    }
    if (data.name === 'Lash Out') {
        overrides.name = 'Lash Out (resolved)';
        overrides.basePower = input.statLoweredEarlier ? 150 : 75;
    }
    if (data.name === 'Assurance' && input.opponentDamagedEarlier) overrides.basePower = 120;
    const move = attack(overrides);
    function side(s) {
        return {isTailwind: s.tailwind, isReflect: s.reflect, isLightScreen: s.lightScreen};
    }
    const field = new calc.Field({
        gameType: 'Singles', weather: input.weather || undefined, terrain: input.terrain || undefined,
        attackerSide: {...side(input.attacker.side), isCharge: input.attackerCharged},
        defenderSide: side(input.defender.side)
    });
    let result = calc.calculate(gen, a, d, move, field);
    if (input.attackerGrounded && field.terrain) {
        // The calculator only exposes grounding through Gravity. Use it
        // for the user's terrain bonus alone, never to bypass an opposing
        // Ground immunity or to boost a move that checks Gravity itself.
        const terrainType = {Electric: 'Electric', Grassy: 'Grass', Psychic: 'Psychic'}[field.terrain];
        if (result.move.type === terrainType || data.name === 'Terrain Pulse' ||
            (data.name === 'Misty Explosion' && field.terrain === 'Misty')) {
            if (move.named('Rising Voltage', 'Grav Apple') || (field.terrain === 'Psychic' && priority > 0)) {
                throw Error('Check the separate grounding conditions for ' + data.name + '.');
            }
            field.isGravity = true;
            result = calc.calculate(gen, a, d, move, field);
        }
    }
    const triggered = hitItem(gen, result, a, d, aAbility, dAbility, dItem);
    // Contact damage happens after each successful hit. Rough Skin and
    // Iron Barbs stack with Rocky Helmet, rounding independently.
    let attackerType = !a.teraType && ['Protean', 'Libero'].includes(aAbility)
        ? result.move.type : undefined;
    const contact = move.flags.contact && aAbility !== 'Long Reach'
        && aItem !== 'Protective Pads' && !(move.flags.punch && aItem === 'Punching Glove');
    const recoil = contact && aAbility !== 'Magic Guard' ?
        (['Rough Skin', 'Iron Barbs'].includes(dAbility) ? Math.max(1, Math.floor(a.maxHP() / 8)) : 0)
        + (dItem === 'Rocky Helmet' ? Math.max(1, Math.floor(a.maxHP() / 6)) : 0) : 0;
    let limitedHits;
    const berryDamage = triggered?.retaliation || 0;
    if ((recoil || berryDamage) && result.damage.length > 1 && Array.isArray(result.damage[0])) {
        const limit = berryDamage >= a.curHP() ? 1 : recoil ? Math.ceil((a.curHP() - berryDamage) / recoil) : Infinity;
        if (limit < result.damage.length) {
            if (aItem?.endsWith(' Berry') || data.drain) throw Error('Check recovery between hits.');
            limitedHits = limit;
            result.damage = result.damage.slice(0, limit);
        }
    }
    let [lo, hi] = result.range();
    if (shock && !a.teraType && hi > 0) {
        attackerType = a.types.find(type => type !== 'Electric');
    }
    const reaction = hitReaction(result, hi, limitedHits ?? move.hits, d.maxHP());
    const touching = contact && hi > 0 && (input.forReply || move.hits > 1)
        ? contactEffect(aAbility, dAbility, aItem, limitedHits ?? move.hits) : {};
    let raw = Array.isArray(result.damage) ? result.damage : [result.damage];
    if (halfHP && hi > 0) {
        lo = hi = Math.max(1, Math.floor(d.curHP() / 2));
        raw = [lo];
    }
    // Run the damage formula at each attainable power. Doubling the
    // damage would get rounding and effects such as Technician wrong.
    function include(other) {
        const range = other.range();
        lo = Math.min(lo, range[0]);
        hi = Math.max(hi, range[1]);
        raw = raw.concat(other.damage);
    }
    const alternatives = additionalPowers(data.name, input).map(basePower => attack({...overrides, basePower}));
    for (const variant of alternatives) include(calc.calculate(gen, a, d, variant, field));
    // The saved position omits the Slow Start turn counter. The standard
    // calculation is at full strength. Also cover the first five turns.
    const slowUser = aAbility === 'Slow Start';
    const slowTarget = dAbility === 'Slow Start' && ['Gyro Ball', 'Electro Ball'].includes(data.name);
    if (slowUser || slowTarget) {
        if (move.hits > 1) throw Error('Check the Slow Start timer before a multi-hit attack.');
        const users = slowUser ? [a, build(input.attacker, undefined, true)] : [a];
        const targets = slowTarget ? [d, build(input.defender, input.defenderType, true, input.defenderAbility)] : [d];
        for (const user of users) for (const target of targets) {
            if (user === a && target === d) continue;
            for (const variant of [move, ...alternatives]) include(calc.calculate(gen, user, target, variant, field));
        }
    }
    if (!Number.isInteger(lo) || !Number.isInteger(hi) || lo < 0 || hi < lo) throw Error('No supported damage range.');
    // The calculator gives raw damage. Its cloned defender already accounts
    // for Mold Breaker, Neutralizing Gas and Ability Shield.
    const survives = d.curHP() === d.maxHP() && (limitedHits ?? move.hits) === 1 &&
        (dItem === 'Focus Sash' ||
         result.defender.ability === 'Sturdy');
    // False Swipe caps damage before Sturdy and Focus Sash and applies
    // even to an already injured target.
    const nonlethal = data.name === 'False Swipe';
    const cap = survives || nonlethal ? d.curHP() - 1 : Infinity;
    const protectedHit = hi > cap && !nonlethal;
    // Keep the actual single-hit rolls for HP-dependent replies. A held
    // berry can trigger on only part of the range. Never flatten hit arrays.
    const rolls = move.hits === 1 && raw.every(Number.isInteger)
        ? [...new Set(raw.map(value => Math.min(cap, value)))].sort((x, y) => x - y) : undefined;
    // The calculator applies the type reduction but retains the original
    // item. Only consume it when the calculation actually used the berry.
    const resisted = dItem?.endsWith(' Berry') && result.rawDesc.defenderItem === dItem;
    const status = input.forReply && hi > 0 ? replyStatus(result, d, aAbility, dAbility, dItem) : {};
    const effect = status.cured || triggered || (resisted ? {amount: 0, threshold: d.maxHP()}
        : hpBerry(dItem, dAbility, aAbility, data.name, d.maxHP()));
    const item = effect && hi > 0 && d.curHP() - hi <= effect.threshold ? effect : undefined;
    if (item?.boost && !item.afterMove && move.hits > 1 && ['def', 'spd'].includes(item.boost.stat)) {
        throw Error('Check the defensive boost between hits.');
    }
    if (item && dItem.endsWith(' Berry') && ['Bug Bite', 'Pluck', 'Incinerate'].includes(data.name)) {
        throw Error('Check berry removal during ' + data.name + '.');
    }
    // A reply targets the HP left after contact, move recoil and Life Orb.
    // Life Orb is paid once per attack, even when it hits several times.
    let flatCost = 0, fraction;
    if (input.forReply && hi > 0 && aAbility !== 'Magic Guard') {
        flatCost = recoil * (limitedHits ?? move.hits) + berryDamage;
        if (aItem === 'Life Orb' && !(aAbility === 'Sheer Force' && data.secondaries)) {
            flatCost += Math.max(1, Math.floor(a.maxHP() / 10));
        }
        if (data.mindBlownRecoil) flatCost += Math.round(a.maxHP() / 2);
        if (aAbility !== 'Rock Head') fraction = data.recoil;
    } else if (input.forReply && hi === 0 && data.hasCrashDamage && aAbility !== 'Magic Guard') {
        flatCost = Math.max(1, Math.floor(a.maxHP() / 2));
    }
    let outcomes, consumedItem, attackerBerry;
    const sash = dItem === 'Focus Sash' && result.defender.ability !== 'Sturdy' && protectedHit;
    const balloon = dItem === 'Air Balloon' && hi > 0;
    const landed = input.forReply && hi > 0;
    const secondary = landed && !(aAbility === 'Sheer Force' && data.secondaries);
    const threshold = secondary && ['Anger Shell', 'Berserk'].includes(dAbility) ? dAbility : undefined;
    const shellBell = secondary && aItem === 'Shell Bell';
    const spray = secondary && aItem === 'Throat Spray' && result.move.flags.sound;
    const spent = !!spray || (landed && aItem === 'Normal Gem' && result.move.type === 'Normal');
    const transfer = landed && itemTransfer(a, d, touching.attackerAbility || aAbility, dAbility, result.move, contact, secondary);
    if (item || flatCost || fraction || sash || balloon || threshold || input.hpDependentReply || spent || shellBell || transfer) {
        const hits = Array.isArray(raw[0]) ? raw : [raw];
        if (flatCost || fraction) attackerBerry = hpBerry(aItem, aAbility, dAbility, '', a.maxHP());
        outcomes = resolveOutcomes(hits, a, d, {item, sash, balloon, cap, flatCost, fraction,
            attackerBerry, threshold, spent, shellBell});
        if (transfer) {
            for (const state of outcomes) {
                const held = state.attackerConsumed ? undefined : a.item;
                const defending = state.consumed ? undefined : d.item;
                if (transfer === 'take' ? (!defending || held) : (!held || defending)) continue;
                const received = held || defending;
                const receiver = held ? dAbility : aAbility;
                const hp = held ? state.hp : state.attackerHP;
                const maxHP = held ? d.maxHP() : a.maxHP();
                const immediate = hpBerry(received, receiver, held ? aAbility : dAbility, '', maxHP);
                if (immediate && hp <= immediate.threshold) throw Error('Check immediate use of the transferred berry.');
                state.transferred = true;
            }
        }
        if (outcomes.some(o => o.consumed)) consumedItem = dItem;
    }
    if (reaction.heal) {
        outcomes = [{hp: Math.min(d.maxHP(), d.curHP() + reaction.heal), consumed: false}];
    }
    const grounded = input.forReply && hi > 0 && data.name === 'Smack Down' && dItem !== 'Iron Ball'
        && (d.hasType('Flying') || dAbility === 'Levitate');
    return JSON.stringify({minimum: Math.min(cap, lo), maximum: Math.min(cap, hi),
                           hp: d.curHP(), maxHP: d.maxHP(), protected: protectedHit, rolls, limitedHits,
                           outcomes, consumedItem, itemBoost: item?.boost,
                           attackerItemBoost: spray ? itemBoost('spa', aAbility, false) : attackerBerry?.boost,
                           attackerType, absorbedBy: reaction.absorbedBy, abilityBoost: reaction.boost,
                           statusAfterHit: status.value, charged: reaction.charged, grounded,
                           fieldChange: reaction.fieldChange, ...touching, attackerHurt: !!(flatCost || fraction)});
}

// Pickpocket checks the move's contact flag, even when Protective Pads
// shield the attacker from the usual on-contact effects.
function itemTransfer(a, d, source, ability, move, contact, secondary) {
    function removable(pokemon, active) {
        if (!pokemon.item || active === 'Sticky Hold') return false;
        return !(pokemon.name.startsWith('Ogerpon') && pokemon.item.endsWith(' Mask'));
    }
    const steal = move.name === 'Thief' || move.name === 'Covet';
    if (secondary && ability === 'Pickpocket' && move.flags.contact) {
        if (steal || source === 'Magician') throw Error('Check the order of the item transfers.');
        if (removable(a, source)) return 'give';
    }
    // The user is itemless now, but a gem still blocks theft this turn.
    const gem = a.item === 'Normal Gem' && move.type === 'Normal' && source !== 'Klutz';
    if ((!gem && (steal || (secondary && source === 'Magician'))) || (contact && d.item === 'Sticky Barb')) {
        if (removable(d, ability)) return 'take';
    }
}

function contactEffect(source, ability, item, hits) {
    if (ability === 'Gooey' || ability === 'Tangling Hair') {
        if (item === 'Clear Amulet' || ['Clear Body', 'White Smoke', 'Full Metal Body'].includes(source)) return {};
        if (source === 'Mirror Armor') throw Error('Check the reflected Speed change after contact.');
        const change = source === 'Contrary' ? 1 : source === 'Simple' ? -2 : -1;
        return {attackerSpeedChange: hits * change};
    }
    if (ability === 'Lingering Aroma' && item !== 'Ability Shield' &&
        !['Lingering Aroma', 'Battle Bond', 'Comatose', 'Disguise', 'Gulp Missile',
          'Ice Face', 'Shields Down', 'Zero to Hero'].includes(source)) {
        if (hits > 1) throw Error('Check the change of ability between hits.');
        return {attackerAbility: 'Lingering Aroma'};
    }
    return {};
}

// Only deterministic changes on a successful hit. An empty string means
// the status was cured. An omitted value preserves the starting status.
function replyStatus(result, defender, source, ability, item) {
    const {name, type} = result.move;
    let current = defender.status;
    if (current === 'slp' && name === 'Uproar') return {value: ''};
    if (current === 'frz' && (type === 'Fire' ||
        ['Hydro Steam', 'Matcha Gotcha', 'Scald', 'Scorching Sands', 'Steam Eruption'].includes(name))) {
        current = '';
    }
    const unchanged = current === defender.status ? {} : {value: current};
    if (source === 'Sheer Force' || ability === 'Shield Dust' || item === 'Covert Cloak') return unchanged;
    if (current === 'brn' && name === 'Sparkling Aria') return {value: ''};
    const value = ({Inferno: 'brn', 'Mortal Spin': 'psn', Nuzzle: 'par', 'Zap Cannon': 'par'})[name];
    if (!value || current) return unchanged;
    const has = type => defender.hasType(type);
    const grounded = item === 'Iron Ball' || (!has('Flying') && ability !== 'Levitate' && item !== 'Air Balloon');
    if ((result.field.terrain === 'Misty' && grounded) || ability === 'Purifying Salt' || ability === 'Comatose' ||
        (ability === 'Leaf Guard' && result.field.weather === 'Sun' && item !== 'Utility Umbrella') ||
        (ability === 'Flower Veil' && has('Grass'))) return unchanged;
    if (value === 'brn' && (has('Fire') || ['Water Bubble', 'Water Veil', 'Thermal Exchange'].includes(ability))) return unchanged;
    if (value === 'par' && (has('Electric') || ability === 'Limber')) return unchanged;
    if (value === 'psn' && (ability === 'Immunity' || (source !== 'Corrosion' && (has('Poison') || has('Steel'))))) return unchanged;
    if (ability === 'Synchronize') throw Error('Check the reflected status before the reply.');
    const cure = {par: 'Cheri Berry', brn: 'Rawst Berry', psn: 'Pecha Berry'}[value];
    if ((item === cure || item === 'Lum Berry') && !blocksBerries(source)) {
        const amount = ability === 'Cheek Pouch' ? Math.floor(defender.maxHP() / 3) : 0;
        return {value: '', cured: {amount, threshold: defender.maxHP()}};
    }
    return {value};
}

// Use the resolved move type and the ability still active after suppression
// and Mold Breaker. Immunities activate once, even on a multi-hit move.
function hitReaction(result, damage, hits, maxHP) {
    const {type, flags} = result.move;
    const ability = result.defender.ability;
    function boost(stat, stages) { return {stat, stages}; }
    if (!damage) {
        // Lightning Rod can trigger on a Ground type before its natural
        // immunity. The calculator's description omits the ability then.
        const absorbedBy = ability;
        switch (type) {
        case 'Fire':
            if (ability === 'Flash Fire') return {absorbedBy};
            if (ability === 'Well-Baked Body') return {absorbedBy, boost: boost('def', 2)};
            break;
        case 'Water':
            if (ability === 'Storm Drain') return {absorbedBy, boost: boost('spa', 1)};
            if (ability === 'Water Absorb' || ability === 'Dry Skin') return {absorbedBy, heal: Math.floor(maxHP / 4)};
            break;
        case 'Electric':
            if (ability === 'Lightning Rod') return {absorbedBy, boost: boost('spa', 1)};
            if (ability === 'Motor Drive') return {absorbedBy, boost: boost('spe', 1)};
            if (ability === 'Volt Absorb') return {absorbedBy, heal: Math.floor(maxHP / 4)};
            break;
        case 'Grass':
            if (ability === 'Sap Sipper') return {absorbedBy, boost: boost('atk', 1)};
            break;
        case 'Ground':
            if (ability === 'Earth Eater') return {absorbedBy, heal: Math.floor(maxHP / 4)};
            break;
        }
        if (ability === 'Wind Rider' && flags.wind) return {absorbedBy, boost: boost('atk', 1)};
    } else {
        if (ability === 'Seed Sower') return {fieldChange: 'grassyTerrain'};
        if (ability === 'Sand Spit') return {fieldChange: 'sand'};
        if (ability === 'Electromorphosis' || (ability === 'Wind Power' && flags.wind)) return {charged: true};
        if (ability === 'Steam Engine' && ['Water', 'Fire'].includes(type)) return {boost: boost('spe', 6 * hits)};
        if (ability === 'Rattled' && ['Bug', 'Dark', 'Ghost'].includes(type)) return {boost: boost('spe', hits)};
        if (ability === 'Justified' && type === 'Dark') return {boost: boost('atk', hits)};
        if (ability === 'Thermal Exchange' && type === 'Fire') return {boost: boost('atk', hits)};
        if (ability === 'Water Compaction' && type === 'Water') return {boost: boost('def', 2 * hits)};
    }
    return {};
}

function matchupHits(data, hint, ability, item) {
    const multi = data.multihit;
    const dice = item === 'Loaded Dice';
    // The hit hint is shared across candidate replies. Fixed counts,
    // including those made fixed by Skill Link, take precedence.
    if (!multi) return 1;
    if (Array.isArray(multi)) {
        if (ability === 'Skill Link') return multi[1];
        const minimum = dice && multi[0] === 2 && multi[1] === 5 ? 4 : multi[0];
        if (Number.isInteger(hint) && hint >= minimum && hint <= multi[1]) return hint;
        throw Error('Choose ' + minimum + '–' + multi[1] + ' hits for ' + data.name);
    }
    if (dice && multi === 10) {
        if (Number.isInteger(hint) && hint >= 4 && hint <= 10) return hint;
        throw Error('Choose 4–10 hits for ' + data.name);
    }
    if (!data.multiaccuracy || dice || ability === 'Skill Link' || hint == null) return multi;
    if (Number.isInteger(hint) && hint >= 1 && hint <= multi) return hint;
    throw Error('Choose 1–' + multi + ' hits for ' + data.name);
}

// The saved position has no history of misses, move streaks or which
// turn an ally fainted. Survival must cover the strongest possible hit,
// while an assured knockout still needs to work at the weakest power.
function additionalPowers(name, input) {
    switch (name) {
    case 'Fickle Beam': return [160];
    case 'Spit Up': return [200, 300];
    case 'Stomping Tantrum': case 'Temper Flare': return [150];
    case 'Fury Cutter': return [80, 160];
    case 'Echoed Voice': return [80, 120, 160, 200];
    case 'Retaliate': return input.attacker.side.alliesFainted > 0 ? [140] : [];
    case 'Payback':
        // A standalone survival test allows either order.
        return !input.forReply && input.actedAfterOpponent == null ? [100] : [];
    default: return [];
    }
}

function blocksBerries(source) {
    return ['Unnerve', 'As One (Glastrier)', 'As One (Spectrier)'].includes(source);
}

function itemBoost(stat, ability, berry) {
    const doubled = ability === 'Simple' || (berry && ability === 'Ripen');
    return {stat, stages: ability === 'Contrary' ? -1 : doubled ? 2 : 1};
}

// These items respond to the move, independently of an HP threshold.
function hitItem(gen, result, a, d, source, ability, item) {
    const {name, category, type, secondaries} = result.move;
    const trigger = {'Absorb Bulb': ['Water', 'spa'], 'Cell Battery': ['Electric', 'atk'],
        'Luminous Moss': ['Water', 'spd'], Snowball: ['Ice', 'atk']}[item];
    if (trigger && trigger[0] === type) {
        return {amount: 0, threshold: d.maxHP(), boost: itemBoost(trigger[1], ability, false)};
    }
    if (!item?.endsWith(' Berry') || blocksBerries(source)) return;
    const effect = {amount: ability === 'Cheek Pouch' ? Math.floor(d.maxHP() / 3) : 0, threshold: d.maxHP()};
    const physical = category === 'Physical';
    if (item === (physical ? 'Kee Berry' : 'Maranga Berry')) {
        if (source === 'Sheer Force' && secondaries) return;
        return {...effect, boost: itemBoost(physical ? 'def' : 'spd', ability, true), afterMove: true};
    }
    if (item === (physical ? 'Jaboca Berry' : 'Rowap Berry') && source !== 'Magic Guard') {
        return {...effect, retaliation: Math.max(1, Math.floor(a.maxHP() / (ability === 'Ripen' ? 4 : 8)))};
    }
    if (item === 'Enigma Berry') {
        // Freeze-Dry and Flying Press depart from the normal type chart.
        const types = d.teraType ? [d.teraType] : d.types.filter(Boolean);
        const multiplier = types.reduce((value, target) => {
            if (name === 'Freeze-Dry' && target === 'Water') return value * 2;
            const extra = name === 'Flying Press' ? gen.types.get('flying').effectiveness[target] : 1;
            return value * extra * (gen.types.get(type.toLowerCase()).effectiveness[target] || 1);
        }, 1);
        if (multiplier > 1) {
            effect.amount += Math.floor(d.maxHP() / 4) * (ability === 'Ripen' ? 2 : 1);
            return effect;
        }
    }
}

function hpBerry(item, ability, source, move, maxHP) {
    if (!item?.endsWith(' Berry')) return;
    if (blocksBerries(source)) return;
    let amount, threshold = maxHP / 2, boost;
    const stat = {'Liechi Berry': 'atk', 'Ganlon Berry': 'def', 'Petaya Berry': 'spa',
        'Apicot Berry': 'spd', 'Salac Berry': 'spe'}[item];
    switch (item) {
    case 'Sitrus Berry': amount = Math.floor(maxHP / 4); break;
    case 'Oran Berry': amount = 10; break;
    case 'Aguav Berry': case 'Figy Berry': case 'Iapapa Berry': case 'Mago Berry': case 'Wiki Berry':
        amount = Math.floor(maxHP / 3);
        if (ability !== 'Gluttony') threshold = maxHP / 4;
        break;
    default:
        if (!stat) return;
        amount = 0;
        if (ability !== 'Gluttony') threshold = maxHP / 4;
        boost = itemBoost(stat, ability, true);
    }
    if (amount && move === 'Psychic Noise' && ability !== 'Shield Dust' && source !== 'Sheer Force') return;
    if (ability === 'Ripen') amount *= 2;
    if (ability === 'Cheek Pouch') amount += Math.floor(maxHP / 3);
    return {amount, threshold, boost};
}

// Keep one entry per attainable (HP, item) state after each hit. Combining
// only the extreme rolls misses berries that activate on part of the range.
function resolveOutcomes(hits, a, d, {item, sash, balloon, cap, flatCost, fraction, attackerBerry, threshold, spent, shellBell}) {
    let states = [{hp: d.curHP(), consumed: false}];
    if (fraction && hits.length !== 1) throw Error('Check the recoil between hits.');
    for (const hit of hits) {
        if (!Array.isArray(hit) || !hit.length || !hit.every(Number.isInteger)) {
            throw Error('Check the individual hits and berry recovery.');
        }
        const next = new Map(), rolls = new Set(hit);
        for (const state of states) {
            for (const roll of rolls) {
                const damage = Math.min(roll, cap, state.hp);
                let hp = state.hp - damage;
                // Anger Shell and Berserk delay healing berries for a single
                // hit. For multiple hits the berry can heal in between.
                const beforeRecovery = hp;
                const activate = item && !state.consumed && hp > 0 && hp <= item.threshold && damage > 0 &&
                    (!item.afterMove || hit === hits[hits.length - 1]);
                if (activate) hp = Math.min(d.maxHP(), hp + item.amount);
                const remaining = hits.length === 1 ? beforeRecovery : hp;
                const halfHPAbility = d.curHP() > d.maxHP() / 2 && remaining > 0 && remaining <= d.maxHP() / 2
                    ? threshold : undefined;
                const consumed = state.consumed || !!activate || (balloon && damage > 0) || (sash && roll > cap);
                const recoil = fraction ? Math.max(1, Math.round(damage * fraction[0] / fraction[1])) : 0;
                let left = Math.max(0, a.curHP() - flatCost - recoil);
                const ate = !!attackerBerry && left > 0 && left <= attackerBerry.threshold;
                if (ate) left = Math.min(a.maxHP(), left + attackerBerry.amount);
                const attackerConsumed = spent || ate;
                // Shell Bell uses the total damage dealt across all hits,
                // including any HP subsequently restored by a berry.
                const dealt = shellBell ? (state.dealt || 0) + damage : undefined;
                if (dealt && left > 0) left = Math.min(a.maxHP(), left + Math.max(1, Math.floor(dealt / 8)));
                const key = [hp, consumed, left, attackerConsumed, halfHPAbility, dealt].join('/');
                next.set(key, {hp, consumed, attackerHP: left, attackerConsumed, halfHPAbility, dealt});
            }
        }
        states = [...next.values()];
    }
    return states;
}
