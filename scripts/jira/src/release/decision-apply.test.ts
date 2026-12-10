// Promise: a recorded placement decision stops reaching Jira or stops saying why it did not
import { describe, it, expect, beforeEach, afterEach, vi } from 'vitest';
import { existsSync, mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import {
  apply, claim, declare, leaseAcquire, leaseRelease, operatorDecision, readMirror, request, rule, state, type Ctx, type Decision, type Judge,
} from './engine.js';
import { doorDecide, doorJudge } from './door.js';
import { applyDecision, type ApplyOptions } from './decision-apply.js';
import { decisionStatus } from './decision-drift.js';
import { loadOrThrow, readLease } from './engine-core.js';
import { loadKey, readChain } from './ledger.js';
import * as rmRunModule from './rm-run.js';
import { terminalOf } from './reducer.js';
import type { DoorJiraPort } from './rule-apply.js';
import type { EventRow, OperatorRow, RequestRow, RulingRow } from './types.js';

vi.mock('./rm-run.js', async (orig) => {
  const m = await orig<typeof import('./rm-run.js')>();
  return { ...m, rmRun: vi.fn(m.rmRun) };
});
const realRmRun = await vi.importActual<typeof import('./rm-run.js')>('./rm-run.js').then((m) => m.rmRun);

class FakeJira implements DoorJiraPort {
  fv = new Map<string, string[]>();
  failPut = new Set<string>();
  unreadable = new Set<string>();
  swallow = false;
  calls = 0;
  comments = new Map<string, Array<{ id: string; body: string }>>();
  async issue() { return null; }
  async newestFixVersionEntry() { return { id: 'create', ts: '' }; }
  async labels() { return []; }
  async removeLabels() {}
  async addLabels() {}
  async fixVersions(key: string) {
    this.calls++;
    if (this.unreadable.has(key)) throw new Error('jira is down');
    return [...(this.fv.get(key) ?? [])];
  }
  async setFixVersion(key: string, op: 'add' | 'remove', v: string) {
    this.calls++;
    if (this.failPut.has(key)) throw new Error(`PUT /issue/${key} answered 500 boom`);
    if (this.swallow) return;
    const cur = this.fv.get(key) ?? [];
    this.fv.set(key, op === 'add' ? [...new Set([...cur, v])] : cur.filter((x) => x !== v));
  }
  async findComment(key: string, marker: string) {
    return this.comments.get(key)?.find((c) => c.body.includes(marker))?.id ?? null;
  }
  async addComment(key: string, body: string) {
    const id = String(1000 + [...this.comments.values()].flat().length);
    this.comments.set(key, [...(this.comments.get(key) ?? []), { id, body }]);
    return id;
  }
}

let root: string;
let jira: FakeJira;
let clock: number;
let saved: string | undefined;
const DOC = '/abs/rm-doc.md';
const OTHER = '/abs/other-owner.md';
const KEYS = Array.from({ length: 12 }, (_, i) => `K-${i + 1}`);
const BASE = Date.parse('2026-10-21T10:00:00.000Z');
const rmEnvOf = (doc: string) => ({ HIMMEL_RELEASE_MANAGER: '1', HIMMEL_CONSOLE_LEG: '1', HIMMEL_RM_DOC: doc, HIMMEL_RM_RELEASE: 'R1' });
const rmEnv = rmEnvOf(DOC);

const at = (env: Record<string, string> = {}, extra: Partial<Ctx> = {}): Ctx => {
  clock += 60_000;
  const d = new Date(BASE + clock);
  return { release: 'R1', dir: join(root, 'release', 'R1'), keyPath: join(root, 'keys', 'R1.key'), env, now: () => d, jira, mirrorRoot: join(root, 'mirror'), ...extra };
};

function mirror(status: Record<string, string> = {}) {
  const dir = join(root, 'mirror');
  mkdirSync(dir, { recursive: true });
  writeFileSync(join(dir, '.cursor.json'), JSON.stringify({ lastSync: '2026-10-21T09:00:00.000Z', total: KEYS.length }));
  for (const key of KEYS) {
    const done = status[key];
    writeFileSync(join(dir, `${key}.md`), [
      '---', `key: "${key}"`, 'type: "Task"', `status: "${done ?? 'To Do'}"`, ...(done ? ['statusCategory: "Done"'] : []),
      'priority: "Medium"', 'sector: "Planning & tracking"', `fixVersions: ${JSON.stringify(jira.fv.get(key) ?? [])}`,
      `resolution: ${done ? '"Done"' : 'null'}`, 'links:', '  blocks: []', '  blocked_by: []', '  relates: []', '---', '', `# ${key}`, '',
    ].join('\n'));
  }
}

const decide = (keys: string[], op: string, from_v: string | null, to_v: string | null, n = String(clock + 1)): OperatorRow =>
  operatorDecision(at(), { decision: n, keys, op, from_v, to_v, verbatim: 'x' });

const dir = () => join(root, 'release', 'R1');
const rows = <T,>(file: string): T[] => {
  const p = join(dir(), `${file}.jsonl`);
  return existsSync(p) ? readChain<T>(p, loadKey(join(root, 'keys', 'R1.key'))).verified : [];
};
const requestsOn = (key: string): RequestRow[] => {
  const m = new Map<string, RequestRow>();
  for (const r of rows<RequestRow>('requests')) if (r.key === key) m.set(r.req, r);
  return [...m.values()];
};
const reqRowsOf = (key: string) => rows<RequestRow>('requests').filter((r) => r.key === key);
const rulingsOn = (key: string): RulingRow[] => {
  const m = new Map<string, RulingRow>();
  for (const r of rows<RulingRow>('rulings')) if (r.key === key) m.set(r.id, r);
  return [...m.values()];
};
const operatorCount = () => rows<OperatorRow>('operator').length;
const epoch = () => readLease(at(), loadKey(join(root, 'keys', 'R1.key'))).epoch;
const heldNow = (k: string) => [...(jira.fv.get(k) ?? [])];
const unmatched = () => decisionStatus(loadOrThrow(at()), heldNow, () => null).filter((r) => r.landed !== true).map((r) => r.key);

const holdLease = (doc = OTHER) => leaseAcquire(at(rmEnvOf(doc)), { expectEpoch: epoch(), doc, session: 'other' });
const dropLease = (doc = OTHER) => leaseRelease(at(rmEnvOf(doc)));

const run = (oId: string, o: ApplyOptions & { judge?: Judge } = {}) => {
  const { judge, ...rest } = o;
  return applyDecision(at(), oId, judge ?? doorJudge, { leaseWaitMs: 200, pollMs: 10, ...rest });
};
const line = (pattern: string) => expect.stringMatching(new RegExp(pattern));

async function ruleUnder(o: OperatorRow, key: string, finish: 'intent' | 'applied' | 'receipted', o2: { kind?: 'rm' | 'operator'; op?: RulingRow['op']; verb?: 'INTAKE' | 'REVERSION'; outcome?: string } = {}): Promise<RulingRow> {
  const op = o2.op ?? { kind: o.op as 'add', from_v: o.from_v ?? null, to_v: o.to_v ?? null };
  const verb = o2.verb ?? (op.kind === 'add' && op.from_v === null ? 'INTAKE' : 'REVERSION');
  const q = request(at(), { verb, key, from_v: op.from_v, to_v: op.to_v, why: 'w', evidence: {}, from: 'console' });
  leaseAcquire(at(rmEnv), { expectEpoch: epoch(), doc: DOC, session: 'setup' });
  claim(at(rmEnv));
  const r = rule(at(rmEnv), {
    req: q.req, outcome: o2.outcome ?? (verb === 'INTAKE' ? 'ADMIT' : 'MOVE'), op, sector: 'Planning & tracking', ground: 'g', reason: 'r', supersedes: [],
    authority: (o2.kind ?? 'operator') === 'operator' ? { kind: 'operator', ref: o.id } : { kind: 'rm', ref: null },
  });
  if (finish !== 'intent') {
    try {
      await apply(at(rmEnv), r.id);
    } catch (err) {
      if (finish !== 'applied') throw err;
    }
  }
  leaseRelease(at(rmEnv));
  return r;
}

const voidWithRoute = async (key: string, move: OperatorRow, id: string): Promise<void> => {
  await ruleUnder(move, key, 'intent', { kind: 'rm', verb: 'REVERSION' });
  jira.fv.set(key, ['v1', 'v2']);
  leaseAcquire(at(rmEnv), { expectEpoch: epoch(), doc: DOC, session: 'repair' });
  await apply(at(rmEnv), id);
  leaseRelease(at(rmEnv));
};

beforeEach(() => {
  root = mkdtempSync(join(tmpdir(), 'decision-apply-'));
  jira = new FakeJira();
  clock = 0;
  saved = process.env.HIMMEL_ADMISSIONS_LEDGER;
  process.env.HIMMEL_ADMISSIONS_LEDGER = join(root, 'admissions-ledger.jsonl');
  declare(at(), { project: 'ACME', versions: ['v1', 'v2'], decision: '106', verbatim: 'R = v1 + v2', mode: 'observe' });
  vi.mocked(rmRunModule.rmRun).mockClear();
  mirror();
});

afterEach(() => {
  if (saved === undefined) delete process.env.HIMMEL_ADMISSIONS_LEDGER;
  else process.env.HIMMEL_ADMISSIONS_LEDGER = saved;
  rmSync(root, { recursive: true, force: true });
});

describe('step 1 classifies and files', () => {
  it('A9 a decision a newer one superseded prints SUPERSEDED, files nothing, takes no lease and runs nothing', async () => {
    const old = decide(['K-4'], 'add', null, 'v1', '1');
    const newer = decide(['K-4'], 'add', null, 'v2', '2');
    const got = await run(old.id);
    expect(got.lines).toEqual([`SUPERSEDED ${old.id} K-4 by ${newer.id}`]);
    expect(got.unapplied).toEqual([]);
    expect(rows<RequestRow>('requests')).toEqual([]);
    expect(epoch()).toBe(0);
    expect(vi.mocked(rmRunModule.rmRun)).not.toHaveBeenCalled();
  });

  it('A9 a decision a later ruling under another authority ended prints SKIPPED ended by, and files nothing', async () => {
    const o = decide(['K-6'], 'add', null, 'v1');
    const ended = await ruleUnder(o, 'K-6', 'receipted', { kind: 'rm' });
    const before = rows<RequestRow>('requests').length;
    const got = await run(o.id);
    expect(got.lines).toEqual([`SKIPPED ${o.id} K-6 ended by ${ended.id}`]);
    expect(got.unapplied).toEqual([]);
    expect(rows<RequestRow>('requests').length).toBe(before);
    expect(vi.mocked(rmRunModule.rmRun)).not.toHaveBeenCalled();
  });

  it('A9 a keep row prints no placement and calls no Jira', async () => {
    const keep = operatorDecision(at(), { decision: '9', keys: ['K-7'], op: 'keep', from_v: 'v1', to_v: 'v1', verbatim: 'x' });
    const calls = jira.calls;
    expect(await run(keep.id, { justRecorded: true })).toEqual({ lines: [`SKIPPED ${keep.id} no placement`], unapplied: [], hints: [] });
    expect(jira.calls).toBe(calls);
    expect(epoch()).toBe(0);
  });

  it('A14 a void ruling with a repair route and Jira not landed is blocked and files nothing', async () => {
    const move = decide(['K-5'], 'move', 'v2', 'v1');
    await voidWithRoute('K-5', move, 'R-R1-0001');
    expect(rulingsOn('K-5')[0].phase).toBe('void');
    const before = rows<RequestRow>('requests').length;
    const got = await run(move.id);
    expect(got.lines).toEqual([line(`^UNAPPLIED ${move.id} K-5 blocked: jira release request R1 --verb REVERSION --key K-5`)]);
    expect(rows<RequestRow>('requests').length).toBe(before);
    expect(vi.mocked(rmRunModule.rmRun)).not.toHaveBeenCalled();
    expect(got.hints).toEqual([`fix the cause, then jira release decision-apply R1 ${move.id}; jira release drift R1 lists it`]);
  });

  it('A17 a receipted ruling whose Jira moved is UNAPPLIED moved, files nothing, and the hint is a new decision', async () => {
    const o = decide(['K-8'], 'add', null, 'v1');
    await ruleUnder(o, 'K-8', 'receipted');
    jira.fv.set('K-8', []);
    const before = rows<RequestRow>('requests').length;
    const got = await run(o.id);
    expect(got.lines).toEqual([`UNAPPLIED ${o.id} K-8 moved: R-R1-0001 of this decision stands, Jira moved since`]);
    expect(got.unapplied).toHaveLength(1);
    expect(got.hints).toEqual(['record a new decision for K-8; jira release drift R1 lists it']);
    expect(rows<RequestRow>('requests').length).toBe(before);
    expect(vi.mocked(rmRunModule.rmRun)).not.toHaveBeenCalled();
  });

  it('a ruling receipted between the live read and the lock is APPLIED, not moved', async () => {
    const o = decide(['K-8'], 'add', null, 'v1');
    await ruleUnder(o, 'K-8', 'receipted');
    vi.spyOn(jira, 'fixVersions').mockResolvedValueOnce([]);
    const got = await run(o.id);
    expect(got.lines).toEqual([`APPLIED ${o.id} K-8 R-R1-0001`]);
    expect(got.unapplied).toEqual([]);
    expect(got.hints).toEqual([]);
  });

  it('a moved read that cannot be confirmed by the second read is UNAPPLIED jira unreadable, not moved', async () => {
    const o = decide(['K-8'], 'add', null, 'v1');
    await ruleUnder(o, 'K-8', 'receipted');
    vi.spyOn(jira, 'fixVersions').mockResolvedValueOnce([]).mockRejectedValueOnce(new Error('jira is down'));
    const got = await run(o.id);
    expect(got.lines).toEqual([`UNAPPLIED ${o.id} K-8 jira unreadable: jira is down`]);
    expect(got.hints).toEqual([`fix the cause, then jira release decision-apply R1 ${o.id}; jira release drift R1 lists it`]);
  });

  it('A19 a version outside the release is UNAPPLIED for a fresh row and SKIPPED for decision-apply', async () => {
    const o = decide(['K-11'], 'add', null, 'v1.1.33');
    const fresh = await run(o.id, { justRecorded: true });
    expect(fresh.lines).toEqual([`UNAPPLIED ${o.id} K-11 v1.1.33 is not a version of R1`]);
    expect(fresh.hints).toEqual(['record a new decision for K-11; jira release drift R1 lists it']);
    expect((await run(o.id)).lines).toEqual([`SKIPPED ${o.id} K-11 outside R1`]);
    expect(rows<RequestRow>('requests')).toEqual([]);
  });

  it('a key whose Jira cannot be read is UNAPPLIED jira unreadable and files nothing', async () => {
    const o = decide(['K-8'], 'add', null, 'v1');
    jira.unreadable.add('K-8');
    const got = await run(o.id);
    expect(got.lines).toEqual([`UNAPPLIED ${o.id} K-8 jira unreadable: jira is down`]);
    expect(rows<RequestRow>('requests')).toEqual([]);
  });

  it('A4 the WILL line comes before each filing, one request per key, and a second run files no second request', async () => {
    const o = decide(['K-1', 'K-2'], 'add', null, 'v1');
    jira.fv.set('K-2', ['v2']);
    const will: string[] = [];
    holdLease();
    const first = await run(o.id, { onWill: (l) => will.push(l), leaseWaitMs: 30 });
    expect(will).toEqual([`WILL ${o.id} K-1 jira=none → add backlog→v1`, `WILL ${o.id} K-2 jira=v2 → add backlog→v1`]);
    expect(first.unapplied).toHaveLength(2);
    expect(requestsOn('K-1')).toHaveLength(1);
    expect(requestsOn('K-2')).toHaveLength(1);
    await run(o.id, { leaseWaitMs: 30 });
    expect(requestsOn('K-1')).toHaveLength(1);
    expect(requestsOn('K-2')).toHaveLength(1);
    expect(reqRowsOf('K-1').filter((r) => r.state === 'open')).toHaveLength(1);
  });

  it('I5 the action taken for each kind of status row is the one step 1 gives it', async () => {
    const o = decide(['K-1', 'K-2', 'K-3', 'K-4', 'K-5'], 'add', null, 'v1');
    await ruleUnder(o, 'K-2', 'receipted');
    await ruleUnder(o, 'K-3', 'receipted');
    jira.fv.set('K-3', []);
    jira.unreadable.add('K-4');
    request(at(), { verb: 'INTAKE', key: 'K-5', from_v: null, to_v: 'v1', why: 'w', evidence: {}, from: 'console' });
    holdLease();
    const status = decisionStatus(loadOrThrow(at()), (k) => (jira.unreadable.has(k) ? undefined : heldNow(k)), () => null);
    const expected = (r: (typeof status)[number]): string => {
      if (r.ruling && (r.ruling.phase === 'intent' || r.ruling.phase === 'applied')) return 'join';
      if (r.ruling?.phase === 'receipted' && r.landed === true) return 'APPLIED';
      if (r.ruling?.phase === 'receipted' && r.landed === false) return 'moved';
      if (r.landed === 'unknown') return 'jira unreadable';
      return 'file';
    };
    const will: string[] = [];
    const got = await run(o.id, { onWill: (l) => will.push(l), leaseWaitMs: 20 });
    expect(status.map(expected)).toEqual(['file', 'APPLIED', 'moved', 'jira unreadable', 'file']);
    for (const row of status) {
      const text = got.lines.find((l) => l.includes(` ${row.key} `))!;
      const want = expected(row);
      expect(will.some((w) => w.includes(` ${row.key} `)), row.key).toBe(want === 'file');
      expect(text, row.key).toContain(want === 'file' ? 'lease held by' : want);
    }
    expect(requestsOn('K-5')).toHaveLength(1);
  });
});

describe('steps 2 to 4 run, wait for the lease and report', () => {
  it('A2 a working Jira lands the key, the ruling cites the O-row, and no drift row is left', async () => {
    const o = decide(['K-1'], 'add', null, 'v1');
    const got = await run(o.id, { justRecorded: true });
    expect(got.lines).toEqual([`APPLIED ${o.id} K-1 R-R1-0001`]);
    expect(got.unapplied).toEqual([]);
    expect(jira.fv.get('K-1')).toEqual(['v1']);
    expect(rulingsOn('K-1')[0]).toMatchObject({ phase: 'receipted', authority: { kind: 'operator', ref: o.id } });
    expect(unmatched()).toEqual([]);
  });

  it('A1 a failed write is UNAPPLIED with the write error, the O-row stands, and a later run applies it', async () => {
    const o = decide(['K-1'], 'add', null, 'v1');
    jira.failPut.add('K-1');
    const count = operatorCount();
    const got = await run(o.id, { justRecorded: true });
    expect(got.lines).toEqual([line(`^UNAPPLIED ${o.id} K-1 .*500 boom`)]);
    expect(got.hints).toEqual([`fix the cause, then jira release decision-apply R1 ${o.id}; jira release drift R1 lists it`]);
    expect(operatorCount()).toBe(count);
    expect(unmatched()).toEqual(['K-1']);
    jira.failPut.clear();
    expect((await run(o.id)).lines).toEqual([line(`^APPLIED ${o.id} K-1 R-R1-\\d+$`)]);
    expect(requestsOn('K-1')).toHaveLength(1);
    expect(operatorCount()).toBe(count);
  });

  it.each([
    ['remove', 'v1', null, ['v1'], []],
    ['move', 'v2', 'v1', ['v2'], ['v1']],
  ] as const)('A3 a %s decision lands', async (op, from, to, held, want) => {
    jira.fv.set('K-1', [...held]);
    mirror();
    const o = decide(['K-1'], op, from, to);
    expect((await run(o.id, { justRecorded: true })).lines).toEqual([`APPLIED ${o.id} K-1 R-R1-0001`]);
    expect(jira.fv.get('K-1')).toEqual(want);
  });

  it('A5 a request on another key is never claimed, so its rows and the oldest open age stay', async () => {
    request(at(), { verb: 'INTAKE', key: 'K-9', from_v: null, to_v: 'v1', why: 'w', evidence: {}, from: 'console' });
    leaseAcquire(at(rmEnv), { expectEpoch: 0, doc: DOC, session: 'stale' });
    claim(at(rmEnv));
    leaseRelease(at(rmEnv));
    request(at(), { verb: 'INTAKE', key: 'K-9', from_v: null, to_v: 'v2', why: 'w2', evidence: {}, from: 'console' });
    const before = reqRowsOf('K-9');
    const oldest = state(at()).requests.oldest_open;
    const o = decide(['K-1'], 'add', null, 'v1');
    expect((await run(o.id)).lines).toEqual([line(`^APPLIED ${o.id} K-1 R-R1-0001$`)]);
    expect(reqRowsOf('K-9')).toEqual(before);
    expect(state(at()).requests.oldest_open).toEqual(oldest);
  });

  it('A6 a lease held past the wait leaves every key UNAPPLIED with the owner, and the O-row stands', async () => {
    const o = decide(['K-1', 'K-2'], 'add', null, 'v1');
    holdLease();
    const count = operatorCount();
    const got = await run(o.id, { leaseWaitMs: 40 });
    expect(got.lines).toEqual([`UNAPPLIED ${o.id} K-1 lease held by ${OTHER}`, `UNAPPLIED ${o.id} K-2 lease held by ${OTHER}`]);
    expect(operatorCount()).toBe(count);
    expect(jira.fv.get('K-1')).toBeUndefined();
  });

  it('A6 a lease the owner releases inside the wait is waited out and the key is APPLIED', async () => {
    const o = decide(['K-1'], 'add', null, 'v1');
    holdLease();
    setTimeout(() => dropLease(), 40);
    const got = await run(o.id, { leaseWaitMs: 2000, pollMs: 10 });
    expect(got.lines).toEqual([`APPLIED ${o.id} K-1 R-R1-0001`]);
    expect(vi.mocked(rmRunModule.rmRun).mock.calls.length).toBeGreaterThan(1);
  });

  it('A6 a holder that applies the key itself leaves it APPLIED when the wait ends', async () => {
    const o = decide(['K-1'], 'add', null, 'v1');
    holdLease(OTHER);
    const holder = rmEnvOf(OTHER);
    let held: Promise<unknown> | undefined;
    setTimeout(() => {
      held = (async () => {
        claim(at(holder));
        rule(at(holder), {
          req: requestsOn('K-1')[0].req, outcome: 'ADMIT', op: { kind: 'add', from_v: null, to_v: 'v1' }, sector: 'Planning & tracking', ground: 'g', reason: 'r',
          supersedes: [], authority: { kind: 'operator', ref: o.id },
        });
        await apply(at(holder), 'R-R1-0001');
      })();
    }, 40);
    const got = await run(o.id, { leaseWaitMs: 400, pollMs: 10 });
    await held;
    expect(got.lines).toEqual([`APPLIED ${o.id} K-1 R-R1-0001`]);
  });

  it('A6 any other throw from the run is not retried', async () => {
    const o = decide(['K-1'], 'add', null, 'v1');
    const judge: Judge = async () => { throw new Error('judge is broken'); };
    const got = await run(o.id, { judge, leaseWaitMs: 2000 });
    expect(vi.mocked(rmRunModule.rmRun)).toHaveBeenCalledTimes(1);
    expect(got.lines).toEqual([line(`^UNAPPLIED ${o.id} K-1 .*judge is broken`)]);
  });

  it('A5 a lease seen on an earlier attempt does not hide the error of a later attempt that took it', async () => {
    const o = decide(['K-1'], 'add', null, 'v1');
    vi.mocked(rmRunModule.rmRun)
      .mockImplementationOnce(async () => { throw new Error('release lease: held by other-doc'); })
      .mockImplementationOnce(async () => { throw new Error('judge exploded'); });
    const got = await run(o.id, { leaseWaitMs: 2000, pollMs: 10 });
    expect(vi.mocked(rmRunModule.rmRun)).toHaveBeenCalledTimes(2);
    expect(got.lines[0]).not.toMatch(/lease held/);
    expect(got.lines[0]).toMatch(/the run stopped: judge exploded/);
  });

  it('A8 a key that already holds the version still gets its ruling, so it is a ruled member and not a leak', async () => {
    jira.fv.set('K-3', ['v1']);
    mirror();
    const o = decide(['K-3'], 'add', null, 'v1');
    expect((await run(o.id)).lines).toEqual([`APPLIED ${o.id} K-3 R-R1-0001`]);
    expect(rulingsOn('K-3')[0]).toMatchObject({ phase: 'receipted', readback: 'ok' });
    expect(JSON.stringify(state(at()).leaks)).not.toContain("K-3");
  });

  it('A9 a newer decision recorded while the run is in flight gives a final SUPERSEDED', async () => {
    const o = decide(['K-1'], 'add', null, 'v1', '1');
    let newer = '';
    const judge: Judge = async (input) => {
      newer = decide(['K-1'], 'add', null, 'v2', '2').id;
      return doorJudge(input);
    };
    expect((await run(o.id, { judge })).lines).toEqual([`SUPERSEDED ${o.id} K-1 by ${newer}`]);
  });

  it('A10 two keys, the write fails for one: one APPLIED and one UNAPPLIED with the write error', async () => {
    const o = decide(['K-1', 'K-2'], 'add', null, 'v1');
    jira.failPut.add('K-2');
    const got = await run(o.id);
    expect(got.lines).toEqual([`APPLIED ${o.id} K-1 R-R1-0001`, line(`^UNAPPLIED ${o.id} K-2 .*500 boom`)]);
    expect(got.unapplied).toHaveLength(1);
  });

  it('A10 a run that throws after the failed write still reports the write error, read from its runLines', async () => {
    const o = decide(['K-1'], 'add', null, 'v1');
    jira.failPut.add('K-1');
    vi.mocked(rmRunModule.rmRun).mockImplementationOnce(async (...a) => {
      const lines = await realRmRun(...a);
      throw Object.assign(new Error('the run was stopped'), { runLines: lines });
    });
    expect((await run(o.id)).lines).toEqual([line(`^UNAPPLIED ${o.id} K-1 .*500 boom`)]);
  });

  it('A11 an unfinished ruling on another key is finished by the command, and an own intent from an older epoch is voided and reapplied', async () => {
    const other = decide(['K-9'], 'add', null, 'v1', '1');
    await ruleUnder(other, 'K-9', 'intent');
    jira.fv.set('K-9', ['v1']);
    const o = decide(['K-1'], 'add', null, 'v1', '2');
    await ruleUnder(o, 'K-1', 'intent');
    expect((await run(o.id)).lines).toEqual([line(`^APPLIED ${o.id} K-1 R-R1-\\d+$`)]);
    expect(rulingsOn('K-9')[0].phase).toBe('receipted');
    expect(rulingsOn('K-1').some((r) => r.phase === 'receipted')).toBe(true);
    expect(jira.fv.get('K-1')).toEqual(['v1']);
  });

  it('A14 a void ruling whose repair route is done and Jira landed gets a request and ends APPLIED', async () => {
    const move = decide(['K-5'], 'move', 'v2', 'v1');
    await voidWithRoute('K-5', move, 'R-R1-0001');
    jira.fv.set('K-5', ['v1']);
    mirror();
    expect((await run(move.id)).lines).toEqual([line(`^APPLIED ${move.id} K-5 R-R1-\\d+$`)]);
    expect(rulingsOn('K-5').some((r) => r.phase === 'receipted' && r.authority.ref === move.id)).toBe(true);
  });

  it('A15 a PUT that lands nothing is UNAPPLIED with the mismatch, and the drift row stays', async () => {
    const o = decide(['K-6'], 'add', null, 'v1');
    jira.swallow = true;
    expect((await run(o.id)).lines).toEqual([line(`^UNAPPLIED ${o.id} K-6 .*readback does not match`)]);
    expect(unmatched()).toEqual(['K-6']);
  });

  it('A16 a Done key is ruled and written like an open one', async () => {
    mirror({ 'K-7': 'Done' });
    const o = decide(['K-7'], 'add', null, 'v1');
    expect(terminalOf(readMirror(join(root, 'mirror')).issues?.get('K-7'))).toBe('Done');
    expect((await run(o.id)).lines).toEqual([`APPLIED ${o.id} K-7 R-R1-0001`]);
    expect(jira.fv.get('K-7')).toEqual(['v1']);
    expect(rulingsOn('K-7')[0].authority).toMatchObject({ kind: 'operator', ref: o.id });
  });

  it('A17 after a hand move, a newer decision of the same placement applies the key', async () => {
    const first = decide(['K-8'], 'add', null, 'v1', '1');
    await ruleUnder(first, 'K-8', 'receipted');
    jira.fv.set('K-8', []);
    mirror();
    expect((await run(first.id)).lines[0]).toContain('moved:');
    const next = decide(['K-8'], 'add', null, 'v1', '2');
    expect((await run(next.id)).lines).toEqual([line(`^APPLIED ${next.id} K-8 R-R1-\\d+$`)]);
    expect(jira.fv.get('K-8')).toEqual(['v1']);
  });

  it('A18 a pending request filed later with no pointer is re-pointed to the O-row and the door rules it by the record', async () => {
    const o = decide(['K-10'], 'add', null, 'v1');
    const stray = request(at(), { verb: 'INTAKE', key: 'K-10', from_v: null, to_v: 'v2', why: 'stray', evidence: {}, from: 'console' });
    request(at(), { verb: 'INTAKE', key: 'K-10', from_v: null, to_v: 'v1', why: 'plain', evidence: {}, from: 'console' });
    expect((await run(o.id)).lines).toEqual([line(`^APPLIED ${o.id} K-10 R-R1-\\d+$`)]);
    expect(rulingsOn('K-10').find((r) => r.phase === 'receipted' && r.authority.ref === o.id)).toBeDefined();
    expect(requestsOn('K-10').find((r) => r.req === stray.req)?.state).toBe('open');
    expect(requestsOn('K-10').filter((r) => r.to_v === 'v1')).toHaveLength(1);
  });

  it('A21 a request of another placement that the run rules first ends the decision: UNAPPLIED displaced', async () => {
    const old = decide(['K-12'], 'add', null, 'v2', '1');
    request(at(), { verb: 'INTAKE', key: 'K-12', from_v: null, to_v: 'v2', why: 'other', evidence: { operator_record: old.id }, from: 'console' });
    const o = decide(['K-12'], 'add', null, 'v1', '2');
    const judge: Judge = async (input) => input.requests.map((q): Decision => (q.to_v === 'v2'
      ? { req: q.req, outcome: 'ADMIT', op: 'add', from: null, to: 'v2', sector: 'Planning & tracking', ground: 'g', reason: 'r', supersedes: [] }
      : doorDecide(input, q)));
    const got = await run(o.id, { judge });
    expect(got.lines).toEqual([line(`^UNAPPLIED ${o.id} K-12 displaced by R-R1-\\d+$`)]);
    expect(got.hints).toEqual(['record a new decision for K-12; jira release drift R1 lists it']);
    expect(jira.fv.get('K-12')).toEqual(['v2']);
  });

  it('A22 a Done key the run rules delivered-follows-merge is APPLIED naming that ruling and its authority', async () => {
    jira.fv.set('K-1', ['v2']);
    mirror({ 'K-1': 'Done' });
    const o = decide(['K-1'], 'move', 'v2', 'v1', '5');
    const got = await applyDecision(at({}, { deliveredPr: () => 5 }), o.id, doorJudge, { leaseWaitMs: 100, pollMs: 10 });
    expect(got.lines).toEqual([line(`^APPLIED ${o.id} K-1 R-R1-\\d+ \\(authority operator\\)$`)]);
    expect(jira.fv.get('K-1')).toEqual(['v1']);
  });

  it('A22 control: a newer decision the request does not cite still refuses the delivered ruling', async () => {
    jira.fv.set('K-1', ['v2']);
    mirror({ 'K-1': 'Done' });
    decide(['K-1'], 'move', 'v2', 'v1', '5');
    request(at(), { verb: 'INTAKE', key: 'K-1', from_v: 'v2', to_v: 'v1', why: 'w', evidence: {}, from: 'console' });
    await realRmRun(at(rmEnv, { deliveredPr: () => 5 }), doorJudge, { session: 'ctl' });
    expect(requestsOn('K-1').at(-1)?.reason).toMatch(/CONFLICT K-1: O-R1-0002 \(newer\) move v2→v1 governs K-1; its work merged/);
    expect(jira.fv.get('K-1')).toEqual(['v2']);
  });

  it('A22 control: a cited decision of another placement still refuses the delivered ruling', async () => {
    jira.fv.set('K-1', ['v2']);
    mirror({ 'K-1': 'Done' });
    const o = decide(['K-1'], 'remove', 'v2', null, '5');
    request(at(), { verb: 'INTAKE', key: 'K-1', from_v: 'v2', to_v: 'v1', why: 'w', evidence: { operator_record: o.id }, from: 'console' });
    await realRmRun(at(rmEnv, { deliveredPr: () => 5 }), doorJudge, { session: 'ctl' });
    expect(requestsOn('K-1').at(-1)?.reason).toMatch(/CONFLICT K-1: O-R1-0002 \(newer\) remove v2→\S+ governs K-1; its work merged/);
    expect(jira.fv.get('K-1')).toEqual(['v2']);
  });

  it('a run leaves a ruled ok event for the applied key', async () => {
    const o = decide(['K-1'], 'add', null, 'v1');
    await run(o.id);
    expect(rows<EventRow>('events').filter((e) => e.kind === 'ruled' && e.readback === 'ok')).toHaveLength(1);
  });
});
