// Promise: pin-check rejects drift, tampering, or reassigned decision numbers and repin appends a fenced chain row without rewriting prior pins.
import { describe, it, expect, beforeEach, afterEach } from 'vitest';
import { chmodSync, existsSync, mkdtempSync, mkdirSync, readFileSync, rmSync, statSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { createHash } from 'node:crypto';
import { declare, decisionWords, operatorDecision, type Ctx, type JiraPort } from './engine.js';
import { repin, repinReview, pinCheck, sealPin } from './pin-repin.js';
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
    expect(() => repin(ctx, { row: ROW, cls: 'header', reason: 'x', priorBytes: p })).toThrow(/not the pin/);
  });

  it('does not accept a corrupted archive as proof of the original bytes', () => {
    drift(`${ORIGINAL}added\n`);
    const arch = join(root, 'specs', 'decisions', 'pinned', `${sha(ORIGINAL)}.txt`);
    chmodSync(arch, 0o644);
    writeFileSync(arch, 'corrupt');
    const p = join(root, 'wrong.txt');
    writeFileSync(p, 'something else');
    expect(() => repin(ctx, { row: ROW, cls: 'header', reason: 'x', priorBytes: p })).toThrow(/not the pin/);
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
  it('passes an untouched live file beside its archive', () => {
    const r = pinCheck(ctx);
    expect(r.ok).toBe(true);
    expect(r.lines).toContain(`PIN ${ROW} ok archive+live`);
    expect(r.lines).toContain('PIN NUMBER 7 resolves=verbatim-decision-7-go.txt');
  });

  it('fails a drifted live file beside an intact archive until a repin accounts for it', () => {
    drift(`${ORIGINAL}added\n`);
    const r = pinCheck(ctx);
    expect(r.ok).toBe(false);
    expect(r.lines.find((l) => l.startsWith(`PIN ${ROW} DRIFT`))).toMatch(/archive of .* intact/);
    repin(ctx, { row: ROW, cls: 'framing', reason: 'line added', priorBytes: prior() });
    const after = pinCheck(ctx);
    expect(after.ok).toBe(true);
    expect(after.lines).toContain(`PIN ${ROW} ok archive+live repinned=framing`);
  });

  it('fails again when the live file drifts a second time after its repin', () => {
    drift(`${ORIGINAL}added\n`);
    repin(ctx, { row: ROW, cls: 'framing', reason: 'line added', priorBytes: prior() });
    drift(`${ORIGINAL}added\nand again\n`);
    const r = pinCheck(ctx);
    expect(r.ok).toBe(false);
    expect(r.lines.find((l) => l.startsWith(`PIN ${ROW} DRIFT`))).toMatch(/after its repin/);
  });

  it('flags an rm beside an intact archive as MISSING', () => {
    chmodSync(live, 0o644);
    rmSync(live);
    const r = pinCheck(ctx);
    expect(r.ok).toBe(false);
    expect(r.lines.find((l) => l.startsWith(`PIN ${ROW} MISSING`))).toMatch(/archive of .* intact/);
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

  it('flags an unrecorded number collision and points at the renumber record, not a file rename', () => {
    writeFileSync(join(root, 'specs', 'decisions', 'verbatim-decision-7-newcomer.txt'), 'new');
    const r = pinCheck(ctx);
    expect(r.ok).toBe(false);
    const line = r.lines.find((l) => l.startsWith('PIN NUMBER 7')) as string;
    expect(line).toMatch(/resolves=2 files \(pinned: verbatim-decision-7-go\.txt; newcomers: verbatim-decision-7-newcomer\.txt\)/);
    expect(line).toContain('unrecorded collision — record the renumber via rulings-in-force.sh renumber in specs/decisions/renumbered.jsonl (do not rename decision files)');
    expect(line).not.toContain('next-id');
  });
});

describe('write-time sealing', () => {
  it('decisionWords on its own creates no archive and leaves the live file writable', () => {
    const other = join(root, 'specs', 'decisions', 'verbatim-decision-8-other.txt');
    writeFileSync(other, 'the operator said yes to this\n');
    decisionWords(ctx, '8', 'the operator said yes to this');
    expect(existsSync(join(root, 'specs', 'decisions', 'pinned', `${sha('the operator said yes to this\n')}.txt`))).toBe(false);
    expect(statSync(other).mode & 0o777).toBe(0o644);
  });

  it('tightens an existing archive left at 0644 and never rewrites its bytes', () => {
    const arch = join(root, 'specs', 'decisions', 'pinned', `${sha(ORIGINAL)}.txt`);
    chmodSync(arch, 0o644);
    sealPin(ctx, live, sha(ORIGINAL));
    expect(statSync(arch).mode & 0o777).toBe(0o444);
    expect(readFileSync(arch, 'utf8')).toBe(ORIGINAL);
  });
});

describe('repin strictness', () => {
  it('refuses prior bytes that do not hash to the pin even though an intact archive exists', () => {
    drift(`${ORIGINAL}added\n`);
    const p = join(root, 'wrong.txt');
    writeFileSync(p, 'something else');
    expect(() => repin(ctx, { row: ROW, cls: 'framing', reason: 'x', priorBytes: p })).toThrow(/not the pin/);
  });

  it('refuses an empty reason and a missing live file with no recorded renumber', () => {
    drift(`${ORIGINAL}added\n`);
    expect(() => repin(ctx, { row: ROW, cls: 'framing', reason: '  ', priorBytes: prior() })).toThrow(/--reason/);
    rmSync(live);
    expect(() => repin(ctx, { row: ROW, cls: 'framing', reason: 'x', priorBytes: prior() })).toThrow(/is missing/);
  });

  it('refuses header and framing when a body line was extended or its framing label rewritten, but accepts superseding', () => {
    for (const text of ['header\nthe operator said go and more\n', 'header\nVerbatim: the operator said go\n']) {
      drift(text);
      for (const cls of ['header', 'framing']) {
        expect(() => repin(ctx, { row: ROW, cls, reason: 'x', priorBytes: prior() })).toThrow(/superseding/);
      }
    }
    drift('header\nthe operator said go and more\n');
    expect(repin(ctx, { row: ROW, cls: 'superseding', reason: 'wording extended', priorBytes: prior() })).toMatchObject({ review: 'chief' });
  });

  it('refuses header and framing when the row\'s verbatim words are gone from the live file', () => {
    drift('header\nsomething else entirely\n');
    expect(() => repin(ctx, { row: ROW, cls: 'framing', reason: 'x', priorBytes: prior() })).toThrow(/superseding/);
  });

  it('lets only header rewrite a "Decision <n>" heading on line 1', () => {
    const f = join(root, 'specs', 'decisions', 'verbatim-decision-9-head.txt');
    writeFileSync(f, 'Decision 9, original heading\nthe operator said go now please\n');
    const row = operatorDecision(ctx, {
      decision: '9', keys: ['K-2'], op: 'none', from_v: null, to_v: null, verbatim: 'the operator said go now please', ...decisionWords(ctx, '9', 'the operator said go now please'),
    });
    const p = join(root, 'prior9.txt');
    writeFileSync(p, 'Decision 9, original heading\nthe operator said go now please\n');
    chmodSync(f, 0o644);
    writeFileSync(f, 'Decision 9 (renumbered from 3), new heading\nthe operator said go now please\n');
    expect(() => repin(ctx, { row: row.id, cls: 'framing', reason: 'x', priorBytes: p })).toThrow(/superseding/);
    expect(repin(ctx, { row: row.id, cls: 'header', reason: 'heading renumbered', priorBytes: p })).toMatchObject({ repin_class: 'header' });
  });
});

describe('superseding review', () => {
  it('fails pin-check on an unreviewed superseding repin and passes once repin-review is appended', () => {
    drift('header\nthe operator said go and more\n');
    const rp = repin(ctx, { row: ROW, cls: 'superseding', reason: 'wording extended', priorBytes: prior() });
    const pending = pinCheck(ctx);
    expect(pending.ok).toBe(false);
    expect(pending.lines).toContain(`PIN REVIEW ${rp.id} pending chief review`);
    const rv = repinReview(ctx, { row: rp.id, note: 'wording extended, same decision' });
    expect(rv).toMatchObject({ kind: 'repin-review', reviews: rp.id, reviewed_by: 'chief' });
    const done = pinCheck(ctx);
    expect(done.ok).toBe(true);
    expect(done.lines.some((l) => l.startsWith('PIN REVIEW'))).toBe(false);
    expect(done.lines).toContain(`PIN ${ROW} ok archive+live repinned=superseding`);
    expect(() => repinReview(ctx, { row: rp.id, note: 'again' })).toThrow(/already reviewed/);
  });

  it('refuses a review of a row that is not a superseding repin, and an empty note', () => {
    expect(() => repinReview(ctx, { row: ROW, note: 'x' })).toThrow(/not a verified superseding repin/);
    expect(() => repinReview(ctx, { row: ROW, note: ' ' })).toThrow(/--note/);
  });
});

describe('recorded renumbers (read-only, no file renames)', () => {
  const decisionsDir = () => join(root, 'specs', 'decisions');
  const target = () => join(decisionsDir(), 'verbatim-decision-70-go.txt');
  const rulings = (...rows: object[]) => writeFileSync(join(decisionsDir(), 'rulings-in-force.jsonl'), `${rows.map((r) => JSON.stringify(r)).join('\n')}\n`);
  const moved = { id: 70, line: 'the go decision (renumbered from 7)', path: 'specs/decisions/verbatim-decision-70-go.txt' };

  it('follows a rulings-in-force renumber for a pinned file that is gone: repin records the target, pin-check passes', () => {
    chmodSync(live, 0o644);
    rmSync(live);
    writeFileSync(target(), `${ORIGINAL}added\n`);
    rulings(moved, { ...moved, kind: 'rule' });
    const before = pinCheck(ctx);
    expect(before.ok).toBe(false);
    expect(before.lines.find((l) => l.startsWith(`PIN ${ROW} DRIFT`))).toBeDefined();
    expect(before.lines).toContain('PIN NUMBER 7 resolves=verbatim-decision-70-go.txt (renumbered from 7)');
    const r = repin(ctx, { row: ROW, cls: 'framing', reason: 'renumbered and line added', priorBytes: prior() });
    expect(r).toMatchObject({ decision_file: 'specs/decisions/verbatim-decision-70-go.txt', live_sha256: sha(`${ORIGINAL}added\n`) });
    const after = pinCheck(ctx);
    expect(after.ok).toBe(true);
    expect(after.lines).toContain(`PIN ${ROW} ok archive+live repinned=framing`);
    expect(existsSync(live)).toBe(false);
  });

  it('keeps checking the row\'s own file when it is on disk, and follows a renumbered.jsonl record for the number only', () => {
    writeFileSync(target(), 'the renumbered file');
    writeFileSync(join(decisionsDir(), 'verbatim-decision-7-newcomer.txt'), 'new');
    writeFileSync(join(decisionsDir(), 'renumbered.jsonl'), `${JSON.stringify({ from: 7, file: 'verbatim-decision-7-go.txt', sha256: sha(ORIGINAL), to: 70, date: '2026-11-28' })}\n`);
    const r = pinCheck(ctx);
    expect(r.ok).toBe(true);
    expect(r.lines).toContain(`PIN ${ROW} ok archive+live`);
    expect(r.lines).toContain('PIN NUMBER 7 resolves=verbatim-decision-70-go.txt (renumbered from 7)');
  });

  it('fails closed when one number is renumbered to two different files', () => {
    writeFileSync(target(), 'x');
    rulings(moved, { id: 71, line: 'other (renumbered from 7)', path: 'specs/decisions/verbatim-decision-71-other.txt' });
    const r = pinCheck(ctx);
    expect(r.ok).toBe(false);
    expect(r.lines.some((l) => l.startsWith('PIN RENUMBER 7 conflicting targets'))).toBe(true);
  });

  it('does not read two ledgers that agree on the same mapping as a conflict, and ignores a conflict no pin references', () => {
    writeFileSync(join(decisionsDir(), 'renumbered.jsonl'), `${JSON.stringify({ from: 7, file: 'verbatim-decision-7-go.txt', sha256: sha(ORIGINAL), to: 70, date: '2026-11-28' })}\n`);
    rulings(moved, { id: 90, line: 'unrelated (renumbered from 55)', path: 'specs/decisions/verbatim-decision-90-a.txt' }, { id: 91, line: 'unrelated (renumbered from 55)', path: 'specs/decisions/verbatim-decision-91-b.txt' });
    const r = pinCheck(ctx);
    expect(r.lines.some((l) => l.startsWith('PIN RENUMBER'))).toBe(false);
    expect(r.lines.find((l) => l.startsWith('PIN NUMBER 7'))).toMatch(/resolves=none \(renumbered to verbatim-decision-70-go\.txt, which is missing/);
  });

  it('passes when both ledgers agree on an existing target and an unrelated renumber conflicts', () => {
    writeFileSync(target(), 'the renumbered file');
    writeFileSync(join(decisionsDir(), 'renumbered.jsonl'), `${JSON.stringify({ from: 7, file: 'verbatim-decision-7-go.txt', sha256: sha(ORIGINAL), to: 70, date: '2026-11-28' })}\n`);
    rulings(moved, { id: 90, line: 'unrelated (renumbered from 55)', path: 'specs/decisions/verbatim-decision-90-a.txt' }, { id: 91, line: 'unrelated (renumbered from 55)', path: 'specs/decisions/verbatim-decision-91-b.txt' });
    const r = pinCheck(ctx);
    expect(r.ok).toBe(true);
    expect(r.lines).toContain('PIN NUMBER 7 resolves=verbatim-decision-70-go.txt (renumbered from 7)');
  });

  it('fails closed when the two ledgers name different files for one pinned number', () => {
    writeFileSync(target(), 'x');
    writeFileSync(join(decisionsDir(), 'renumbered.jsonl'), `${JSON.stringify({ from: 7, file: 'verbatim-decision-7-go.txt', sha256: sha(ORIGINAL), to: 70, date: '2026-11-28' })}\n`);
    rulings({ ...moved, path: 'specs/decisions/verbatim-decision-70-other.txt' });
    const r = pinCheck(ctx);
    expect(r.ok).toBe(false);
    expect(r.lines.some((l) => l.startsWith('PIN RENUMBER 7 conflicting targets'))).toBe(true);
  });

  it('fails closed when the two ledgers give one file two different destination numbers', () => {
    writeFileSync(target(), 'x');
    writeFileSync(join(decisionsDir(), 'renumbered.jsonl'), `${JSON.stringify({ from: 7, file: 'verbatim-decision-7-go.txt', sha256: sha(ORIGINAL), to: 70, date: '2026-11-28' })}\n`);
    rulings({ ...moved, id: 71 });
    const r = pinCheck(ctx);
    expect(r.ok).toBe(false);
    expect(r.lines.some((l) => l.startsWith('PIN RENUMBER 7 conflicting targets'))).toBe(true);
  });

  it('fails the number check when a renumbered.jsonl record names a target that is not on disk', () => {
    writeFileSync(join(decisionsDir(), 'renumbered.jsonl'), `${JSON.stringify({ from: 7, file: 'verbatim-decision-7-go.txt', sha256: sha(ORIGINAL), to: 70, date: '2026-11-28' })}\n`);
    const r = pinCheck(ctx);
    expect(r.ok).toBe(false);
    expect(r.lines.find((l) => l.startsWith('PIN NUMBER 7'))).toMatch(/resolves=none \(renumbered to verbatim-decision-70-\*, which is missing/);
  });

  it('fails the number check when the renumber target shares its number with another file', () => {
    writeFileSync(target(), 'x');
    writeFileSync(join(decisionsDir(), 'verbatim-decision-70-intruder.txt'), 'y');
    rulings(moved);
    const r = pinCheck(ctx);
    expect(r.ok).toBe(false);
    expect(r.lines.find((l) => l.startsWith('PIN NUMBER 7'))).toMatch(/shares number 70 with verbatim-decision-70-intruder\.txt/);
  });

  it('fails the number check when the renumber target is not on disk', () => {
    rulings(moved);
    const r = pinCheck(ctx);
    expect(r.ok).toBe(false);
    expect(r.lines.find((l) => l.startsWith('PIN NUMBER 7'))).toMatch(/resolves=none/);
  });
});
