// Promise: an agent-run host writes an operator allowance row, or a forged or unsigned row reads as valid, and release spend is granted nobody authorised.
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { spawn } from 'node:child_process';
import { once } from 'node:events';
import { appendFileSync, existsSync, mkdirSync, mkdtempSync, readFileSync, renameSync, rmSync, symlinkSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { declare } from './engine.js';
import { appendChain, contentSha, loadKey, readChain, readSigned, writeSigned } from './ledger.js';
import type { Ctx, JiraPort } from './engine-core.js';
import type { OperatorKind, OperatorRow } from './types.js';
import { allowance, allowanceStatus, AnchorError, anchorOnly, readAllowance } from './allowance.js';

const HOST = 'pid:[4026531836] user:[4026531837]';

interface P { pid: number; ppid?: number; uid?: number; env?: Record<string, string> | null; nspid?: string; cmdline?: string[] }

function fakeProc(procs: P[]) {
  const procRoot = mkdtempSync(join(tmpdir(), 'allowance-proc-'));
  for (const p of procs) {
    const d = join(procRoot, String(p.pid));
    mkdirSync(d);
    const uid = p.uid ?? 1000;
    writeFileSync(join(d, 'status'), `Name:\tproc\nPid:\t${p.pid}\nPPid:\t${p.ppid ?? 0}\nUid:\t${uid}\t${uid}\t${uid}\t${uid}\nNSpid:\t${p.nspid ?? p.pid}\n`);
    if (p.env !== null) writeFileSync(join(d, 'environ'), Object.entries(p.env ?? { PATH: '/usr/bin' }).map(([k, v]) => `${k}=${v}\0`).join(''));
    writeFileSync(join(d, 'cmdline'), (p.cmdline ?? ['node', 'dist/index.js']).map((a) => `${a}\0`).join(''));
  }
  const first = String(procs[0].pid);
  mkdirSync(join(procRoot, first, 'ns'));
  symlinkSync('pid:[4026531836]', join(procRoot, first, 'ns', 'pid'));
  symlinkSync('user:[4026531837]', join(procRoot, first, 'ns', 'user'));
  symlinkSync(first, join(procRoot, 'self'));
  const hostNsPath = join(procRoot, 'host-ns-ref');
  writeFileSync(hostNsPath, `${HOST}\n`);
  return { procRoot, hostNsPath };
}

const tree = (over: Partial<Record<300 | 200 | 100 | 1, Partial<P>>> = {}) => fakeProc([
  { pid: 300, ppid: 200, ...over[300] },
  { pid: 200, ppid: 100, ...over[200] },
  { pid: 100, ppid: 1, ...over[100] },
  { pid: 1, ppid: 0, uid: 0, env: null, ...over[1] },
]);

const KEY = 'ACME-10505';
const VERSION = 'v1.1.3';
let root: string;
let clock = 0;

const stateRoot = () => join(root, 'release');
const keyDir = () => join(root, 'keys');
const env = (): Record<string, string> => ({ HIMMEL_RELEASE_STATE_DIR: stateRoot(), HIMMEL_RELEASE_KEY_DIR: keyDir() });

function ctx(release: string, over: Partial<Ctx> = {}): Ctx {
  return {
    release, dir: join(stateRoot(), release), keyPath: join(keyDir(), `${release}.key`), env: {},
    now: () => new Date(Date.UTC(2026, 10, 26, 10, 0, clock++)), jira: {} as JiraPort, mirrorRoot: null, ...over,
  };
}

function declared(release = 'R1', versions = [VERSION, 'v1.1.4']): Ctx {
  const c = ctx(release);
  declare(c, { project: 'HIMMEL', versions, decision: '106', verbatim: 'R = v1.1.3 + v1.1.4', mode: 'observe' });
  return c;
}

function put(release: string, row: Partial<OperatorRow> & { kind: OperatorKind }): OperatorRow {
  const c = ctx(release);
  const path = join(c.dir, 'operator.jsonl');
  const k = loadKey(c.keyPath);
  const n = Math.max(0, ...readChain<OperatorRow>(path, k).rows.map((r) => Number(/^O-.+-(\d+)$/.exec(r.id)?.[1] ?? 0)));
  return appendChain<OperatorRow>(path, k, { decision: '1', id: `O-${release}-${String(n + 1).padStart(4, '0')}`, ts: c.now().toISOString(), ...row });
}

const base = (usd: string, proofs: string[], release = 'R1') => put(release, { kind: 'allowance', version: VERSION, usd, proofs, verbatim: 'the operator\'s words' });
const topup = (usd: string, proof: string, release = 'R1') => put(release, { kind: 'allowance-top-up', version: VERSION, usd, proof, verbatim: 'the operator\'s words' });

const set = (c: Ctx, over: Partial<Parameters<typeof allowance>[1]> = {}, platform?: NodeJS.Platform) =>
  allowance(c, { version: VERSION, usd: '60', proofs: [KEY], decision: '1394', words: 'sixty dollars for the judge A/B', ...over }, { platform });

const rows = (c: Ctx, kind: OperatorKind) => readChain<OperatorRow>(join(c.dir, 'operator.jsonl'), loadKey(c.keyPath)).verified.filter((r) => r.kind === kind);

const ledgerPath = () => join(root, 'credit', 'ledger.json');
const anchors = () => JSON.parse(readFileSync(ledgerPath(), 'utf8')) as { proof_anchors?: Record<string, { rows: number; last: string; digest?: string }>; accounts: Record<string, { jobs: Record<string, { status: string; actual_usd: string }> }> };

beforeEach(() => {
  root = mkdtempSync(join(tmpdir(), 'allowance-'));
  mkdirSync(keyDir(), { recursive: true });
  mkdirSync(join(root, 'credit'));
  writeFileSync(join(root, 'credit', 'config.json'), JSON.stringify({
    version: 1, ledger_path: ledgerPath(), accounts: { A: { organization_id: 'org-a', cycle_id: 'cycle-a', cap_usd: '1.00' } },
  }));
  vi.stubEnv('HIMMEL_API_CREDIT_CONFIG', join(root, 'credit', 'config.json'));
  vi.stubEnv('HIMMEL_API_ACCOUNT', 'A');
  clock = 0;
});

afterEach(() => {
  vi.unstubAllEnvs();
  rmSync(root, { recursive: true, force: true });
});

describe('release operator allowance: who may write it', () => {
  it('R1: an ancestor holding CLAUDECODE=1 is refused and appends no row; a clean host tree appends one verified row', () => {
    const c = declared();
    const marked = tree({ 100: { env: { CLAUDECODE: '1' } } });
    expect(() => set({ ...c, ...marked })).toThrow(/an agent session cannot set a spend allowance; run it from a terminal no Claude session started/);
    expect(rows(c, 'allowance')).toHaveLength(0);
    const row = set({ ...c, ...tree() });
    expect(rows(c, 'allowance')).toEqual([row]);
    expect(row).toMatchObject({ kind: 'allowance', decision: '1394', version: VERSION, usd: '60.000000', proofs: [KEY], verbatim: 'sixty dollars for the judge A/B' });
  });

  it('R2: a pid-namespace root as pid 1 is refused; the clean host tree is allowed', () => {
    const c = declared();
    expect(() => set({ ...c, ...tree({ 1: { nspid: '1\t1' } }) })).toThrow(/pid namespace/);
    expect(rows(c, 'allowance')).toHaveLength(0);
    set({ ...c, ...tree() });
    expect(rows(c, 'allowance')).toHaveLength(1);
  });

  it('P-1: CLAUDECODE=1 in ctx.env is refused on a clean tree; without it the row is written', () => {
    const c = declared();
    expect(() => set({ ...c, ...tree(), env: { CLAUDECODE: '1' } })).toThrow(/an agent session cannot set a spend allowance/);
    expect(rows(c, 'allowance')).toHaveLength(0);
    set({ ...c, ...tree(), env: {} });
    expect(rows(c, 'allowance')).toHaveLength(1);
  });

  it('P-9: a claude argv[0] ancestor with no marker is refused; a bash ancestor is allowed', () => {
    const c = declared();
    expect(() => set({ ...c, ...tree({ 200: { cmdline: ['claude', '--print'] } }) })).toThrow(/an agent session cannot set a spend allowance/);
    expect(rows(c, 'allowance')).toHaveLength(0);
    set({ ...c, ...tree({ 200: { cmdline: ['bash', '-l'] } }) });
    expect(rows(c, 'allowance')).toHaveLength(1);
  });

  it('R6: on darwin the verb is refused before any check; linux with a clean tree passes', () => {
    const c = declared();
    expect(() => set({ ...c, ...tree() }, {}, 'darwin')).toThrow(/release operator allowance: Linux only \(no process ancestry to check\)/);
    expect(rows(c, 'allowance')).toHaveLength(0);
    set({ ...c, ...tree() }, {}, 'linux');
    expect(rows(c, 'allowance')).toHaveLength(1);
  });

  it('refuses a version the release does not declare, a bad amount, a bad key and empty words', () => {
    const c = { ...declared(), ...tree() };
    expect(() => set(c, { version: 'v9.9.9' })).toThrow(/v9\.9\.9 is not a version of R1/);
    for (const usd of ['0', '0.000000', '-5', '1e3', 'ten', '1.1234567']) expect(() => set(c, { usd })).toThrow(/--usd must be a positive amount/);
    expect(() => set(c, { proofs: ['acme-1'] })).toThrow(/is not a ticket key/);
    expect(() => set(c, { proofs: ['ACME-0'] })).toThrow(/is not a ticket key/);
    expect(() => set(c, { words: '  ' })).toThrow(/--words/);
    expect(rows(c, 'allowance')).toHaveLength(0);
    expect(set(c, { usd: '60.5' }).usd).toBe('60.500000');
  });
});

describe('the ledger anchor', () => {
  const linux = { platform: 'linux' } as const;
  const setL = (c: Ctx, over: Partial<Parameters<typeof allowance>[1]> = {}) => set(c, over, 'linux');
  const anchorL = (c: Ctx, o: Parameters<typeof anchorOnly>[1]) => anchorOnly(c, o, linux);

  it('R22: a written row anchors the ledger at the verified chain; a truncated chain re-anchors lower only through --anchor-only, with an optional carry', () => {
    const c = { ...declared(), ...tree() };
    const first = setL(c);
    expect(anchors().proof_anchors?.[VERSION]).toEqual({ rows: 1, last: first.id, digest: expect.stringMatching(/^[0-9a-f]{64}$/) });
    const extra = topup('5.000000', 'ACME-2');
    anchorL(c, { version: VERSION });
    expect(anchors().proof_anchors?.[VERSION]).toEqual({ rows: 2, last: extra.id, digest: expect.stringMatching(/^[0-9a-f]{64}$/) });
    const path = join(c.dir, 'operator.jsonl');
    const lines = readFileSync(path, 'utf8').split('\n').filter(Boolean);
    writeFileSync(path, `${lines.slice(0, -1).join('\n')}\n`);
    expect(readAllowance(VERSION, env())).toMatchObject({ usd: '60.000000', anchor: { rows: 1, last: first.id } });
    anchorL(c, { version: VERSION, carryUsd: '3.5' });
    const got = anchors();
    expect(got.proof_anchors?.[VERSION]).toEqual({ rows: 1, last: first.id, digest: expect.stringMatching(/^[0-9a-f]{64}$/) });
    const carry = Object.entries(got.accounts.A.jobs).filter(([id]) => id.startsWith(`proof:${VERSION}:carry:`));
    expect(carry).toHaveLength(1);
    expect(carry[0][1]).toMatchObject({ status: 'settled', actual_usd: '3.500000' });
    expect(rows(c, 'allowance')).toHaveLength(1);
  });

  it('the reader chain has one digest per row, each prefix is stable when the chain grows, and the anchor stores the last digest', () => {
    const c = { ...declared(), ...tree() };
    setL(c);
    const one = readAllowance(VERSION, env());
    if (one.state !== 'valid') throw new Error('expected a valid allowance');
    expect(one.anchor.chain).toHaveLength(1);
    topup('2.000000', 'ACME-2');
    const two = readAllowance(VERSION, env());
    if (two.state !== 'valid') throw new Error('expected a valid allowance');
    expect(two.anchor.chain).toHaveLength(2);
    expect(two.anchor.chain[0]).toBe(one.anchor.chain[0]);
    expect(two.anchor.chain[1]).not.toBe(two.anchor.chain[0]);
    anchorL(c, { version: VERSION });
    expect(anchors().proof_anchors?.[VERSION]?.digest).toBe(two.anchor.chain[1]);
  });

  it('a verb that would write past the row limit is refused before it signs a row', () => {
    const c = { ...declared(), ...tree() };
    setL(c);
    expect(() => allowance(c, { version: VERSION, usd: '1', proofs: ['ACME-1'], words: 'again', decision: 'allowance' } as Parameters<typeof allowance>[1], { ...linux, maxRows: 1 })).toThrow(/already has 1 allowance rows/);
    expect(rows(c, 'allowance')).toHaveLength(1);
  });

  it.each([
    ['its key does not load', () => rmSync(join(keyDir(), 'R2.key')), /release R2: its key does not load/],
    ['its chain does not verify', () => appendFileSync(join(stateRoot(), 'R2', 'operator.jsonl'), '{"id":"O-R2-9999"}\n'), /release R2: operator\.jsonl does not verify/],
  ])('a sibling release that cannot be read is refused before a row is signed: %s', (_name, breakSibling, why) => {
    const c = { ...declared('R1'), ...tree() };
    declared('R2');
    base('10.000000', [KEY], 'R2');
    breakSibling();
    expect(() => setL(c)).toThrow(why);
    expect(rows(c, 'allowance')).toHaveLength(0);
    expect(existsSync(ledgerPath())).toBe(false);
  });

  it('(control) with a readable sibling and one row below the limit the row is written and anchored, and every lock is released', () => {
    const c = { ...declared('R1'), ...tree() };
    declared('R2');
    base('10.000000', [KEY], 'R2');
    const row = allowance(c, { version: VERSION, usd: '20', proofs: [KEY], decision: '1', words: 'twenty' }, { ...linux, maxRows: 2 });
    expect(readAllowance(VERSION, env())).toMatchObject({ state: 'valid', usd: '20.000000', anchor: { rows: 2, last: row.id } });
    expect(anchors().proof_anchors?.[VERSION]).toMatchObject({ rows: 2, last: row.id });
    for (const dir of [stateRoot(), c.dir, join(stateRoot(), 'R2')]) expect(existsSync(join(dir, '.lock'))).toBe(false);
  });

  it('two releases writing one version at one row below the limit write one row, not two', async () => {
    const c = { ...declared('R1'), ...tree() };
    declared('R2');
    base('10.000000', [KEY]);
    const input = { version: VERSION, usd: '20', proofs: [KEY], decision: '1', words: 'twenty' };
    const dist = new URL('../../dist/release/allowance.js', import.meta.url).href;
    const arg = { dist, input, ready: join(root, 'ready'), done: join(root, 'done'), now: c.now().toISOString(), ctx: { ...ctx('R2'), ...tree() } };
    const rival = `
      import { writeFileSync } from 'node:fs';
      const a = JSON.parse(process.argv[1]);
      const { allowance } = await import(a.dist);
      writeFileSync(a.ready, '');
      let out = 'written';
      try {
        allowance({ ...a.ctx, now: () => new Date(a.now) }, a.input, { platform: 'linux', maxRows: 2 });
      } catch (e) {
        out = e.message;
      }
      writeFileSync(a.done, out);`;
    const until = (path: string, ms: number) => {
      for (const end = Date.now() + ms; !existsSync(path) && Date.now() < end;) Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 20);
    };
    let closed: Promise<unknown> | undefined;
    const nowWithRivalBetweenCountAndAppend = () => {
      closed = once(spawn(process.execPath, ['--input-type=module', '-e', rival, JSON.stringify(arg)], { stdio: 'ignore' }), 'close');
      until(arg.ready, 3_000);
      until(arg.done, 1_000);
      return c.now();
    };
    allowance({ ...c, now: nowWithRivalBetweenCountAndAppend }, input, { ...linux, maxRows: 2 });
    await closed;
    expect(readAllowance(VERSION, env())).toMatchObject({ state: 'valid', anchor: { rows: 2 } });
    expect(readFileSync(arg.done, 'utf8')).toMatch(/already has 2 allowance rows/);
    expect(rows(c, 'allowance')).toHaveLength(2);
  });

  it('a row written after the anchor was raised keeps the larger anchor and raises it again', () => {
    const c = { ...declared(), ...tree() };
    setL(c);
    topup('1.000000', 'ACME-2');
    const second = setL(c, { usd: '70' });
    expect(anchors().proof_anchors?.[VERSION]).toEqual({ rows: 3, last: second.id, digest: expect.stringMatching(/^[0-9a-f]{64}$/) });
  });

  it('a ledger that cannot take the anchor leaves the row written and fails with exit 3 and the remedy line', () => {
    const c = { ...declared(), ...tree() };
    vi.stubEnv('HIMMEL_API_CREDIT_CONFIG', join(root, 'credit', 'missing.json'));
    let caught: unknown;
    try {
      setL(c);
    } catch (e) {
      caught = e;
    }
    expect(caught).toBeInstanceOf(AnchorError);
    expect((caught as AnchorError).exitCode).toBe(3);
    expect((caught as AnchorError).message).toMatch(/the ledger anchor was not set; the row O-R1-\d+ is written .*run: release operator allowance R1 --version v1\.1\.3 --anchor-only/);
    expect(rows(c, 'allowance')).toHaveLength(1);
  });

  it('--anchor-only is refused in an agent session, on darwin, for an undeclared version, for a bad carry, and with no allowance row', () => {
    const c = { ...declared(), ...tree() };
    setL(c);
    const before = readFileSync(ledgerPath(), 'utf8');
    expect(() => anchorL({ ...c, ...tree({ 100: { env: { CLAUDECODE: '1' } } }) }, { version: VERSION })).toThrow(/an agent session cannot set a spend allowance/);
    expect(() => anchorOnly(c, { version: VERSION }, { platform: 'darwin' })).toThrow(/Linux only/);
    expect(() => anchorL(c, { version: 'v9.9.9' })).toThrow(/not a version of R1/);
    for (const carryUsd of ['0', '-1', 'x']) expect(() => anchorL(c, { version: VERSION, carryUsd })).toThrow(/--carry-usd must be a positive amount/);
    expect(() => anchorL(c, { version: 'v1.1.4' })).toThrow(AnchorError);
    expect(readFileSync(ledgerPath(), 'utf8')).toBe(before);
  });
});

