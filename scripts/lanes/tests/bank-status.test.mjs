import './lib/hermetic-config.mjs';
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { chmodSync, existsSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { makeTmpDir } from '../../lib/test-tmpdir.mjs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { execFile, execFileSync, spawnSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import {
  claudeCacheReadings,
  formatBankAnnotation,
  formatMeasured,
  formatUnmeasurable,
  guardState,
  parseBankStatusOutput,
} from '../bank-status-core.mjs';
import { formatQuotaAnnotation, resolveActiveAccessPath, resolveBankTargets } from '../resolve.mjs';

const TEST_DIR = dirname(fileURLToPath(import.meta.url));
const USAGE_STATUS = join(TEST_DIR, '..', 'usage-status.ts');
const RESOLVER = join(TEST_DIR, '..', 'resolve.mjs');

const BUN_SKIP = (() => {
  try {
    execFileSync('bun', ['--version'], { stdio: 'ignore' });
    return undefined;
  } catch {
    return 'bun not installed — CLI tests need it; pure-function tests still run';
  }
})();

function fixtureRegistry(dir) {
  const path = join(dir, 'lanes.json');
  writeFileSync(path, JSON.stringify({ lanes: [
    { id: 'glm', label: 'GLM', class: 'impl', bestFor: 'bulk', effort: 'low', probe: { kind: 'always' }, quota: { bank: 'glm', accessPaths: [{ kind: 'subscription', windows: ['5h'] }], activeAccessPath: 0 } },
    { id: 'codex-t3-design', label: 'codex-t3-design', class: 'impl', bestFor: 'implementation', effort: 'high', probe: { kind: 'always' }, quota: { bank: 'codex', accessPaths: [{ kind: 'subscription', windows: ['weekly'] }], activeAccessPath: 0 } },
  ] }));
  return path;
}

const CODEX_RESETS_AT_SEC = 4102444800;
const CODEX_RESETS_ISO = new Date(CODEX_RESETS_AT_SEC * 1000).toISOString();
function codexCacheFile(dir, usedPct = 14) {
  const path = join(dir, 'codex-bank.json');
  writeFileSync(path, JSON.stringify({
    limits: [{ limitId: 'primary', usedPercent: usedPct, windowDurationMins: 10080, resetsAt: CODEX_RESETS_AT_SEC }],
    planType: 'prolite',
    capturedAt: new Date().toISOString(),
  }));
  return path;
}

test('bank detail formatting makes measured and unmeasurable states explicit', () => {
  assert.equal(formatMeasured([{ window: 'weekly', usedPct: 14 }]), 'measured weekly used=14% free=86%');
  assert.equal(formatUnmeasurable('file missing'), 'unmeasurable reason="file missing"');
  const statuses = parseBankStatusOutput([
    'codex-t3-design funded measured weekly used=14% free=86%',
    'sonnet unknown unmeasurable reason="missing weekly window"',
    'codex-exec unknown unmeasurable reason="I/O timeout"',
  ].join('\n'));
  assert.equal(formatBankAnnotation(statuses.get('codex-t3-design')), '[bank: weekly 14% used / 86% free]');
  assert.equal(formatBankAnnotation(statuses.get('sonnet')), '[bank: unmeasurable — missing weekly window]');
  assert.equal(formatBankAnnotation(statuses.get('codex-exec')), '[bank: unmeasurable — I/O timeout]');
});

test('bank annotation keeps "free" attached to its window across MULTI-reading details', () => {
  const detail = 'measured weekly used=14% free=86%; daily used=5% free=95%';
  const statuses = parseBankStatusOutput(`claude funded ${detail}`);
  assert.equal(
    formatBankAnnotation(statuses.get('claude')),
    '[bank: weekly 14% used / 86% free, daily 5% used / 95% free]',
  );
  const measured = formatMeasured([
    { window: 'weekly', usedPct: 14 },
    { window: 'daily', usedPct: 5 },
  ]);
  assert.equal(measured, 'measured weekly used=14% free=86%; daily used=5% free=95%');
  assert.equal(
    formatBankAnnotation(parseBankStatusOutput(`claude funded ${measured}`).get('claude')),
    '[bank: weekly 14% used / 86% free, daily 5% used / 95% free]',
  );
});

