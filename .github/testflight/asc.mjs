// App Store Connect team-key authentication and run-specific internal distribution.
import { createPrivateKey, sign } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { setTimeout as sleep } from 'node:timers/promises';

const origin = 'https://api.appstoreconnect.apple.com';
const platformID = { iOS: 'IOS', macOS: 'MAC_OS' };
const encode = value => Buffer.from(JSON.stringify(value)).toString('base64url');
const query = (path, params) => `${path}?${new URLSearchParams(params)}`;

function requireThat(ok, message) {
  if (!ok) throw new Error(message);
}

export function createClient({ keyId, issuerId, keyPath }) {
  let key;
  try {
    key = createPrivateKey(readFileSync(keyPath));
  } catch {
    throw new Error('Unable to read the App Store Connect private key.');
  }
  requireThat(keyId && issuerId && key.asymmetricKeyDetails?.namedCurve === 'prime256v1',
    'Check the App Store Connect team key and issuer.');

  function token() {
    const iat = Math.floor(Date.now() / 1000);
    const header = encode({ alg: 'ES256', kid: keyId, typ: 'JWT' });
    const claims = encode({ iss: issuerId, iat, exp: iat + 600, aud: 'appstoreconnect-v1' });
    const input = header + '.' + claims;
    const signature = sign('sha256', Buffer.from(input), { key, dsaEncoding: 'ieee-p1363' });
    return input + '.' + signature.toString('base64url');
  }

  return async function request(method, path, data) {
    const url = new URL(path, origin);
    requireThat(url.origin === origin && url.pathname.startsWith('/v1/')
      && !url.username && !url.password, 'Untrusted App Store Connect endpoint.');
    const attempts = method === 'GET' ? 3 : 1;
    for (let n = 1; n <= attempts; n++) {
      let res;
      try {
        res = await fetch(url, {
          method, redirect: 'error', signal: AbortSignal.timeout(20_000),
          headers: { Authorization: 'Bearer ' + token(), 'Content-Type': 'application/json' },
          body: data && JSON.stringify({ data }),
        });
        if (res.ok) return method === 'GET' ? await res.json() : undefined;
      } catch {
        // Do not print request bodies, token data, file paths or raw transport errors.
        res = null;
      }
      const transient = !res || res.status === 429 || res.status >= 500;
      if (n < attempts && transient) {
        const retry = Number(res?.headers.get('retry-after'));
        await sleep(Math.min(30, retry > 0 ? retry : 2 ** n) * 1000);
        continue;
      }
      const reason = res ? 'HTTP ' + res.status : 'network or response error';
      const error = new Error(`App Store Connect ${method} failed (${reason}).`);
      error.uncertain = transient || res?.status === 409;
      throw error;
    }
  };
}

async function list(client, path) {
  const items = [];
  for (let page = 0; path && page < 50; page++) {
    const response = await client('GET', path);
    requireThat(Array.isArray(response.data), 'Invalid App Store Connect collection.');
    items.push(...response.data);
    path = response.links?.next;
  }
  requireThat(!path, 'Reached pagination limit. Check App Store Connect.');
  return items;
}

async function target(client, spec, warn = true) {
  requireThat(Object.hasOwn(platformID, spec.platform) && spec.bundleId && spec.group?.trim()
    && [spec.version, spec.build].every(v => typeof v === 'string' && /^\d+(\.\d+){0,2}$/.test(v)),
    'Missing or invalid TestFlight release coordinates.');
  requireThat(spec.notes && Object.keys(spec.notes).length && Object.entries(spec.notes).every(
    ([locale, text]) => /^[a-z]{2,3}(-[A-Za-z0-9]{2,8})*$/.test(locale) &&
      typeof text === 'string' && text.trim() && [...text].length <= 4000),
    'Provide valid localized What to Test notes.');
  const apps = await list(client, query('/v1/apps', { 'filter[bundleId]': spec.bundleId }));
  requireThat(apps.length === 1 && apps[0].attributes.bundleId === spec.bundleId,
    'Expected one App Store Connect record for this bundle ID.');
  const appId = apps[0].id;
  const groups = await list(client, `/v1/apps/${appId}/betaGroups?limit=200`);
  const match = groups.filter(g => g.attributes.name === spec.group);
  requireThat(match.length === 1 && match[0].attributes.isInternalGroup === true
    && match[0].attributes.hasAccessToAllBuilds === false,
    'Select one exact internal TestFlight group with automatic distribution off.');
  if (warn && groups.some(g => g.attributes.hasAccessToAllBuilds)) {
    console.warn('Other TestFlight groups have automatic access to uploaded builds. Check distribution settings.');
  }
  return { appId, groupId: match[0].id };
}

function filters(spec, appId) {
  return { 'filter[app]': appId, 'filter[preReleaseVersion.platform]': platformID[spec.platform],
    'filter[preReleaseVersion.version]': spec.version };
}

