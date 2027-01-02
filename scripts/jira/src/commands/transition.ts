import { stripBacklog } from '../backlog.js';
import type { Command } from 'commander';
import { request } from '../client.js';
import { browseLine } from '../browse-line.js';
import { writeJiraBreadcrumb } from '../breadcrumb.js';
import type { JiraTransition } from '../types.js';
import { markdownToAdf } from '../adf.js';
import { readAdmissions } from './admissions-ledger.js';
import { parseFrozen, probes, type OwedRow } from './version-freeze.js';
import { statSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { earliestUnreleased, fetchVersions, projectFromKey, setFixVersion } from './versions.js';
import { admits } from '../release/admits.js';
import { fileCloseIntake, mergedPrOf, requestLine } from '../release/close-placement.js';
import { isPhaseLabel, phaseSwap } from '../phase.js';
import { execFileSync, spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { defaultRoot, renderIssue, type MirrorIssue } from './mirror.js';
import { DROP_ONLY, isDropClose, keepCheck, KeepRecordRefused, KeepUsage, openOnly, DONE_BY_ONLY, doneCheck } from './keep-gate.js';
import { runsCheck, RunsRefused } from './runs-gate.js';

type TargetedTransition = JiraTransition & { to?: { name?: string } };
const destination = (t: TargetedTransition) => t.to?.name ?? t.name;
const isDone = (t: TargetedTransition) =>
  t.name.toLowerCase() === 'done' || destination(t).toLowerCase() === 'done';

export function findTransition(
  transitions: JiraTransition[],
  name: string,
  destinationOnly = false,
): JiraTransition | undefined {
  const target = name.toLowerCase();
  const action = transitions.find((t) => t.name.toLowerCase() === target);
  if (!destinationOnly && action) return action;
  return transitions.find((t: TargetedTransition) => t.to?.name?.toLowerCase() === target);
}

export class TransitionNotFound extends Error {
  constructor(readonly status: string, readonly available: string[]) {
    super(`Transition "${status}" not found. Available:\n${available.map((n) => `- ${n}`).join('\n')}`);
  }
}

export class OpenProofRefused extends Error {}

const CLOSE_FACTS = join(dirname(fileURLToPath(import.meta.url)), '..', '..', '..', 'handover', 'chief-kit', 'close-facts.sh');
const UNFULFILLED = new Set(['wont do', "won't do", 'wont fix', "won't fix", 'closed', 'cancelled', 'duplicate', 'rejected']);
export const isUnfulfilled = (t: { name: string; to?: { name?: string } }): boolean =>
  UNFULFILLED.has(t.name.toLowerCase()) || UNFULFILLED.has((t.to?.name ?? '').toLowerCase());

function ledgerPath(): string {
  try {
    return join(probes.bucket(), 'owed.jsonl');
  } catch {
    return '';
  }
}

function unfulfilledGuard(key: string, match: TargetedTransition, already: boolean, o: { rehomeTo?: string; operatorWaive?: string; guarded?: boolean }): string[] {
  if (!isUnfulfilled(match)) {
    if (o.rehomeTo !== undefined || o.operatorWaive !== undefined) throw new KeepUsage('--rehome-to and --operator-waive apply only to a wont do, wont fix, Closed, cancelled, duplicate or rejected close');
    return [];
  }
  return already || o.guarded ? [] : closeTargetGuard(key, unfulfilledStatus(match), o);
}

export const unfulfilledStatus = (t: { name: string; to?: { name?: string } }): string =>
  UNFULFILLED.has(t.name.toLowerCase()) ? t.name : t.to?.name ?? t.name;

const TRANSITION_HINT = 'Move them with --rehome-to <KEY>, or have the operator waive them with --operator-waive "<reason>". The transition was not sent.';

export function closeTargetGuard(key: string, status: string, o: { rehomeTo?: string; operatorWaive?: string }, hint: string = TRANSITION_HINT): string[] {
  const mirror = process.env.TICK_TRACKER_MIRROR_DIR || defaultRoot(projectFromKey(key));
  const flags = [...(o.rehomeTo === undefined ? [] : ['--rehome-to', o.rehomeTo]), ...(o.operatorWaive === undefined ? [] : ['--operator-waive', o.operatorWaive])];
  const r = spawnSync('bash', ['-c', '. "$1" || exit 3; shift; close_target_guard "$@"', 'bash', CLOSE_FACTS, key, status, ledgerPath(), mirror, ...flags], { encoding: 'utf8' });
  const lines = (r.stdout ?? '').split('\n').filter(Boolean);
  if (r.status === 0) return lines;
  if (r.status === 1) {
    throw new KeepRecordRefused([
      ...lines,
      `REFUSED ${key} → ${status}: open deferrals or proofs point at this ticket.`,
      hint,
    ].join('\n'));
  }
  if (r.status === 2) throw new KeepUsage(o.rehomeTo === undefined ? '--operator-waive takes a non-empty reason' : '--rehome-to takes another ticket key and --operator-waive takes a non-empty reason');
  throw new Error(`close guard did not run (exit ${r.status ?? r.signal}): ${(r.stderr ?? '').trim().split('\n')[0]}`);
}

function openProofRows(key: string): string | undefined {
  let bucket: string;
  try {
    bucket = probes.bucket();
  } catch {
    return undefined;
  }
  const ledger = join(bucket, 'owed.jsonl');
  try {
    statSync(ledger);
  } catch (e) {
    if ((e as NodeJS.ErrnoException).code === 'ENOENT') return undefined;
    return `the owed ledger is unreadable (${(e as Error).message.split('\n')[0]}), so open proof rows cannot be ruled out`;
  }
  let rows: OwedRow[];
  try {
    rows = probes.owedOpen(bucket);
  } catch (e) {
    return `the owed ledger is unreadable (${(e as Error).message.split('\n')[0]}), so open proof rows cannot be ruled out`;
  }
  const open = rows.filter((r) => r.kind === 'proof' && r.action !== 'notify' && r.key === key);
  if (open.length === 0) return undefined;
  return `open proof owed: ${open.map((r) => `${r.id} "${(r.text ?? '').replace(/\s+/g, ' ').trim()}"`).join('; ')}`;
}

function refuseOpenProof(key: string, match: TargetedTransition, exempt: boolean): void {
  if (exempt || !isDone(match)) return;
  const owed = openProofRows(key);
  if (owed) throw new OpenProofRefused(`${key} stays open: ${owed}. Close each with its PROOF result, or bind the decision with --proof.`);
}

async function keepChecks(
  key: string,
  match: TargetedTransition,
  already: boolean,
  options: { ruling?: string; dryRun?: boolean; doneBy?: string; guarded?: boolean },
  readIssue: () => Promise<{ key?: string; fields?: { status?: { name?: string; statusCategory?: { key?: string } } } }>,
  req: typeof request,
): Promise<{ cleared?: string; proofNote?: string }> {
  const drop = isDropClose(match);
  if ((options.ruling !== undefined || options.dryRun) && !drop) throw new KeepUsage(DROP_ONLY);
  const done = !drop && isDone(match);
  if (options.doneBy !== undefined && !done) throw new KeepUsage(DONE_BY_ONLY);
  if (already || !(drop || (done && !options.guarded))) return {};
  const issue = await readIssue();
  const now = issue.fields?.status;
  if (now?.statusCategory?.key === 'done') {
    if (options.ruling !== undefined) throw new KeepUsage(openOnly(key, now.name));
    return {};
  }
  const named = issue.key ?? key;
  if (drop) return { cleared: (await keepCheck(named, match, { ruling: options.ruling, req, env: process.env })).cleared };
  return { proofNote: await doneCheck(named, match, { doneBy: options.doneBy, merged: () => mergedPrOf(named.toUpperCase()) !== undefined, req, env: process.env }) };
}

export interface TransitionResult {
  name: string;
  /** Set when a Done close was left unstamped on purpose (a ruled-out frozen key): the caller fails with exit 3. */
  unstamped?: string;
  /** The phase label(s) a Done-category close could not remove; the WARN is already printed. */
  phaseLeft?: string;
  dryRun?: boolean;
  cleared?: string;
}

async function stampOrFoldOnDone(key: string, req: typeof request): Promise<string | undefined> {
  const fixVersions = (
    await req<{ fields: { fixVersions?: Array<{ name?: string }> } }>('GET', `/issue/${key}?fields=fixVersions`)
  ).fields.fixVersions;
  if (fixVersions && fixVersions.length > 0) {
    let versions: ProjectVersion[] | undefined;
    try {
      versions = await fetchVersions(projectFromKey(key));
    } catch (e) {
      console.error(`WARN ${key} keeps ${fixVersions.map((v) => v.name ?? '').join(', ')}: the version list could not be read (${(e as Error).message}); no fold`);
    }
    if (versions) await foldIntoCurrent(key, fixVersions.map((v) => v.name ?? ''), versions);
    return undefined;
  }
  const versions = await fetchVersions(projectFromKey(key));
  const version = earliestUnreleased(versions);
  if (!version) return undefined;
  const placement = await placeInto(key, version, versions, 'earliest unreleased; --no-version opts out');
  if (placement.write) {
    await setFixVersion(key, 'add', version, 'transition-stamp');
    console.log(`${key} fixVersion +${version} (${placement.note})`);
    return undefined;
  }
  return placement.why;
}

async function postTransition(
  key: string,
  transitionId: string,
  proofNote: string | undefined,
  options: { beforePost?: () => Promise<void>; recover?: boolean },
  req: typeof request,
): Promise<Error | undefined> {
  if (proofNote) await req('POST', `/issue/${key}/comment`, { body: markdownToAdf(proofNote) });
  try {
    await options.beforePost?.();
    await req('POST', `/issue/${key}/transitions`, { transition: { id: transitionId } });
    return undefined;
  } catch (e) {
    if (!options.recover || !isAmbiguous(e)) throw e;
    return e as Error;
  }
}

async function verifyTransitionReadBack(
  key: string,
  target: string,
  lost: Error | undefined,
  req: typeof request,
): Promise<{ category?: string; labels: string[] }> {
  let actual: string | undefined;
  let category: string | undefined;
  let labels: string[] = [];
  try {
    const f = (await req<{ fields?: { status?: { name?: string; statusCategory?: { key?: string } }; labels?: string[] } }>('GET', `/issue/${key}?fields=status,labels`)).fields;
    actual = f?.status?.name;
    category = f?.status?.statusCategory?.key;
    labels = Array.isArray(f?.labels) ? f.labels : [];
  } catch (e) {
    throw new Error(`Transition ${key}: the POST was sent but the status read-back failed (${(e as Error).message}); the outcome is unconfirmed.${lost ? ` The POST itself failed first: ${lost.message}.` : ''}`);
  }
  if (actual?.toLowerCase() !== target.toLowerCase()) {
    throw new Error(
      `Transition ${key}: status was not changed — requested '${target}' but the issue ` +
        `still reads '${actual || 'none'}' after the POST.${lost ? ` The POST failed: ${lost.message}.` : ''}`,
    );
  }
  return { category, labels };
}

/**
 * The one transition operation, shared by `jira transition`, `jira move` (its
 * source close) and the MCP bridge (which runs this CLI verb). A Done close of a
 * versionless ticket is stamped first (see below); then the POST; then the
 * status is read back. A 2xx POST does not prove the status moved (a validator
 * or post function can swallow it), so the read-back always runs: against the
 * transition's `to` status, or its name when the payload carries no `to`.
 */
export async function transitionIssue(
  key: string,
  status: string,
  options: { version: boolean; destinationOnly?: boolean; beforePost?: () => Promise<void>; backlogLabel?: 'retain' | 'require-removal'; recover?: boolean; ruling?: string; dryRun?: boolean; proofBound?: boolean; rehomeTo?: string; operatorWaive?: string; guarded?: boolean; doneBy?: string },
  req: typeof request = request,
): Promise<TransitionResult> {
  const readStatus = () => req<{ key?: string; fields?: { status?: { name?: string; statusCategory?: { key?: string } } } }>('GET', `/issue/${key}?fields=status`);
  const before = options.recover ? await readStatus() : undefined;
  const already = before?.fields?.status?.name?.toLowerCase() === status.toLowerCase();
  const { transitions } = await req<{ transitions: JiraTransition[] }>('GET', `/issue/${key}/transitions`);
  const match = findTransition(transitions, status, options.destinationOnly) ?? (already ? { id: '', name: before?.fields?.status?.name ?? status } : undefined);
  if (!match) throw new TransitionNotFound(status, transitions.map((t) => t.name));
  refuseOpenProof(key, match, already || Boolean(options.proofBound));
  const { cleared, proofNote } = await keepChecks(key, match, already, options, async () => before ?? await readStatus(), req);
  await runsCheck(key, isDone(match), already || Boolean(options.guarded), req);
  for (const line of unfulfilledGuard(key, match, already, options)) console.log(line);
  if (options.dryRun) return { name: match.name, dryRun: true };
  const unstamped = options.version && isDone(match) ? await stampOrFoldOnDone(key, req) : undefined;
  const lost = already ? undefined : await postTransition(key, match.id, proofNote, options, req);
  const target = destination(match);
  const { category, labels } = await verifyTransitionReadBack(key, target, lost, req);
  writeJiraBreadcrumb(key);
  if (options.backlogLabel !== 'retain') {
    await stripBacklog(key, labels, req).catch((e: Error) => {
      if (options.backlogLabel === 'require-removal') throw e;
      console.error(`WARN ${key} transitioned to ${target} but could not remove the backlog label (${e.message})`);
    });
  }
  const phaseLeft = category === 'done' ? await clearPhase(key, labels, req) : undefined;
  return { name: match.name, unstamped, phaseLeft, cleared };
}

function isAmbiguous(e: unknown): boolean {
  const message = (e as Error)?.message ?? '';
  if (/^HTTP \d{3}\b|did not accept the API token|refused, nothing was posted/.test(message)) return false;
  return /timed out after|fetch failed|terminated|socket|ECONNRESET|EPIPE|other side closed|network/i.test(`${message} ${(e as { cause?: { message?: string } })?.cause?.message ?? ''}`);
}

type Placement = { write: true; note: string } | { write: false; why: string };

async function placeInto(
  key: string,
  version: string,
  versions: Array<{ name: string; description?: string }>,
  plainNote: string,
): Promise<Placement> {
  const frozen = parseFrozen(versions.find((v) => v.name === version)?.description);
  if (frozen === undefined || frozen.keys.includes(key)) return { write: true, note: plainNote };
  const latest = readAdmissions(version).filter((r) => r.key === key).pop();
  if (latest?.kind === 'deferral' || latest?.kind === 'rm-remove') {
    return { write: false, why: `${version} is frozen and the latest ledger row for ${key} is a ${latest.kind}` };
  }
  if (admits(latest)) return { write: true, note: plainNote };
  const pr = mergedPrOf(key);
  if (!pr) {
    return { write: false, why: `${version} is frozen and ${key} has no merged PR to file its INTAKE with; run: ${requestLine(key, version)}` };
  }
  try {
    fileCloseIntake(key, version, pr);
  } catch (e) {
    return {
      write: false,
      why: `${version} is frozen and the INTAKE for ${key} with merged PR #${pr.number} could not be filed (${(e as Error).message}); run: ${requestLine(key, version)}`,
    };
  }
  return { write: true, note: `frozen: INTAKE filed with merged PR #${pr.number}` };
}

interface ProjectVersion {
  name: string;
  released?: boolean;
  archived?: boolean;
  releaseDate?: string;
  description?: string;
}

function currentVersion(versions: ProjectVersion[]): string | undefined {
  const live = versions.filter((v) => !v.released && !v.archived);
  const dated = live
    .filter((v) => v.releaseDate)
    .sort((a, b) => (a.releaseDate! < b.releaseDate! ? -1 : a.releaseDate! > b.releaseDate! ? 1 : 0));
  return (dated[0] ?? live[0])?.name;
}

async function foldIntoCurrent(key: string, held: string[], versions: ProjectVersion[]): Promise<void> {
  const cur = currentVersion(versions);
  if (!cur) return;
  const open = new Set(versions.filter((v) => !v.released && !v.archived).map((v) => v.name));
  const later = held.filter((n) => open.has(n) && n !== cur);
  if (later.length === 0) return;
  const placement = await placeInto(key, cur, versions, 'current');
  if (!placement.write) {
    console.log(`${key} keeps ${later.join(', ')}: ${placement.why}`);
    return;
  }
  try {
    if (!held.includes(cur)) await setFixVersion(key, 'add', cur, 'transition-stamp');
    for (const n of later) await setFixVersion(key, 'remove', n, 'transition-stamp');
  } catch (e) {
    console.error(`WARN ${key} fold from ${later.join(', ')} to ${cur} did not finish (${(e as Error).message}); check its fixVersions`);
    return;
  }
  console.log(`${key} fixVersion +${cur} -${later.join(', -')} (folded into the current version; --no-version opts out)`);
}

async function clearPhase(key: string, labels: string[], req: typeof request): Promise<string | undefined> {
  const had = labels.filter(isPhaseLabel);
  if (had.length === 0) return undefined;
  let left = had;
  let why = 'the read-back still holds it';
  try {
    await req('PUT', `/issue/${key}`, { update: phaseSwap(labels, 'none') });
    const back = (await req<{ fields?: { labels?: unknown } }>('GET', `/issue/${key}?fields=labels`)).fields?.labels;
    if (Array.isArray(back)) left = (back as string[]).filter(isPhaseLabel);
    else why = 'the read-back carried no labels';
  } catch (e) {
    why = (e as Error).message;
  }
  if (left.length === 0) return undefined;
  console.error(`WARN ${key} closed with ${left.join(', ')} still on it (${why})`);
  return left.join(', ');
}

export function registerTransition(program: Command): void {
  program
    .command('transition <key> <status>')
    .description('Transition a Jira issue to a new status')
    .option('--destination', 'Select by destination status instead of workflow action name')
    .option('--no-version', 'Do not stamp the current fixVersion on a versionless Done close')
    .option('--proof <id>', 'Bind a chief proof decision to an existing owed validation action')
    .option('--proof-bucket <path>', 'Existing owed bucket for --proof')
    .option('--proof-decision <path>', 'Explicit chief evidence decision JSON; grants no permission')
    .option('--ruling <ref>', 'The operator disposition ref that lets a wont do, wont fix or Closed close of a kept ticket through')
    .option('--done-by <proof>', 'What did the work of a kept ticket: a merged PR, a commit on main, a file on main or in the state repo, or a newer ticket')
    .option('--rehome-to <key>', 'Ticket that takes over the deferrals and proofs pointing at an unfulfilled close')
    .option('--operator-waive <reason>', 'The operator-given reason to close an unfulfilled ticket that deferrals or proofs still point at')
    .option('--dry-run', 'Run the checks of a wont do, wont fix or Closed close and send nothing')
    .action(async (key: string, status: string, options: { version: boolean; destination?: boolean; proof?: string; proofBucket?: string; proofDecision?: string; ruling?: string; dryRun?: boolean; rehomeTo?: string; operatorWaive?: string; doneBy?: string }) => {
      const proofArgs = [options.proof, options.proofBucket, options.proofDecision];
      if (proofArgs.some(Boolean) && !proofArgs.every(Boolean)) throw new Error('--proof, --proof-bucket and --proof-decision are required together');
      const proof = async (mode: '--check' | '--settle', unstamped?: string, decisionHash?: string) => {
        const issue = await request<MirrorIssue & { fields: { status?: { name?: string; statusCategory?: { key?: string } } } }>(
          'GET', `/issue/${key}?fields=description,status`);
        if (issue.fields.description === undefined) throw new Error('proof: current requirements unreadable');
        const mirror = renderIssue(issue, []);
        const output = execFileSync('python3', [fileURLToPath(new URL('../../../handover/proof-validate.py', import.meta.url)),
          '--bucket', options.proofBucket!, mode, options.proof!, '--decision', options.proofDecision!, '--current-stdin',
          ...(decisionHash ? ['--decision-hash', decisionHash] : [])],
          { input: JSON.stringify({ key, mirror, status: issue.fields.status?.name, category: issue.fields.status?.statusCategory?.key, unstamped }), encoding: 'utf8', timeout: 100_000 });
        return JSON.parse(output) as { closed?: boolean; verdict?: string; decision_hash?: string; reconciliation?: string | null; remainder?: string[] };
      };
      let checkedHash: string | undefined;
      if (options.proof) {
        const checked = await proof('--check');
        if (checked.closed) { console.log(`${key} proof action ${options.proof} already discharged`); return; }
        if (!/^[0-9a-f]{64}$/.test(checked.decision_hash ?? '')) throw new Error('proof: the check returned no decision hash');
        checkedHash = checked.decision_hash;
        if (status.toLowerCase() !== (checked.verdict === 'CLOSE' ? 'done' : 'to do')) throw new Error('proof decision requires Done for CLOSE or To Do for KEEP');
      }
      let result: TransitionResult;
      try {
        result = await transitionIssue(key, status, { version: options.version, destinationOnly: options.destination, recover: Boolean(options.proof), ruling: options.ruling, dryRun: options.dryRun, rehomeTo: options.rehomeTo, operatorWaive: options.operatorWaive, proofBound: Boolean(options.proof), doneBy: options.doneBy });
      } catch (e) {
        if (e instanceof OpenProofRefused || e instanceof RunsRefused) {
          console.error(e.message);
          process.exitCode = 4;
          return;
        }
        if (e instanceof KeepRecordRefused || e instanceof KeepUsage) {
          console.error(e.message);
          process.exitCode = e instanceof KeepUsage ? 2 : 4;
          return;
        }
        if (!(e instanceof TransitionNotFound)) throw e;
        console.error(`Transition "${e.status}" not found. Available:`);
        for (const name of e.available) console.error(`- ${name}`);
        process.exit(1);
      }
      if (result.dryRun) {
        console.log(`DRY-RUN ${key} → ${result.name}: would transition`);
        return;
      }
      if (result.cleared) console.log(result.cleared);
      console.log(`${key} → ${result.name}`);
      if (options.proof) {
        let settled: Awaited<ReturnType<typeof proof>>;
        try {
          settled = await proof('--settle', result.unstamped, checkedHash);
        } catch (e) {
          const why = String((e as { stderr?: unknown }).stderr || (e as Error).message).trim();
          const quote = (arg: string) => (/^[\w@%+=:,./-]+$/.test(arg) ? arg : `'${arg.replace(/'/g, `'\\''`)}'`);
          const again = ['node', process.argv[1] ?? 'jira', 'transition', key, status, ...(options.version ? [] : ['--no-version']),
            '--proof', options.proof!, '--proof-bucket', options.proofBucket!, '--proof-decision', options.proofDecision!].map(quote).join(' ');
          console.error(`FAIL ${key} is now ${result.name} in Jira but validation ${options.proof} is NOT settled: ${why}\nNothing was moved back. Run it again: ${again}\nIf a tool with its own time limit runs it, give it 300000 ms or more: a slow read can take its whole budget in the check and again in the settle.`);
          process.exitCode = 1;
          return;
        }
        if (settled.reconciliation !== undefined) {
          console.error(settled.remainder
            ? `FAIL ${key} is Done but ${settled.remainder.join('; ')} still blocks the CLOSE; validation ${options.proof} stays pending and remainder reconciliation ${settled.reconciliation} is the chief's owned next action: clear it, close that step, then record the decision again`
            : `FAIL ${key} is Done but its DoD/Proof changed after the evidence was bound; validation ${options.proof} stays pending and requirements-reconciliation ${settled.reconciliation} is the chief's owned next action`);
          process.exitCode = 3;
        }
      }
      const browse = browseLine(key);
      if (browse) console.log(browse);
      if (result.unstamped) {
        console.error(`FAIL ${key} closed with no fixVersion: ${result.unstamped}; place it with version-defer --to or edit --fix-version`);
        process.exitCode = 3;
      }
    });
}
