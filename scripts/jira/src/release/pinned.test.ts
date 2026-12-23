// Promise: a decision file pinned inside a capped-carry proof is archived read-only when the row is written and pin-check catches its drift or removal.
import { describe, it, expect, beforeEach, afterEach } from 'vitest';
import { chmodSync, existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, statSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { createHash } from 'node:crypto';
import { declare, type Ctx, type JiraPort } from './engine.js';
import { appendOperator, locked } from './engine-core.js';
import { cappedDecisionPins } from './pin-seal.js';
import { pinCheck } from './pin-repin.js';
import type { OperatorRow } from './types.js';

const sha = (b: string) => createHash('sha256').update(b).digest('hex');
const BODY = 'the operator ruled on the capped carry\n';

let root: string;
let ctx: Ctx;
let decision: string;
let proof: object;

const append = (row: Partial<OperatorRow>) => locked(ctx, (l) => appendOperator(ctx, l.k, { kind: 'spec', decision: null, ...row } as Omit<OperatorRow, 'id' | 'ts'>));

beforeEach(() => {
  root = mkdtempSync(join(tmpdir(), 'pinned-sites-'));
  ctx = {
    release: 'R1', dir: join(root, 'release', 'R1'), keyPath: join(root, 'keys', 'R1.key'), env: {},
    now: () => new Date('2026-12-08T10:00:00.000Z'), jira: {} as JiraPort, mirrorRoot: null,
  };
  mkdirSync(join(root, 'specs', 'decisions'), { recursive: true });
  decision = join(root, 'specs', 'decisions', 'verbatim-decision-985-two-resets.txt');
  writeFileSync(decision, BODY);
  declare(ctx, { project: 'HIMMEL', versions: ['v1'], decision: '106', verbatim: 'R = v1', mode: 'observe' });
  proof = { pins: [{ role: 'artifact', path: join(root, 'spec.md'), sha256: sha('spec') }, { role: 'decision', path: decision, sha256: sha(BODY), mtime_ms: 1 }] };
});

afterEach(() => {
  rmSync(root, { recursive: true, force: true });
});

describe('capped-carry decision pins', () => {
  it('lists only the role: decision file pins of a proof', () => {
    expect(cappedDecisionPins({ capped_carry: proof as OperatorRow['capped_carry'] })).toEqual([{ role: 'decision', path: decision, sha256: sha(BODY), mtime_ms: 1 }]);
    expect(cappedDecisionPins({})).toEqual([]);
  });

  it('archives the pinned decision at 0444 and makes the live file read-only when the row is appended', () => {
    append({ capped_carry: proof as OperatorRow['capped_carry'] });
    const arch = join(root, 'specs', 'decisions', 'pinned', `${sha(BODY)}.txt`);
    expect(readFileSync(arch, 'utf8')).toBe(BODY);
    expect(statSync(arch).mode & 0o777).toBe(0o444);
    expect(statSync(decision).mode & 0o777).toBe(0o444);
  });

  it('refuses to append a row whose decision pin no longer matches the file', () => {
    writeFileSync(decision, 'changed before the row was written\n');
    expect(() => append({ capped_carry: proof as OperatorRow['capped_carry'] })).toThrow(/changed while it was being pinned/);
  });

  it('pin-check passes an intact site, then catches a rewrite and an rm of the live file', () => {
    const row = append({ capped_carry: proof as OperatorRow['capped_carry'] });
    const site = `PIN ${row.id}#verbatim-decision-985-two-resets.txt`;
    const ok = pinCheck(ctx);
    expect(ok.ok).toBe(true);
    expect(ok.lines).toContain(`${site} ok archive+live`);
    expect(ok.lines).toContain('PIN NUMBER 985 resolves=verbatim-decision-985-two-resets.txt');
    chmodSync(decision, 0o644);
    writeFileSync(decision, 'rewritten\n');
    const drift = pinCheck(ctx);
    expect(drift.ok).toBe(false);
    expect(drift.lines.some((l) => l.startsWith(`${site} DRIFT`))).toBe(true);
    rmSync(decision);
    const gone = pinCheck(ctx);
    expect(gone.ok).toBe(false);
    expect(gone.lines.some((l) => l.startsWith(`${site} MISSING`))).toBe(true);
    expect(existsSync(join(root, 'specs', 'decisions', 'pinned', `${sha(BODY)}.txt`))).toBe(true);
  });
});
