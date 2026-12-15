// Compile the small, transparent item PNGs into a single ID-keyed bundle resource.
// Keep this separate from the battle data so a new icon never invalidates a saved team.
const assert = require('node:assert/strict');
const {execFileSync} = require('node:child_process');
const {createHash} = require('node:crypto');
const {readFileSync, writeFileSync} = require('node:fs');
const {join} = require('node:path');
const {DatabaseSync} = require('node:sqlite');
const sharp = require('sharp');
const legacy = require('./legacy-items.cjs');

const root = join(__dirname, '../..');
const checkout = join(root, '.upstream/sprites');
const git = (...args) => execFileSync('git', ['-C', checkout, ...args], {encoding: 'utf8'}).trim();
const revision = '9519e66d5cf998fe4453144cf5119c28113234a2';
const directory = 'src/minisprites/items';

async function compile() {
    assert.equal(git('rev-parse', 'HEAD'), revision);
    assert.equal(sharp.versions.sharp, '0.34.5');
    const sources = new Map();
    for (const line of git('ls-tree', '--format=%(objectname) %(path)', 'HEAD:' + directory).split('\n')) {
        const [hash, name] = line.split(' ');
        if (!/^i[a-z0-9_]+\.png$/.test(name)) continue;
        const id = name.slice(1, -4).replaceAll('_', '');
        assert(!sources.has(id), 'Ambiguous item: ' + id);
        sources.set(id, {hash, name});
    }
    // Stick was renamed Leek. Both records describe Farfetch'd's held leek.
    assert(!sources.has('stick'));
    sources.set('stick', sources.get('leek'));
    const db = new DatabaseSync(join(root, 'Sources/PokelyticsCore/Resources/catalog.sqlite'), {readOnly: true});
    const rows = db.prepare("SELECT id FROM records WHERE kind='item' ORDER BY id").all();
    db.close();

    const images = {};
    for (const {id} of rows) {
        const source = sources.get(id);
        let png;
        if (Object.hasOwn(legacy, id)) {
            assert(!source, 'Revisit legacy override for ' + id);
            png = await sharp(Buffer.from(legacy[id])).trim({threshold: 1, lineArt: true}).png().toBuffer();
        } else {
            assert(source, 'No held-item art for ' + id);
            png = readFileSync(join(checkout, directory, source.name));
            const hash = createHash('sha1').update('blob ' + png.length + '\0').update(png).digest('hex');
            assert.equal(hash, source.hash, 'Unexpected source for ' + id);
        }
        const meta = await sharp(png).metadata();
        assert(meta.hasAlpha && meta.width <= 32 && meta.height <= 32, 'Invalid icon for ' + id);
        images[id] = png.toString('base64');
    }
    writeFileSync(join(root, 'App/HeldItems.json'), JSON.stringify(images, null, 2) + '\n');
    console.log(rows.length, 'held-item icons');
}
compile();