describe('readAllowance', () => {
  it('R3: a row appended without a valid MAC makes the reader unreadable; the verb-written row reads valid', () => {
    const c = declared();
    set({ ...c, ...tree() });
    expect(readAllowance(VERSION, env())).toMatchObject({ state: 'valid', usd: '60.000000' });
    const k = loadKey(c.keyPath);
    const head = readChain<OperatorRow>(join(c.dir, 'operator.jsonl'), k).head;
    appendFileSync(join(c.dir, 'operator.jsonl'), `${JSON.stringify({ id: 'O-R1-9999', kind: 'allowance', ts: '2026-11-26T11:00:00.000Z', decision: '1', version: VERSION, usd: '999.000000', proofs: [KEY], prev: head, mac: 'a'.repeat(64) })}\n`);
    const got = readAllowance(VERSION, env());
    expect(got).toMatchObject({ state: 'unreadable' });
    expect(got).toHaveProperty('why', expect.stringMatching(/R1.*does not verify/));
  });

  it('R4: a release whose key does not load is unreadable; with every key loading it reads valid', () => {
    declared('R1');
    declared('R2', ['v2.0.0']);
    base('60.000000', [KEY]);
    expect(readAllowance(VERSION, env())).toMatchObject({ state: 'valid', usd: '60.000000' });
    rmSync(join(keyDir(), 'R2.key'));
    const got = readAllowance(VERSION, env());
    expect(got).toMatchObject({ state: 'unreadable' });
    expect(got).toHaveProperty('why', expect.stringMatching(/release R2.*key/));
  });

  it('R5: a later base replaces the earlier one and an earlier top-up stops counting; a later top-up adds', () => {
    declared();
    base('60.000000', ['ACME-1']);
    topup('10.000000', 'ACME-2');
    expect(readAllowance(VERSION, env())).toMatchObject({ state: 'valid', usd: '70.000000', proofs: ['ACME-1', 'ACME-2'] });
    base('50.000000', ['ACME-3']);
    expect(readAllowance(VERSION, env())).toMatchObject({ state: 'valid', usd: '50.000000', proofs: ['ACME-3'], topups: [] });
    const later = topup('5.500000', 'ACME-4');
    expect(readAllowance(VERSION, env())).toMatchObject({ state: 'valid', usd: '55.500000', proofs: ['ACME-3', 'ACME-4'], topups: [later.id] });
  });

  it('a top-up later in the same second as a base without milliseconds still adds', () => {
    declared();
    put('R1', { kind: 'allowance', version: VERSION, usd: '60.000000', proofs: ['ACME-1'], ts: '2026-11-26T10:00:05Z' });
    put('R1', { kind: 'allowance-top-up', version: VERSION, usd: '10.000000', proof: 'ACME-2', ts: '2026-11-26T10:00:05.500Z' });
    expect(readAllowance(VERSION, env())).toMatchObject({ state: 'valid', usd: '70.000000', proofs: ['ACME-1', 'ACME-2'] });
  });

  it('a top-up with no base counts on its own; another version\'s rows never count', () => {
    declared();
    topup('12.000000', 'ACME-2');
    put('R1', { kind: 'allowance', version: 'v1.1.4', usd: '99.000000', proofs: ['ACME-9'] });
    expect(readAllowance(VERSION, env())).toMatchObject({ state: 'valid', usd: '12.000000', proofs: ['ACME-2'], base_id: null });
  });

  it('orders rows across releases by ts, then release name, then position', () => {
    declared('R1');
    declared('R2');
    const at = (release: string, ts: string, usd: string) => put(release, { kind: 'allowance', version: VERSION, usd, proofs: [KEY], ts });
    at('R2', '2026-11-27T00:00:00.000Z', '20.000000');
    at('R1', '2026-11-27T00:00:00.000Z', '10.000000');
    expect(readAllowance(VERSION, env())).toMatchObject({ usd: '20.000000' });
    at('R1', '2026-11-27T00:00:01.000Z', '30.000000');
    expect(readAllowance(VERSION, env())).toMatchObject({ usd: '30.000000' });
  });

  it('a row for this version in a release whose release.json does not verify is unreadable', () => {
    declared('R1');
    base('60.000000', [KEY]);
    writeFileSync(join(stateRoot(), 'R1', 'release.json'), '{}\n');
    expect(readAllowance(VERSION, env())).toMatchObject({ state: 'unreadable', why: expect.stringMatching(/release R1.*release\.json/) });
  });

  it('a row for this version in a release whose release.json is gone is unreadable', () => {
    declared('R1');
    base('60.000000', [KEY]);
    rmSync(join(stateRoot(), 'R1', 'release.json'));
    expect(readAllowance(VERSION, env())).toMatchObject({ state: 'unreadable', why: expect.stringMatching(/release R1.*release\.json/) });
  });

  it('a declared release renamed to another directory is unreadable', () => {
    declared('R1');
    base('60.000000', [KEY]);
    renameSync(join(stateRoot(), 'R1'), join(stateRoot(), 'R9'));
    renameSync(join(keyDir(), 'R1.key'), join(keyDir(), 'R9.key'));
    expect(readAllowance(VERSION, env())).toMatchObject({ state: 'unreadable', why: expect.stringMatching(/release R9.*release\.json/) });
  });

  it('a signed row for a version its release does not declare is unreadable', () => {
    declared('R1', ['v1.1.4']);
    base('60.000000', [KEY]);
    expect(readAllowance(VERSION, env())).toMatchObject({ state: 'unreadable', why: expect.stringMatching(/release R1.*does not declare v1\.1\.3/) });
  });

  it.each([['missing', undefined], ['a string', VERSION]])('a signed declaration whose versions is %s is unreadable, not a throw', (_name, versions) => {
    const c = declared('R1');
    const k = loadKey(c.keyPath);
    const declPath = join(c.dir, 'release.json');
    writeSigned(declPath, k, { release: 'R1', versions });
    rmSync(join(c.dir, 'operator.jsonl'));
    put('R1', { kind: 'declare', sha: contentSha(readSigned<object>(declPath, k).value as object) });
    base('60.000000', [KEY]);
    expect(readAllowance(VERSION, env())).toMatchObject({ state: 'unreadable', why: expect.stringMatching(/release R1.*does not declare v1\.1\.3/) });
  });

  it.each([['missing', undefined], ['empty', ''], ['a number', 5], ['no date', 'unknown']])('a verified row whose ts is %s is unreadable, not a throw', (_name, ts) => {
    declared();
    base('60.000000', [KEY]);
    put('R1', { kind: 'allowance', version: VERSION, usd: '1.000000', proofs: [KEY], ts: ts as string });
    expect(readAllowance(VERSION, env())).toMatchObject({ state: 'unreadable', why: expect.stringMatching(/ts is missing/) });
  });

  it('P-2: the anchor is {rows:0} when absent, then counts every version row, the replaced base included', () => {
    declared();
    expect(readAllowance(VERSION, env())).toEqual({ state: 'absent', anchor: { rows: 0 } });
    const b = base('60.000000', [KEY]);
    expect(readAllowance(VERSION, env())).toMatchObject({ anchor: { rows: 1, last: b.id } });
    topup('1.000000', 'ACME-2');
    const t2 = topup('2.000000', 'ACME-3');
    expect(readAllowance(VERSION, env())).toMatchObject({ anchor: { rows: 3, last: t2.id } });
    const b2 = base('40.000000', [KEY]);
    expect(readAllowance(VERSION, env())).toMatchObject({ usd: '40.000000', anchor: { rows: 4, last: b2.id } });
  });

  it('P-15: a zero top-up adds its proof and no dollars; a top-up above zero adds its amount', () => {
    declared();
    base('60.000000', [KEY]);
    topup('0.000000', 'ACME-2');
    expect(readAllowance(VERSION, env())).toMatchObject({ usd: '60.000000', proofs: [KEY, 'ACME-2'] });
    topup('4.000000', 'ACME-3');
    expect(readAllowance(VERSION, env())).toMatchObject({ usd: '64.000000', proofs: [KEY, 'ACME-2', 'ACME-3'] });
  });
});