test('bank-status CLI ignores retired GLM bank and reports Codex weekly headroom', { skip: BUN_SKIP }, () => {
  const dir = makeTmpDir('lane-bank-');
  const registry = fixtureRegistry(dir);
  const cache = codexCacheFile(dir, 14);
  const ledger = join(dir, 'quota-gauge.jsonl');
  writeFileSync(ledger, glmLedgerLine({ usedPct: 2, resetAt: new Date(Date.now() + 3600_000).toISOString() }) + '\n');
  const out = execFileSync('bun', [USAGE_STATUS], {
    encoding: 'utf8',
    env: {
      ...process.env,
      LANES_REGISTRY: registry,
      HIMMEL_QUOTA_GAUGE_LEDGER: ledger,
      CODEX_USAGE_CACHE: cache,
    },
  });
  assert.doesNotMatch(out, /^glm /m);
  assert.match(out, new RegExp(`^codex-t3-design funded measured weekly used=14% free=86% resets=${CODEX_RESETS_ISO}$`, 'm'));
});

test('bank-status CLI names an unreadable Codex bank instead of silently reporting unknown', { skip: BUN_SKIP }, () => {
  const dir = makeTmpDir('lane-bank-missing-');
  const registry = fixtureRegistry(dir);
  const out = execFileSync('bun', [USAGE_STATUS], {
    encoding: 'utf8',
    env: { ...process.env, LANES_REGISTRY: registry, CODEX_USAGE_CACHE: join(dir, 'missing.json') },
  });
  assert.match(out, /^codex-t3-design unknown unmeasurable reason="codex bank cache missing — run: bun scripts\/lanes\/codex-usage-probe\.ts"$/m);
});

function glmLedgerLine({ usedPct, resetAt }) {
  return JSON.stringify({
    v: 1,
    ts: new Date().toISOString(),
    lane: 'glm',
    source: 'monitor-endpoint',
    used_pct: usedPct,
    window: '5h',
    reset_at: resetAt,
    tier: null,
    glm_peak: false,
    note: null,
  });
}

