import { changesMembership, grouped } from './reducer.js';
import { keyNewestDecision, landed } from './rule-apply.js';
import { latestOrEmpty } from './request-queue.js';
import type { Op, OperatorRow, Phase, RequestRow, RulingRow } from './types.js';
import type { Loaded } from './engine-core.js';

export interface StatusRow {
  o: string;
  key: string;
  op: 'add' | 'remove' | 'move';
  from: string | null;
  to: string | null;
  terminal: boolean;
  jira: string[] | 'unknown';
  landed: boolean | 'unknown';
  request: string | null;
  last_request: { id: string; state: string } | null;
  ruling: { id: string; phase: Phase; repair: boolean } | null;
}

export type Governing = { d: OperatorRow } | { none: 'newer' | 'ended' | 'outside' | 'no-placement'; by?: string };

const PLACEMENT = new Set(['add', 'remove', 'move']);
const ms = (ts: string): number => Date.parse(ts);

function firstAndLast(l: Loaded): Map<string, { first: RulingRow; last: RulingRow }> {
  const out = new Map<string, { first: RulingRow; last: RulingRow }>();
  for (const r of l.rulings.verified) out.set(r.id, { first: out.get(r.id)?.first ?? r, last: r });
  return out;
}

function endedBy(l: Loaded, d: OperatorRow, key: string, rulings: Map<string, { first: RulingRow; last: RulingRow }>): string | undefined {
  for (const e of l.events.verified) {
    if (e.key !== key || !changesMembership(e) || !(ms(e.ts) > ms(d.ts))) continue;
    if (e.kind !== 'ruled') return `${e.kind} ${e.ts}`;
    if (e.readback === 'mismatch') continue;
    const first = e.ruling === undefined ? undefined : rulings.get(e.ruling)?.first;
    if (first && ms(first.ts) > ms(d.ts) && first.authority.ref !== d.id) return e.ruling;
  }
  return undefined;
}

function governing(l: Loaded, key: string, d: OperatorRow | undefined, rulings: Map<string, { first: RulingRow; last: RulingRow }>, newest: OperatorRow | undefined): Governing {
  if (!d || !PLACEMENT.has(d.op ?? '')) return { none: 'no-placement' };
  if (newest?.id !== d.id) return { none: 'newer', by: newest?.id };
  if (![d.from_v, d.to_v].some((v) => v != null && l.decl.versions.includes(v))) return { none: 'outside' };
  const by = endedBy(l, d, key, rulings);
  return by === undefined ? { d } : { none: 'ended', by };
}

export function governingDecision(l: Loaded, key: string, oId: string): Governing {
  const d = l.operator.verified.find((x) => x.id === oId && x.kind === 'decision' && (x.keys ?? []).includes(key));
  return governing(l, key, d, firstAndLast(l), keyNewestDecision(l.operator.verified, key));
}

const samePlacement = (a: { from_v: string | null; to_v: string | null }, d: OperatorRow): boolean =>
  a.from_v === (d.from_v ?? null) && a.to_v === (d.to_v ?? null);

function requestsOf(ofKey: RequestRow[], filed: Map<string, string>, d: OperatorRow): { request: string | null; last: StatusRow['last_request'] } {
  const mine = ofKey.filter((r) => samePlacement(r, d));
  const pending = mine.find((r) => r.state === 'open' || r.state.startsWith('claimed:'));
  const since = mine.filter((r) => ms(filed.get(r.req) ?? r.ts) >= ms(d.ts))
    .sort((a, b) => ms(filed.get(a.req) ?? a.ts) - ms(filed.get(b.req) ?? b.ts)).pop();
  return { request: pending?.req ?? null, last: since ? { id: since.req, state: since.state } : null };
}

function rulingOf(ofKey: { last: RulingRow }[], d: OperatorRow): StatusRow['ruling'] {
  const match = ofKey.filter(({ last }) => last.op.kind === d.op && samePlacement(last.op, d)
    && (ms(last.ts) >= ms(d.ts) || last.phase === 'intent' || last.phase === 'applied'))
    .sort((a, b) => ms(a.last.ts) - ms(b.last.ts)).pop();
  if (!match) return null;
  const last = match.last as RulingRow & { repair?: unknown };
  return { id: last.id, phase: last.phase, repair: last.phase === 'void' && !!last.repair };
}

export function decisionStatus(
  l: Loaded,
  heldOf: (key: string) => string[] | undefined,
  terminalOf: (key: string) => string | null,
): StatusRow[] {
  const rulings = firstAndLast(l);
  const rulingsOf = grouped(rulings.values(), (r) => r.last.key);
  const filed = new Map<string, string>();
  for (const r of l.requests.verified) if (!filed.has(r.req)) filed.set(r.req, r.ts);
  const latestOf = grouped(latestOrEmpty(l.requests).values(), (r) => r.key);
  const keys = new Set(l.operator.verified.filter((x) => x.kind === 'decision').flatMap((x) => x.keys ?? []));
  const rows: StatusRow[] = [];
  for (const key of keys) {
    const d = keyNewestDecision(l.operator.verified, key);
    const g = governing(l, key, d, rulings, d);
    if (!('d' in g)) continue;
    const jira = heldOf(key);
    const op: Op = { kind: g.d.op as Op['kind'], from_v: g.d.from_v ?? null, to_v: g.d.to_v ?? null };
    const { request, last } = requestsOf(latestOf.get(key) ?? [], filed, g.d);
    rows.push({
      o: g.d.id, key, op: g.d.op as StatusRow['op'], from: op.from_v, to: op.to_v,
      terminal: terminalOf(key) !== null, jira: jira ?? 'unknown', landed: jira ? landed(op, jira) : 'unknown',
      request, last_request: last, ruling: rulingOf(rulingsOf.get(key) ?? [], g.d),
    });
  }
  return rows.sort((a, b) => a.key.localeCompare(b.key, 'en', { numeric: true }));
}

export function decisionDrift(rows: StatusRow[], version?: string): StatusRow[] {
  return rows.filter((r) => !r.terminal && r.landed !== true && (version === undefined || r.from === version || r.to === version));
}
