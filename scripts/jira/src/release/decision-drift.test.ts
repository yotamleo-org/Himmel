// Promise: drift rows stop naming owed operator placements
import { describe, it, expect, beforeEach, afterEach } from 'vitest';
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import {
  apply, claim, declare, fold, leaseAcquire, leaseRelease, operatorDecision, readMirror, reopen, request, rule, withdraw,
  type Ctx, type JiraPort,
} from './engine.js';
import { decisionDrift, decisionStatus, governingDecision } from './decision-drift.js';
import { loadOrThrow } from './engine-core.js';
import { terminalOf } from './reducer.js';
import type { OperatorRow, RulingRow, Verb } from './types.js';

class FakeJira implements JiraPort {
  fv = new Map<string, string[]>();
  swallow = false;
  failComment = false;
  comments = new Map<string, Array<{ id: string; body: string }>>();
  async issue() { return null; }
  async newestFixVersionEntry() { return { id: 'create', ts: '' }; }
  async labels() { return []; }
  async removeLabels() {}
  async fixVersions(key: string) { return [...(this.fv.get(key) ?? [])]; }
  async setFixVersion(key: string, op: 'add' | 'remove', v: string) {
    if (this.swallow) return;
    const cur = this.fv.get(key) ?? [];
    this.fv.set(key, op === 'add' ? [...new Set([...cur, v])] : cur.filter((x) => x !== v));
  }
  async findComment(key: string, marker: string) {
    return this.comments.get(key)?.find((c) => c.body.includes(marker))?.id ?? null;
  }
  async addComment(key: string, body: string) {
    if (this.failComment) throw new Error('comment down');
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
const rmEnv = { HIMMEL_RELEASE_MANAGER: '1', HIMMEL_CONSOLE_LEG: '1', HIMMEL_RM_DOC: DOC, HIMMEL_RM_RELEASE: 'R1' };

const at = (env: Record<string, string> = {}): Ctx => {
  clock += 60_000;
  const d = new Date(Date.parse('2026-10-21T10:00:00.000Z') + clock);
  return {
    release: 'R1', dir: join(root, 'release', 'R1'), keyPath: join(root, 'keys', 'R1.key'),
    env, now: () => d, jira, mirrorRoot: join(root, 'mirror'),
  };
};
const hold = (c: Ctx, ts: Date): Ctx => ({ ...c, now: () => ts });

function mirror(keys: Array<{ key: string; status?: string; category?: string; resolution?: string; fixVersions?: string[] }>) {
  const dir = join(root, 'mirror');
  mkdirSync(dir, { recursive: true });
  writeFileSync(join(dir, '.cursor.json'), JSON.stringify({ lastSync: '2026-10-21T09:00:00.000Z', total: keys.length }));
  for (const i of keys) {
    writeFileSync(join(dir, `${i.key}.md`), [
      '---', `key: "${i.key}"`, 'type: "Task"', `status: "${i.status ?? 'To Do'}"`,
      ...(i.category ? [`statusCategory: "${i.category}"`] : []), 'priority: "Medium"',
      `fixVersions: ${JSON.stringify(i.fixVersions ?? [])}`, `resolution: ${i.resolution ? JSON.stringify(i.resolution) : 'null'}`,
      'links:', '  blocks: []', '  blocked_by: []', '  relates: []', '---', '', `# ${i.key}`, '',
    ].join('\n'));
  }
}

const decide = (decision: string, keys: string[], op: string, from_v: string | null, to_v: string | null): OperatorRow =>
  operatorDecision(at(), { decision, keys, op, from_v, to_v, verbatim: 'x' });

const load = () => loadOrThrow(at());
const status = (live: Record<string, string[]> = {}, terminal: Record<string, string> = {}) => {
  const l = load();
  return decisionStatus(l, (k) => live[k], (k) => terminal[k] ?? null);
};
const live = (...pairs: Array<[string, string[]]>) => Object.fromEntries(pairs);

type Finish = 'intent' | 'applied' | 'receipted';
async function ruleUnder(o: OperatorRow, key: string, finish: Finish, o2: { verb?: Verb; outcome?: string; ref?: string | null; kind?: 'rm' | 'operator'; op?: RulingRow['op'] } = {}): Promise<RulingRow> {
  const op = o2.op ?? { kind: o.op as 'add', from_v: o.from_v ?? null, to_v: o.to_v ?? null };
  const verb = o2.verb ?? (op.kind === 'add' && op.from_v === null ? 'INTAKE' : 'REVERSION');
  const outcome = o2.outcome ?? (verb === 'INTAKE' ? 'ADMIT' : 'MOVE');
  const q = request(at(), { verb, key, from_v: op.from_v, to_v: op.to_v, why: 'w', evidence: {}, from: 'console' });
  claim(at(rmEnv));
  const kind = o2.kind ?? 'operator';
  const r = rule(at(rmEnv), {
    req: q.req, outcome, op, sector: 'Planning & tracking', ground: 'g', reason: 'r', supersedes: [],
    authority: kind === 'operator' ? { kind, ref: o2.ref === undefined ? o.id : o2.ref } : { kind: 'rm', ref: null },
  });
  if (finish === 'intent') return r;
  if (finish === 'applied') jira.failComment = true;
  try {
    await apply(at(rmEnv), r.id);
  } catch (e) {
    if (finish !== 'applied') throw e;
  } finally {
    jira.failComment = false;
  }
  return r;
}

const newEpoch = (expect: number) => {
  leaseRelease(at(rmEnv));
  leaseAcquire(at(rmEnv), { expectEpoch: expect, doc: DOC, session: `rm-${expect + 1}` });
};

beforeEach(() => {
  root = mkdtempSync(join(tmpdir(), 'drift-'));
  jira = new FakeJira();
  clock = 0;
  saved = process.env.HIMMEL_ADMISSIONS_LEDGER;
  process.env.HIMMEL_ADMISSIONS_LEDGER = join(root, 'admissions-ledger.jsonl');
  declare(at(), { project: 'ACME', versions: ['v1', 'v2'], decision: '106', verbatim: 'R = v1 + v2', mode: 'observe' });
  leaseAcquire(at(rmEnv), { expectEpoch: 0, doc: DOC, session: 'rm-1' });
});

afterEach(() => {
  if (saved === undefined) delete process.env.HIMMEL_ADMISSIONS_LEDGER;
  else process.env.HIMMEL_ADMISSIONS_LEDGER = saved;
  rmSync(root, { recursive: true, force: true });
});

describe('D1/D2 the 2026-10-31 shape', () => {
  const keys = ['K-1', 'K-2', 'K-3', 'K-4', 'K-5', 'K-6', 'K-7', 'K-8'];
  const eight = () => {
    return [
      decide('1', keys.slice(0, 3), 'add', null, 'v1').id,
      decide('2', keys.slice(3, 4), 'move', 'v2', 'v1').id,
      decide('3', keys.slice(4), 'add', null, 'v1').id,
    ];
  };

  it('D1: eight keys short of v1 are eight drift rows with no request or ruling', () => {
    const [a, b, c] = eight();
    const held = Object.fromEntries(keys.map((k, i) => [k, i % 2 ? ['v2'] : []]));
    const rows = decisionDrift(status(held));
    expect(rows.map((r) => r.key)).toEqual(keys);
    expect(rows.every((r) => r.request === null && r.ruling === null && r.last_request === null && r.landed === false)).toBe(true);
    expect(rows.map((r) => r.o)).toEqual([a, a, a, b, c, c, c, c]);
  });

  it('D2 (control): the same keys after the hand apply give zero rows', () => {
    eight();
    const held = Object.fromEntries(keys.map((k) => [k, ['v1']]));
    expect(decisionDrift(status(held))).toEqual([]);
  });
});

describe('D3 a later membership event ends the decision', () => {
  it('a later ruling under another authority, a fold and a reopen each end it; the twin does not', async () => {
    const o = decide('1', ['K-1', 'K-2', 'K-3', 'K-4'], 'add', null, 'v1');
    expect(decisionDrift(status()).map((r) => r.key)).toEqual(['K-1', 'K-2', 'K-3', 'K-4']);

    jira.fv.set('K-1', []);
    await ruleUnder(o, 'K-1', 'receipted', { kind: 'rm', op: { kind: 'add', from_v: null, to_v: 'v2' } });
    mirror([{ key: 'K-2', status: 'Done', category: 'Done', resolution: 'Done' }, { key: 'K-3', status: 'Done', category: 'Done', resolution: 'Done' }]);
    fold(at(), { to: 'v1', items: [{ key: 'K-2', pr: 7 }, { key: 'K-3', pr: 8 }] });
    reopen(at(), { key: 'K-3', from: 'v1' });

    const rows = status().map((r) => r.key);
    expect(rows).toEqual(['K-4']);
    const l = load();
    expect(governingDecision(l, 'K-1', o.id)).toMatchObject({ none: 'ended' });
    expect(governingDecision(l, 'K-2', o.id)).toMatchObject({ none: 'ended' });
    expect(governingDecision(l, 'K-3', o.id)).toMatchObject({ none: 'ended' });
    expect(governingDecision(l, 'K-4', o.id)).toHaveProperty('d');
  });

  it('an event at the decision timestamp leaves it governing', () => {
    const t = new Date('2026-10-21T12:00:00.000Z');
    mirror([{ key: 'K-1', status: 'Done', category: 'Done', resolution: 'Done' }]);
    const o = operatorDecision(hold(at(), t), { decision: '1', keys: ['K-1'], op: 'add', from_v: null, to_v: 'v1', verbatim: 'x' });
    fold(hold(at(), t), { to: 'v1', items: [{ key: 'K-1', pr: 7 }] });
    expect(governingDecision(load(), 'K-1', o.id)).toHaveProperty('d');
  });
});

describe('D4 the request and the ruling of a placement', () => {
  it('a pending request of the same placement fills request, also when it cites an older O-row', () => {
    const old = decide('1', ['K-1'], 'add', null, 'v1');
    const q = request(at(), { verb: 'INTAKE', key: 'K-1', from_v: null, to_v: 'v1', why: 'w', evidence: { operator: old.id }, from: 'console' });
    const newer = decide('2', ['K-1'], 'add', null, 'v1');
    const rows = status();
    expect(rows).toHaveLength(1);
    const [row] = rows;
    expect(row).toMatchObject({ o: newer.id, request: q.req });
    expect(row.last_request).toBeNull();
  });

  it('a request filed at or after the decision is last_request in whatever state it is in', () => {
    const o = decide('1', ['K-1'], 'add', null, 'v1');
    const q = request(at(), { verb: 'INTAKE', key: 'K-1', from_v: null, to_v: 'v1', why: 'w', evidence: {}, from: 'console' });
    withdraw(at(), { req: q.req, reason: 'no' });
    const rows = status();
    expect(rows).toHaveLength(1);
    const [row] = rows;
    expect(row.request).toBeNull();
    expect(row.last_request).toEqual({ id: q.req, state: expect.stringMatching(/^withdrawn:/) });
    expect(row.o).toBe(o.id);
  });

  it('a ruling fills ruling with each phase', async () => {
    const o = decide('1', ['K-1', 'K-2', 'K-3'], 'add', null, 'v1');
    await ruleUnder(o, 'K-1', 'intent');
    await ruleUnder(o, 'K-2', 'applied');
    await ruleUnder(o, 'K-3', 'receipted');
    const rows = status(live(['K-1', []], ['K-2', ['v1']], ['K-3', ['v1']]));
    expect(rows.map((r) => r.ruling?.phase)).toEqual(['intent', 'applied', 'receipted']);
    expect(rows[2].ruling).toEqual({ id: expect.stringMatching(/^R-R1-/), phase: 'receipted', repair: false });
    expect(rows[0].request).toBeNull();
    expect(rows[0].last_request?.state).toMatch(/^ruled:/);
  });

  it('a void ruling carries repair only when it has a repair route', async () => {
    const o = decide('1', ['K-1', 'K-2'], 'add', null, 'v1');
    await ruleUnder(o, 'K-1', 'intent');
    const move = decide('2', ['K-2'], 'move', 'v2', 'v1');
    await ruleUnder(move, 'K-2', 'intent', { kind: 'rm', verb: 'REVERSION', outcome: 'MOVE' });
    newEpoch(1);
    jira.fv.set('K-2', ['v1', 'v2']);
    await apply(at(rmEnv), 'R-R1-0001');
    await apply(at(rmEnv), 'R-R1-0002');
    const rows = status(live(['K-1', []], ['K-2', ['v1', 'v2']]));
    expect(rows.find((r) => r.key === 'K-1')?.ruling).toMatchObject({ phase: 'void', repair: false });
    expect(rows.find((r) => r.key === 'K-2')?.ruling).toMatchObject({ phase: 'void', repair: true });
  });
});

describe('D5 a key Jira did not answer for', () => {
  it('fixVersionsOf returning undefined gives landed unknown and decisionDrift keeps the row', () => {
    decide('1', ['K-1'], 'add', null, 'v1');
    const rows = status();
    expect(rows).toHaveLength(1);
    const [row] = rows;
    expect(row).toMatchObject({ jira: 'unknown', landed: 'unknown' });
    expect(decisionDrift([row])).toEqual([row]);
  });
});

describe('D9 terminal keys and keys outside the release', () => {
  it('a Done and a Won\'t Do key give terminal rows that decisionDrift drops; the open twin drifts', () => {
    decide('1', ['K-1', 'K-2', 'K-3', 'K-4'], 'add', null, 'v1');
    const done = { 'K-1': 'Done', 'K-2': "Won't Do" };
    const rows = status({}, done);
    expect(rows.map((r) => [r.key, r.terminal])).toEqual([['K-1', true], ['K-2', true], ['K-3', false], ['K-4', false]]);
    expect(decisionDrift(rows).map((r) => r.key)).toEqual(['K-3', 'K-4']);
  });

  it('terminalOf of the mirror agrees with the reducer', () => {
    mirror([{ key: 'K-1', status: 'Done', category: 'Done', resolution: 'Done' }]);
    expect(terminalOf(readMirror(join(root, 'mirror')).issues?.get('K-1'))).toBe('Done');
  });

  it('a decision naming only versions outside the release gives no row and outside; the declared twin gives rows', () => {
    const out = decide('1', ['K-1'], 'add', null, 'v9');
    const inside = decide('2', ['K-2'], 'add', null, 'v1');
    expect(status().map((r) => r.key)).toEqual(['K-2']);
    expect(governingDecision(load(), 'K-1', out.id)).toEqual({ none: 'outside' });
    expect(governingDecision(load(), 'K-2', inside.id)).toHaveProperty('d');
  });
});

describe('D10 two decisions on one key', () => {
  it('older matched and newer unmatched is one row citing the newer', () => {
    decide('1', ['K-1'], 'add', null, 'v1');
    const newer = decide('2', ['K-1'], 'move', 'v1', 'v2');
    const rows = status(live(['K-1', ['v1']]));
    expect(rows).toHaveLength(1);
    expect(rows[0]).toMatchObject({ o: newer.id, landed: false });
  });

  it('older unmatched and newer matched is no drift row', () => {
    decide('1', ['K-1'], 'add', null, 'v1');
    decide('2', ['K-1'], 'move', 'v1', 'v2');
    expect(decisionDrift(status(live(['K-1', ['v2']])))).toEqual([]);
  });

  it('an older unmatched add under a newer keep or none gives no row and newer', () => {
    const older = decide('1', ['K-1', 'K-2'], 'add', null, 'v1');
    const keep = decide('2', ['K-1'], 'keep', 'v1', 'v1');
    decide('3', ['K-2'], 'none', null, null);
    expect(status()).toEqual([]);
    const l = load();
    expect(governingDecision(l, 'K-1', older.id)).toEqual({ none: 'newer', by: keep.id });
    expect(governingDecision(l, 'K-1', keep.id)).toEqual({ none: 'no-placement' });
  });
});

describe('D11 a ruling that moves nothing', () => {
  it('an op none ruling and a void ruling leave the row in place', async () => {
    const o = decide('1', ['K-1', 'K-2'], 'add', null, 'v1');
    const q = request(at(), { verb: 'INTAKE', key: 'K-1', from_v: null, to_v: 'v1', why: 'w', evidence: {}, from: 'console' });
    claim(at(rmEnv));
    const none = rule(at(rmEnv), {
      req: q.req, outcome: 'BACKLOG', op: { kind: 'none', from_v: null, to_v: null }, sector: 'Planning & tracking',
      ground: 'g', reason: 'r', supersedes: [], authority: { kind: 'rm', ref: null },
    });
    await apply(at(rmEnv), none.id);
    await ruleUnder(o, 'K-2', 'intent');
    newEpoch(1);
    await apply(at(rmEnv), 'R-R1-0002');
    const rows = status();
    expect(rows.map((r) => r.key)).toEqual(['K-1', 'K-2']);
    expect(governingDecision(load(), 'K-1', o.id)).toHaveProperty('d');
    expect(governingDecision(load(), 'K-2', o.id)).toHaveProperty('d');
  });
});

describe('D12 events that do not end the decision', () => {
  it('a mismatch of the decision\'s own ruling leaves the row; an ok ruling under another authority ends it', async () => {
    const o = decide('1', ['K-1', 'K-2'], 'add', null, 'v1');
    jira.swallow = true;
    await expect(ruleUnder(o, 'K-1', 'receipted')).rejects.toThrow(/readback/);
    jira.swallow = false;
    expect(governingDecision(load(), 'K-1', o.id)).toHaveProperty('d');
    expect(status().map((r) => r.key)).toEqual(['K-1', 'K-2']);

    await ruleUnder(o, 'K-2', 'receipted', { kind: 'rm', op: { kind: 'add', from_v: null, to_v: 'v2' } });
    expect(governingDecision(load(), 'K-2', o.id)).toMatchObject({ none: 'ended' });
    expect(status().map((r) => r.key)).toEqual(['K-1']);
  });

  it('the ok event of a ruling made before the decision and replayed after it leaves the row', async () => {
    const q = request(at(), { verb: 'INTAKE', key: 'K-1', from_v: null, to_v: 'v2', why: 'w', evidence: {}, from: 'console' });
    claim(at(rmEnv));
    const before = rule(at(rmEnv), {
      req: q.req, outcome: 'ADMIT', op: { kind: 'add', from_v: null, to_v: 'v2' }, sector: 'Planning & tracking',
      ground: 'g', reason: 'r', supersedes: [], authority: { kind: 'rm', ref: null },
    });
    const o = decide('1', ['K-1'], 'add', null, 'v1');
    newEpoch(1);
    jira.fv.set('K-1', ['v2']);
    await apply(at(rmEnv), before.id);
    const l = load();
    expect(l.events.verified.some((e) => e.kind === 'ruled' && e.readback === 'ok')).toBe(true);
    expect(governingDecision(l, 'K-1', o.id)).toHaveProperty('d');
    expect(status(live(['K-1', ['v2']]))[0]).toMatchObject({ landed: false, ruling: null });
  });
});

describe('D13 a ruling from before a newer decision of the same placement', () => {
  it('still at intent it fills ruling; receipted it does not', async () => {
    const first = decide('1', ['K-1', 'K-2'], 'add', null, 'v1');
    await ruleUnder(first, 'K-1', 'intent');
    await ruleUnder(first, 'K-2', 'receipted');
    const second = decide('2', ['K-1', 'K-2'], 'add', null, 'v1');
    const rows = status(live(['K-1', []], ['K-2', ['v1']]));
    expect(rows.map((r) => r.o)).toEqual([second.id, second.id]);
    expect(rows.find((r) => r.key === 'K-1')?.ruling?.phase).toBe('intent');
    expect(rows.find((r) => r.key === 'K-2')?.ruling).toBeNull();
  });
});