test('/lanes output surfaces limit structure, binding windows, and measured bank data', { skip: BUN_SKIP }, () => {
  const dir = makeTmpDir('lane-output-');
  const registry = fixtureRegistry(dir);
  const cache = codexCacheFile(dir, 14);
  const ledger = join(dir, 'quota-gauge.jsonl');
  writeFileSync(ledger, glmLedgerLine({ usedPct: 2, resetAt: new Date(Date.now() + 3600_000).toISOString() }) + '\n');
  const out = execFileSync(process.execPath, [RESOLVER], {
    encoding: 'utf8',
    env: {
      ...process.env,
      LANES_REGISTRY: registry,
      HIMMEL_QUOTA_GAUGE_LEDGER: ledger,
      CODEX_USAGE_CACHE: cache,
      HOME: dir,
      HIMMEL_POLICY_FOLLOWS_HOME: '1',
      HIMMEL_LANE_POLICY_PATH: join(dir, 'lane-policy.json'),
    },
  });
  assert.doesNotMatch(out, /GLM .*\[bank: 5h 2% used/);
  assert.match(out, new RegExp(`codex-t3-design .*\\[access: subscription; windows: weekly; binds: weekly\\].*\\[bank: weekly 14% used / 86% free resets=${CODEX_RESETS_ISO}\\]`));
});

test('bank probe surfaces an overlay-only quota bank instead of "no status returned"', () => {
  const base = { lanes: [
    { id: 'sonnet', quota: { bank: 'claude' } },
    { id: 'plain', quota: {} },
  ] };
  const local = { lanes: [
    { id: 'himmel1690-overlay-only', quota: { bank: 'codex' } },
  ] };
  const bankIds = ['claude', 'codex'];

  const merged = resolveBankTargets(base, local, bankIds);
  assert.ok(
    merged.withBank.some((t) => t.lane === 'himmel1690-overlay-only' && t.bank === 'codex'),
    'overlay-only quota bank is probed (real status, not "no status returned")',
  );
  assert.ok(merged.withBank.some((t) => t.lane === 'sonnet'), 'base bank lane retained');
  assert.ok(merged.without.includes('plain'), 'non-bank lane listed in without');

  const noOverlay = resolveBankTargets(base, null, bankIds);
  assert.ok(
    !noOverlay.withBank.some((t) => t.lane === 'himmel1690-overlay-only'),
    'overlay-only bank lane is absent without the overlay',
  );
});

test('resolveActiveAccessPath: an explicit bad index is a registry error, never a paths[0] fallback', () => {
  const two = { accessPaths: [{ kind: 'subscription', windows: ['weekly'] }, { kind: 'metered-api-key', windows: [] }] };
  assert.deepEqual(
    resolveActiveAccessPath({ ...two, activeAccessPath: 1 }),
    { ok: true, index: 1, path: two.accessPaths[1] },
  );
  assert.deepEqual(resolveActiveAccessPath(two), { ok: true, index: 0, path: two.accessPaths[0] });
  for (const bad of [2, -1, 1.5, '1']) {
    const r = resolveActiveAccessPath({ ...two, activeAccessPath: bad });
    assert.equal(r.ok, false, `activeAccessPath ${JSON.stringify(bad)} must not resolve`);
    assert.match(r.reason, /does not select one of 2 declared access path/);
  }
  assert.equal(resolveActiveAccessPath(undefined).ok, false);
  assert.equal(resolveActiveAccessPath({}).ok, false);
  assert.equal(resolveActiveAccessPath({ accessPaths: [] }).ok, false);
});

test('guardState: funded/spent derive from per-window evidence — every declared window needs a reading', () => {
  const sub = resolveActiveAccessPath({ accessPaths: [{ kind: 'subscription', windows: ['5h', 'weekly'] }], activeAccessPath: 0 });
  const both = { kind: 'measured', readings: [{ window: '5h', usedPct: 12 }, { window: 'weekly', usedPct: 34 }] };
  assert.equal(guardState(both, sub, 99), 'funded');
  assert.equal(guardState(both, sub, 30), 'spent');

  assert.equal(guardState({ kind: 'unmeasurable', reason: 'x' }, sub, 99), 'unknown');

  const dup = { kind: 'measured', readings: [{ window: '5h', usedPct: 10 }, { window: '5h', usedPct: 10 }] };
  assert.equal(guardState(dup, sub, 99), 'unknown');

  const one = { kind: 'measured', readings: [{ window: '5h', usedPct: 10 }] };
  assert.equal(guardState(one, sub, 99), 'unknown');
  const fiveOnly = resolveActiveAccessPath({ accessPaths: [{ kind: 'subscription', windows: ['5h'] }], activeAccessPath: 0 });
  assert.equal(
    guardState({ kind: 'measured', readings: [{ window: '5hour', usedPct: 10 }] }, fiveOnly, 99),
    'unknown',
  );
  assert.equal(
    guardState({ kind: 'measured', readings: [{ window: '5h', usedPct: 10 }, { window: 'weekly', usedPct: 99 }] }, fiveOnly, 99),
    'funded',
  );
});

test('guardState: empty window lists split by path kind — metered funded, everything else unknown', () => {
  const metered = resolveActiveAccessPath({
    accessPaths: [{ kind: 'subscription', windows: ['5h'] }, { kind: 'metered-api-key', provider: 'z.ai', windows: [] }],
    activeAccessPath: 1,
  });
  assert.equal(metered.ok, true);
  assert.equal(guardState({ kind: 'unmeasurable', reason: 'no live usage window' }, metered, 99), 'funded');
  assert.equal(guardState({ kind: 'measured', readings: [{ window: '5h', usedPct: 100 }] }, metered, 99), 'funded');

  const emptySub = resolveActiveAccessPath({ accessPaths: [{ kind: 'subscription', windows: [] }], activeAccessPath: 0 });
  assert.equal(guardState({ kind: 'measured', readings: [{ window: '5h', usedPct: 80 }] }, emptySub, 50), 'unknown');
  assert.equal(guardState({ kind: 'unmeasurable', reason: 'x' }, emptySub, 50), 'unknown');

  const broken = resolveActiveAccessPath({
    accessPaths: [{ kind: 'subscription', windows: ['5h'] }, { kind: 'metered-api-key', windows: [] }],
    activeAccessPath: 7,
  });
  assert.equal(guardState({ kind: 'measured', readings: [{ window: '5h', usedPct: 1 }] }, broken, 99), 'unknown');
});

test('formatQuotaAnnotation lists every path except the ACTIVE one, not paths.slice(1)', () => {
  const quota = { accessPaths: [{ kind: 'subscription', windows: ['5h'] }, { kind: 'metered-api-key', provider: 'z.ai', windows: [] }] };
  assert.equal(
    formatQuotaAnnotation({ ...quota, activeAccessPath: 1 }),
    '[access: metered API key (z.ai); windows: none; binds: metered spend; alternative: subscription 5h]',
  );
  assert.equal(
    formatQuotaAnnotation({ ...quota, activeAccessPath: 0 }),
    '[access: subscription; windows: 5h; binds: unknown; alternative: metered API key (z.ai)]',
  );
  assert.equal(
    formatQuotaAnnotation({ ...quota, activeAccessPath: 5 }),
    '[access: unresolved — activeAccessPath 5 does not select one of 2 declared access path(s)]',
  );
});

function writeRegistry(dir, lanes) {
  const path = join(dir, 'lanes.json');
  writeFileSync(path, JSON.stringify({ lanes }));
  return path;
}

test('bank-status CLI: a subscription path declaring no windows is unknown, not fail-open funded', { skip: BUN_SKIP }, () => {
  const dir = makeTmpDir('lane-bank-emptywin-');
  const registry = writeRegistry(dir, [
    { id: 'nosub', quota: { bank: 'codex', accessPaths: [{ kind: 'subscription', windows: [] }], activeAccessPath: 0 } },
  ]);
  const out = execFileSync('bun', [USAGE_STATUS], {
    encoding: 'utf8',
    env: {
      ...process.env,
      LANES_REGISTRY: registry,
      LANE_FUNDED_MAX_PCT: '50',
      CODEX_USAGE_CACHE: codexCacheFile(dir, 80),
    },
  });
  assert.match(out, new RegExp(`^nosub unknown measured weekly used=80% free=20% resets=${CODEX_RESETS_ISO}$`, 'm'));
  assert.doesNotMatch(out, /^nosub funded /m);
});

test('bank-status CLI: an active metered-api-key path stays funded even when the subscription cache is missing', { skip: BUN_SKIP }, () => {
  const dir = makeTmpDir('lane-bank-metered-');
  const registry = writeRegistry(dir, [
    { id: 'payg', quota: { bank: 'codex', accessPaths: [{ kind: 'subscription', windows: ['weekly'] }, { kind: 'metered-api-key', provider: 'openai', windows: [] }], activeAccessPath: 1 } },
  ]);
  const out = execFileSync('bun', [USAGE_STATUS], {
    encoding: 'utf8',
    env: {
      ...process.env,
      LANES_REGISTRY: registry,
      CODEX_USAGE_CACHE: join(dir, 'missing.json'),
    },
  });
  assert.match(out, /^payg funded unmeasurable reason="codex bank cache missing/);
});

test('bank-status CLI: out-of-range activeAccessPath reports unknown with a stderr diagnostic', { skip: BUN_SKIP }, () => {
  const dir = makeTmpDir('lane-bank-oor-');
  const registry = writeRegistry(dir, [
    { id: 'oor', quota: { bank: 'codex', accessPaths: [{ kind: 'subscription', windows: ['weekly'] }, { kind: 'metered-api-key', windows: [] }], activeAccessPath: 3 } },
  ]);
  const run = spawnSync('bun', [USAGE_STATUS], {
    encoding: 'utf8',
    env: { ...process.env, LANES_REGISTRY: registry, CODEX_USAGE_CACHE: codexCacheFile(dir, 14) },
  });
  assert.equal(run.status, 0);
  assert.match(run.stdout, new RegExp(`^oor unknown measured weekly used=14% free=86% resets=${CODEX_RESETS_ISO}$`, 'm'));
  assert.match(run.stderr, /lane 'oor': activeAccessPath 3 does not select one of 2 declared access path/);
});

test('bank-status CLI: a lane with no accessPaths at all is unknown, whatever the bank read', { skip: BUN_SKIP }, () => {
  const dir = makeTmpDir('lane-bank-nopath-');
  const registry = writeRegistry(dir, [{ id: 'nopath', quota: { bank: 'codex' } }]);
  const run = spawnSync('bun', [USAGE_STATUS], {
    encoding: 'utf8',
    env: {
      ...process.env,
      LANES_REGISTRY: registry,
      CODEX_USAGE_CACHE: codexCacheFile(dir, 2),
    },
  });
  assert.equal(run.status, 0);
  assert.match(run.stdout, new RegExp(`^nopath unknown measured weekly used=2% free=98% resets=${CODEX_RESETS_ISO}$`, 'm'));
  assert.match(run.stderr, /lane 'nopath': no access path declared/);
});

test('the SHIPPED lanes.json stays guardable end-to-end against the reader contract (round-1 lesson)', { skip: BUN_SKIP }, () => {
  const dir = makeTmpDir('lane-bank-shipped-');
  const ledger = join(dir, 'quota-gauge.jsonl');
  const cache = join(dir, 'statusline-cache.json');
  const codexCache = codexCacheFile(dir, 14);
  writeFileSync(ledger, glmLedgerLine({ usedPct: 2, resetAt: new Date(Date.now() + 3600_000).toISOString() }) + '\n');
  writeFileSync(cache, JSON.stringify({
    five_hour: { utilization: 12, resets_at: Math.floor((Date.now() + 3600_000) / 1000) },
    seven_day: { utilization: 34, resets_at: Math.floor((Date.now() + 7 * 86400_000) / 1000) },
  }));
  const out = execFileSync('bun', [USAGE_STATUS], {
    encoding: 'utf8',
    env: {
      ...process.env,
      LANES_REGISTRY: join(TEST_DIR, '..', 'lanes.json'),
      HIMMEL_QUOTA_GAUGE_LEDGER: ledger,
      CODEX_USAGE_CACHE: codexCache,
      CLAUDE_USAGE_CACHE: cache,
    },
  });
  for (const lane of ['haiku', 'sonnet', 'opus', 'fable']) {
    assert.match(out, new RegExp(`^${lane} funded measured 5h used=12% free=88%; weekly used=34% free=66%$`, 'm'));
  }
  assert.doesNotMatch(out, /^glm /m);
  for (const lane of ['codex-exec']) {
    assert.match(out, new RegExp(`^${lane} funded measured weekly used=14% free=86% resets=${CODEX_RESETS_ISO}$`, 'm'));
  }
  assert.doesNotMatch(out, /^(haiku|sonnet|opus|fable|glm|codex-t3-design|codex-exec) (unknown|spent) /m);
});

test('bank-status CLI: a stamped claude cache surfaces account/age/producer provenance', { skip: BUN_SKIP }, () => {
  const dir = makeTmpDir('lane-bank-provenance-');
  const registry = writeRegistry(dir, [
    { id: 'sonnet', quota: { bank: 'claude', accessPaths: [{ kind: 'subscription', windows: ['5h'] }], activeAccessPath: 0 } },
  ]);
  const acctConfig = join(dir, 'account.json');
  writeFileSync(acctConfig, JSON.stringify({ oauthAccount: { accountUuid: 'aaaa-current-account' } }));
  const acctHash = createHash('sha256').update('aaaa-current-account').digest('hex').slice(0, 16);
  const cache = join(dir, 'statusline-cache.json');
  const derivedAt = Math.floor(Date.now() / 1000) - 30;
  writeFileSync(cache, JSON.stringify({
    five_hour: { utilization: 12, resets_at: Math.floor((Date.now() + 3600_000) / 1000) },
    account: acctHash,
    derived_at: derivedAt,
    produced_by: 4242,
  }));
  const out = execFileSync('bun', [USAGE_STATUS], {
    encoding: 'utf8',
    env: { ...process.env, LANES_REGISTRY: registry, CLAUDE_USAGE_CACHE: cache, CLAUDE_ACCOUNT_CONFIG: acctConfig },
  });
  assert.match(out, /^sonnet funded measured 5h used=12% free=88% provenance=account=match age=\d+s producer=4242$/m);
});

test('bank-status CLI: a claude cache stamped by a DIFFERENT account surfaces MISMATCH', { skip: BUN_SKIP }, () => {
  const dir = makeTmpDir('lane-bank-provenance-mismatch-');
  const registry = writeRegistry(dir, [
    { id: 'sonnet', quota: { bank: 'claude', accessPaths: [{ kind: 'subscription', windows: ['5h'] }], activeAccessPath: 0 } },
  ]);
  const acctConfig = join(dir, 'account.json');
  writeFileSync(acctConfig, JSON.stringify({ oauthAccount: { accountUuid: 'aaaa-current-account' } }));
  const cache = join(dir, 'statusline-cache.json');
  writeFileSync(cache, JSON.stringify({
    five_hour: { utilization: 12, resets_at: Math.floor((Date.now() + 3600_000) / 1000) },
    account: 'deadbeefdeadbeef',
    derived_at: Math.floor(Date.now() / 1000),
    produced_by: 9999,
  }));
  const out = execFileSync('bun', [USAGE_STATUS], {
    encoding: 'utf8',
    env: { ...process.env, LANES_REGISTRY: registry, CLAUDE_USAGE_CACHE: cache, CLAUDE_ACCOUNT_CONFIG: acctConfig },
  });
  assert.match(out, /^sonnet funded measured 5h used=12% free=88% provenance=account=MISMATCH age=\d+s producer=9999$/m);
});

const APPSERVER_STUB = join(TEST_DIR, 'fixtures', 'codex-appserver-stub.mjs');
function staleCodexCache(dir) {
  const path = join(dir, 'codex-bank.json');
  writeFileSync(path, JSON.stringify({
    limits: [{ limitId: 'primary', usedPercent: 99, windowDurationMins: 10080, resetsAt: CODEX_RESETS_AT_SEC }],
    planType: 'prolite',
    capturedAt: new Date(Date.now() - 4 * 86400_000).toISOString(),
  }));
  return path;
}
function runBankStatus(dir, extraEnv, timeout) {
  const started = Date.now();
  const out = execFileSync('bun', [USAGE_STATUS], {
    encoding: 'utf8',
    timeout,
    env: { ...process.env, LANES_REGISTRY: fixtureRegistry(dir), HIMMEL_QUOTA_GAUGE_LEDGER: join(dir, 'none.jsonl'), ...extraEnv },
  });
  return { out, ms: Date.now() - started };
}

test('bank-status refreshes a STALE codex cache through the probe, once, and reports the fresh number', { skip: BUN_SKIP }, () => {
  const dir = makeTmpDir('lane-bank-refresh-stale-');
  const cache = staleCodexCache(dir);
  const { out } = runBankStatus(dir, { CODEX_USAGE_CACHE: cache, CODEX_USAGE_PROBE_CMD: `node ${APPSERVER_STUB}` });
  assert.match(out, /^codex-t3-design funded measured weekly used=20% free=80% resets=/m);
  assert.ok(Date.parse(JSON.parse(readFileSync(cache, 'utf8')).capturedAt) > Date.now() - 60_000, 'cache was rewritten fresh');
});

test('bank-status reads the CODEX_USAGE_* names and ignores the retired CODEX_BANK_* ones', { skip: BUN_SKIP }, () => {
  const dir = makeTmpDir('lane-bank-refresh-usage-');
  const cache = staleCodexCache(dir);
  const { out } = runBankStatus(dir, {
    CODEX_USAGE_CACHE: cache, CODEX_USAGE_PROBE_CMD: `node ${APPSERVER_STUB}`,
    CODEX_BANK_CACHE: join(dir, 'absent.json'), CODEX_BANK_PROBE_CMD: join(dir, 'no-such-codex'),
  });
  assert.match(out, /^codex-t3-design funded measured weekly used=20% free=80% resets=/m);
  assert.ok(Date.parse(JSON.parse(readFileSync(cache, 'utf8')).capturedAt) > Date.now() - 60_000, 'CODEX_USAGE_CACHE was rewritten fresh');
  const boxDir = makeTmpDir('lane-bank-refresh-usage-box-');
  const hang = runBankStatus(boxDir, {
    CODEX_USAGE_CACHE: staleCodexCache(boxDir), CODEX_USAGE_PROBE_CMD: `node ${APPSERVER_STUB}`, STUB_SILENT: '1',
    STUB_PID_FILE: join(boxDir, 'stub.pid'), CODEX_USAGE_REFRESH_BOX_MS: '1500', CODEX_BANK_REFRESH_BOX_MS: '60000',
  });
  assert.ok(existsSync(join(boxDir, 'stub.pid')), 'the hanging probe never started');
  assert.ok(hang.ms < 10_000, `CODEX_USAGE_REFRESH_BOX_MS ignored: ${hang.ms}ms`);
});

test('bank-status refreshes a MISSING codex cache through the probe', { skip: BUN_SKIP }, () => {
  const dir = makeTmpDir('lane-bank-refresh-missing-');
  const { out } = runBankStatus(dir, { CODEX_USAGE_CACHE: join(dir, 'codex-bank.json'), CODEX_USAGE_PROBE_CMD: `node ${APPSERVER_STUB}` });
  assert.match(out, /^codex-t3-design funded measured weekly used=20% free=80%/m);
});

test('bank-status stays unmeasurable within the time box when the probe HANGS', { skip: BUN_SKIP }, () => {
  const dir = makeTmpDir('lane-bank-refresh-hang-');
  const cache = staleCodexCache(dir);
  const { out, ms } = runBankStatus(dir, {
    CODEX_USAGE_CACHE: cache,
    CODEX_USAGE_PROBE_CMD: `node ${APPSERVER_STUB}`,
    STUB_SILENT: '1',
    CODEX_USAGE_REFRESH_BOX_MS: '1500',
  });
  assert.match(out, /^codex-t3-design unknown unmeasurable reason="codex bank cache stale/m);
  assert.ok(ms < 10_000, `bank-status took ${ms}ms with a 1500ms box`);
});

test('bank-status stays unmeasurable when the probe FAILS, and does not re-probe inside the backoff', { skip: BUN_SKIP }, () => {
  const dir = makeTmpDir('lane-bank-refresh-fail-');
  const cache = staleCodexCache(dir);
  const pidFile = join(dir, 'stub.pid');
  const env = { CODEX_USAGE_CACHE: cache, CODEX_USAGE_PROBE_CMD: join(dir, 'no-such-codex'), STUB_PID_FILE: pidFile };
  const first = runBankStatus(dir, env).out;
  assert.match(first, /^codex-t3-design unknown unmeasurable reason="codex bank cache stale/m);
  const second = runBankStatus(dir, { ...env, CODEX_USAGE_PROBE_CMD: `node ${APPSERVER_STUB}` }).out;
  assert.match(second, /^codex-t3-design unknown unmeasurable reason="codex bank cache stale/m);
  assert.equal(existsSync(pidFile), false, 'probe was not re-run inside the backoff');
});

test('bank-status: a concurrent caller waits for the active refresh instead of reading the backoff stamp', { skip: BUN_SKIP }, async () => {
  const dir = makeTmpDir('lane-bank-refresh-concurrent-');
  const cache = staleCodexCache(dir);
  const slow = join(dir, 'slow-codex.sh');
  writeFileSync(slow, `#!/bin/sh\nsleep 2\nnode ${APPSERVER_STUB}\n`);
  chmodSync(slow, 0o755);
  const env = {
    ...process.env, LANES_REGISTRY: fixtureRegistry(dir), HIMMEL_QUOTA_GAUGE_LEDGER: join(dir, 'none.jsonl'),
    CODEX_USAGE_CACHE: cache, CODEX_USAGE_PROBE_CMD: slow,
  };
  const first = new Promise((resolve) => execFile('bun', [USAGE_STATUS], { encoding: 'utf8', env, timeout: 60_000 }, (_e, out) => resolve(out)));
  Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 800);
  const second = execFileSync('bun', [USAGE_STATUS], { encoding: 'utf8', env, timeout: 60_000 });
  assert.match(second, /^codex-t3-design funded measured weekly used=20% free=80%/m);
  assert.match(await first, /^codex-t3-design funded measured weekly used=20% free=80%/m);
});

test('bank-status stays unmeasurable, without spinning, when the cache directory is unwritable', { skip: BUN_SKIP || process.getuid?.() === 0 }, () => {
  const dir = makeTmpDir('lane-bank-refresh-ro-');
  const roDir = join(dir, 'ro');
  mkdirSync(roDir);
  chmodSync(roDir, 0o555);
  try {
    const { out, ms } = runBankStatus(dir, {
      CODEX_USAGE_CACHE: join(roDir, 'codex-bank.json'),
      CODEX_USAGE_PROBE_CMD: `node ${APPSERVER_STUB}`,
      CODEX_USAGE_REFRESH_BOX_MS: '20000',
    }, 15_000);
    assert.match(out, /^codex-t3-design unknown unmeasurable reason="codex bank cache missing/m);
    assert.ok(ms < 10_000, `bank-status took ${ms}ms against an unwritable cache dir`);
  } finally {
    chmodSync(roDir, 0o755);
  }
});

test('bank-status does not refresh when CODEX_USAGE_CACHE is overridden without a probe command', { skip: BUN_SKIP }, () => {
  const dir = makeTmpDir('lane-bank-refresh-seam-');
  const { out } = runBankStatus(dir, { CODEX_USAGE_CACHE: join(dir, 'missing.json') });
  assert.match(out, /^codex-t3-design unknown unmeasurable reason="codex bank cache missing — run: bun scripts\/lanes\/codex-usage-probe\.ts"$/m);
});

test('an idle 5h window reads as 0% only beside a live weekly window in a fresh, account-matched cache', () => {
  const dir = makeTmpDir('bank-status-idle-');
  const config = join(dir, 'account.json');
  writeFileSync(config, JSON.stringify({ oauthAccount: { accountUuid: 'uuid-idle' } }));
  const env = { CLAUDE_ACCOUNT_CONFIG: config };
  const account = createHash('sha256').update('uuid-idle').digest('hex').slice(0, 16);
  const nowMs = Date.now();
  const nowSec = Math.floor(nowMs / 1000);
  const state = (over) => {
    const cache = { five_hour: {}, seven_day: { utilization: 0, resets_at: nowSec + 3600 }, primaries_refreshed_at: nowSec, account, ...over };
    const active = { ok: true, path: { kind: 'subscription', windows: ['5h', 'weekly'] } };
    return guardState({ kind: 'measured', readings: claudeCacheReadings(cache, nowMs, env).readings }, active, 90);
  };
  assert.equal(state({}), 'funded');
  assert.equal(state({ seven_day: { utilization: 95, resets_at: nowSec + 3600 } }), 'spent');
  for (const over of [
    { seven_day: undefined },
    { seven_day: {} },
    { seven_day: { utilization: 0, resets_at: nowSec - 1 } },
    { seven_day: { utilization: 'x', resets_at: nowSec + 3600 } },
    { five_hour: undefined },
    { five_hour: { error: 'x' } },
    { five_hour: { utilization: 12, resets_at: nowSec - 1 } },
    { primaries_refreshed_at: undefined },
    { primaries_refreshed_at: nowSec - 3600 },
    { account: 'deadbeefdeadbeef' },
    { account: null },
  ]) assert.equal(state(over), 'unknown', JSON.stringify(over));
});
