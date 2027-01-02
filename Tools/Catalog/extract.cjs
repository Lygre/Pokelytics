/* Extract a bounded snapshot through the same Dex and TeamValidator used by battles. */
'use strict';
const fs = require('node:fs');
const path = require('node:path');
const { execFileSync } = require('node:child_process');

const checkout = path.resolve(process.argv[2]);
const revision = '24c80eefdadc02bbcac1d3a3e69c9f89dad244f7';
function git(...args) {
    return execFileSync('git', ['-C', checkout, ...args], {encoding: 'utf8'}).trim();
}
if (git('rev-parse', 'HEAD') !== revision || git('status', '--porcelain', '--untracked-files=no')) {
    throw Error('Expected a clean checkout of ' + revision);
}
const {TeamValidator, Teams, toID} = require(path.join(checkout, 'dist/sim'));
const formatID = 'gen9ou';
const validator = TeamValidator.get(formatID);
const dex = validator.dex;
const text = dex.loadTextData('en');
if (dex.gen !== 9 || validator.format.gameType !== 'singles') throw Error('Unsupported format');
const records = {species: [], move: [], ability: [], item: [], nature: [], set: []};
const learnsets = [], quarantine = [];
// Staging validates exactly the same inputs as a release, without rebuilding
// learnsets or writing the app resource. Keep the rejected input for review.
const staging = process.argv[4] === '--sets-only';
const fields = ['id', 'purpose', 'species', 'item', 'ability', 'nature', 'evs', 'tera', 'moves',
    'role', 'strategyID', 'partners', 'drawback', 'ivs'];
const inputPath = staging ? process.argv[5] : path.join(__dirname, 'sets.tsv');
const rows = fs.readFileSync(inputPath, 'utf8').split(/\r?\n/);
const header = rows.shift().split('\t');
if (header.length !== fields.length || !fields.every(field => header.includes(field))) {
    throw Error('Expected TSV header with exactly: ' + fields.join(', '));
}

// The simulator's import parser is intentionally lenient. Reject malformed or
// out-of-range spreads before it can silently supply defaults or clamp values.
function checkSpread(value, ivs) {
    const seen = new Set();
    let total = 0;
    for (const part of value.split(' / ')) {
        const match = /^(\d{1,3}) (HP|Atk|Def|SpA|SpD|Spe)$/.exec(part);
        if (!match || seen.has(match[2]) || Number(match[1]) > (ivs ? 31 : 252)) return false;
        seen.add(match[2]);
        total += Number(match[1]);
    }
    return ivs || total <= 510;
}

