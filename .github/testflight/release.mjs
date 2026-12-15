// Only the export and delivery steps receive the team API key.
import { spawnSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { appendFileSync, createReadStream, lstatSync, mkdtempSync, readFileSync,
  readdirSync, rmSync, writeFileSync } from 'node:fs';
import { join, dirname, resolve } from 'node:path';
import { pathToFileURL } from 'node:url';
import { createClient, deliver, preflight } from './asc.mjs';

function ensure(condition, message) {
  if (!condition) throw new Error(message);
}

export function testerNotes(directory) {
  ensure(lstatSync(directory).isDirectory(), 'Expected a regular TestFlight directory.');
  const notes = {};
  for (const name of readdirSync(directory).filter(n => n.startsWith('WhatToTest'))) {
    const match = /^WhatToTest\.([a-z]{2,3}(?:-[A-Za-z0-9]{2,8})*)\.txt$/.exec(name);
    const file = join(directory, name);
    ensure(match && lstatSync(file).isFile(), 'Use regular WhatToTest.<locale>.txt files.');
    const content = new TextDecoder('utf-8', { fatal: true }).decode(readFileSync(file))
      .replaceAll('\r\n', '\n').trim();
    ensure(content && !content.includes('\0') && [...content].length <= 4000, 'Invalid What to Test notes.');
    notes[match[1]] = content;
  }
  ensure(notes['en-US'], 'Missing TestFlight/WhatToTest.en-US.txt.');
  return notes;
}

export function exportOptions(team) {
  ensure(/^[A-Z0-9]{10}$/.test(team), 'Check APPLE_TEAM_ID.');
  return `<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
  <key>method</key><string>app-store-connect</string>
  <key>destination</key><string>upload</string>
  <key>teamID</key><string>${team}</string>
  <key>signingStyle</key><string>automatic</string>
  <key>manageAppVersionAndBuildNumber</key><false/>
  <key>uploadSymbols</key><true/>
  <key>testFlightInternalTestingOnly</key><false/>
</dict></plist>\n`;
}

export async function unpack(temp, platform, expectedDigest) {
  ensure(['iOS', 'macOS'].includes(platform), 'Invalid archive platform.');
  const tar = join(temp, 'download', platform + '.tar');
  const hash = createHash('sha256');
  for await (const chunk of createReadStream(tar)) hash.update(chunk);
  ensure(hash.digest('hex') === expectedDigest, 'Archive checksum mismatch.');
  const result = spawnSync('/usr/bin/tar', ['-xf', tar, '-C', temp]);
  ensure(result.status === 0, 'Could not restore archive.');
  const path = join(temp, platform + '.xcarchive');
  ensure(lstatSync(path).isDirectory(), 'Expected an Xcode archive.');
  return path;
}

export function upload(archive, dir, credentials, team) {
  const options = join(dir, 'ExportOptions.plist');
  writeFileSync(options, exportOptions(team), { mode: 0o600 });
  const args = ['-exportArchive', '-archivePath', archive, '-exportPath', join(dir, 'export'),
    '-exportOptionsPlist', options, '-allowProvisioningUpdates',
    '-authenticationKeyPath', credentials.keyPath, '-authenticationKeyID', credentials.keyId,
    '-authenticationKeyIssuerID', credentials.issuerId];
  const result = spawnSync('/usr/bin/xcodebuild', args, {
    encoding: 'utf8', maxBuffer: 16 * 1024 * 1024, timeout: 20 * 60 * 1000,
    env: { PATH: process.env.PATH, HOME: process.env.HOME, TMPDIR: process.env.TMPDIR,
      DEVELOPER_DIR: process.env.DEVELOPER_DIR, LANG: 'en_US.UTF-8' },
  });
  // Xcode emits signing identifiers and paths. Print only coarse diagnostics.
  const log = (result.stdout || '') + (result.stderr || '');
  if (result.status !== 0) {
    const hint = /certificate|provision|signing/i.test(log) ? 'Check cloud signing and profiles.'
      : /authentication|unauthorized|forbidden/i.test(log) ? 'Check team key access.'
      : /already been used|previously uploaded|redundant binary/i.test(log) ? 'Check the build offset.'
      : 'Check app validation, credentials and Apple service status.';
    throw new Error('Export or upload failed. ' + hint + ' Inspect App Store Connect before retrying.');
  }
  console.log('Xcode completed export. The delivery job will verify acceptance by Apple.');
}

export async function run(stage, env, api = { createClient, preflight, deliver, upload }) {
  const app = JSON.parse(readFileSync('.github/testflight/app.json', 'utf8'));
  const notes = testerNotes(join(dirname(app.container), 'TestFlight'));
  if (stage === 'notes') return;
  ensure(['upload', 'deliver'].includes(stage) && Object.hasOwn(app.schemes, env.PLATFORM),
    'Check release stage and platform.');
  const spec = { bundleId: app.bundleId, platform: env.PLATFORM, version: env.VERSION,
    build: env.BUILD, group: env.TESTFLIGHT_GROUP, notes };
  ensure(spec.group && env.ASC_KEY_P8_BASE64 && env.ASC_KEY_ID && env.ASC_ISSUER_ID,
    'Missing TestFlight group or App Store Connect secrets.');
  const archive = stage === 'upload' ? await unpack(env.RUNNER_TEMP, spec.platform, env.TAR_SHA256) : null;
  const dir = mkdtempSync(join(env.RUNNER_TEMP, 'actionsflight-'));
  try {
    const keyPath = join(dir, 'AuthKey.p8');
    writeFileSync(keyPath, Buffer.from(env.ASC_KEY_P8_BASE64, 'base64'), { mode: 0o600, flag: 'wx' });
    const credentials = { keyPath, keyId: env.ASC_KEY_ID, issuerId: env.ASC_ISSUER_ID };
    const client = api.createClient(credentials);
    if (stage === 'upload') {
      await api.preflight(client, spec);
      api.upload(archive, dir, credentials, env.APPLE_TEAM_ID);
    } else {
      await api.deliver(client, spec);
      console.log('Verified processing, tester notes and internal testing access.');
    }
    const title = stage === 'upload' ? 'Export completed' : 'Internal TestFlight verified';
    appendFileSync(env.GITHUB_STEP_SUMMARY, `### ${title}\n\n${spec.platform} · ${spec.version} (${spec.build})\n`);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}

if (process.argv[1] && import.meta.url === pathToFileURL(resolve(process.argv[1])).href) {
  run(process.argv[2], process.env).catch(error => {
    console.error(error.code ? 'Check files, key configuration and runner tools.' : error.message);
    process.exitCode = 1;
  });
}
