import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { chmodSync, existsSync, mkdirSync, mkdtempSync, readdirSync, rmSync, symlinkSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { test } from 'node:test';
import { fileURLToPath, pathToFileURL } from 'node:url';

const STATION_CONFIG = '.himmel/config.json';
const READER = fileURLToPath(new URL('./station-fallback.mjs', import.meta.url));

export function fixtureEntrypoint(home, name) {
  const root = join(home, 'station-test-repo');
  const source = fileURLToPath(new URL('../../', import.meta.url));
  const api = join(root, 'scripts', 'api-lane');
  if (!existsSync(api)) {
    mkdirSync(api, { recursive: true });
    for (const skip of ['scripts', 'scripts/api-lane', 'scripts/api-lane/station-fallback.mjs']) {
      const parent = dirname(skip);
      for (const entry of readdirSync(join(source, parent))) {
        const path = join(parent, entry);
        if (path !== skip) symlinkSync(join(source, path), join(root, path));
      }
    }
    writeFileSync(join(api, 'station-fallback.mjs'),
      `import { stationGranted } from ${JSON.stringify(pathToFileURL(READER).href)};
export const stationOwnerGranted = () => stationGranted(${JSON.stringify(home)}, process.getuid());\n`);
  }
  return join(api, name);
}

export const chainNamesSub = (chain) => (chain ?? '').split(',').includes('sub');

export function stationGrant(home, raw = '{"api_lane":{"judge_subscription_fallback_ok":true}}') {
  const config = join(home, STATION_CONFIG);
  mkdirSync(dirname(config), { recursive: true });
  writeFileSync(config, raw);
  return config;
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  test('only an unlinked station config with a strict boolean grant opts in', (t) => {
    const home = mkdtempSync(join(tmpdir(), 'station-fallback-'));
    t.after(() => rmSync(home, { recursive: true, force: true }));
    const alternate = join(home, 'alternate');
    stationGrant(alternate);
    const reader = join(home, 'reader.mjs');
    symlinkSync(READER, reader);
    const preload = join(home, 'passwd-home.cjs');
    writeFileSync(preload, `const os = require('node:os'); const userInfo = os.userInfo;
os.userInfo = (options) => ({ ...userInfo(options), homedir: ${JSON.stringify(home)} });\n`);
    const env = { HOME: alternate };
    const check = () => spawnSync(process.execPath, ['--require', preload, '--input-type=module', '-e', `
      import { stationOwnerGranted } from ${JSON.stringify(pathToFileURL(reader).href)};
      process.exitCode = stationOwnerGranted() === true ? 0 : 1;
    `], { env, encoding: 'utf8' });
    const denied = () => {
      const r = check();
      assert.equal(r.status, 1, r.stderr);
      assert.equal(r.stderr, '');
      assert.equal(r.stdout, '');
    };
    denied();
    for (const raw of ['{', '{}', '{"api_lane":{"judge_subscription_fallback_ok":"true"}}']) {
      stationGrant(home, raw);
      denied();
    }
    const config = stationGrant(home);
    const allowed = check();
    assert.equal(allowed.status, 0, allowed.stderr);
    assert.equal(allowed.stdout, '');
    chmodSync(config, 0o666);
    denied();
    rmSync(config);
    symlinkSync(join(alternate, STATION_CONFIG), config);
    denied();
    rmSync(dirname(config), { recursive: true });
    symlinkSync(dirname(join(alternate, STATION_CONFIG)), dirname(config));
    denied();
  });
}
