// Promise: pin-check rejects drift, tampering, or reassigned decision numbers and repin appends a fenced chain row without rewriting prior pins.
import { describe, it, expect, beforeEach, afterEach } from 'vitest';
import { chmodSync, existsSync, mkdtempSync, mkdirSync, readFileSync, rmSync, statSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { createHash } from 'node:crypto';
import { declare, decisionWords, operatorDecision, type Ctx, type JiraPort } from './engine.js';
import { repin, pinCheck, sealPin } from './pin-repin.js';
import { readChain, loadKey } from './ledger.js';

const sha = (b: string) => createHash('sha256').update(b).digest('hex');
let root: string;
let ctx: Ctx;
let live: string;
const ORIGINAL = 'header\nthe operator said go\n';
const ROW = 'O-R1-0002';

const ops = () => readFileSync(join(ctx.dir, 'operator.jsonl'), 'utf8');

beforeEach(() => {
  root = mkdtempSync(join(tmpdir(), 'pin-repin-'));
  ctx = {
    release: 'R1', dir: join(root, 'release', 'R1'), keyPath: join(root, 'keys', 'R1.key'), env: {},
    now: () => new Date('2026-12-08T10:00:00.000Z'), jira: {} as JiraPort, mirrorRoot: null,
  };
  const decisions = join(root, 'specs', 'decisions');
  mkdirSync(decisions, { recursive: true });
  live = join(decisions, 'verbatim-decision-7-go.txt');
  writeFileSync(live, ORIGINAL);
  declare(ctx, { project: 'HIMMEL', versions: ['v1'], decision: '106', verbatim: 'R = v1', mode: 'observe' });
  operatorDecision(ctx, {
    decision: '7', keys: ['K-1'], op: 'none', from_v: null, to_v: null, verbatim: 'the operator said go', ...decisionWords(ctx, '7', 'the operator said go'),
  });
});

afterEach(() => {
  rmSync(root, { recursive: true, force: true });
});

const drift = (text: string) => {
  chmodSync(live, 0o644);
  writeFileSync(live, text);
};
const prior = () => {
  const p = join(root, 'prior.txt');
  writeFileSync(p, ORIGINAL);
  return p;
};

describe('pin time', () => {
  it('archives the pinned bytes read-only and makes the live file read-only', () => {
    const arch = join(root, 'specs', 'decisions', 'pinned', `${sha(ORIGINAL)}.txt`);
    expect(readFileSync(arch, 'utf8')).toBe(ORIGINAL);
    expect(statSync(arch).mode & 0o777).toBe(0o444);
    expect(statSync(live).mode & 0o777).toBe(0o444);
  });
});

describe('sealPin', () => {
  it('rejects bytes that no longer hash to the expected sha, with no archive and the mode untouched', () => {
    chmodSync(live, 0o644);
    writeFileSync(live, 'changed after hashing');
    const arch = join(root, 'specs', 'decisions', 'pinned', `${sha('changed after hashing')}.txt`);
    expect(() => sealPin(ctx, live, sha(ORIGINAL))).toThrow(/changed while it was being pinned/);
    expect(existsSync(arch)).toBe(false);
    expect(statSync(live).mode & 0o777).toBe(0o644);
  });
});

describe('repin', () => {
  it('is refused without --prior-bytes', () => {
    drift(`${ORIGINAL}added\n`);
    expect(() => repin(ctx, { row: ROW, cls: 'header', reason: 'x' })).toThrow(/--prior-bytes is mandatory/);
    expect(ops().split('\n').filter(Boolean).some((l) => JSON.parse(l).kind === 'repin')).toBe(false);
  });

  it('is refused when the prior bytes hash to neither the pin nor an archive', () => {
    drift(`${ORIGINAL}added\n`);
    rmSync(join(root, 'specs', 'decisions', 'pinned'), { recursive: true });
    const p = join(root, 'wrong.txt');
    writeFileSync(p, 'something else');
    expect(() => repin(ctx, { row: ROW, cls: 'header', reason: 'x', priorBytes: p })).toThrow(/not archived/);
  });

  it('does not accept a corrupted archive as proof of the original bytes', () => {
    drift(`${ORIGINAL}added\n`);
    const arch = join(root, 'specs', 'decisions', 'pinned', `${sha(ORIGINAL)}.txt`);
    chmodSync(arch, 0o644);
    writeFileSync(arch, 'corrupt');
    const p = join(root, 'wrong.txt');
    writeFileSync(p, 'something else');
    expect(() => repin(ctx, { row: ROW, cls: 'header', reason: 'x', priorBytes: p })).toThrow(/not archived/);
  });

  it('refuses a class outside header | framing | superseding and accepts each valid one', () => {
    drift(`${ORIGINAL}added\n`);
    expect(() => repin(ctx, { row: ROW, cls: 'cosmetic', reason: 'x', priorBytes: prior() })).toThrow(/not allowed/);
    for (const cls of ['header', 'framing', 'superseding']) {
      const r = repin(ctx, { row: ROW, cls, reason: `why ${cls}`, priorBytes: prior() });
      expect(r).toMatchObject({ kind: 'repin', repins: ROW, repin_class: cls, old_sha256: sha(ORIGINAL), live_sha256: sha(`${ORIGINAL}added\n`) });
      expect(r.review).toBe(cls === 'superseding' ? 'chief' : undefined);
    }
  });

  it('appends a chain row and never rewrites an earlier row', () => {
    drift(`${ORIGINAL}added\n`);
    const before = ops();
    repin(ctx, { row: ROW, cls: 'framing', reason: 'label added', priorBytes: prior() });
    const after = ops();
    expect(after.startsWith(before)).toBe(true);
    expect(after.length).toBeGreaterThan(before.length);
    const chain = readChain(join(ctx.dir, 'operator.jsonl'), loadKey(ctx.keyPath));
    expect(chain.bad).toEqual([]);
    expect(JSON.parse(before.trim().split('\n').at(-1) as string).decision_sha256).toBe(sha(ORIGINAL));
  });
});

describe('pin-check', () => {
  it('resolves a drifted live file through the archive and prints PIN NUMBER', () => {
    drift(`${ORIGINAL}added\n`);
    const r = pinCheck(ctx);
    expect(r.ok).toBe(true);
    expect(r.lines).toContain(`PIN ${ROW} ok archive`);
    expect(r.lines).toContain('PIN NUMBER 7 resolves=verbatim-decision-7-go.txt');
  });

  it('catches an rm of the live file (number resolves=none) and of the archive too', () => {
    chmodSync(live, 0o644);
    rmSync(live);
    const r = pinCheck(ctx);
    expect(r.ok).toBe(false);
    expect(r.lines).toContain('PIN NUMBER 7 resolves=none');
    const arch = join(root, 'specs', 'decisions', 'pinned', `${sha(ORIGINAL)}.txt`);
    rmSync(arch);
    expect(pinCheck(ctx).lines.some((l) => l.startsWith(`PIN ${ROW} MISSING`))).toBe(true);
  });

  it('catches a rewrite of the live file when no archive exists, and a tampered archive', () => {
    const arch = join(root, 'specs', 'decisions', 'pinned', `${sha(ORIGINAL)}.txt`);
    chmodSync(arch, 0o644);
    writeFileSync(arch, 'tampered');
    expect(pinCheck(ctx).lines.some((l) => l.startsWith(`PIN ${ROW} TAMPERED`))).toBe(true);
    rmSync(arch);
    drift('rewritten');
    const r = pinCheck(ctx);
    expect(r.ok).toBe(false);
    expect(r.lines.some((l) => l.startsWith(`PIN ${ROW} DRIFT`))).toBe(true);
    expect(existsSync(arch)).toBe(false);
  });

  it('flags a number reassigned to a different file after the pinned one is removed', () => {
    chmodSync(live, 0o644);
    rmSync(live);
    writeFileSync(join(root, 'specs', 'decisions', 'verbatim-decision-7-other.txt'), 'other');
    const r = pinCheck(ctx);
    expect(r.ok).toBe(false);
    expect(r.lines.find((l) => l.startsWith('PIN NUMBER 7'))).toMatch(/reassigned/);
  });

  it('flags a number collision: the pinned file keeps the number, the newcomer takes next-id', () => {
    writeFileSync(join(root, 'specs', 'decisions', 'verbatim-decision-7-newcomer.txt'), 'new');
    const r = pinCheck(ctx);
    expect(r.ok).toBe(false);
    expect(r.lines.find((l) => l.startsWith('PIN NUMBER 7'))).toMatch(/resolves=2 files \(pinned keeps the number: verbatim-decision-7-go\.txt; newcomer takes rulings-in-force\.sh next-id: verbatim-decision-7-newcomer\.txt\)/);
  });
});
