import { existsSync, readdirSync, realpathSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { AGENT_COMMANDS, AGENT_MARKERS, passwdHome, walk } from './fence-ancestry.js';
import { appendOperator, locked, operatorFence, type Ctx } from './engine-core.js';
import { loadKey, readChain } from './ledger.js';
import { releaseKeyPath, releaseRoot } from './paths.js';
import type { OperatorRow } from './types.js';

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

export function allowance(ctx: Ctx, o: AllowanceInput, opts: { platform?: NodeJS.Platform } = {}): OperatorRow {
  const platform = opts.platform ?? process.platform;
  if (platform === 'darwin') throw new Error('release operator allowance: Linux only (no process ancestry to check)');
  operatorFence(ctx);
  if (ctx.env.CLAUDECODE === '1') throw new Error(AGENT_REFUSAL);
  const w = walk({ procRoot: ctx.procRoot, hostNsPath: ctx.hostNsPath, platform, markers: AGENT_MARKERS, commands: AGENT_COMMANDS });
  if (w.stop !== 'allow') throw new Error(`${AGENT_REFUSAL}: ${w.why}`);
  const micros = toMicros(o.usd);
  if (micros === null || micros === 0n) throw new Error('release operator allowance: --usd must be a positive amount of at most 6 decimals');
  const bad = o.proofs.find((k) => !TICKET.test(k));
  if (bad !== undefined) throw new Error(`release operator allowance: --proof ${bad} is not a ticket key`);
  if (!o.words.trim()) throw new Error('release operator allowance: --words carries the operator\'s words');
  return locked(ctx, (l) => {
    if (!l.decl.versions.includes(o.version)) throw new Error(`release operator allowance: ${o.version} is not a version of ${ctx.release}`);
    return appendOperator(ctx, l.k, {
      kind: 'allowance', decision: o.decision, version: o.version, usd: fromMicros(micros), proofs: [...new Set(o.proofs)], verbatim: o.words.trim(),
    });
  });
}

export type AllowanceRead =
  | { state: 'absent'; anchor: { rows: 0 } }
  | { state: 'valid'; usd: string; proofs: string[]; base_id: string | null; topups: string[]; anchor: { rows: number; last: string } }
  | { state: 'unreadable'; why: string };

const unreadable = (why: string): AllowanceRead => ({ state: 'unreadable', why });

export function readAllowance(version: string, env: Env = process.env): AllowanceRead {
  const root = releaseRoot(env);
  const found: Array<{ r: OperatorRow; release: string; i: number }> = [];
  for (const release of existsSync(root) ? readdirSync(root).sort() : []) {
    if (!existsSync(join(root, release, 'release.json'))) continue;
    let k: Buffer;
    try {
      k = loadKey(releaseKeyPath(release, env));
    } catch (e) {
      return unreadable(`release ${release}: its key does not load (${(e as Error).message})`);
    }
    const chain = readChain<OperatorRow>(join(root, release, 'operator.jsonl'), k);
    if (chain.bad.length) return unreadable(`release ${release}: operator.jsonl does not verify (${chain.bad[0]})`);
    chain.verified.forEach((r, i) => {
      if ((r.kind === 'allowance' || r.kind === 'allowance-top-up') && r.version === version) found.push({ r, release, i });
    });
  }
  if (!found.length) return { state: 'absent', anchor: { rows: 0 } };
  found.sort((a, b) => a.r.ts.localeCompare(b.r.ts) || a.release.localeCompare(b.release) || a.i - b.i);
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
    anchor: { rows: found.length, last: found[found.length - 1].r.id },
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