const ids = new Set(), builds = new Map();
for (const [index, row] of rows.entries()) {
    if (!row && index === rows.length - 1) continue; // preserve trailing optional TSV fields
    const columns = row.split('\t');
    const input = Object.fromEntries(header.map((key, i) => [key, columns[i]]));
    const {id, purpose, species, item, ability, nature, evs, ivs, tera, moves, role, strategyID, partners, drawback} = input;
    function reject(...reasons) {
        quarantine.push({line: index + 2, id, reasons, input: row});
    }
    if (columns.length !== fields.length) { reject('Wrong column count'); continue; }
    if (fields.some(key => (!input[key] && !['item', 'ivs'].includes(key)) || input[key] !== input[key].trim())) {
        reject('Missing value or extra whitespace'); continue;
    }
    if (![id, strategyID].every(key => /^[a-z0-9]+(-[a-z0-9]+)*$/.test(key))) { reject('Invalid ID'); continue; }
    if (ids.has(id)) { reject('Duplicate ID'); continue; }
    ids.add(id);
    if (!checkSpread(evs, false)) { reject('Invalid EVs'); continue; }
    if (ivs && !checkSpread(ivs, true)) { reject('Invalid IVs'); continue; }
    const moveList = moves.split(' / ');
    if (moveList.length !== 4 || new Set(moveList.map(move => dex.moves.get(move).id)).size !== 4) {
        reject('Expected four distinct moves'); continue;
    }
    if (!dex.species.get(species).exists || !dex.natures.get(nature).exists ||
        !dex.types.get(tera).exists || !dex.abilities.get(ability).exists ||
        (item && !dex.items.get(item).exists) || moveList.some(move => !dex.moves.get(move).exists)) {
        reject('Unknown build field'); continue;
    }
    const lines = [species + (item ? ' @ ' + item : ''), 'Ability: ' + ability, 'Level: 100',
        'Tera Type: ' + tera, 'EVs: ' + evs, nature + ' Nature', ...(ivs ? ['IVs: ' + ivs] : []),
        ...moveList.map(move => '- ' + move)];
    const team = Teams.import(lines.join('\n'));
    if (team?.length !== 1) { reject('Expected one set'); continue; }
    const reasons = validator.validateTeam(team);
    if (reasons?.length) { reject(...reasons); continue; }
    // Validation determines effective starting form. Cosmetic formes share one
    // battle identity. Sort a COPY of move IDs so exports keep authored order.
    const s = team[0], form = dex.species.get(s.species);
    const base = dex.species.get(form.baseSpecies);
    const battleForm = base.cosmeticFormes?.includes(form.name) ? base.id : form.id;
    const set = {species: form.id, level: s.level, item: toID(s.item) || null,
        nature: toID(s.nature), ability: toID(s.ability), teraType: toID(s.teraType),
        gender: s.gender || null, evs: s.evs, ivs: s.ivs, moves: s.moves.map(toID), extraLines: []};
    const key = JSON.stringify({...set, species: battleForm, gender: null, moves: [...set.moves].sort()});
    if (builds.has(key)) { reject('Duplicate build of ' + builds.get(key)); continue; }
    builds.set(key, id);
    records.set.push({id, purpose, role, strategyID, partners, drawback, source: 'Original Pokélytics singles build',
        validated: true, formatID, revision, set});
}
if (staging) {
    fs.writeFileSync(process.argv[3], JSON.stringify({records: {set: records.set}, quarantine}));
    console.log('Staged ' + records.set.length + ' builds; quarantined ' + quarantine.length);
    for (const bad of quarantine) console.warn(bad.id, bad.reasons);
    process.exit(0);
}

