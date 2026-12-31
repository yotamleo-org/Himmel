import { spawnSync } from 'node:child_process';
import { existsSync, readdirSync, realpathSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { AGENT_COMMANDS, AGENT_MARKERS, passwdHome, walk } from './fence-ancestry.js';
import { appendOperator, loadOrThrow, locked, operatorFence, type Ctx, type Loaded } from './engine-core.js';
import { contentSha, loadKey, readChain, readSigned, sha256, withLock } from './ledger.js';
import { releaseKeyPath, releaseRoot } from './paths.js';
import { byTime, type Declaration, type OperatorRow } from './types.js';

type Env = Record<string, string | undefined>;

const MONEY = /^(\d+)(?:\.(\d{1,6}))?$/;
const TICKET = /^[A-Z][A-Z0-9]+-[1-9][0-9]*$/;
const AGENT_REFUSAL = 'release operator allowance: an agent session cannot set a spend allowance; run it from a terminal no Claude session started';

const toMicros = (usd: string): bigint | null => {
  const m = MONEY.exec(usd);
  return m ? BigInt(m[1]) * 1_000_000n + BigInt((m[2] ?? '').padEnd(6, '0')) : null;
};

const fromMicros = (n: bigint): string => `${n / 1_000_000n}.${(n % 1_000_000n).toString().padStart(6, '0')}`;

export interface AllowanceInput {
  version: string;
  usd: string;
  proofs: string[];
  decision: string;
  words: string;
}

const LEDGER = fileURLToPath(new URL('../../../lib/api-credit-state.mjs', import.meta.url));

const MAX_ALLOWANCE_ROWS = 2000;

export class AnchorError extends Error {
  readonly exitCode = 3;
}

function operatorOnly(ctx: Ctx, platform: NodeJS.Platform): void {
  if (platform === 'darwin') throw new Error('release operator allowance: Linux only (no process ancestry to check)');
  operatorFence(ctx);
  if (ctx.env.CLAUDECODE === '1') throw new Error(AGENT_REFUSAL);
  const w = walk({ procRoot: ctx.procRoot, hostNsPath: ctx.hostNsPath, platform, markers: AGENT_MARKERS, commands: AGENT_COMMANDS });
  if (w.stop !== 'allow') throw new Error(`${AGENT_REFUSAL}: ${w.why}`);
}

const ledgerEnv = (ctx: Ctx): NodeJS.ProcessEnv => ({ ...process.env, CLAUDECODE: ctx.env.CLAUDECODE, HIMMEL_RELEASE_STATE_DIR: dirname(ctx.dir), HIMMEL_RELEASE_KEY_DIR: dirname(ctx.keyPath) });

function anchorLedger(ctx: Ctx, version: string, reset: { carryUsd?: string } | null, written: string): void {
  const remedy = `run: release operator allowance ${ctx.release} --version ${version} --anchor-only`;
  const env = ledgerEnv(ctx);
  const read = readAllowance(version, env);
  if (read.state !== 'valid') {
    const why = read.state === 'unreadable' ? read.why : 'no allowance row for this version';
    throw new AnchorError(`release operator allowance: the ledger anchor was not set${written} (${why}); fix that, then ${remedy}`);
  }
  const args = [LEDGER, 'proof-anchor', ...(reset ? ['--reset'] : []), '--version', version, '--rows', String(read.anchor.rows), '--last', read.anchor.last, '--chain', read.anchor.chain.join(','),
    ...(reset?.carryUsd === undefined ? [] : ['--carry-usd', reset.carryUsd])];
  const r = spawnSync(process.execPath, args, { env, encoding: 'utf8', timeout: 30_000 });
  let answer: { verdict?: string; reason?: string } = {};
  try {
    answer = JSON.parse(r.stdout);
  } catch {
    answer = { reason: (r.stderr || r.error?.message || 'no answer').trim().slice(0, 120) };
  }
  if (r.status !== 0 || answer.verdict !== 'PROCEED') {
    throw new AnchorError(`release operator allowance: the ledger anchor was not set${written} (${answer.reason ?? answer.verdict ?? 'no answer'}); ${remedy}`);
  }
}

export function anchorOnly(ctx: Ctx, o: { version: string; carryUsd?: string }, opts: { platform?: NodeJS.Platform } = {}): void {
  operatorOnly(ctx, opts.platform ?? process.platform);
  if (o.carryUsd !== undefined && (toMicros(o.carryUsd) ?? 0n) === 0n) throw new Error('release operator allowance: --carry-usd must be a positive amount of at most 6 decimals');
  locked(ctx, (l) => {
    if (!l.decl.versions.includes(o.version)) throw new Error(`release operator allowance: ${o.version} is not a version of ${ctx.release}`);
  });
  anchorLedger(ctx, o.version, { carryUsd: o.carryUsd }, '');
}

function lockedWithSiblings<T>(ctx: Ctx, fn: (l: Loaded) => T): T {
  loadOrThrow(ctx);
  return withLock(dirname(ctx.dir), () => locked(ctx, fn));
}

export function allowance(ctx: Ctx, o: AllowanceInput, opts: { platform?: NodeJS.Platform; maxRows?: number } = {}): OperatorRow {
  operatorOnly(ctx, opts.platform ?? process.platform);
  const micros = toMicros(o.usd);
  if (micros === null || micros === 0n) throw new Error('release operator allowance: --usd must be a positive amount of at most 6 decimals');
  const bad = o.proofs.find((k) => !TICKET.test(k));
  if (bad !== undefined) throw new Error(`release operator allowance: --proof ${bad} is not a ticket key`);
  if (!o.words.trim()) throw new Error('release operator allowance: --words carries the operator\'s words');
  const row = lockedWithSiblings(ctx, (l) => {
    if (!l.decl.versions.includes(o.version)) throw new Error(`release operator allowance: ${o.version} is not a version of ${ctx.release}`);
    const held = readAllowance(o.version, ledgerEnv(ctx));
    const cap = opts.maxRows ?? MAX_ALLOWANCE_ROWS;
    if (held.state === 'unreadable') throw new Error(`release operator allowance: the allowance rows of ${o.version} cannot be counted (${held.why}); no row is written, fix that and rerun`);
    if (held.anchor.rows >= cap) throw new Error(`release operator allowance: ${o.version} already has ${held.anchor.rows} allowance rows, the most the proof anchor can carry (${cap})`);
    return appendOperator(ctx, l.k, {
      kind: 'allowance', decision: o.decision, version: o.version, usd: fromMicros(micros), proofs: [...new Set(o.proofs)], verbatim: o.words.trim(),
    });
  });
  anchorLedger(ctx, o.version, null, `; the row ${row.id} is written`);
  return row;
}

export type AllowanceRead =
  | { state: 'absent'; anchor: { rows: 0 } }
  | { state: 'valid'; usd: string; proofs: string[]; base_id: string | null; topups: string[]; anchor: { rows: number; last: string; chain: string[] } }
  | { state: 'unreadable'; why: string };

const unreadable = (why: string): AllowanceRead => ({ state: 'unreadable', why });

/**
 * One digest per allowance row, each over the one before and over the row's release, id and signature, so the
 * digest at row n binds the content of rows 1..n: a rewritten or deleted earlier row changes every digest after it.
 */
function chainDigests(found: Array<{ r: OperatorRow; release: string }>): string[] {
  const out: string[] = [];
  let prev = 'allowance-chain';
  for (const { r, release } of found) {
    prev = sha256(`${prev}\n${release}\n${r.id}\n${(r as { mac?: string }).mac ?? ''}`);
    out.push(prev);
  }
  return out;
}

export function readAllowance(version: string, env: Env = process.env): AllowanceRead {
  const root = releaseRoot(env);
  const found: Array<{ r: OperatorRow; release: string; i: number }> = [];
  for (const release of existsSync(root) ? readdirSync(root).sort() : []) {
    if (!['release.json', 'operator.jsonl'].some((name) => existsSync(join(root, release, name)))) continue;
    let k: Buffer;
    try {
      k = loadKey(releaseKeyPath(release, env));
    } catch (e) {
      return unreadable(`release ${release}: its key does not load (${(e as Error).message})`);
    }
    const chain = readChain<OperatorRow>(join(root, release, 'operator.jsonl'), k);
    if (chain.bad.length) return unreadable(`release ${release}: operator.jsonl does not verify (${chain.bad[0]})`);
    const mine = chain.verified.flatMap((r, i) => ((r.kind === 'allowance' || r.kind === 'allowance-top-up') && r.version === version ? [{ r, release, i }] : []));
    if (!mine.length) continue;
    const decl = readSigned<Declaration>(join(root, release, 'release.json'), k);
    const declRow = chain.verified.find((r) => r.kind === 'declare');
    if (!decl.ok || !decl.value || !declRow || declRow.sha !== contentSha(decl.value) || decl.value.release !== release) {
      return unreadable(`release ${release}: its release.json is missing or does not verify`);
    }
    if (!Array.isArray(decl.value.versions) || !decl.value.versions.includes(version)) return unreadable(`release ${release}: it does not declare ${version}`);
    const undated = mine.find(({ r }) => typeof r.ts !== 'string' || Number.isNaN(Date.parse(r.ts)));
    if (undated) return unreadable(`${undated.r.id}: its ts is missing or not a date`);
    found.push(...mine);
  }
  if (!found.length) return { state: 'absent', anchor: { rows: 0 } };
  found.sort((a, b) => byTime(a.r.ts, b.r.ts) || a.release.localeCompare(b.release) || a.i - b.i);
  const baseAt = found.map((x) => x.r.kind).lastIndexOf('allowance');
  const base = baseAt < 0 ? null : found[baseAt].r;
  const later = found.slice(baseAt + 1).map((x) => x.r).filter((r) => r.kind === 'allowance-top-up');
  const amount = (r: OperatorRow): bigint | null => toMicros(r.usd ?? '');
  let total = 0n;
  const proofs: string[] = [];
  for (const r of base ? [base, ...later] : later) {
    const n = amount(r);
    const named = r.kind === 'allowance' ? r.proofs : [r.proof];
    if (n === null || !Array.isArray(named) || named.some((k) => typeof k !== 'string' || !TICKET.test(k))) return unreadable(`${r.id}: its amount or proofs are malformed`);
    total += n;
    for (const k of named as string[]) if (!proofs.includes(k)) proofs.push(k);
  }
  return {
    state: 'valid', usd: fromMicros(total), proofs, base_id: base?.id ?? null, topups: later.map((r) => r.id),
    anchor: { rows: found.length, last: found[found.length - 1].r.id, chain: chainDigests(found) },
  };
}

const canonical = (p: string): string => {
  try {
    return realpathSync(p);
  } catch {
    return resolve(p);
  }
};

function passwdRoot(env: Env, home: string): string | null {
  const { HANDOVER_DIR: _h, USER_SLUG: _u, ...rest } = env;
  try {
    return releaseRoot({ ...rest, HOME: home });
  } catch {
    return null;
  }
}

export function allowanceStatus(version: string, env: Env = process.env, deps: { home?: string } = {}): AllowanceRead & { root: string; bucket: string; seam_moved: boolean } {
  const home = deps.home ?? passwdHome();
  const root = releaseRoot(env);
  const resting = passwdRoot(env, home);
  const seam_moved = env.HIMMEL_RELEASE_STATE_DIR !== undefined || env.HIMMEL_RELEASE_KEY_DIR !== undefined
    || canonical(env.HOME || home) !== canonical(home)
    || resting === null || canonical(root) !== canonical(resting);
  return { ...readAllowance(version, env), root, bucket: dirname(root), seam_moved };
}
