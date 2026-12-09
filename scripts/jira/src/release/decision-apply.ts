import { decisionStatus, governingDecision, type Governing, type StatusRow } from './decision-drift.js';
import { type Ctx, latestRequests, loadOrThrow, locked, readMirror, vName, type Loaded } from './engine-core.js';
import { terminalOf } from './reducer.js';
import { fileRequest } from './request-queue.js';
import { landed } from './rule-apply.js';
import { type Judge, LIVE_LOOKUP_MS, LIVE_READS, rmRun, type RunRecord } from './rm-run.js';
import type { Op, OperatorRow, RulingRow, Verb } from './types.js';

export interface ApplyOptions {
  leaseWaitMs?: number;
  pollMs?: number;
  /** The command that has just written the O-row: a version outside the release is a failure, not a skip. */
  fresh?: boolean;
  /** Called inside the filing lock, before each request is filed. */
  onWill?: (line: string) => void;
}

export interface ApplyOut { lines: string[]; unapplied: string[]; hints: string[] }

interface Held { versions: Map<string, string[]>; errors: Map<string, string> }
interface Outcome { line: string; newDecision?: boolean }

const message = (e: unknown): string => (e instanceof Error ? e.message : String(e));
const pause = (ms: number): Promise<void> => new Promise((resolve) => { setTimeout(resolve, ms); });

async function liveRead(ctx: Ctx, keys: string[]): Promise<Held> {
  const out: Held = { versions: new Map(), errors: new Map() };
  const queue = [...keys];
  const read = async (key: string): Promise<void> => {
    let timer: NodeJS.Timeout | undefined;
    try {
      out.versions.set(key, await Promise.race([
        ctx.jira.fixVersions(key),
        new Promise<never>((_, reject) => { timer = setTimeout(() => reject(new Error('no answer')), LIVE_LOOKUP_MS); }),
      ]));
    } catch (e) {
      out.errors.set(key, message(e));
    } finally {
      clearTimeout(timer);
    }
  };
  const worker = async (): Promise<void> => {
    for (let key = queue.shift(); key !== undefined; key = queue.shift()) await read(key);
  };
  await Promise.all(Array.from({ length: Math.min(LIVE_READS, queue.length) }, worker));
  return out;
}

const heldText = (row: StatusRow): string => (row.jira === 'unknown' ? 'unknown' : row.jira.join(',') || 'none');
const lastRuling = (l: Loaded, id: string): RulingRow | undefined => l.rulings.verified.filter((r) => r.id === id).at(-1);
const firstRuling = (l: Loaded, id: string): RulingRow | undefined => l.rulings.verified.find((r) => r.id === id);

function notGoverning(release: string, oId: string, key: string, d: OperatorRow, g: Extract<Governing, { none: string }>, fresh: boolean): Outcome {
  if (g.none === 'newer') return { line: `SUPERSEDED ${oId} ${key} by ${g.by}` };
  if (g.none === 'ended') return { line: `SKIPPED ${oId} ${key} ended by ${g.by}` };
  if (g.none === 'no-placement') return { line: `SKIPPED ${oId} ${key} no placement` };
  if (!fresh) return { line: `SKIPPED ${oId} ${key} outside ${release}` };
  return { line: `UNAPPLIED ${oId} ${key} ${d.to_v ?? d.from_v} is not a version of ${release}`, newDecision: true };
}

function repairLine(l: Loaded, id: string): string {
  const repair = (lastRuling(l, id) as (RulingRow & { repair?: { line?: string } }) | undefined)?.repair;
  return repair?.line ?? 'a repair route stands';
}

