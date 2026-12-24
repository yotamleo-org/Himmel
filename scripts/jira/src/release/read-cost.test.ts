// Promise: reading the release state stays quick on a long ledger
import { describe, it, expect } from 'vitest';
import { decisionStatus } from './decision-drift.js';
import type { Loaded } from './engine-core.js';
import type { Chain } from './ledger.js';
import { reduce } from './reducer.js';
import { voidedRequests } from './request-queue.js';
import type { OperatorRow, RequestRow, RulingRow } from './types.js';

const N = 20_000;
const BUDGET_MS = 1_500;
const V = 'v1.0.0';
const ts = '2026-12-01T00:00:00.000Z';
const op = { kind: 'add' as const, from_v: null, to_v: V };
const chain = <T>(rows: T[]): Chain<T> => ({ rows, verified: rows, bad: [], badKeys: new Set(), unparseable: false, head: '' });
const ids = [...Array(N).keys()];
const twice = [...Array(2 * N).keys()];

const ruling = (i: number, phase: RulingRow['phase']): RulingRow => ({
  id: `R-${i}`, epoch: 1, req: `Q-${i}`, ts, verb: 'add', key: `X-${i}`, op, outcome: 'approved', class: 'bug',
  sector: '', ground: '', reason: '', supersedes: [], authority: { kind: 'rm', ref: null }, phase,
}) as RulingRow;
const asked = (i: number): RequestRow => ({
  req: `Q-${i}`, ts, from: 'x', verb: 'add', key: `X-${i}`, from_v: null, to_v: V, why: '', evidence: null, state: `ruled:R-${i}`,
}) as RequestRow;
const decided = (i: number): OperatorRow => ({ id: `O-${i}`, kind: 'decision', ts, decision: null, keys: [`X-${i}`], op: 'add', from_v: null, to_v: V });

const ledger = (decisions: number, extra: RulingRow[] = [], rows = ids): Loaded => ({
  k: Buffer.alloc(0),
  decl: { project: 'X', release: V, versions: [V], current: V, mode: 'live', decision: 'd', ts },
  baselines: [], base_history: [],
  rulings: chain([...rows.map((i) => ruling(i, 'receipted')), ...extra]),
  operator: chain(ids.slice(0, decisions).map(decided)),
  events: chain([]),
  requests: chain(rows.map(asked)),
});

function timed<T>(fn: () => T): { out: T; ms: number } {
  const t0 = process.cpuUsage();
  const out = fn();
  const { user, system } = process.cpuUsage(t0);
  return { out, ms: (user + system) / 1000 };
}

describe('the cost of one read of the release state', () => {
  it('finds the voided requests, and one new void row changes the answer', () => {
    expect(voidedRequests(ledger(0, [], twice))).toEqual([]);
    const { out, ms } = timed(() => voidedRequests(ledger(0, [ruling(7, 'void')], twice)));
    expect(out.map((q) => q.req)).toEqual(['Q-7']);
    expect(ms).toBeLessThan(BUDGET_MS);
  });

  it('reports every owed placement with its own request and ruling', () => {
    const l = ledger(1_500);
    const { out, ms } = timed(() => decisionStatus(l, () => [], () => null));
    expect(out).toHaveLength(1_500);
    expect(out[3]).toMatchObject({ key: 'X-3', last_request: { id: 'Q-3' }, ruling: { id: 'R-3', phase: 'receipted' } });
    expect(ms).toBeLessThan(BUDGET_MS);
  });

  it('builds one record for each ticket', () => {
    const l = ledger(0);
    const admissions = ids.map((i) => ({ ts, version: V, key: `X-${i}`, kind: 'filed' as const, actor: 'x' }));
    const { out, ms } = timed(() => reduce({ ...l, issues: new Map(), mirrorSync: ts, admissions }));
    expect(out.records).toHaveLength(N);
    expect(out.records.every((r) => r.placement === 'in' && r.ruling === r.key.replace('X', 'R') && r.bookkeeping === 'admission:filed')).toBe(true);
    expect(ms).toBeLessThan(BUDGET_MS);
  });
});