function official(record) {
    return record.exists && record.gen <= 9 && !['CAP', 'Custom', 'Future'].includes(record.isNonstandard);
}
const testSet = {name: 'Reference', moves: [], ability: '', species: '', item: '', level: 100};
function effect(kind, id) {
    const entry = text[kind][id];
    return entry?.shortDesc || entry?.desc || '';
}
for (const [kind, table, descriptions, check] of [
    ['item', dex.items, 'Items', 'checkItem'], ['ability', dex.abilities, 'Abilities', 'checkAbility'],
]) {
    for (const entry of table.all().filter(official)) {
        records[kind].push({id: entry.id, name: entry.name, effect: effect(descriptions, entry.id),
            eligible: !validator[check](testSet, entry, {})});
    }
}
for (const {id, name, plus, minus} of dex.natures.all()) records.nature.push({id, name, plus, minus});
// Variable typing, fixed damage, OHKO and nonstandard effectiveness cannot provide ordinary coverage.
// Flying Press and Freeze-Dry have explicit handling in TeamAnalyzer.
for (const move of dex.moves.all().filter(official)) {
    const id = toID(move.name); // retains typed, historical Hidden Power variants as distinct references
    const ordinaryDamage = move.category !== 'Status' && !move.ohko && !move.damage &&
        !move.damageCallback && !move.onModifyType && !['bide', 'struggle', 'thousandarrows', 'present'].includes(move.id);
    records.move.push({
        id, name: move.name, type: move.type.toLowerCase(), category: move.category.toLowerCase(),
        priority: move.priority, power: move.basePower || null, accuracy: move.accuracy === true ? null : move.accuracy,
        effect: effect('Moves', move.id), ordinaryDamage, eligible: !validator.checkMove(testSet, move, {}),
    });
}
const availableMoves = records.move.filter(m => m.eligible).map(m => dex.moves.get(m.id));
const formItems = records.item.filter(i => i.eligible && dex.items.get(i.id).forcedForme);
// Dex.all() omits generated cosmetic formes, including seasonal and flower variants.
const speciesByID = new Map(dex.species.all().map(s => [s.id, s]));
for (const s of dex.species.all()) {
    for (const displayName of s.cosmeticFormes ?? []) {
        const forme = dex.species.get(displayName);
        if (!forme.exists) throw Error('Missing form ' + displayName);
        speciesByID.set(forme.id, forme);
    }
}
const picker = {cosmetic: [], NFE: [], LC: []};
for (const species of [...speciesByID.values()].filter(s => official(s) && s.num > 0)) {
    // The teambuilder keeps tiered pre-evolutions in the regular tiers.
    if (dex.species.get(species.baseSpecies).cosmeticFormes?.includes(species.name)) {
        picker.cosmetic.push(species.id);
    } else if (species.tier === 'NFE' || species.tier === 'LC') {
        picker[species.tier].push(species.id);
    }
    const eligible = !species.battleOnly && !validator.checkSpecies(testSet, species, species, {});
    const record = {
        id: species.id, num: species.num, name: species.name, baseSpecies: toID(species.baseSpecies),
        types: species.types.map(t => t.toLowerCase()), baseStats: species.baseStats, maxHP: species.maxHP ?? null,
        abilities: [...new Set(Object.values(species.abilities).map(toID))], eligible,
        requiredItems: (species.requiredItems ?? []).map(toID), requiredAbility: toID(species.requiredAbility) || null,
        requiredMove: toID(species.requiredMove) || null, requiredTeraType: toID(species.requiredTeraType) || null,
        gender: species.gender || null,
    };
    records.species.push(record);
    if (!eligible) continue;

    // Showdown's form validator both rejects illegal pairings and rewrites starting forms.
    // Probe independent triggers with the remaining required fields already satisfied.
    const formRules = [];
    function checkForm(field, value) {
        const trial = {
            species: species.name, item: species.requiredItems?.[0] ?? '',
            ability: species.abilities[0], moves: species.requiredMove ? [species.requiredMove] : [],
        };
        if (field === 'move') trial.moves.push(value);
        else trial[field] = value;
        if (validator.validateForme(trial).length) return false;
        const target = toID(trial.species);
        if (target !== species.id) formRules.push({field, value: toID(value), target});
        return true;
    }
    if (!record.requiredItems.length) {
        for (const item of formItems) checkForm('item', item.name);
    }
    for (const ability of record.abilities) checkForm('ability', ability);
    for (const move of availableMoves) {
        if (!validator.checkCanLearn(move, species) && checkForm('move', move.name)) {
            learnsets.push([species.id, toID(move.name)]);
        }
    }
    if (formRules.length) record.formRules = formRules;
}
const realIDs = new Set(Object.values(records).flat().map(e => e.id));
const aliases = [...dex.loadAliases()].filter(([alias, target]) => !realIDs.has(alias) && realIDs.has(target));
const typings = dex.types.names().filter(t => !['Stellar','???'].includes(t));
const chart = Object.fromEntries(typings.map(a => [toID(a), Object.fromEntries(typings.map(d =>
    [toID(d), dex.getImmunity(a,d) ? 2 ** dex.getEffectiveness(a,d) : 0]))]));
const metadata = {revision, formatID, schemaVersion: '2', complete: 'true',
    rules: JSON.stringify([...validator.ruleTable.entries()].sort())};
for (const ids of Object.values(picker)) ids.sort();
fs.writeFileSync(process.argv[3], JSON.stringify({metadata, records, learnsets, aliases, quarantine, chart, picker}));
console.log('Validated ' + records.set.length + ' builds; quarantined ' + quarantine.length);
for (const bad of quarantine) console.warn(bad.id, bad.reasons);