async function exact(client, spec, ids) {
  const result = await client('GET', query('/v1/builds', {
    ...filters(spec, ids.appId), 'filter[version]': spec.build,
    include: 'app,preReleaseVersion,buildBetaDetail,betaGroups', 'limit[betaGroups]': 50,
  }));
  requireThat(!result.links?.next && result.data.length <= 1, 'Ambiguous TestFlight build.');
  const [item] = result.data;
  if (!item) return null;
  const rel = item.relationships;
  function included(name) {
    const ref = rel[name]?.data;
    return ref && result.included?.find(r => r.id === ref.id && r.type === ref.type)?.attributes;
  }
  const train = included('preReleaseVersion');
  requireThat(item.attributes.version === spec.build && rel.app?.data?.id === ids.appId
    && train?.version === spec.version && train.platform === platformID[spec.platform],
    'Build identity could not be verified. Check the app, platform and version.');
  const groups = rel.betaGroups;
  const needsMembership = item.attributes.processingState === 'VALID' && !item.attributes.expired;
  requireThat(!needsMembership || (Array.isArray(groups?.data) && !groups.links?.next &&
    !(groups.meta?.paging?.total > groups.data.length)), 'Cannot verify complete group membership.');
  return { id: item.id, state: item.attributes.processingState, expired: item.attributes.expired,
    internal: included('buildBetaDetail')?.internalBuildState,
    assigned: groups?.data?.some(g => g.type === 'betaGroups' && g.id === ids.groupId) };
}

export async function checkAvailable(client, spec) {
  return Boolean(await exact(client, spec, await target(client, spec)));
}

function comparable(value) {
  requireThat(/^\d+(\.\d+){0,2}$/.test(value), 'Unsupported existing build number. Verify manually.');
  const [a, b = 0, c = 0] = value.split('.');
  return [a, b, c].map(n => String(Number(n)).padStart(16, '0')).join('.');
}

export async function preflight(client, spec) {
  const ids = await target(client, spec);
  requireThat(!await exact(client, spec, ids), 'This TestFlight build already exists. Do not upload it again.');
  const params = filters(spec, ids.appId);
  // macOS build numbers must increase even across marketing versions.
  if (spec.platform === 'macOS') delete params['filter[preReleaseVersion.version]'];
  const prior = await list(client, query('/v1/builds', { ...params, 'fields[builds]': 'version', limit: 200 }));
  const next = comparable(spec.build);
  requireThat(prior.every(b => comparable(b.attributes.version) < next),
    'Increase the build counter above previously uploaded builds.');
  return ids;
}

async function poll(check, deadline, pause, message) {
  while (Date.now() < deadline) {
    const value = await check();
    if (value) return value;
    await sleep(Math.min(pause, Math.max(0, deadline - Date.now())));
  }
  throw new Error(message);
}

async function writeOnce(client, method, path, data) {
  try {
    await client(method, path, data);
  } catch (error) {
    // A lost response may mask success. Reconcile using GET before another run writes.
    if (!error.uncertain) throw error;
    console.warn('Apple write outcome uncertain. Checking the remote state.');
  }
}

async function localize(client, buildId, notes, deadline, pause) {
  const path = `/v1/builds/${buildId}/betaBuildLocalizations?limit=200`;
  const load = async () => {
    const rows = await list(client, path);
    const map = new Map(rows.map(r => [r.attributes.locale, r]));
    requireThat(map.size === rows.length, 'Ambiguous tester-note locale.');
    return map;
  };
  const current = await load();
  const entries = Object.entries(notes);
  for (const [locale, whatsNew] of entries) {
    const row = current.get(locale);
    const type = 'betaBuildLocalizations';
    if (!row) {
      await writeOnce(client, 'POST', '/v1/' + type, {
        type, attributes: { locale, whatsNew },
        relationships: { build: { data: { type: 'builds', id: buildId } } },
      });
    } else if (row.attributes.whatsNew !== whatsNew) {
      await writeOnce(client, 'PATCH', `/v1/${type}/${row.id}`, { type, id: row.id, attributes: { whatsNew } });
    }
  }
  await poll(async () => {
    const verified = await load();
    return entries.every(([locale, text]) => verified.get(locale)?.attributes.whatsNew === text);
  }, Math.min(deadline, Date.now() + 120_000), pause, 'Could not confirm What to Test. Check Apple before resuming.');
}

export async function deliver(client, spec, { timeoutMs = 1_800_000, intervalMs = 20_000 } = {}) {
  const deadline = Date.now() + timeoutMs;
  const ids = await target(client, spec);
  async function ready() {
    const b = await exact(client, spec, ids);
    if (!b) return null;
    requireThat(!['FAILED', 'INVALID'].includes(b.state) && !b.expired
      && !['EXPIRED', 'PROCESSING_EXCEPTION'].includes(b.internal), 'Apple rejected or expired the build.');
    requireThat(b.internal !== 'MISSING_EXPORT_COMPLIANCE', 'Resolve export compliance in App Store Connect, then resume.');
    return b.state === 'VALID' && b.expired === false &&
      ['READY_FOR_BETA_TESTING', 'IN_BETA_TESTING'].includes(b.internal) ? b : null;
  }
  const build = await poll(ready, deadline, intervalMs, 'Timed out waiting for Apple processing or export compliance.');
  // Check the group again after processing, before performing any write.
  const currentIds = await target(client, spec, false);
  requireThat(currentIds.appId === ids.appId && currentIds.groupId === ids.groupId,
    'The app or beta group changed during processing. Check distribution settings.');
  await localize(client, build.id, spec.notes, deadline, intervalMs);
  const verified = await ready();
  requireThat(verified?.id === build.id, 'Build changed while verifying tester notes.');
  if (!verified.assigned) {
    await writeOnce(client, 'POST', `/v1/betaGroups/${ids.groupId}/relationships/builds`,
      [{ type: 'builds', id: build.id }]);
  }
  await poll(async () => {
    const current = await ready();
    return current?.id === build.id && current.assigned && current.internal === 'IN_BETA_TESTING';
  }, deadline, intervalMs, 'Timed out verifying active testing and internal group assignment.');
  return { ...ids, buildId: build.id };
}
