import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { mkdirSync, mkdtempSync, rmSync, symlinkSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';

const STATION_CONFIG = '.himmel/config.json';
const READER = fileURLToPath(new URL('./station-fallback.mjs', import.meta.url));

export function fixtureNodePath(home) {
  const bin = join(home, 'bin-station-fixture');
  mkdirSync(bin);
  const preload = join(bin, 'passwd-home.cjs');
  writeFileSync(preload, `const os = require('node:os'); const userInfo = os.userInfo;
os.userInfo = (options) => ({ ...userInfo(options), homedir: ${JSON.stringify(home)} });\n`);
  writeFileSync(join(bin, 'node'), `#!/bin/bash\nexec "${process.execPath}" --require "${preload}" "$@"\n`, { mode: 0o700 });
  return `${bin}:${process.env.PATH}`;
}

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
    const env = { PATH: fixtureNodePath(home), HOME: alternate };
    const check = () => spawnSync('node', [READER], { env, encoding: 'utf8' });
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
    rmSync(config);
    symlinkSync(join(alternate, STATION_CONFIG), config);
    denied();
    rmSync(dirname(config), { recursive: true });
    symlinkSync(dirname(join(alternate, STATION_CONFIG)), dirname(config));
    denied();
  });
}
