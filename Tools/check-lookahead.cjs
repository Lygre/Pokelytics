// Independent expectations for both the Swift codec and simulator exports.
// Read the authored TSV, never the Swift template definitions or pair solver.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

function authoredBuild(Teams) {
    const [header, ...rows] = fs.readFileSync(path.join(__dirname, 'Catalog/sets.tsv'), 'utf8').trimEnd().split(/\r?\n/);
    const keys = header.split('\t');
    const records = new Map(rows.map(row => {
        const fields = row.split('\t');
        const record = Object.fromEntries(keys.map((key, i) => [key, fields[i]]));
        return [record.id, record];
    }));
    return id => {
        assert.ok(records.has(id), 'Missing authored build ' + id);
        const {species, item, ability, nature, evs, ivs, tera, moves} = records.get(id);
        const text = [species + (item ? ' @ ' + item : ''), 'Ability: ' + ability, 'Tera Type: ' + tera,
            'EVs: ' + evs, nature + ' Nature', ...(ivs ? ['IVs: ' + ivs] : []),
            ...moves.split(' / ').map(move => '- ' + move)];
        const parsed = Teams.import(text.join('\n'));
        assert.equal(parsed?.length, 1, id);
        return parsed[0];
    };
}

module.exports = function planningFixtures(Teams, groundSix) {
    const build = authoredBuild(Teams);
    return {
        dance: ['dragonite-dance', 'primarina-pivot', 'kingambit-endgame', 'dragapult-specs',
            'greattusk-offensive', 'clefable-rocks'].map(build),
        band: ['dragonite-band', 'slowkinggalar-pivot', 'meowscarada-scarf', 'gholdengo-setup',
            'irontreads-support', 'rotomwash-pivot'].map(build),
        encore: ['dragonite-encore', 'gholdengo-setup', 'samurotthisui-lead', 'ironvaliant-mixed',
            'heatran-trap', 'greattusk-offensive'].map(build),
        nonTemplate: [...groundSix.slice(0, 4), build('greattusk-offensive'), build('clefable-rocks')],
    };
};
module.exports.authoredBuild = authoredBuild;