describe('allowanceStatus: seam_moved', () => {
  const passwd = () => mkdtempSync(join(tmpdir(), 'allowance-home-'));
  const homeWith = (home: string, handover: string, slug = 'op') => {
    mkdirSync(join(home, '.himmel'), { recursive: true });
    mkdirSync(handover, { recursive: true });
    writeFileSync(join(home, '.himmel', 'himmel.conf'), `USER_SLUG=${slug}\nHANDOVER_DIR=${handover}\n`);
  };
  const status = (envIn: Record<string, string>, home: string) => allowanceStatus(VERSION, envIn, { home });

  it('R7: a HANDOVER_DIR that differs from the config layers reports seam_moved true; the same one as the layers reports false', () => {
    const home = passwd();
    const handover = join(root, 'handover');
    homeWith(home, handover);
    vi.stubEnv('HOME', home);
    expect(status({ HOME: home, HANDOVER_DIR: handover }, home)).toMatchObject({ seam_moved: false });
    const other = join(root, 'other-handover');
    mkdirSync(other);
    const moved = status({ HOME: home, HANDOVER_DIR: other }, home);
    expect(moved).toMatchObject({ seam_moved: true });
    expect(moved.root).toContain('other-handover');
    expect(status({ HOME: home }, home)).toMatchObject({ seam_moved: false, state: 'absent' });
  });

  it('reports the root, its bucket, and a moved release state dir or key dir as moved', () => {
    const home = passwd();
    const handover = join(root, 'handover');
    homeWith(home, handover);
    vi.stubEnv('HOME', home);
    const got = status({ HOME: home }, home);
    expect(dirname(got.bucket)).toBe(join(handover, 'op'));
    expect(got.root).toBe(join(got.bucket, 'release'));
    expect(status({ HOME: home, HIMMEL_RELEASE_KEY_DIR: keyDir() }, home).seam_moved).toBe(true);
    expect(status({ HOME: home, HIMMEL_RELEASE_STATE_DIR: stateRoot() }, home).seam_moved).toBe(true);
  });

  it('R20: HOME set to a temp dir with its own config, key and self-signed chain reports seam_moved true though both configs resolve one root; HOME equal to the passwd home reports false', () => {
    const real = passwd();
    const shared = join(root, 'shared-handover');
    homeWith(real, shared);
    const fakeHome = passwd();
    homeWith(fakeHome, shared);
    vi.stubEnv('HOME', fakeHome);
    const state = status({ HOME: fakeHome }, real).root;
    const release = join(state, 'R1');
    const keyPath = join(fakeHome, '.config', 'himmel', 'release', 'R1.key');
    declare(ctx('R1', { dir: release, keyPath, env: { HIMMEL_RELEASE_STATE_DIR: state } }), { project: 'HIMMEL', versions: [VERSION], decision: '106', verbatim: 'self-declared', mode: 'observe' });
    appendChain(join(release, 'operator.jsonl'), loadKey(keyPath), { id: 'O-R1-0002', kind: 'allowance', ts: '2026-11-26T10:00:00.000Z', decision: '1', version: VERSION, usd: '500.000000', proofs: [KEY] });
    const moved = status({ HOME: fakeHome }, real);
    expect(moved).toMatchObject({ state: 'valid', usd: '500.000000', seam_moved: true });
    vi.stubEnv('HOME', real);
    expect(status({ HOME: real }, real)).toMatchObject({ seam_moved: false });
  });
});
