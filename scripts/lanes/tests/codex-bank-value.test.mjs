import './lib/hermetic-config.mjs';
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { readCodexBankValue } from '../codex-bank-value.mjs';

const HERE = dirname(fileURLToPath(import.meta.url));
const SCRIPT = join(HERE, '..', 'codex-bank-value.mjs');
const NOW = Date.parse('2026-12-05T12:00:00.000Z');
const RESET = '2099-01-01T00:00:00.000Z';
const dir = mkdtempSync(join(tmpdir(), 'codex-bank-value-'));
test.after(() => rmSync(dir, { recursive: true, force: true }));

function cache(name, body) {
  const path = join(dir, name);
  writeFileSync(path, typeof body === 'string' ? body : JSON.stringify(body));
  return path;
}

function fixture(limits, capturedAt = new Date(NOW - 60_000).toISOString()) {
  return { capturedAt, limits };
}

const weekly = (usedPercent, resetsAt = RESET) => ({ usedPercent, windowDurationMins: 10080, resetsAt });

function read(path, { refresh = () => assert.fail('refresh must not run') } = {}) {
  return readCodexBankValue({ env: { CODEX_USAGE_CACHE: path }, nowMs: NOW, refresh });
}

test('a live weekly window gives the USED percent and the reset time', () => {
  const value = read(cache('live.json', fixture([weekly(93)])));
  assert.deepEqual(value, { bank: 'codex', window: 'weekly', state: 'measured', used_percent: 93, resets_at: RESET });
});

test('used_percent is the used value, never 100 minus it', () => {
  assert.equal(read(cache('low.json', fixture([weekly(7)]))).used_percent, 7);
});

test('the weekly reading is picked next to a 5h one', () => {
  const five = { usedPercent: 99, windowDurationMins: 300, resetsAt: RESET };
  assert.equal(read(cache('both.json', fixture([five, weekly(40)]))).used_percent, 40);
});

test('a weekly window that already reset is dropped', () => {
  const value = read(cache('reset.json', fixture([weekly(95, '2026-12-05T11:00:00.000Z')])));
  assert.equal(value.state, 'unknown');
  assert.equal(value.used_percent, null);
  assert.equal(value.resets_at, null);
});

test('a cache with only a 5h window reads unknown with the no-weekly reason', () => {
  const five = { usedPercent: 50, windowDurationMins: 300, resetsAt: RESET };
  const value = read(cache('five.json', fixture([five])));
  assert.equal(value.state, 'unknown');
  assert.match(value.reason, /holds no live weekly window/);
});

test('a missing cache reads unknown with the probe remedy', () => {
  const value = read(join(dir, 'absent.json'), { refresh: () => {} });
  assert.equal(value.state, 'unknown');
  assert.match(value.reason, /^codex bank cache missing — run: bun scripts\/lanes\/codex-usage-probe\.ts$/);
});

test('an unreadable cache reads unknown with the error code and starts no refresh', () => {
  const value = read(dir);
  assert.equal(value.state, 'unknown');
  assert.match(value.reason, /^codex bank cache unreadable \(EISDIR\)/);
});

test('an unparseable cache reads unknown and starts no refresh', () => {
  const value = read(cache('junk.json', '{not json'));
  assert.equal(value.state, 'unknown');
  assert.match(value.reason, /unparseable/);
});

test('a stale cache refreshes once, then re-reads', () => {
  const path = cache('stale.json', fixture([weekly(95)], new Date(NOW - 7 * 3600_000).toISOString()));
  let runs = 0;
  const value = readCodexBankValue({
    env: { CODEX_USAGE_CACHE: path },
    nowMs: NOW,
    refresh: () => {
      runs += 1;
      writeFileSync(path, JSON.stringify(fixture([weekly(96)])));
    },
    forceRefresh: true,
  });
  assert.equal(runs, 1);
  assert.equal(value.state, 'measured');
  assert.equal(value.used_percent, 96);
});

test('a stale cache still stale after the refresh reads unknown', () => {
  const path = cache('stale2.json', fixture([weekly(95)], new Date(NOW - 7 * 3600_000).toISOString()));
  const value = readCodexBankValue({ env: { CODEX_USAGE_CACHE: path }, nowMs: NOW, refresh: () => {}, forceRefresh: true });
  assert.equal(value.state, 'unknown');
  assert.match(value.reason, /stale/);
});

test('a fixture cache with no probe command starts no real refresh', () => {
  const value = readCodexBankValue({ env: { CODEX_USAGE_CACHE: join(dir, 'never.json') }, nowMs: NOW });
  assert.equal(value.state, 'unknown');
  assert.match(value.reason, /missing/);
});

test('CODEX_USAGE_CACHE_TTL_SECONDS widens the freshness window', () => {
  const path = cache('ttl.json', fixture([weekly(50)], new Date(NOW - 7 * 3600_000).toISOString()));
  const value = readCodexBankValue({ env: { CODEX_USAGE_CACHE: path, CODEX_USAGE_CACHE_TTL_SECONDS: '86400' }, nowMs: NOW });
  assert.equal(value.state, 'measured');
});

function cli(args, extraEnv) {
  const base = { ...process.env };
  for (const key of ['CODEX_USAGE_PROBE_CMD', 'CODEX_USAGE_CACHE', 'CODEX_USAGE_CACHE_TTL_SECONDS', 'LANE_FUNDED_MAX_PCT', 'CLAUDEX_USAGE_REFUSE_PCT']) delete base[key];
  const run = spawnSync(process.execPath, [SCRIPT, ...args], { encoding: 'utf8', env: { ...base, ...extraEnv } });
  return { rc: run.status, out: run.stdout, err: run.stderr };
}

test('the command prints exactly one JSON line and exits 0 for an unknown value', () => {
  const run = cli([], { CODEX_USAGE_CACHE: join(dir, 'gone.json') });
  assert.equal(run.rc, 0);
  const lines = run.out.split('\n').filter(Boolean);
  assert.equal(lines.length, 1);
  assert.equal(JSON.parse(lines[0]).state, 'unknown');
});

test('the command prints the measured value', () => {
  const run = cli([], { CODEX_USAGE_CACHE: cache('cli-live.json', fixture([weekly(93)], new Date().toISOString())) });
  assert.equal(run.rc, 0);
  assert.equal(JSON.parse(run.out).state, 'measured');
});

test('--lane-of maps a Codex instance to codex-t3 and a Claude one to native', () => {
  assert.equal(cli(['--lane-of', 'codex_x'], {}).out.trim(), 'codex-t3');
  assert.equal(cli(['--lane-of', 'claudeAgent_x'], {}).out.trim(), 'native');
});

test('--lane-of prints nothing for an unknown instance and for none', () => {
  assert.equal(cli(['--lane-of', 'mystery'], {}).out, '');
  assert.equal(cli(['--lane-of'], {}).out, '');
});

test('--threshold prints the one funded threshold and honors LANE_FUNDED_MAX_PCT', () => {
  assert.equal(cli(['--threshold'], { LANE_FUNDED_MAX_PCT: '', CLAUDEX_USAGE_REFUSE_PCT: '' }).out.trim(), '100');
  assert.equal(cli(['--threshold'], { LANE_FUNDED_MAX_PCT: '96' }).out.trim(), '96');
});