export async function applyDecision(ctx: Ctx, oId: string, judge: Judge, o: ApplyOptions = {}): Promise<ApplyOut> {
  const first = loadOrThrow(ctx);
  const d = first.operator.verified.find((x) => x.id === oId && x.kind === 'decision');
  if (!d) throw new Error(`release decision-apply: ${ctx.release} has no operator decision ${oId}`);
  if (d.op !== 'add' && d.op !== 'remove' && d.op !== 'move') return { lines: [`SKIPPED ${oId} no placement`], unapplied: [], hints: [] };
  const fresh = o.fresh === true;
  const keys = [...new Set(d.keys ?? [])];
  const op: Op = { kind: d.op, from_v: d.from_v ?? null, to_v: d.to_v ?? null };
  const out = new Map<string, Outcome>();
  const joined = new Set<string>();
  const stale = new Map<string, string>();
  const failAll = (keysOf: Iterable<string>, e: unknown) => { for (const k of keysOf) out.set(k, { line: `UNAPPLIED ${oId} ${k} ${message(e)}` }); };

  const held = await liveRead(ctx, keys);
  try {
    locked(ctx, (l) => {
      const rows = decisionStatus(l, (k) => held.versions.get(k), () => null);
      for (const key of keys) {
        try {
          const g = governingDecision(l, key, oId);
          if (!('d' in g)) { out.set(key, notGoverning(ctx.release, oId, key, d, g, fresh)); continue; }
          const row = rows.find((r) => r.key === key && r.o === oId);
          if (!row) throw new Error('no status row');
          const r = row.ruling;
          if (r && (r.phase === 'intent' || r.phase === 'applied')) { joined.add(key); continue; }
          if (r?.phase === 'receipted' && row.landed === true) { out.set(key, { line: `APPLIED ${oId} ${key} ${r.id}` }); continue; }
          if (r?.phase === 'receipted' && row.landed === false) {
            out.set(key, { line: `UNAPPLIED ${oId} ${key} moved: ${r.id} of this decision stands, Jira moved since`, newDecision: true });
            stale.set(key, r.id);
            continue;
          }
          if (row.landed === 'unknown') { out.set(key, { line: `UNAPPLIED ${oId} ${key} jira unreadable: ${held.errors.get(key) ?? 'no answer'}` }); continue; }
          if (r?.phase === 'void' && r.repair && row.landed !== true) {
            out.set(key, { line: `UNAPPLIED ${oId} ${key} blocked: ${repairLine(l, r.id)}` });
            continue;
          }
          const pending = row.request === null ? undefined : latestRequests(l.requests).get(row.request);
          const verb: Verb = pending?.verb ?? (row.to === null ? 'REVERSION' : 'INTAKE');
          o.onWill?.(`WILL ${oId} ${key} jira=${heldText(row)} → ${row.op} ${vName(row.from)}→${vName(row.to)}`);
          fileRequest(ctx, l, {
            verb, key, from_v: row.from, to_v: row.to, from: 'console',
            why: `the operator's ${oId} owes this ${row.op} ${vName(row.from)}→${vName(row.to)}`, evidence: { operator_record: oId },
          });
          joined.add(key);
        } catch (e) {
          out.set(key, { line: `UNAPPLIED ${oId} ${key} ${message(e)}` });
        }
      }
    });
  } catch (e) {
    joined.clear();
    failAll(keys.filter((k) => !out.has(k)), e);
  }

  if (stale.size) {
    const again = await liveRead(ctx, [...stale.keys()]);
    for (const [key, id] of stale) {
      const now = again.versions.get(key);
      if (now && landed(op, now)) out.set(key, { line: `APPLIED ${oId} ${key} ${id}` });
      else if (!now) out.set(key, { line: `UNAPPLIED ${oId} ${key} jira unreadable: ${again.errors.get(key) ?? 'no answer'}` });
    }
  }

  let runLines: string[] = [];
  let leaseReason: string | undefined;
  let thrown: string | undefined;
  if (joined.size) {
    const until = Date.now() + (o.leaseWaitMs ?? 120_000);
    for (;;) {
      try {
        runLines = await rmRun(ctx, judge, { onlyKeys: [...joined], session: `decision-${oId}` });
        leaseReason = undefined;
        break;
      } catch (e) {
        const err = e as Error & Partial<RunRecord>;
        const heldBy = /^release lease: held by (\S+)/.exec(err.message);
        if (!heldBy && !err.message.startsWith('release lease: epoch is')) {
          thrown = err.message;
          runLines = err.runLines ?? [];
          break;
        }
        leaseReason = heldBy ? `lease held by ${heldBy[1]}` : err.message;
        if (Date.now() >= until) break;
        await pause(Math.min(o.pollMs ?? 5000, Math.max(0, until - Date.now())));
      }
    }

    const after = await liveRead(ctx, [...joined]);
    const finalOutcome = (l: Loaded, rows: StatusRow[], key: string): Outcome => {
      const g = governingDecision(l, key, oId);
      if (!('d' in g)) {
        if (g.none !== 'ended') return notGoverning(ctx.release, oId, key, d, g, fresh);
        const ruling = g.by === undefined ? undefined : firstRuling(l, g.by);
        if (!ruling) return { line: `SKIPPED ${oId} ${key} ended by ${g.by}` };
        const now = after.versions.get(key);
        if (!now) return { line: `UNAPPLIED ${oId} ${key} jira unreadable: ${after.errors.get(key) ?? 'no answer'}` };
        if (landed(op, now)) return { line: `APPLIED ${oId} ${key} ${ruling.id} (authority ${ruling.authority.kind})` };
        return { line: `UNAPPLIED ${oId} ${key} displaced by ${ruling.id}`, newDecision: true };
      }
      const row = rows.find((r) => r.key === key && r.o === oId);
      if (!row) throw new Error('no status row');
      const r = row.ruling;
      if (row.landed === true && r && (r.phase === 'applied' || r.phase === 'receipted')) return { line: `APPLIED ${oId} ${key} ${r.id}` };
      const pendingLine = r ? runLines.find((x) => x.startsWith(`PENDING ${r.id}: `))?.slice(`PENDING ${r.id}: `.length) : undefined;
      const mismatch = r && l.events.verified.some((e) => e.kind === 'ruled' && e.ruling === r.id && e.readback === 'mismatch')
        ? `${r.id} read back a mismatch: Jira does not hold the placement` : undefined;
      const lr = row.last_request;
      const asked = lr ? latestRequests(l.requests).get(lr.id) : undefined;
      const requestState = lr ? `${lr.id} is ${lr.state}${asked?.reason ? `: ${asked.reason}` : ''}` : undefined;
      const unreadable = row.landed === 'unknown' ? `jira unreadable: ${after.errors.get(key) ?? 'no answer'}` : undefined;
      const reason = leaseReason ?? pendingLine ?? mismatch ?? requestState ?? unreadable ?? thrown ?? 'not applied';
      const stopped = thrown !== undefined && !reason.includes(thrown) ? `; the run stopped: ${thrown}` : '';
      return { line: `UNAPPLIED ${oId} ${key} ${reason}${stopped}` };
    };
    try {
      locked(ctx, (l) => {
        const rows = decisionStatus(l, (k) => after.versions.get(k), () => null);
        for (const key of joined) {
          try {
            out.set(key, finalOutcome(l, rows, key));
          } catch (e) {
            out.set(key, { line: `UNAPPLIED ${oId} ${key} ${message(e)}` });
          }
        }
      });
    } catch (e) {
      failAll(joined, e);
    }
  }

  const lines = keys.map((k) => out.get(k)?.line ?? `UNAPPLIED ${oId} ${k} not applied`);
  const unapplied = lines.filter((x) => x.startsWith('UNAPPLIED '));
  return { lines, unapplied, hints: hintsFor(ctx, oId, keys, out) };
}

function hintsFor(ctx: Ctx, oId: string, keys: string[], out: Map<string, Outcome>): string[] {
  let open = (_key: string): boolean => true;
  try {
    const issues = readMirror(ctx.mirrorRoot).issues;
    if (issues) open = (k) => terminalOf(issues.get(k)) === null;
  } catch { }
  const listed = (k: string) => (open(k) ? `; jira release drift ${ctx.release} lists it` : '');
  const hints: string[] = [];
  const generic: string[] = [];
  for (const key of keys) {
    const got = out.get(key);
    if (!got?.line.startsWith('UNAPPLIED ')) continue;
    if (got.newDecision) hints.push(`record a new decision for ${key}${listed(key)}`);
    else generic.push(key);
  }
  if (generic.length) hints.push(`fix the cause, then jira release decision-apply ${ctx.release} ${oId}${generic.some(open) ? `; jira release drift ${ctx.release} lists it` : ''}`);
  return hints;
}
