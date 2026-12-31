import { ISSUE_KEY } from '../release/operator-acts.js';
import { placeBacklog } from '../backlog.js';
import { execFileSync, spawnSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { createRequire } from 'node:module';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import type { Command } from 'commander';
import { authHeader, baseUrl, fetchFollowingRedirects, formatNetworkError, hostOf, projectKey, request } from '../client.js';
import { refuseTestJiraPost } from '../live-test-guard.js';
import { writeJiraBreadcrumb } from '../breadcrumb.js';
import { markdownToAdf } from '../adf.js';
import { pinnedSha } from '../release/pinned.js';
import { boundWriter, newestFixVersionEntry, type Getter } from '../release/version-writes.js';
import { repairRun, RequestRefused } from '../release/repair-run.js';
import { doorJudge, earlierThan } from '../release/door.js';
import { bucketGitleaks, goAnswer } from '../release/go-answer.js';
import { bridgeWords } from '../release/bridge-words.js';
import { verifyUpdate } from '../release/operator-words-spawn.js';
import { readBodyFile } from './body-file.js';
import { defaultRoot } from './mirror.js';
import { sectorField, sectorOf } from './sector.js';
import { fetchVersions, setFixVersion } from './versions.js';
import { checkConsoleOverride } from './intake-gate.js';
import { chiefCall, type ChiefCall } from '../release/chief-thread.js';
import { attemptLaunch, repairStateOf } from '../release/repair-state.js';
import { readAdmissions, underTmp } from './admissions-ledger.js';
import { parseFrozen } from './version-freeze.js';
import { specSignerPolicy } from '../../../lib/policy.mjs';
import { coreCheckBatch, coreGroupLines, loadCoreInputs } from './core-check.js';
import {
  ack, apply, bucketCheck, chainFault, clearProposedLabels, coreBypass, coreSnapshot, declare, decisionWords, fold, FORK_LOGS, type ForkLog, freeze, operatorFence, JudgeReplyError, LIVE_LOOKUP_MS, LIVE_READS, leaseAcquire, leaseRelease, operatorDecision, outOfVersion, repin, repairFork, repinReview, pinCheck, OUT_OF_VERSION_MS, PLACEHOLDER, PULL_MAX, pull, readMirror, releaseForProject, reopen, request as releaseRequest, requestWithWords, reviewed, rmRun, rmRunSummary, signSpec, specCheck, specReview, standing, state, takeover, withdraw,
  type ApprovalAlert, type Ctx, type FoldItem, type JiraPort, type Judge, type RunRecord, type StateOut,
} from '../release/engine.js';
import { allowance, allowanceStatus, anchorOnly, AnchorError } from '../release/allowance.js';
import { signCheck, signerCheck, specSigner, type SignerAlert } from '../release/spec-sign.js';
import { admissionBudget, commentLeaks, leakDiff, leakLine } from '../release/leaks.js';
import { releaseDir, releaseKeyPath, releaseRoot } from '../release/paths.js';
import { terminalOf } from '../release/reducer.js';
import { decisionDrift, decisionStatus, type StatusRow } from '../release/decision-drift.js';
import { strandedBlockers } from '../release/stranded.js';
import { applyDecision, type ApplyOptions } from '../release/decision-apply.js';
import { loadOrThrow, vName } from '../release/engine-core.js';
import type { VersionLines } from '../release/lines.js';
import { mergedPrOf } from '../release/close-placement.js';
import { isSerious, type TicketFacts } from '../release/operator-work.js';
import type { IssueSnap, Op, OperatorKind, Verb } from '../release/types.js';

export const liveJira: JiraPort & { addLabels(key: string, labels: string[]): Promise<void>; issue(key: string, opts?: { signal?: AbortSignal }): Promise<IssueSnap | null> } = {
  placeBacklog,
  async fixVersions(key) {
    const got = await request<{ fields?: { fixVersions?: Array<{ name?: string }> } }>('GET', `/issue/${key}?fields=fixVersions`);
    return (got.fields?.fixVersions ?? []).map((v) => v.name ?? '');
  },
  newestFixVersionEntry: (key) => newestFixVersionEntry(<T>(path: string) => request<T>('GET', path), key),
  async setFixVersion(key, op, version, leave, bound) {
    await setFixVersion(key, op, version, bound ? boundWriter('rm-apply', bound) : 'rm-apply', leave);
    writeJiraBreadcrumb(key);
  },
  async findComment(key, marker) {
    for (let startAt = 0; ; startAt += 100) {
      const page = await request<{ comments?: Array<{ id: string; body: unknown }>; total?: number }>(
        'GET', `/issue/${key}/comment?startAt=${startAt}&maxResults=100`,
      );
      const hit = (page.comments ?? []).find((c) => JSON.stringify(c.body).includes(marker));
      if (hit) return hit.id;
      if (!page.comments?.length || startAt + page.comments.length >= (page.total ?? 0)) return null;
    }
  },
  async addComment(key, markdown) {
    const got = await request<{ id: string }>('POST', `/issue/${key}/comment`, { body: markdownToAdf(markdown) });
    writeJiraBreadcrumb(key);
    return got.id;
  },
  async labels(key) {
    const got = await request<{ fields?: { labels?: string[] } }>('GET', `/issue/${key}?fields=labels`);
    return got.fields?.labels ?? [];
  },
  async removeLabels(key, labels) {
    await request('PUT', `/issue/${key}`, { update: { labels: labels.map((remove) => ({ remove })) } });
    writeJiraBreadcrumb(key);
  },
  async addLabels(key, labels) {
    await request('PUT', `/issue/${key}`, { update: { labels: labels.map((add) => ({ add })) } });
    writeJiraBreadcrumb(key);
  },
  async issue(key: string, opts: { signal?: AbortSignal } = {}) {
    const sf = sectorField();
    const fields = ['status', 'issuetype', 'priority', 'fixVersions', 'resolution', 'labels', ...(sf ? [sf] : [])].join(',');
    const got = await request<{ fields?: Record<string, unknown> & {
      status?: { name?: string; statusCategory?: { name?: string } }; issuetype?: { name?: string }; priority?: { name?: string };
      fixVersions?: Array<{ name?: string }>; resolution?: { name?: string } | null; labels?: string[];
    } }>('GET', `/issue/${key}?fields=${fields}`, undefined, undefined, { signal: opts.signal });
    const f = got.fields;
    if (!f) return null;
    return {
      key, status: f.status?.name ?? '', statusCategory: f.status?.statusCategory?.name ?? null, type: f.issuetype?.name ?? '',
      priority: f.priority?.name ?? '', fixVersions: (f.fixVersions ?? []).map((v) => v.name ?? ''),
      resolution: f.resolution?.name ?? null, sector: sectorOf(f) ?? null, labels: f.labels ?? [],
    };
  },
};

export const DOOR_PLACES = 'placement is by the door; rm-run rules every request';

const FENCED = ['chief_placement', 'operator_record', 'filed_by', 'operator_update', 'bridge_chat', 'remainder', 'follow_up_of'] as const;
const FENCED_REMEDY: Record<string, string> = {
  chief_placement: 'pass --chief-reason "<reason>"',
  remainder: 'pass --required-by <key>',
  follow_up_of: 'pass --required-by <key>',
};
export function evidenceFence(evidence: Record<string, unknown>): string | undefined {
  return FENCED.find((k) => k in evidence && !(k === 'remainder' && evidence[k] === false));
}

function chiefReasonOf(ctx: Ctx, raw: string, call: ChiefCall): string {
  let reason: string;
  try {
    reason = checkConsoleOverride(raw, call);
    operatorFence(ctx);
  } catch (e) {
    throw new RequestRefused(`release request: --chief-reason refused: ${(e as Error).message.replace(/--chief-override/g, '--chief-reason')}`);
  }
  return reason;
}

async function neverOut(ctx: Ctx, key: string, to: string | null): Promise<void> {
  let held: string[];
  try {
    held = await ctx.jira.fixVersions(key);
  } catch {
    held = readMirror(ctx.mirrorRoot).issues?.get(key)?.fixVersions ?? [];
  }
  if (!held.length) return;
  const decl = { versions: state(ctx).versions };
  if (to === null) throw new RequestRefused(`release request: --chief-reason cannot send ${key} to the backlog while it holds ${held.join(', ')}; only the operator moves a ticket out`);
  const later = held.find((h) => earlierThan(decl, h, to));
  if (later) throw new RequestRefused(`release request: --chief-reason cannot place ${key} in ${to}, later than ${later} it holds; only the operator moves a ticket out`);
}

export function ctxFor(release: string, mirrorRoot?: string): Ctx {
  if (!/^[A-Za-z0-9._-]+$/.test(release) || release === '.' || release === '..') throw new Error(`release: bad release name '${release}'`);
  const dir = releaseDir(release);
  const keyPath = releaseKeyPath(release);
  for (const p of process.env.VITEST ? [dir, keyPath] : []) {
    if (!underTmp(p)) throw new Error(`release: ${p} is outside the temp dir under vitest; set HIMMEL_RELEASE_STATE_DIR and HIMMEL_RELEASE_KEY_DIR`);
  }
  return {
    release, dir, keyPath, env: process.env, now: () => new Date(),
    jira: liveJira, mirrorRoot: mirrorRoot ?? (process.env.JIRA_PROJECT_KEY ? defaultRoot(process.env.JIRA_PROJECT_KEY) : null),
    deliveredPr: (key) => mergedPrOf(key)?.number,
  };
}

const isPr = (pr: unknown): boolean => Number.isInteger(pr) && (pr as number) > 0;

export { asksOperator, type TicketFacts } from '../release/operator-work.js';

export type Origin = 'cli' | 'create' | 'close-fold' | 'repair';

export async function ticketFacts(ctx: Ctx, key: string): Promise<TicketFacts | null> {
  const snap = readMirror(ctx.mirrorRoot).issues?.get(key);
  if (snap) return { labels: snap.labels ?? [], priority: snap.priority, open: terminalOf(snap) === null };
  try {
    const got = await request<{ fields?: { labels?: string[]; priority?: { name?: string } | null; status?: { statusCategory?: { name?: string } } } }>(
      'GET', `/issue/${key}?fields=labels,priority,status`,
    );
    const f = got?.fields;
    if (!f) return null;
    return { labels: f.labels ?? [], priority: f.priority?.name ?? '', open: f.status?.statusCategory?.name !== 'Done' };
  } catch {
    return null;
  }
}

export function refuseRequest(ctx: Ctx, o: {
  verb: Verb; key: string; from_v: string | null; to_v: string | null; why: string; evidence?: Record<string, unknown>;
  origin: Origin; ticket?: TicketFacts | null; decision?: string;
}): void {
  const why = o.why.trim();
  const tail = why.slice(why.lastIndexOf(':') + 1).trim();
  if (why.length < 8 || tail.length < 3 || PLACEHOLDER.test(tail)) {
    throw new RequestRefused(`release request: "${o.why}" is a placeholder why; say in one line why ${o.key} needs the release manager`);
  }
  const { issues, sync } = readMirror(ctx.mirrorRoot);
  const snap = issues?.get(o.key);
  const versions = snap ? state(ctx).versions : [];
  if (!snap || versions.length === 0) return;
  const held = snap.fixVersions.join(', ') || 'no version';
  const terminal = terminalOf(snap);
  if (o.verb === 'INTAKE' && terminal !== null && !isPr(o.evidence?.['pr']) && snap.fixVersions.every((v) => !versions.includes(v))) {
    throw new RequestRefused(`release request: ${o.key} is closed (${terminal}) in ${held}, outside ${ctx.release} (${versions.join(', ')}); a closed ticket outside the release takes an INTAKE only as a Done-fold naming its merged PR (--evidence '{"pr":N}')`);
  }
  if (o.verb !== 'INTAKE' && o.from_v !== null && !snap.fixVersions.includes(o.from_v)) {
    throw new RequestRefused(`release request: ${o.key} is in ${held}, not ${o.from_v} (mirror synced ${sync}); run \`jira mirror\` if the mirror is stale`);
  }
}

export const list = (s?: string) => (s ?? '').split(',').map((x) => x.trim()).filter(Boolean);
export const ver = (s?: string) => (!s || s === 'backlog' ? null : s);

export function op(kind: string, from?: string, to?: string): Op {
  const kinds: Op['kind'][] = ['add', 'remove', 'move', 'keep', 'discharge', 'none'];
  if (!kinds.includes(kind as Op['kind'])) throw new Error(`release: --op is one of ${kinds.join('|')}`);
  return { kind: kind as Op['kind'], from_v: ver(from), to_v: ver(to) };
}

export function parseFoldFile(text: string): FoldItem[] {
  return text.split('\n').flatMap((raw, i) => {
    const l = raw.replace(/#.*/, '').trim();
    if (!l) return [];
    const m = /^(\S+)\s+(\d+)$/.exec(l);
    if (!m) throw new Error(`release fold: --file line ${i + 1} is not "<key> <pr>": ${l}`);
    return [{ key: m[1], pr: Number(m[2]) }];
  });
}

const PRIORITY_ORDER = ['Highest', 'High', 'Medium', 'Low', 'Lowest'];

function linesText(v: string, l: VersionLines): string[] {
  if (l.status !== 'OK') return [`${v} lines: UNKNOWN (${l.reason})`];
  const last = l.days.at(-1);
  const out: string[] = [];
  if (last) {
    const n = Math.min(7, l.days.length);
    const from = l.days.length > 7 ? l.days[l.days.length - 8] : null;
    const rise = (f: 'came_in' | 'done') => last[f] - (from ? from[f] : 0);
    const notOperator = l.left.filter((x) => x.authority !== 'operator').length;
    out.push(`${v} as of ${l.as_of}: came in ${last.came_in} (+${rise('came_in')} in ${n} days), done ${last.done} (+${rise('done')}; ${last.closed_undelivered} closed without delivery), left ${last.left} (${notOperator} not by the operator), open ${last.open} (came in, not done, not left), Jira open ${l.jira.open}`);
    const arrived: Record<string, number> = {};
    let serious = 0;
    for (const d of l.days.slice(-n)) {
      for (const [why, k] of Object.entries(d.arrived)) arrived[why] = (arrived[why] ?? 0) + k;
      serious += d.arrived_serious;
    }
    const reasons = Object.entries(arrived).sort((x, y) => y[1] - x[1] || x[0].localeCompare(y[0])).map(([why, k]) => `${why} ${k}`);
    out.push(`${v} arrived in ${n} days: ${reasons.join(', ') || 'none'}`, `${v} arrived serious in ${n} days: ${serious}`);
  } else {
    out.push(`${v} as of ${l.as_of}: came in 0, done 0, left 0, open 0 (came in, not done, not left), Jira open ${l.jira.open}`);
  }
  const named = [...PRIORITY_ORDER, ...Object.keys(l.open_by_priority).filter((p) => !PRIORITY_ORDER.includes(p) && p !== 'none').sort(), 'none'];
  const byPriority = named.filter((p) => l.open_by_priority[p]).map((p) => `${p} ${l.open_by_priority[p]}`);
  out.push(`${v} open by priority: ${byPriority.join(', ') || 'none'}`);
  const o = l.oldest_untouched;
  out.push(o ? `${v} oldest untouched: ${o.key}, waiting ${o.days} days since ${o.since}` : `${v} oldest untouched: none`);
  const a = l.apart;
  out.push(`${v} against Jira (mirror ${l.jira.synced}): open ${l.jira.open} = ${last?.open ?? 0} counted + ${l.unrecorded.open.length} with no ledger record (${a.admitted.open.length} with a counted admissions row) + ${a.left_member.open.length} left (by a ruling or a re-freeze), still in Jira - ${a.counted_not_member.open.length} counted, no longer in Jira; closed ${l.jira.closed} = ${last?.done ?? 0} + ${l.unrecorded.closed.length} (${a.admitted.closed.length}) + ${a.left_member.closed.length} - ${a.counted_not_member.closed.length}`);
  if (l.done_undated) out.push(`${v} done with no date: ${l.done_undated}`);
  return out;
}

export function renderState(s: StateOut, budgets: Record<string, number> = {}): string {
  const out = [`release ${s.release}: ${s.status}${s.mode ? ` (${s.mode})` : ''}`];
  out.push(`inputs: ${Object.entries(s.inputs).map(([k, v]) => `${k}=${v}`).join(' ')}`);
  if (s.lease) out.push(`lease: epoch ${s.lease.epoch} ${s.lease.released ? 'released' : `held by ${s.lease.owner_doc}`}`);
  for (const [v, b] of Object.entries(s.burndown)) {
    out.push(`${v}: baseline ${b.baseline} (open ${b.baseline_open}), admitted open ${b.admitted_open}, emergency open ${b.emergency_open}, deferred out ${b.deferred_out}`);
  }
  for (const [v, l] of Object.entries(s.version_lines ?? {})) out.push(...linesText(v, l));
  const today = Object.entries(s.admissions_today).map(([v, n]) => {
    const budget = budgets[v];
    return `${v} ${n}${budget === undefined ? '' : ` of ${budget}${n > budget ? ' OVER BUDGET' : ''}`}`;
  });
  if (today.length) out.push(`operator admissions today: ${today.join(', ')}`);
  out.push(`leaks: unauthorized ${s.leaks.unauthorized.join(', ') || 'none'}; ruled-in non-member ${s.leaks.ruled_in_non_member.join(', ') || 'none'}`);
  out.push(`requests: open ${s.requests.open.join(', ') || 'none'}; claimed ${s.requests.claimed.join(', ') || 'none'}`);
  for (const c of s.remainder_conflicts ?? []) out.push(`remainder: ${c.parent} cannot close without ${c.child} (${c.phase} ${c.req}); ${c.owner}: ${c.next}`);
  if (s.stranded_blockers === null) out.push('stranded: not checked, the Jira mirror or the release ledger cannot be read');
  for (const e of s.stranded_blockers ?? []) {
    const other = e.blocker_at === null ? `out of ${e.blocked_at}` : `to ${e.blocker_at}`;
    out.push(`stranded: ${e.blocked} (${e.blocked_at}) waits on ${e.blocker} (${e.blocker_at ?? 'no version'}); chunk ${e.chunk.join(', ')}; move ${e.blocker} to ${e.blocked_at} or ${e.blocked} ${other}, or end the dependency`);
  }
  for (const u of s.unfinished_rulings ?? []) out.push(u.status === 'blocked'
    ? `unfinished: ${u.ruling} ${u.phase} ${u.key} ${u.op}; blocked: ${u.observed ?? 'membership unknown'}; ${u.owner}: ${u.next}`
    : `unfinished: ${u.ruling} ${u.phase} ${u.key} ${u.op}; ${u.owner} runs \`${u.next}\``);
  for (const i of s.integrity) out.push(`integrity: ${i}`);
  return out.join('\n');
}

const repoRoot = join(dirname(fileURLToPath(import.meta.url)), '..', '..', '..', '..');

function originSlug(): string | null {
  const r = spawnSync('git', ['-C', repoRoot, 'remote', 'get-url', 'origin'], { encoding: 'utf8', timeout: 10_000 });
  const slug = r.status === 0 ? r.stdout.trim().replace(/(\.git)?\/?$/, '').replace(/^.*[:/]([^:/]+\/[^:/]+)$/, '$1') : '';
  return /^[A-Za-z0-9][A-Za-z0-9._-]*\/[A-Za-z0-9][A-Za-z0-9._-]*$/.test(slug) ? slug : null;
}

export function sendApprovalAlert(a: ApprovalAlert): number {
  const dir = mkdtempSync(join(tmpdir(), 'version-approval-'));
  try {
    const words = join(dir, 'words.txt');
    writeFileSync(words, a.words);
    const r = spawnSync('bash', [join(repoRoot, 'scripts', 'handover', 'chief-kit', 'version-approval-alert.sh'), a.key, a.version, a.decision, String(a.open), words],
      { stdio: ['ignore', 'inherit', 'inherit'], timeout: 60_000 });
    return r.status ?? 1;
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}

export const SIGNER_ALERT_TIMEOUT_MS = 30_000;

export function sendSignerAlert(a: SignerAlert, timeoutMs = SIGNER_ALERT_TIMEOUT_MS): number {
  const seam = ['MERGE_BLOCK_ALERT_CMD', 'TELEGRAM_ACCESS_PATH', 'BRIDGE_ROOT'].find((v) => process.env[v]);
  if (seam && process.env.HIMMEL_TEST_FIXTURE !== '1') {
    console.error(`release: ${seam} is set outside a test fixture (HIMMEL_TEST_FIXTURE is not 1); the operator alert is not sent`);
    return 1;
  }
  const dir = mkdtempSync(join(tmpdir(), 'spec-signer-'));
  try {
    const words = join(dir, 'words.txt');
    writeFileSync(words, a.words);
    const note = a.kind === 'record' ? a.notes.join('; ') : a.chiefSigned.join(', ');
    const r = spawnSync('bash', [join(repoRoot, 'scripts', 'handover', 'chief-kit', 'spec-signer-alert.sh'), a.kind, a.scope, a.signer, a.decision, words, ...(note ? [note] : [])],
      { stdio: ['ignore', 'inherit', 'inherit'], timeout: timeoutMs });
    return r.status ?? 1;
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}

const readbackScript = () => join(repoRoot, 'scripts', 'handover', 'chief-kit', 'reply-readback.sh');

export function runReadbackGate(script = readbackScript()): void {
  const hookRunner = createRequire(import.meta.url)(join(repoRoot, 'scripts', 'hooks', 'run-hook-with-bash.js')) as { resolveBash: () => string | null };
  const bash = hookRunner.resolveBash();
  if (!bash) throw new Error('release operator spec: the read-back gate cannot run (no usable bash); no record written');
  const r = spawnSync(bash, [script, 'gate'], { encoding: 'utf8', timeout: 30_000, shell: false });
  if (r.status === 0) return;
  const why = r.error ? r.error.message : r.signal ? `killed by ${r.signal}` : `exit ${r.status}`;
  throw new Error(`release operator spec: the operator read-back gate refused (${why}); no record written\n${(r.stderr ?? '').trim()}`.trimEnd());
}

export const SPEC_CC_TIMEOUT_MS = 60_000;

export interface SpecCopyArgs { oid: string; keys: string; spec: string; sha: string; page: string }

const specCopyScript = () => join(repoRoot, 'scripts', 'handover', 'chief-kit', 'spec-cc.sh');

export function sealedPage(row: { spec_path?: string | null; verdicts?: Array<{ path: string; sha256: string }> }): string | null {
  if (!row.spec_path) return null;
  const page = row.spec_path.replace(/\.md$/, '.html');
  for (const v of row.verdicts ?? []) {
    const verdict = pinnedSha(v.path);
    if (!('bytes' in verdict) || verdict.sha256 !== v.sha256) continue;
    const text = verdict.bytes.toString('utf8');
    const last = text.split('\n').map((l) => l.trim()).filter(Boolean).at(-1) ?? '';
    if (!/^SPEC (CLEAN|FINDINGS \d+)$/.test(last)) continue;
    for (const m of text.matchAll(/^CONTENT-SHA256 ([0-9a-f]{64}) (\S.*)$/gm)) {
      if (resolve(dirname(v.path), m[2]) !== page) continue;
      const got = pinnedSha(page);
      if ('bytes' in got && got.sha256 === m[1]) return page;
    }
  }
  return null;
}

export function runSpecCopy(a: SpecCopyArgs, timeoutMs = SPEC_CC_TIMEOUT_MS): number {
  const seam = ['MERGE_BLOCK_ALERT_CMD', 'TELEGRAM_ACCESS_PATH', 'BRIDGE_ROOT'].find((v) => process.env[v]);
  if (seam && process.env.HIMMEL_TEST_FIXTURE !== '1') {
    console.error(`release: ${seam} is set outside a test fixture (HIMMEL_TEST_FIXTURE is not 1); the spec copy is not sent`);
    return 1;
  }
  const args = [specCopyScript(), a.oid, a.keys, a.spec, a.sha, a.page];
  const opts = { stdio: ['ignore', 'inherit', 'inherit'] as ['ignore', 'inherit', 'inherit'], timeout: timeoutMs + 5_000, killSignal: 'SIGKILL' as const };
  const bounded = spawnSync('timeout', ['-k', '2', String(timeoutMs / 1000), 'bash', ...args], opts);
  if ((bounded.error as NodeJS.ErrnoException | undefined)?.code !== 'ENOENT') return bounded.status ?? 1;
  return spawnSync('bash', args, { ...opts, timeout: timeoutMs }).status ?? 1;
}

export async function backlogAlerts(ctx: Ctx, release: string, lines: string[]): Promise<string[]> {
  const alerts: string[] = [];
  for (const l of lines) {
    const m = /^RULING \S+ \S+ (INTAKE|REVERSION) (\S+) \S+ \S+ (BACKLOG|KEEP) .*? — .*?: (.*)$/s.exec(l);
    if (!m || (m[1] === 'INTAKE') !== (m[3] === 'BACKLOG')) continue;
    const door = / — door:/.test(l);
    if (door && m[3] === 'KEEP') continue;
    const t = await ticketFacts(ctx, m[2]);
    const kinds = [t && !door && isSerious(t.priority) ? t.priority : null, t?.labels.includes('security') ? 'security' : null].filter((k) => k !== null);
    if (kinds.length) alerts.push(`RM-RUN ${release} alert: ${m[2]} ${kinds.join(' and ')} BACKLOG: ${m[4].split('\n')[0]}`);
  }
  return alerts;
}

export function judgeFor(_ctx: Ctx): Judge {
  return doorJudge;
}

async function admissionBudgets(versions: string[]): Promise<Record<string, number>> {
  const out: Record<string, number> = {};
  const project = projectKey();
  try {
    const known = await fetchVersions(project);
    for (const v of versions) {
      const budget = admissionBudget(known.find((k) => k.name === v)?.description);
      if (budget !== undefined) out[v] = budget;
    }
  } catch { }
  return out;
}

const READ_ONLY_VERBS = new Set(['state', 'drift', 'leaks', 'spec-check', 'signer-check', 'sign-check', 'core-check', 'core-check-batch', 'bucket-check', 'allowance-status']);

export const REPAIR_READ_DEADLINE_MS = 5000;

export function repairGetter(deadlineMs: number = REPAIR_READ_DEADLINE_MS): Getter {
  return async <T>(path: string): Promise<T> => {
    const targetUrl = `${baseUrl()}/rest/api/3${path}`;
    const auth = authHeader();
    const state = { url: targetUrl };
    const abort = new AbortController();
    let timer: ReturnType<typeof setTimeout> | undefined;
    const deadline = new Promise<never>((_, reject) => {
      timer = setTimeout(() => {
        abort.abort();
        reject(new Error(`cannot reach ${hostOf(state.url)}: read of ${path.split('?')[0]} timed out`));
      }, deadlineMs);
    });
    const read = async (): Promise<T> => {
      let text: string;
      try {
        const res = await fetchFollowingRedirects(targetUrl, { method: 'GET', headers: { Authorization: auth, Accept: 'application/json' } }, abort.signal, state);
        if (!res.ok) throw new Error(`HTTP ${res.status}`);
        text = await res.text();
      } catch (err) {
        if (abort.signal.aborted || (err instanceof Error && (/^HTTP \d{3}$/.test(err.message) || err.message.startsWith('cannot reach ')))) throw err;
        throw new Error(formatNetworkError(state.url, err), { cause: err });
      }
      return JSON.parse(text) as T;
    };
    try {
      return await Promise.race([read(), deadline]);
    } finally {
      clearTimeout(timer);
    }
  };
}

const runGh = (args: string[]): string => execFileSync('gh', args, { encoding: 'utf8', timeout: 60_000, maxBuffer: 16 * 1024 * 1024 });

const TEST_RUN_GUARD = join(dirname(fileURLToPath(import.meta.url)), '../../../lib/test-run-guard');

function refuseTestWrite(verb: string): void {
  let root: string;
  try {
    root = releaseRoot();
  } catch {
    return;
  }
  const r = spawnSync('bash', [TEST_RUN_GUARD, 'check', `jira-release-${verb}`, root], { stdio: ['ignore', 'inherit', 'inherit'] });
  if (r.status === 77) throw new Error(`release ${verb}: refused, nothing was written`);
}

export { refuseTestJiraPost };

export function refuseTestKeyMint(release: string): void {
  const real = process.env.HIMMEL_RELEASE_KEY_DIR === undefined ? ['--real'] : [];
  const r = spawnSync('bash', [TEST_RUN_GUARD, 'check', ...real, 'jira-release-key-mint', releaseKeyPath(release)], { stdio: ['ignore', 'inherit', 'inherit'] });
  if (r.status === 77) throw new Error('release operator declare: refused, nothing was written');
}

const JIRA_POSTING_VERBS = new Set(['apply', 'rm-run', 'decision-apply']);

async function applyAndReport(ctx: Ctx, oId: string, o: ApplyOptions): Promise<void> {
  const got = await applyDecision(ctx, oId, judgeFor(ctx), o);
  for (const l of got.lines) (l.startsWith('UNAPPLIED ') ? console.error : console.log)(l);
  for (const h of got.hints) console.error(`hint: ${h}`);
  if (got.unapplied.length) process.exitCode = 2;
}

const PLACEMENT_OPS = new Set(['add', 'remove', 'move']);

const driftLine = (r: StatusRow): string =>
  `DRIFT ${r.o} ${r.key} ${r.op} ${vName(r.from)}→${vName(r.to)} jira=${r.jira === 'unknown' ? 'unknown' : r.jira.join(',') || 'none'} `
  + (r.request ?? (r.ruling ? `${r.ruling.id} ${r.ruling.phase}` : 'unfiled'));

async function liveVersions(ctx: Ctx, keys: string[]): Promise<Map<string, string[]>> {
  const out = new Map<string, string[]>();
  const queue = [...keys];
  const read = async (key: string): Promise<void> => {
    let timer: NodeJS.Timeout | undefined;
    try {
      const got = await Promise.race([
        ctx.jira.fixVersions(key),
        new Promise<never>((_, reject) => { timer = setTimeout(() => reject(new Error('timeout')), LIVE_LOOKUP_MS); }),
      ]);
      out.set(key, got);
    } catch {
      out.delete(key);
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

async function driftOf(release: string, o: { version?: string; keys?: string; mirrorRoot?: string }): Promise<void> {
  const ctx = ctxFor(release, o.mirrorRoot);
  const fault = chainFault(ctx);
  if (fault !== undefined) {
    console.log(`UNKNOWN ${fault}`);
    process.exitCode = 1;
    return;
  }
  const l = loadOrThrow(ctx);
  const issues = readMirror(ctx.mirrorRoot).issues;
  if (issues === null) {
    console.log('UNKNOWN mirror');
    process.exitCode = 1;
    return;
  }
  const terminal = (k: string): string | null => terminalOf(issues.get(k));
  const open = decisionStatus(l, () => undefined, terminal).filter((r) => !r.terminal).map((r) => r.key);
  const held = await liveVersions(ctx, open);
  const rows = decisionStatus(l, (k) => held.get(k), terminal);
  const drift = decisionDrift(rows, o.version);
  for (const r of drift) console.log(driftLine(r));
  for (const key of list(o.keys)) {
    const r = rows.find((x) => x.key === key);
    if (!r) console.log(`NONE ${key}`);
    else if (r.terminal) console.log(`TERMINAL ${key}`);
    else if (r.landed === true) console.log(`OK ${r.o} ${key}`);
  }
  for (const e of strandedBlockers(l, issues)) {
    if (o.version && e.blocked_at !== o.version && e.blocker_at !== o.version) continue;
    console.log(`STRANDED ${e.blocked} ${e.blocked_at} blocked-by ${e.blocker} ${e.blocker_at ?? 'none'} chunk ${e.chunk.join(',')}`);
  }
  console.log(`DRIFT ${release}${o.version ? ` ${o.version}` : ''}: ${drift.length} rows`);
  if (drift.length) process.exitCode = 1;
}

export function registerRelease(program: Command): void {
  const rel = program.command('release').description('Release ledger: placement rulings, lease and burn-down state');
  rel.command('repair-backlog <keys...>')
    .description('Preview legacy backlog label repairs for explicit issue keys')
    .option('--apply', 'Perform the reported transitions and label removals')
    .action(async (keys: string[], o: { apply?: boolean }) => {
      if (keys.some((key) => !ISSUE_KEY.test(key))) throw new Error('Expected Jira issue keys');
      for (const key of new Set(keys)) console.log(await placeBacklog(key, 'repair', !!o.apply));
    });
  rel.hook('preAction', (_release, action) => {
    const verb = action.name();
    const postsToJira = action.parent === rel
      && ((verb === 'leaks' && Boolean(action.opts().comment)) || (verb === 'repair-backlog' && Boolean(action.opts().apply)) || JIRA_POSTING_VERBS.has(verb));
    if (postsToJira) refuseTestJiraPost(`release ${verb}`);
    const readOnly = action.parent === rel && (READ_ONLY_VERBS.has(verb) || ((verb === 'repair' || verb === 'repair-backlog') && !action.opts().apply)) && !postsToJira;
    if (!readOnly) refuseTestWrite(verb);
  });

  rel.command('state <release>')
    .description('Effective release state from the one reducer (never a clean result on unknown input)')
    .option('--json', 'Print the full state as JSON')
    .option('--mirror-root <dir>', 'Jira mirror directory (default: the JIRA_PROJECT_KEY mirror)')
    .action(async (release: string, o: { json?: boolean; mirrorRoot?: string }) => {
      const s = state(ctxFor(release, o.mirrorRoot));
      const budgets = s.status === 'OK' ? await admissionBudgets(s.versions) : {};
      console.log(o.json ? JSON.stringify({ ...s, admission_budget: budgets }, null, 2) : renderState(s, budgets));
      if (s.status !== 'OK') process.exitCode = 3;
    });

  rel.command('drift <release>')
    .description('Placement decisions Jira does not match, read live: DRIFT lines then a count; exit 1 on any row, a chain fault or an unreadable mirror. Read-only')
    .option('--version <v>', 'Only rows that move into or out of this version')
    .option('--keys <list>', 'Comma-separated keys; each also prints OK, NONE or TERMINAL')
    .option('--mirror-root <dir>', 'Jira mirror directory (default: the JIRA_PROJECT_KEY mirror)')
    .action((release: string, o: { version?: string; keys?: string; mirrorRoot?: string }) => driftOf(release, o));

  rel.command('leaks <version>')
    .description('Open tickets in a frozen version that are in neither its frozen set nor the admissions ledger')
    .option('--mirror-root <dir>', 'Jira mirror directory (default: the JIRA_PROJECT_KEY mirror)')
    .option('--comment', 'Post one comment on each leak (a leak already commented is skipped)')
    .action(async (version: string, o: { mirrorRoot?: string; comment?: boolean }) => {
      const found = (await fetchVersions(projectKey())).find((v) => v.name === version);
      if (!found) throw new Error(`release leaks: no version named "${version}"`);
      const frozen = parseFrozen(found.description);
      if (!frozen) throw new Error(`release leaks: ${version} is not frozen (no frozen: and frozen-keys: lines in its description)`);
      const mirror = readMirror(o.mirrorRoot ?? defaultRoot(projectKey()));
      if (!mirror.issues) throw new Error('release leaks: the Jira mirror is missing or unreadable, so no leak result');
      const leaks = leakDiff(version, frozen.keys, mirror.issues, readAdmissions(version));
      if (leaks.length === 0) console.log(`leaks ${version}: none (mirror synced ${mirror.sync})`);
      for (const key of leaks) console.log(leakLine(key, version, frozen.date));
      if (o.comment) await commentLeaks(liveJira, leaks, version, frozen.date);
    });

  rel.command('spec-check <keys...>')
    .description('Per key: SPEC ok, SPEC-STALE or NO-SPEC from the signed spec records of every declared release; exit 1 unless all are SPEC ok')
    .option('--mirror <dir>', 'Jira mirror directory, for a sub-task\'s parent (default: the JIRA_PROJECT_KEY mirror)')
    .option('--kinds <list>', 'Comma-separated record kinds that count: spec, spec-review', 'spec')
    .option('--plan <file>', 'A plan file each SPEC ok key\'s live record must bind by realpath and sha256; a key that does not prints PLAN-UNBOUND on stderr, and the exit is 1')
    .action((keys: string[], o: { mirror?: string; kinds: string; plan?: string }) => {
      const kinds = list(o.kinds);
      const bad = kinds.filter((k) => k !== 'spec' && k !== 'spec-review');
      if (!kinds.length || bad.length) throw new Error(`release spec-check: --kinds takes spec and spec-review, not '${o.kinds}'`);
      const mirror = o.mirror ?? (process.env.JIRA_PROJECT_KEY ? defaultRoot(process.env.JIRA_PROJECT_KEY) : null);
      const r = specCheck(process.env, keys, mirror, { kinds: kinds as OperatorKind[], plan: o.plan });
      for (const l of r.lines) console.log(l);
      for (const n of r.notes) console.error(n);
      for (const warning of r.warnings) console.error(`WARN ${warning}`);
      if (!r.ok) process.exitCode = 1;
    });

  rel.command('signer-check <keys...>')
    .description('Per key: SIGNER <K> chief|operator <governing id|policy:always-operator|default>, SIGNER <K> operator <id> via <V>, or UNKNOWN <K> <why>; who must sign its spec now. The answer follows policy.specSignerPolicy in ~/.himmel/config.json. Read-only; exit 0')
    .option('--spec <file>', 'A spec file: a ticket its header names at operator voids the chief for every key')
    .option('--mirror <dir>', 'Jira mirror directory, for a sub-task\'s parent (default: the JIRA_PROJECT_KEY mirror)')
    .action((keys: string[], o: { spec?: string; mirror?: string }) => {
      const mirror = o.mirror ?? (process.env.JIRA_PROJECT_KEY ? defaultRoot(process.env.JIRA_PROJECT_KEY) : null);
      const specText = o.spec === undefined ? undefined : readFileSync(o.spec, 'utf8');
      const policy = specSignerPolicy();
      console.error(`signer policy: ${policy.value} (${policy.layer})${policy.value === 'invalid' ? ': ' + policy.reason : ''}`);
      for (const l of signerCheck(process.env, keys, mirror, { specText, policy })) console.log(l);
    });

  rel.command('allowance-status')
    .description('A version\'s live-proof spend allowance, read fail-closed from every declared release\'s signed operator chain, with the release root, its bucket and seam_moved. Read-only')
    .requiredOption('--version <v>', 'The version whose allowance to read')
    .requiredOption('--json', 'Print the result as JSON')
    .action((o: { version: string }) => {
      try {
        console.log(JSON.stringify(allowanceStatus(o.version)));
      } catch (e) {
        console.error((e as Error).message.replace(/[\r\n]+/g, ' '));
        process.exitCode = 2;
      }
    });

  rel.command('sign-check')
    .description('The signing verbs\' byte checks on a spec and its critic returns: SIGN-CHECK OK (exit 0) or SIGN-CHECK REFUSED: <the signing message> (exit 1); a usage error exits 2. Read-only')
    .option('--keys <list>', 'Comma-separated keys the spec covers')
    .option('--spec <path>', 'The spec file')
    .option('--plan <path>', 'The spec\'s plan file; --route spec-review needs it')
    .option('--verdict <path>', 'A critic verdict file; give each one the signing verb would be given', (v: string, all: string[]) => [...all, v], [] as string[])
    .option('--route <route>', 'The signing verb to check for: spec or spec-review', 'spec')
    .option('--source-root <path>', 'With --route spec: the citation root, as release operator spec takes it')
    .exitOverride((e) => process.exit(e.exitCode ? 2 : 0))
    .action((o: { keys?: string; spec?: string; plan?: string; verdict: string[]; route: string; sourceRoot?: string }) => {
      const route = o.route === 'spec' || o.route === 'spec-review' ? o.route : undefined;
      if (!o.keys || !o.spec || !o.verdict.length || !route || (route === 'spec-review' && o.sourceRoot !== undefined)) {
        console.error('release sign-check: usage: --keys <K[,K]> --spec <spec> [--plan <plan>] --verdict <return> [--verdict <return>] [--route spec|spec-review] [--source-root <dir>, route spec only]');
        process.exitCode = 2;
        return;
      }
      try {
        const r = signCheck({ keys: list(o.keys), spec: o.spec, plan: o.plan, verdicts: o.verdict, route, sourceRoot: o.sourceRoot });
        console.log(`SIGN-CHECK OK spec-sha=${r.specSha} plan-sha=${r.planSha ?? 'none'}`);
      } catch (e) {
        console.log(`SIGN-CHECK REFUSED: ${(e as Error).message}`);
        process.exitCode = 1;
      }
    });

  rel.command('bucket-check <keys...>')
    .description('Per key, first match: FAILED <why>, NONE <mirror>, APPROVED decision= record=, DONE, IN current= via=, or '
      + 'OUTSIDE <versions|none> current= open=; whether the key is in the current version\'s bucket. Read-only; exit 0 once every key has its line')
    .requiredOption('--mirror <dir>', 'The key project\'s Jira mirror directory; required, with no JIRA_PROJECT_KEY fallback')
    .action(async (keys: string[], o: { mirror: string }) => {
      const lines = await bucketCheck(process.env, keys, o.mirror, { get: repairGetter(), deadlineMs: REPAIR_READ_DEADLINE_MS, now: new Date(), cli: resolve(process.argv[1]) });
      for (const l of lines) console.log(l);
    });

  rel.command('for-project <project>')
    .description('The verified declarations naming the project, as [{release, current, versions}]; [] when none does. '
      + 'Exits 1 when the release root cannot be resolved or a declaration that could name it does not parse or verify. Read-only')
    .option('--json', 'Print JSON (the only output form)')
    .action((project: string) => {
      const decls = releaseForProject(process.env, project);
      if (decls === 'unreadable') throw new Error(`release for-project: the declarations naming ${project} cannot be read (set USER_SLUG or HIMMEL_RELEASE_STATE_DIR, and check each release.json)`);
      console.log(JSON.stringify(decls.map(({ release, current, versions }) => ({ release, current, versions }))));
    });

  rel.command('core-check')
    .description('Per key: CORE, REVIEW, BYPASS, UNKNOWN or NOT-CORE from scripts/ci/core-paths.txt, the mirror and the '
      + 'core-bypass and core-snapshot records of every declared release (a rename or bulk change touching core is REVIEW)')
    .requiredOption('--paths <paths>', 'Comma-separated repository-relative files or directories the change touches; for a rename pass both the old and the new path')
    .requiredOption('--key <keys...>', 'Ticket key(s) of the worker')
    .option('--change-class <class>', 'rename or bulk: a mechanical change, ruled case by case')
    .option('--core-paths <file>', 'Core list (default: scripts/ci/core-paths.txt of this checkout)')
    .option('--widen-reason <why>', 'Let a core list matching more than 2 % of tracked files proceed, with this reason on the record')
    .option('--docs-only', 'The worker touches docs only: a key core by its label alone is a design worker and BYPASS')
    .option('--mirror <dir>', 'Jira mirror directory (default: the JIRA_PROJECT_KEY mirror); a key with no mirror file is UNKNOWN')
    .action((o: { paths: string; key: string[]; changeClass?: string; corePaths?: string; widenReason?: string; docsOnly?: boolean; mirror?: string }) => {
      if (o.changeClass !== undefined && o.changeClass !== 'rename' && o.changeClass !== 'bulk') {
        throw new Error('release core-check: --change-class is rename or bulk');
      }
      const inputs = loadCoreInputs(o);
      if (inputs.guardLine) console.log(inputs.guardLine);
      for (const l of coreGroupLines(inputs, o.paths, o.key, { changeClass: o.changeClass, docsOnly: o.docsOnly })) console.log(l);
    });

  rel.command('core-check-batch <file>')
    .description('core-check for many groups in one process: <file> is a JSON list of {"paths": "<the --paths string>", "keys": [...]}; '
      + 'prints an optional CORE-PATHS-WIDE line, then per group "== <n>" and that group\'s core-check lines; any fault prints nothing and exits 1')
    .option('--core-paths <file>', 'Core list (default: scripts/ci/core-paths.txt of this checkout)')
    .option('--widen-reason <why>', 'Let a core list matching more than 2 % of tracked files proceed, with this reason on the record')
    .option('--mirror <dir>', 'Jira mirror directory (default: the JIRA_PROJECT_KEY mirror); a key with no mirror file is UNKNOWN')
    .action((file: string, o: { corePaths?: string; widenReason?: string; mirror?: string }) => coreCheckBatch(file, o));

  rel.command('repair <release>')
    .description('Classify every Fix Version mismatch into one lane and print the plan as JSON; a dry run writes nothing, --apply files, folds and writes the held file (the chief)')
    .option('--apply', 'File requests, fold finished keys and write repair-held.json (never a Fix Version)')
    .option('--repo <owner/name>', 'The GitHub repo every gh lookup names (required)')
    .option('--mirror-root <dir>', 'Jira mirror directory (default: the JIRA_PROJECT_KEY mirror)')
    .action(async (release: string, o: { apply?: boolean; repo?: string; mirrorRoot?: string }) => {
      const report = await repairRun(ctxFor(release, o.mirrorRoot), { repo: o.repo ?? null, apply: o.apply, get: repairGetter(), gh: runGh, refuse: refuseRequest });
      console.log(JSON.stringify(report, null, 2));
      if (report.status === 'stopped') process.exitCode = 3;
      else if (report.status === 'error') process.exitCode = 2;
    });

  rel.command('unfork <release>')
    .description('Take out the last row of a release log when two runs wrote it and the row before it from the same state (the chief); without --apply it only shows the row')
    .requiredOption('--log <name>', FORK_LOGS.join(' | '))
    .option('--apply', 'Keep a full copy beside the log, take the row out and record it in fork-repairs.jsonl')
    .action((release: string, o: { log: string; apply?: boolean }) => {
      if (!FORK_LOGS.includes(o.log as ForkLog)) throw new Error(`release unfork: --log is one of ${FORK_LOGS.join(', ')}`);
      const got = repairFork(ctxFor(release), { log: o.log as ForkLog, apply: o.apply === true });
      console.log(`${o.apply ? `REMOVED from ${got.log}.jsonl, full copy in ${got.copy}` : `WOULD REMOVE from ${got.log}.jsonl`}: ${JSON.stringify(got.removed)}`);
      if (o.apply) console.log('Run the command that wrote this row again.');
    });

  rel.command('repair-state <release>')
    .description('Print the version repair\'s one state record (off|idle|running|held|lost, reason, signature, held keys, the operator command, the launch-attempt clock); a crashed run reads lost')
    .option('--json', 'Print the record as JSON')
    .option('--repo <owner/name>', 'The GitHub repo the operator command names (default: this checkout\'s origin)')
    .option('--attempt', 'Record a launch attempt before the detached repair start (the tick\'s one prepare step); exits 3 while a run is alive, 2 under a worker fence')
    .action((release: string, o: { json?: boolean; repo?: string; attempt?: boolean }) => {
      const repo = o.repo ?? originSlug();
      const out = o.attempt ? attemptLaunch(ctxFor(release), { repo }) : { ok: true as const, record: repairStateOf(ctxFor(release), { repo }) };
      const got = out.record;
      const refusal = out.ok ? '' : out.why === 'fenced' ? `fenced: ${out.detail}` : out.why;
      const tail = o.attempt ? `; attempt ${out.ok ? 'recorded' : `refused (${refusal})`}, ${got.attempts} so far` : '';
      if (o.json && !out.ok && out.why === 'fenced') console.error(`repair-state ${release}${tail}`);
      if (o.json) console.log(JSON.stringify(got));
      else console.log(`repair-state ${release}: ${got.state}${got.reason ? ` (${got.reason})` : ''}; held ${got.held_keys.length}, unfiled ${got.unfiled}${got.operator_command ? `; run: ${got.operator_command}` : ''}${tail}`);
      if (!out.ok) process.exitCode = out.why === 'busy' ? 3 : 2;
    });

  rel.command('request <release>')
    .description('Queue a placement request for the release manager (the chief writes these)')
    .requiredOption('--verb <verb>', 'INTAKE | REVERSION | DISCHARGE')
    .requiredOption('--key <key>', 'Issue key')
    .option('--from <version>', 'Source version, or backlog', 'backlog')
    .option('--to <version>', 'Target version, or backlog', 'backlog')
    .requiredOption('--why <text>', 'One line: why the request exists')
    .option('--evidence <json>', 'Evidence object as JSON', '{}')
    .option('--decision <n>', 'The operator decision whose words this request records (its specs/decisions verbatim file); optional for every filer, since the door rules the request')
    .option('--words <text>', 'The operator\'s exact words in that file; with --decision, recorded as an O- record the request cites')
    .option('--required-by <key>', 'The open current-version ticket that cannot close without this one: records the remainder in the evidence (follow_up_of, remainder)')
    .option('--chief-reason <reason>', 'The chief places the ticket at --to with this reason (chief session only, never from a worker); never later than a version the key holds')
    .option('--mirror-root <dir>', 'Jira mirror directory (default: the JIRA_PROJECT_KEY mirror)')
    .action(async (release: string, o: { verb: string; key: string; from: string; to: string; why: string; evidence: string; decision?: string; words?: string; requiredBy?: string; chiefReason?: string; mirrorRoot?: string }) => {
      if (!['INTAKE', 'REVERSION', 'DISCHARGE'].includes(o.verb)) throw new Error('release request: --verb is INTAKE, REVERSION or DISCHARGE');
      const evidence: unknown = JSON.parse(o.evidence);
      if (!evidence || typeof evidence !== 'object' || Array.isArray(evidence)) throw new Error('release request: --evidence is a JSON object');
      const forged = evidenceFence(evidence as Record<string, unknown>);
      if (forged) throw new RequestRefused(`release request: --evidence may not carry ${forged}; ${FENCED_REMEDY[forged] ?? 'that field is written only by its own path'}`);
      if (o.requiredBy !== undefined) {
        const have = (evidence as Record<string, unknown>)['follow_up_of'];
        if (!/^[A-Z][A-Z0-9]*-\d+$/.test(o.requiredBy) || o.requiredBy === o.key) throw new RequestRefused(`release request: --required-by names another ticket key, not "${o.requiredBy}"`);
        if (have !== undefined && have !== o.requiredBy) throw new RequestRefused(`release request: --evidence follow_up_of ${String(have)} contradicts --required-by ${o.requiredBy}`);
        Object.assign(evidence, { follow_up_of: o.requiredBy, remainder: true });
      }
      const ctx = ctxFor(release, o.mirrorRoot);
      if (o.chiefReason !== undefined) {
        const call = chiefCall();
        const reason = chiefReasonOf(ctx, o.chiefReason, call);
        const { thread } = call;
        await neverOut(ctx, o.key, ver(o.to));
        Object.assign(evidence, { chief_placement: { reason, ...(thread && { thread }), ts: ctx.now().toISOString() } });
      }
      if (o.decision !== undefined && o.words === undefined) throw new RequestRefused('release request: --decision needs --words "<the operator\'s exact words>"');
      if (o.words !== undefined && o.decision === undefined) throw new RequestRefused('release request: --words needs --decision <n>, the decision whose file holds them');
      const row = { verb: o.verb as Verb, key: o.key, from_v: ver(o.from), to_v: ver(o.to), why: o.why };
      refuseRequest(ctx, { ...row, evidence: evidence as Record<string, unknown>, origin: 'cli' });
      if (o.decision !== undefined && o.words !== undefined) {
        const applies = o.verb === 'INTAKE' || o.verb === 'REVERSION';
        if (applies) refuseTestJiraPost('release request');
        const got = requestWithWords(ctx, { ...row, evidence: evidence as Record<string, unknown>, from: 'console' }, { decision: o.decision, words: o.words, pointer: applies });
        console.log(`OPERATOR ${got.operator.id} (decision ${o.decision}, the operator's words)`);
        if (got.withdrawn) console.log(`WITHDRAWN ${got.withdrawn.req} (${got.withdrawn.state})`);
        console.log(`REQ ${got.request.req}`);
        if (applies) await applyAndReport(ctx, got.operator.id, { justRecorded: true });
        return;
      }
      const r = releaseRequest(ctx, { ...row, evidence: evidence as Record<string, unknown>, from: 'console' });
      console.log(`REQ ${r.req}`);
      if (r.state !== 'open' && !r.state.startsWith('claimed:')) {
        console.error(`release request: ${r.req} is already ${r.state} and nothing in this ask is new, so none was queued; \`jira release state ${release} --json\` lists its refused_asks remedy (new facts or evidence, the operator's words, or an ack)`);
      }
    });

  rel.command('decision-apply <release> <oid>')
    .description('Apply a recorded placement decision to Jira now: the same step as `operator decision`, for a row that is still unapplied (the chief)')
    .option('--mirror-root <dir>', 'Jira mirror directory (default: the JIRA_PROJECT_KEY mirror)')
    .action(async (release: string, oid: string, o: { mirrorRoot?: string }) => {
      const ctx = ctxFor(release, o.mirrorRoot);
      operatorFence(ctx);
      await applyAndReport(ctx, oid, { onWill: (line) => console.log(line) });
    });

  rel.command('pull <release>')
    .description('Queue one INTAKE per open blocker of a current-version ticket that sits outside it, under the standing blocker-pull record (the chief; a re-run queues none)')
    .option('--max <n>', 'Requests to file in one run', String(PULL_MAX))
    .option('--dry-run', 'List the rows and file nothing')
    .option('--mirror-root <dir>', 'Jira mirror directory (default: the JIRA_PROJECT_KEY mirror)')
    .action((release: string, o: { max: string; dryRun?: boolean; mirrorRoot?: string }) => {
      if (!/^[1-9]\d*$/.test(o.max)) throw new Error('release pull: --max needs a positive whole number');
      const out = pull(ctxFor(release, o.mirrorRoot), { max: Number(o.max), dryRun: o.dryRun });
      const filed = new Map(out.filed.map((r) => [r.key, r.req]));
      for (const r of out.rows) {
        const line = `PULL ${r.key} for ${r.blocks.join(',')} from ${r.from_v ?? 'backlog'} to ${r.to_v}`;
        console.log(filed.has(r.key) ? `${line} REQ ${filed.get(r.key)}` : out.deferred.includes(r) ? `${line} DEFERRED` : line);
      }
      for (const k of out.skipped) console.log(`PULL-SKIP ${k} epic`);
      for (const k of out.unknown) console.log(`PULL-UNKNOWN ${k}`);
    });

  rel.command('withdraw <release>')
    .description('Retire an open, claimed or held request with a reason (the chief, never a worker)')
    .requiredOption('--req <id>', 'Request id (Q-<R>-NNNN)')
    .requiredOption('--reason <text>', 'Why the request is withdrawn')
    .option('--by <O-id>', 'The operator decision row that settles it; it must cover the request\'s key')
    .action(async (release: string, o: { req: string; reason: string; by?: string }) => {
      const ctx = ctxFor(release);
      const r = withdraw(ctx, o);
      console.log(`WITHDRAWN ${r.req} (${r.state}): ${r.reason}`);
      if (r.verb === 'INTAKE') await clearProposedLabels(ctx.jira, r.key);
    });

  rel.command('ack <release>')
    .description('End a refused ask the chief holds right: one signed events row (the chief; never an operator-asked key)')
    .requiredOption('--ruling <id>', 'The refusing ruling (R-<R>-NNNN), as state --json lists it under refused_asks')
    .requiredOption('--reason <text>', 'Why the refusal is right')
    .option('--mirror-root <dir>', 'Jira mirror directory (default: the JIRA_PROJECT_KEY mirror)')
    .action((release: string, o: { ruling: string; reason: string; mirrorRoot?: string }) => {
      const e = ack(ctxFor(release, o.mirrorRoot), { ruling: o.ruling, reason: o.reason });
      console.log(`ACK ${e.key}@${e.ruling}: ${e.reason}`);
    });

  rel.command('reviewed <release>')
    .description('Clear an entry of the priority review, chief placements or asks apart: one signed events row (the chief)')
    .option('--ruling <id>', 'The listed ruling (R-<R>-NNNN) to clear')
    .option('--through <id>', 'Clear every entry of that ruling\'s own list up to and including it')
    .requiredOption('--reason <text>', 'What you checked or relayed')
    .option('--mirror-root <dir>', 'Jira mirror directory (default: the JIRA_PROJECT_KEY mirror)')
    .action((release: string, o: { ruling?: string; through?: string; reason: string; mirrorRoot?: string }) => {
      const e = reviewed(ctxFor(release, o.mirrorRoot), { ruling: o.ruling, through: o.through, reason: o.reason });
      console.log(`REVIEWED ${e.key}@${e.ruling}${e.through === undefined ? '' : ' (through)'}: ${e.reason}`);
    });

  rel.command('rm-run <release>')
    .description('Rule every pending request in one on-demand batch: lease, claim, the door rules each, apply, release (the chief)')
    .option('--doc <path>', 'Absolute run doc to take the lease as (after an operator takeover of a crashed run)')
    .option('--mirror-root <dir>', 'Jira mirror directory (default: the JIRA_PROJECT_KEY mirror)')
    .action(async (release: string, o: { doc?: string; mirrorRoot?: string }) => {
      const ctx = ctxFor(release, o.mirrorRoot);
      const stop = new AbortController();
      const signals: NodeJS.Signals[] = ['SIGTERM', 'SIGINT', 'SIGHUP'];
      const onSignal = (sig: NodeJS.Signals) => {
        for (const s of signals) process.off(s, onSignal);
        stop.abort(new Error(`rm-run: stopped by ${sig}; nothing more ruled`));
      };
      for (const s of signals) process.on(s, onSignal);
      const judgeLine: string[] = [];
      let lines: string[];
      try {
        lines = await rmRun(ctx, judgeFor(ctx), {
          doc: o.doc, session: `rm-run-${process.pid}`, signal: stop.signal,
          onJudge: (n, ms) => { judgeLine.push(`RM-RUN ${release} judge: ${n} requests, ${ms} ms`); },
        });
      } catch (e) {
        const r = e as Partial<RunRecord>;
        for (const l of [...(r.runLines ?? []), ...judgeLine]) console.log(l);
        if (r.runDoc) console.log(`RM-RUN ${release} run record: ${r.runDoc}`);
        throw e;
      } finally {
        for (const s of signals) process.off(s, onSignal);
      }
      for (const l of [...lines, ...judgeLine]) console.log(l);
      const summary = rmRunSummary(release, lines);
      if (summary) console.log(summary);
      for (const a of await backlogAlerts(ctx, release, lines)) console.log(a);
      if (lines.some((l) => /^(REFUSED|PENDING) /.test(l))) process.exitCode = 2;
    });

  rel.command('claim <release>')
    .description('Parked: placement is by the door; rm-run claims and rules every request')
    .action(() => {
      throw new RequestRefused(DOOR_PLACES);
    });

  rel.command('rule <release>')
    .description('Parked: placement is by the door; rm-run rules every request')
    .requiredOption('--req <id>', 'Request id (Q-<R>-NNNN)')
    .requiredOption('--outcome <outcome>', 'ADMIT | BACKLOG | AD-HOC | MOVE | KEEP | ACCEPT | REJECT')
    .requiredOption('--op <kind>', 'add | remove | move | keep | discharge | none')
    .option('--from <version>', 'Source version, or backlog', 'backlog')
    .option('--to <version>', 'Target version, or backlog', 'backlog')
    .option('--sector <sector>', 'The ticket sector (required only when a Sector field is configured)', '')
    .requiredOption('--ground <ground>', 'The ground of the ruling (e.g. regression, frozen-set, found-work)')
    .option('--reason <text>', 'One-line reason')
    .option('--reason-file <path>', 'Read the reason from a file')
    .option('--supersedes <ids>', 'Comma-separated rulings (or baseline-<v>-g<n>) this replaces', '')
    .option('--authority <kind>', 'rm | operator | import', 'rm')
    .option('--ref <id>', 'The O- record (operator) or source (import)')
    .action(() => {
      throw new RequestRefused(DOOR_PLACES);
    });

  rel.command('apply <release> <ruling>')
    .description('Apply a ruling to Jira, read it back and post its receipt comment (idempotent)')
    .action(async (release: string, id: string) => {
      console.log((await apply(ctxFor(release), id)).line);
    });

  rel.command('fold <release>')
    .description('Record finished tickets as delivered in a version: one signed events row per key (the chief)')
    .requiredOption('--to <version>', 'The version the work was delivered in')
    .option('--key <key>', 'One issue key (with --pr)')
    .option('--pr <n>', 'The delivering PR number (with --key)')
    .option('--file <path>', 'Batch: one "<key> <pr>" per line; blank lines and # comments are ignored')
    .option('--mirror-root <dir>', 'Jira mirror directory (default: the JIRA_PROJECT_KEY mirror)')
    .action((release: string, o: { to: string; key?: string; pr?: string; file?: string; mirrorRoot?: string }) => {
      if (!o.file === !o.key || (o.key && !o.pr) || (o.file && o.pr)) throw new Error('release fold: give --key with --pr, or --file');
      if (o.pr !== undefined && !/^\d+$/.test(o.pr)) throw new Error('release fold: --pr needs a decimal PR number');
      const items = o.file ? parseFoldFile(readBodyFile(o.file, '--file')) : [{ key: o.key as string, pr: Number(o.pr) }];
      const out = fold(ctxFor(release, o.mirrorRoot), { to: o.to, items });
      for (const e of out.folded) console.log(`FOLD ${e.key} → ${o.to} (PR ${e.pr})`);
      for (const k of out.already) console.log(`ALREADY ${k}`);
      for (const s of out.skipped) console.log(`SKIPPED ${s.key} terminal=${JSON.stringify(s.terminal)} resolution=${JSON.stringify(s.resolution)}`);
      console.log(`FOLDED ${out.folded.length}, ALREADY ${out.already.length}, SKIPPED ${out.skipped.length}`);
      if (out.skipped.length) process.exitCode = 2;
    });

  rel.command('reopen <release>')
    .description('Reverse a fold: the key counts against the version again (the chief)')
    .requiredOption('--key <key>', 'Issue key')
    .requiredOption('--from <version>', 'The version the key was folded into')
    .action((release: string, o: { key: string; from: string }) => {
      const e = reopen(ctxFor(release), { key: o.key, from: o.from });
      console.log(`REOPEN ${e.key} ← ${o.from}`);
    });

  const lease = rel.command('lease').description('The release-manager ownership lease');
  lease.command('acquire <release>')
    .requiredOption('--expect-epoch <n>', 'The epoch the brief names')
    .requiredOption('--doc <path>', 'This session\'s absolute handover doc (HIMMEL_RM_DOC)')
    .requiredOption('--session <name>', 'This session\'s name')
    .action((release: string, o: { expectEpoch: string; doc: string; session: string }) => {
      const l = leaseAcquire(ctxFor(release), { expectEpoch: Number(o.expectEpoch), doc: o.doc, session: o.session });
      console.log(`LEASE ${release} epoch ${l.epoch} held by ${l.owner_doc}`);
    });
  lease.command('release <release>').action((release: string) => {
    const l = leaseRelease(ctxFor(release));
    console.log(`LEASE ${release} epoch ${l.epoch} released`);
  });

  const operator = rel.command('operator').description('Record an operator decision (the chief, never a worker)');
  operator.command('declare <release>')
    .requiredOption('--versions <list>', 'Comma-separated versions; the first is current')
    .requiredOption('--decision <n>', 'Operator decision number')
    .requiredOption('--verbatim-file <path>', 'The operator\'s words, verbatim')
    .option('--mode <mode>', 'observe | live', 'observe')
    .action((release: string, o: { versions: string; decision: string; verbatimFile: string; mode: string }) => {
      if (o.mode !== 'observe' && o.mode !== 'live') throw new Error('release operator declare: --mode is observe or live');
      refuseTestKeyMint(release);
      const d = declare(ctxFor(release), {
        project: projectKey(), versions: list(o.versions), decision: o.decision,
        verbatim: readBodyFile(o.verbatimFile, '--verbatim-file').trim(), mode: o.mode,
      });
      console.log(`DECLARED ${release} = ${d.versions.join(' + ')} (current ${d.current}, ${d.mode})`);
    });
  operator.command('freeze <release>')
    .requiredOption('--version <v>', 'The version whose baseline this freezes')
    .requiredOption('--keys <list>', 'Comma-separated keys')
    .requiredOption('--decision <n>', 'Operator decision number')
    .requiredOption('--verbatim-file <path>', 'The operator\'s words, verbatim')
    .action((release: string, o: { version: string; keys: string; decision: string; verbatimFile: string }) => {
      const b = freeze(ctxFor(release), {
        version: o.version, keys: list(o.keys), decision: o.decision, verbatim: readBodyFile(o.verbatimFile, '--verbatim-file').trim(),
      });
      console.log(`FROZEN baseline-${b.version}-g${b.gen} (${b.keys.length} keys)`);
    });
  operator.command('decision <release>')
    .requiredOption('--decision <n>', 'Operator decision number')
    .requiredOption('--keys <list>', 'Comma-separated keys the decision covers')
    .requiredOption('--op <kind>', 'add | remove | move | keep | discharge | none (a record that places nothing)')
    .option('--from <version>', 'Source version, or backlog', 'backlog')
    .option('--to <version>', 'Target version, or backlog', 'backlog')
    .option('--words <text>', 'The operator\'s exact words, checked against the --decision verbatim file; the row is a words record')
    .option('--verbatim-file <path>', 'Legacy form: the operator\'s words, verbatim, unchecked (never a words record)')
    .action(async (release: string, o: { decision: string; keys: string; op: string; from: string; to: string; words?: string; verbatimFile?: string }) => {
      if ((o.words === undefined) === (o.verbatimFile === undefined)) {
        throw new Error('release operator decision: give --words or --verbatim-file, exactly one');
      }
      const ctx = ctxFor(release);
      const applies = PLACEMENT_OPS.has(op(o.op, o.from, o.to).kind);
      if (applies) refuseTestJiraPost('release operator decision');
      const r = operatorDecision(ctx, {
        decision: o.decision, keys: list(o.keys), op: op(o.op, o.from, o.to).kind, from_v: ver(o.from), to_v: ver(o.to),
        ...(o.words !== undefined
          ? { verbatim: o.words, ...decisionWords(ctx, o.decision, o.words) }
          : { verbatim: readBodyFile(o.verbatimFile as string, '--verbatim-file').trim() }),
      });
      console.log(`${r.id} recorded; cite it as --authority operator --ref ${r.id}`);
      if (applies) await applyAndReport(ctx, r.id, { justRecorded: true });
    });
  operator.command('repin <release>')
    .description('Record that a pinned decision file drifted; appends a row, never replaces the original pin')
    .requiredOption('--row <id>', 'The operator row whose pin drifted')
    .requiredOption('--class <class>', 'header | framing | superseding (superseding is flagged for chief review)')
    .requiredOption('--reason <text>', 'Why the file drifted')
    .option('--prior-bytes <path>', 'The bytes the row was signed on (mandatory)')
    .action((release: string, o: { row: string; class: string; reason: string; priorBytes?: string }) => {
      const r = repin(ctxFor(release), { row: o.row, cls: o.class, reason: o.reason, priorBytes: o.priorBytes });
      console.log(`${r.id} repin of ${o.row} (${o.class})${o.class === 'superseding' ? '; flagged for chief review' : ''}`);
    });
  operator.command('repin-review <release>')
    .description('Record the chief\'s review of a superseding repin row; until then pin-check fails closed on PIN REVIEW')
    .requiredOption('--row <id>', 'The superseding repin row (from `repin`)')
    .requiredOption('--note <text>', 'What the chief reviewed')
    .action((release: string, o: { row: string; note: string }) => {
      const r = repinReview(ctxFor(release), { row: o.row, note: o.note });
      console.log(`${r.id} review of ${o.row}`);
    });
  operator.command('pin-check <release>')
    .description('Check every decision-file pin resolves to the bytes it was signed on; exit 1 on drift')
    .action((release: string) => {
      const r = pinCheck(ctxFor(release));
      for (const l of r.lines) console.log(l);
      if (!r.ok) process.exitCode = 1;
    });
  operator.command('go-answer')
    .description('Record the operator\'s Telegram answer to a go-code ask (the bypass service only; refused in any Claude session)')
    .requiredOption('--request <file>', 'The <bucket>/bypass-queue/<name>.answer.pending request')
    .requiredOption('--request-sha256 <sha>', 'The request\'s sha256, taken at the ask')
    .option('--check', 'Check the request and the environment and print the ask line; writes nothing')
    .option('--lookup', 'Print the record --update already backs (exit 3 with none); never writes')
    .option('--update <id>', 'The Telegram update id of the operator\'s reply')
    .option('--code <code>', 'The ask\'s go code')
    .option('--asked <epoch>', 'When the ask was sent, in epoch seconds')
    .option('--ttl <seconds>', 'How long the ask stays open')
    .action((o: { request: string; requestSha256: string; check?: boolean; lookup?: boolean; update?: string; code?: string; asked?: string; ttl?: string }) => {
      const num = (s?: string) => (s === undefined ? undefined : /^\d+$/.test(s) ? Number(s) : Number.NaN);
      try {
        const out = goAnswer({ ...o, update: num(o.update), asked: num(o.asked), ttl: num(o.ttl) }, {
          env: process.env, now: () => new Date(), platform: process.platform, ctxFor, mirrorRoot: defaultRoot,
          verify: (id) => verifyUpdate(id), gitleaks: (file) => bucketGitleaks(file, process.env),
        });
        if (out.mode === 'check') console.log(`ok key=${out.key} from=${out.from}\nask=${out.ask}`);
        else if (out.mode === 'record') console.log(JSON.stringify(out.record));
        else process.exitCode = 3;
      } catch (e) {
        console.error((e as Error).message.replace(/[\r\n]+/g, ' '));
        process.exitCode = 2;
      }
    });
  operator.command('bridge-words <release>')
    .description('Record the operator\'s Telegram line on each ticket the bridge filed (exit 3 on any refusal)')
    .option('--max <n>', 'Candidates per run', '3')
    .option('--dry-run', 'Run every check and write nothing')
    .action(async (release: string, o: { max: string; dryRun?: boolean }) => {
      try {
        if (!/^[1-9]\d*$/.test(o.max)) throw new Error('--max is a positive number');
        const out = await bridgeWords(ctxFor(release), { max: Number(o.max), dryRun: o.dryRun }, {
          verify: (id) => verifyUpdate(id), gitleaks: (file) => bucketGitleaks(file, process.env),
        });
        for (const l of out.lines) console.log(l);
        if (out.refused) process.exitCode = 3;
      } catch (e) {
        console.error((e as Error).message.replace(/[\r\n]+/g, ' '));
        process.exitCode = 3;
      }
    });
  operator.command('standing <release>')
    .description('Record a standing operator rule on a release declared before it existed (new releases get it at declare)')
    .requiredOption('--kind <kind>', 'blocker-pull | delivered-follows-merge')
    .requiredOption('--decision <n>', 'Operator decision number')
    .requiredOption('--verbatim-file <path>', 'The operator\'s words, verbatim')
    .action((release: string, o: { kind: string; decision: string; verbatimFile: string }) => {
      if (o.kind !== 'blocker-pull' && o.kind !== 'delivered-follows-merge') throw new Error('release operator standing: --kind is blocker-pull or delivered-follows-merge');
      const r = standing(ctxFor(release), { kind: o.kind, decision: o.decision, verbatim: readBodyFile(o.verbatimFile, '--verbatim-file').trim() });
      console.log(o.kind === 'blocker-pull'
        ? `${r.id} recorded; \`jira release pull ${release}\` files the INTAKE requests it covers`
        : `${r.id} recorded; \`jira release rm-run ${release}\` admits a delivered ticket in a later version under it`);
    });
  operator.command('spec <release>')
    .description('Sign a minerva spec for its keys: the chief by default, the operator where he marked it')
    .requiredOption('--keys <list>', 'Comma-separated keys the spec covers')
    .requiredOption('--spec <path>', 'The spec file (by convention under the state repo specs/designs/ bucket; any path signs)')
    .option('--plan <path>', 'The spec\'s plan file (the trace lint reads the invariants\' tests from it); default: the spec')
    .option('--source-root <path>', 'Citation root: primary or a registered live linked worktree of this repository (default: primary)')
    .requiredOption('--verdict <path>', 'A critic verdict file; give the spec critic\'s and the plan critic\'s', (v: string, all: string[]) => [...all, v], [] as string[])
    .option('--decision <n>', 'Operator decision number')
    .option('--signer <who>', 'chief (default) or operator: the operator signs the keys his --words name', 'chief')
    .option('--words <text>', 'With --signer operator: the operator\'s exact words, checked against the --decision verbatim file')
    .option('--verbatim-file <path>', 'With --signer chief: the operator\'s words, verbatim')
    .option('--supersedes <O-id>', 'The spec record this re-sign replaces')
    .option('--read-return <path=sha256>', 'Chief only: a later critic return on another paper of the ticket, read and named by this signature; repeatable', (v: string, all: string[]) => [...all, v], [] as string[])
    .action((release: string, o: { readReturn: string[]; keys: string; spec: string; plan?: string; sourceRoot?: string; verdict: string[]; decision?: string; signer: string; words?: string; verbatimFile?: string; supersedes?: string }) => {
      if (o.signer !== 'chief' && o.signer !== 'operator') throw new Error(`release operator spec: --signer is chief or operator, not '${o.signer}'`);
      if (o.decision === undefined) throw new Error('release operator spec: a signature needs --decision');
      if (o.signer === 'operator' && (o.verbatimFile !== undefined || o.words === undefined)) {
        throw new Error('release operator spec: --signer operator takes --words, the operator\'s exact words, not --verbatim-file');
      }
      if (o.signer === 'chief' && (o.verbatimFile === undefined || o.words !== undefined)) {
        throw new Error('release operator spec: a chief signature needs --decision and --verbatim-file, not --words');
      }
      runReadbackGate();
      const named = o.readReturn.map(entry => {
        const unread = `${entry}: its last line could not be read`;
        try {
          const bytes = readFileSync(entry.slice(0, -65));
          return createHash('sha256').update(bytes).digest('hex') === entry.slice(-64) ? `${entry}: ${bytes.toString('utf8').trim().split('\n').at(-1)}` : unread;
        } catch { return unread; }
      });
      const r = signSpec(ctxFor(release), {
        keys: list(o.keys), spec: o.spec, plan: o.plan, sourceRoot: o.sourceRoot, verdicts: o.verdict, decision: o.decision, supersedes: o.supersedes, readReturns: o.readReturn,
        policy: specSignerPolicy(),
        ...(o.signer === 'operator'
          ? { signer: 'operator' as const, words: o.words, alert: (a: SignerAlert) => sendSignerAlert(a) }
          : { signer: 'chief' as const, verbatim: readBodyFile(o.verbatimFile as string, '--verbatim-file').trim() }),
      });
      console.log(`${r.id} spec ${r.spec_path} signed for ${(r.keys ?? []).join(', ')}${r.signer === 'operator' ? ` (the operator signs ${(r.operator_keys ?? []).join(', ') || 'none'})` : ''}`);
      for (const line of named) console.log(`RETURN-READ ${r.id} ${line}`);
      if (r.signer === 'chief') {
        const copy = { oid: r.id, keys: (r.keys ?? []).join(', '), spec: r.spec_path ?? '', sha: r.spec_sha256 ?? '', page: sealedPage(r) ?? '-' };
        const rc = runSpecCopy(copy);
        if (rc !== 0) {
          const quote = (x: string) => "'" + x.split("'").join("'\\''") + "'";
          const resend = ['bash', specCopyScript(), copy.oid, copy.keys, copy.spec, copy.sha, '-'].map(quote).join(' ');
          console.error(`WARN spec copy not sent (exit ${rc}); the signature stands; resend the text line (a page is never resent, its seal is checked only at signing): ${resend}`);
        }
      }
    });
  operator.command('spec-signer <release>')
    .description('Record who signs specs: with --keys a mark (operator) or a lift (chief) per key, without it the station default')
    .requiredOption('--signer <who>', 'chief or operator')
    .option('--keys <list>', 'Comma-separated keys the operator\'s words name; omit for the station default')
    .requiredOption('--decision <n>', 'Operator decision number')
    .requiredOption('--words <text>', 'The operator\'s exact words, checked against the --decision verbatim file')
    .option('--mirror-root <dir>', 'Jira mirror directory, for a sub-task\'s parent and a mark\'s bypass note (default: the JIRA_PROJECT_KEY mirror)')
    .action((release: string, o: { signer: string; keys?: string; decision: string; words: string; mirrorRoot?: string }) => {
      if (o.signer !== 'chief' && o.signer !== 'operator') throw new Error(`release operator spec-signer: --signer is chief or operator, not '${o.signer}'`);
      const r = specSigner(ctxFor(release, o.mirrorRoot), {
        signer: o.signer, keys: o.keys === undefined ? undefined : list(o.keys), decision: o.decision, words: o.words, alert: (a) => sendSignerAlert(a),
      });
      console.log(`${r.row.id} spec-signer ${r.row.keys?.length ? r.row.keys.join(', ') : 'the station default'} signed by ${r.row.signer}`);
      for (const n of r.notes) console.log(n);
      if (r.warn) console.error(r.warn);
    });
  operator.command('spec-review <release>')
    .description('Record a spec, its plan and one passing or folded critic round for its keys; no operator signature')
    .requiredOption('--keys <list>', 'Comma-separated keys; each critic\'s Key: line names exactly these')
    .requiredOption('--spec <path>', 'The spec file; its header names each key')
    .requiredOption('--plan <path>', 'The plan file, never the spec')
    .requiredOption('--verdict <path>', 'The spec critic\'s verdict file, and optionally the plan critic\'s', (v: string, all: string[]) => [...all, v], [] as string[])
    .option('--supersedes <O-id>', 'The spec-review record this one replaces')
    .action((release: string, o: { keys: string; spec: string; plan: string; verdict: string[]; supersedes?: string }) => {
      const r = specReview(ctxFor(release), { keys: list(o.keys), spec: o.spec, plan: o.plan, verdicts: o.verdict, supersedes: o.supersedes });
      console.log(`${r.id} spec-review ${r.spec_path} for ${(r.keys ?? []).join(', ')}`);
    });
  operator.command('core-bypass <release>')
    .description('Let core keys build without a signed spec; core-check reads it from every declared release')
    .requiredOption('--keys <list>', 'Comma-separated keys the bypass covers')
    .requiredOption('--decision <n>', 'Operator decision number')
    .requiredOption('--verbatim-file <path>', 'The operator\'s words, verbatim')
    .option('--waive-spec', 'The operator waives the signed-spec requirement for these keys')
    .action((release: string, o: { keys: string; decision: string; verbatimFile: string; waiveSpec?: boolean }) => {
      const r = coreBypass(ctxFor(release), { keys: list(o.keys), decision: o.decision, verbatim: readBodyFile(o.verbatimFile, '--verbatim-file').trim(), waiveSpec: o.waiveSpec });
      console.log(`${r.id} core-bypass for ${(r.keys ?? []).join(', ')}`);
    });
  operator.command('out-of-version <release>')
    .description('Approve one key as out of version for 14 days on the operator\'s numbered verbatim file; the operator\'s phone gets the words before the record is signed')
    .requiredOption('--key <key>', 'The one key the operator approved')
    .requiredOption('--decision <n>', 'Operator decision number; the verbatim file carries the same number')
    .requiredOption('--verbatim-file <path>', 'specs/decisions/verbatim-decision-<n>-* beside the release root, with a Verbatim: block')
    .requiredOption('--reason <text>', 'Why this ticket now: 8 characters or more, not a placeholder')
    .option('--mirror-root <dir>', 'Jira mirror directory (default: the JIRA_PROJECT_KEY mirror)')
    .action((release: string, o: { key: string; decision: string; verbatimFile: string; reason: string; mirrorRoot?: string }) => {
      const r = outOfVersion(ctxFor(release, o.mirrorRoot), { key: o.key, decision: o.decision, verbatimFile: o.verbatimFile, reason: o.reason, alert: sendApprovalAlert });
      console.log(`${r.id} out-of-version for ${o.key} (decision ${r.decision}), valid until ${new Date(Date.parse(r.ts) + OUT_OF_VERSION_MS).toISOString()}`);
    });
  operator.command('core-snapshot <release>')
    .description('Record, once, the tickets in flight when the core gate turns on; core-check reads them as grandfathered')
    .requiredOption('--keys-file <path>', 'One key per line; blank lines and # comments are skipped')
    .action((release: string, o: { keysFile: string }) => {
      const keys = readFileSync(o.keysFile, 'utf8').split('\n').map((l) => l.trim()).filter((l) => l !== '' && !l.startsWith('#'));
      const r = coreSnapshot(ctxFor(release), { keys });
      console.log(`${r.id} core-snapshot of ${(r.keys ?? []).length} keys`);
    });
  operator.command('allowance <release>')
    .description('Set a version\'s live-proof spend allowance: the operator at a terminal no Claude session started (refused in any agent session and on macOS)')
    .requiredOption('--version <v>', 'A version of this release')
    .option('--usd <n>', 'The allowance in USD, at most 6 decimals')
    .option('--proof <keys...>', 'The proof tickets that may draw on it')
    .option('--decision <n>', 'Operator decision number')
    .option('--words <text>', 'The operator\'s words')
    .option('--anchor-only', 'Write no row: re-read the verified chain and reset the ledger anchor to it')
    .option('--carry-usd <n>', 'With --anchor-only, book this much as already spent on the version')
    .action((release: string, o: { version: string; usd?: string; proof?: string[]; decision?: string; words?: string; anchorOnly?: boolean; carryUsd?: string }) => {
      try {
        if (o.anchorOnly) {
          anchorOnly(ctxFor(release), { version: o.version, carryUsd: o.carryUsd });
          console.log(`ledger anchor for ${o.version} reset to the verified chain of ${release}`);
          return;
        }
        if (o.carryUsd !== undefined) throw new Error('release operator allowance: --carry-usd goes with --anchor-only');
        const missing = (['usd', 'proof', 'decision', 'words'] as const).filter((k) => o[k] === undefined);
        if (missing.length) throw new Error(`release operator allowance: missing ${missing.map((k) => `--${k}`).join(', ')}`);
        const r = allowance(ctxFor(release), { version: o.version, usd: o.usd as string, proofs: o.proof as string[], decision: o.decision as string, words: o.words as string });
        console.log(`${r.id} allowance $${r.usd} for ${r.version}: ${(r.proofs ?? []).join(', ')}`);
      } catch (e) {
        console.error((e as Error).message.replace(/[\r\n]+/g, ' '));
        process.exitCode = e instanceof AnchorError ? e.exitCode : 2;
      }
    });
  operator.command('takeover <release>')
    .requiredOption('--epoch <n>', 'The epoch being taken over')
    .requiredOption('--doc <path>', 'The successor\'s absolute handover doc')
    .action((release: string, o: { epoch: string; doc: string }) => {
      const r = takeover(ctxFor(release), { epoch: Number(o.epoch), doc: o.doc });
      console.log(`${r.id} takeover of epoch ${o.epoch} for ${o.doc}`);
    });
}
