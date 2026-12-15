// Offline asset compiler. The app and the release checker only use the committed output.
const { execFileSync } = require('node:child_process');
const { createHash } = require('node:crypto');
const { readFileSync, renameSync, mkdtempSync, rmSync } = require('node:fs');
const { join } = require('node:path');
const { DatabaseSync } = require('node:sqlite');
const assert = require('node:assert/strict');
const sharp = require('sharp');

const revision = '9519e66d5cf998fe4453144cf5119c28113234a2';
const root = join(__dirname, '../..');
const checkout = join(root, '.upstream/sprites');
const git = (...args) => execFileSync('git', ['-C', checkout, ...args], { encoding: 'utf8', maxBuffer: 4 * 1024 * 1024 }).trim();

// These records are absent from the Gen 9 previews. Use each exact alternate form.
// The six costume models supply only their first, static frame.
const exceptions = {
    greninjabond: 'champions/sgreninja-obond.png',
    pichuspikyeared: 'sprites/gen4/spichu-ospiky_eared-gh.png',
    pikachubelle: 'models/spikachu-obelle.gif',
    pikachucosplay: 'models/spikachu-ocosplay.gif',
    pikachulibre: 'models/spikachu-olibre.gif',
    pikachuphd: 'models/spikachu-ophd.gif',
    pikachupopstar: 'models/spikachu-opop_star.gif',
    pikachurockstar: 'models/spikachu-orock_star.gif',
};

function sources() {
    assert.equal(git('rev-parse', 'HEAD'), revision, 'Wrong sprite revision');
    const paths = ['previews/gen9', 'models', 'champions', 'sprites/gen4'];
    const tree = git('ls-tree', '-r', '--format=%(objectname) %(path)', 'HEAD:src', '--', ...paths);
    const hashes = new Map();
    const forms = new Map();
    for (const line of tree.split('\n')) {
        const [hash, path] = line.split(' ');
        hashes.set(path, hash);
        // Only a species name, its optional forme, and the Gigantamax flag.
        // Cosmetic subvariations, vendor suffixes and gender never alter a form ID.
        const match = /^previews\/gen9\/s([a-z0-9_]+)(?:-o([a-z0-9_]+))?(-g)?\.png$/.exec(path);
        if (!match) continue;
        const id = (match[1] + (match[2] ?? '')).replaceAll('_', '') + (match[3] ? 'gmax' : '');
        assert(!forms.has(id), 'Ambiguous sprite for ' + id);
        forms.set(id, path);
    }
    for (const [id, path] of Object.entries(exceptions)) {
        assert(!forms.has(id), 'Remove obsolete override for ' + id);
        forms.set(id, path);
    }
    return { hashes, forms };
}

async function compile(output) {
    assert.equal(sharp.versions.sharp, '0.34.5');
    const { hashes, forms } = sources();
    const catalog = new DatabaseSync(join(root, 'Sources/PokelyticsCore/Resources/catalog.sqlite'), { readOnly: true });
    const entries = catalog.prepare("SELECT id FROM records WHERE kind = 'species' ORDER BY id").all();
    catalog.close();

    const db = new DatabaseSync(output);
    db.exec(`CREATE TABLE sprites (
        id TEXT NOT NULL, shiny INTEGER NOT NULL, female INTEGER NOT NULL,
        source TEXT NOT NULL, image BLOB NOT NULL, PRIMARY KEY (id, shiny, female)
    );
    CREATE TABLE provenance (revision TEXT NOT NULL);
    BEGIN;`);
    db.prepare('INSERT INTO provenance VALUES (?)').run(revision);
    const insert = db.prepare('INSERT INTO sprites VALUES (?, ?, ?, ?, ?)');
    for (const { id } of entries) {
        const original = forms.get(id);
        assert(original, 'No matching sprite for ' + id);
        for (const female of [0, 1]) {
            const base = female ? original.replace('.png', '-f.png') : original;
            if (female && (base === original || !hashes.has(base))) continue;
            for (const shiny of [0, 1]) {
                const path = shiny ? base.replace(/(\.\w+)$/, '-s$1') : base;
                const bytes = readFileSync(join(checkout, 'src', path));
                const hash = createHash('sha1').update('blob ' + bytes.length + '\0').update(bytes).digest('hex');
                assert.equal(hash, hashes.get(path), 'Unexpected source for ' + id);
                const frame = sharp(bytes, { pages: 1 });
                assert((await frame.metadata()).hasAlpha, 'Missing transparency on ' + path);
                const sprite = await frame.resize(192, 192, { fit: 'inside', withoutEnlargement: true })
                    .webp({ quality: 90, smartSubsample: true }).toBuffer();
                insert.run(id, shiny, female, path, sprite);
            }
        }
    }
    db.exec('COMMIT');
    console.log(entries.length, 'forms,', db.prepare('SELECT COUNT(*) AS n FROM sprites').get().n, 'sprites');
    db.close();
}

const stage = mkdtempSync(join(root, '.upstream/artwork-'));
const output = join(stage, 'Sprites.sqlite');
compile(output).then(() => renameSync(output, join(root, 'App/Sprites.sqlite')))
    .finally(() => rmSync(stage, { recursive: true, force: true }));
