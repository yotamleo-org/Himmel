import { execFileSync } from 'node:child_process';
import { existsSync, lstatSync, readdirSync, realpathSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import type { request } from '../client.js';
import { adfToPlainText } from '../adf-render.js';
import { loadKey, readChain } from '../release/ledger.js';
import { releaseKeyPath, releaseRoot } from '../release/paths.js';
import type { OperatorRow } from '../release/types.js';
import { fetchAllComments } from './comments.js';
import { bucketDefault } from './version-freeze.js';

type Env = Record<string, string | undefined>;
type DropMatch = { name: string; to?: { name?: string } };

const DROPS = new Set(['wont do', 'wont fix', 'closed']);
const LABELS = new Set(['wontdo', 'wontfix', 'closed']);
const REF = /^([A-Z][A-Z0-9]*-\d+)-(\d{4}-\d{2}-\d{2})-([A-Za-z0-9]+?)(?:-(\d+))?$/;
const TOKEN = /\bO-v\d+(?:\.\d+)*-\d+\b/g;
const NOT_SENT = 'The transition was not sent.';

export const DROP_ONLY = '--ruling and --dry-run apply only to a wont do, wont fix or Closed close';
export const DONE_BY_ONLY = '--done-by applies only to a Done close';
export const openOnly =(key: string, status: string | undefined): string =>
  `--ruling applies only to an open ticket; ${key} is ${status ?? 'closed'}`;

export class KeepRecordRefused extends Error {}
export class KeepUsage extends Error {}

const plain = (name: string | undefined): string => (name ?? '').toLowerCase().replace(/['’]/g, '');

export function isDropClose(t: DropMatch): boolean {
  return DROPS.has(plain(t.name)) || DROPS.has(plain(t.to?.name));
}

interface Dated { id: string; date: string }
interface Found { printed: string[]; ids: string[]; dated: Dated[]; unreadable: string[] }

const isKeepRow = (row: OperatorRow, key: string): boolean =>
  (row.kind === 'decision' || row.kind === 'out-of-version') && (row.keys?.includes(key) ?? false);
type Counts = typeof isKeepRow;
const isExplicitKeep: Counts = (row, key) => isKeepRow(row, key) && row.op === 'keep';

const why = (e: unknown): string => (e as Error).message;

function listDir(dir: string): string[] {
  try {
    return readdirSync(dir);
  } catch (e) {
    if ((e as NodeJS.ErrnoException).code === 'ENOENT') return [];
    throw e;
  }
}

function ledgerRecords(key: string, env: Env, counts: Counts = isKeepRow):Found & { rows: Map<string, OperatorRow> } {
  const found = { printed: [] as string[], ids: [] as string[], dated: [] as Dated[], unreadable: [] as string[], rows: new Map<string, OperatorRow>() };
  const keyDir = dirname(releaseKeyPath('any', env));
  let keyFiles: string[] = [];
  try {
    keyFiles = listDir(keyDir).filter((n) => n.endsWith('.key')).sort();
  } catch (e) {
    found.unreadable.push(`release key directory ${keyDir}: ${why(e)}`);
  }
  let root: string;
  try {
    root = releaseRoot(env);
  } catch (e) {
    if (keyFiles.length > 0) found.unreadable.push(`release state root: ${why(e)} (key ${join(keyDir, keyFiles[0]!)} exists)`);
    return found;
  }
  for (const file of keyFiles) {
    const dir = join(root, file.slice(0, -'.key'.length));
    const gone = [dir, join(dir, 'release.json'), join(dir, 'operator.jsonl')].find((p) => !existsSync(p));
    if (gone) found.unreadable.push(`key ${join(keyDir, file)}: ${gone} is missing`);
  }
  let releases: string[] = [];
  try {
    releases = listDir(root).sort();
  } catch (e) {
    found.unreadable.push(`release state root ${root}: ${why(e)}`);
  }
  for (const release of releases) {
    if (!existsSync(join(root, release, 'release.json'))) continue;
    const keyFile = releaseKeyPath(release, env);
    if (!keyFiles.includes(`${release}.key`)) continue;
    const operator = join(root, release, 'operator.jsonl');
    let chain;
    try {
      chain = readChain<OperatorRow>(operator, loadKey(keyFile));
    } catch (e) {
      found.unreadable.push(`${operator}: ${why(e)}`);
      continue;
    }
    if (chain.bad.length > 0) found.unreadable.push(`${operator}: ${chain.bad[0]}`);
    for (const row of chain.verified) {
      found.rows.set(row.id, row);
      if (!counts(row, key)) continue;
      const op = row.op ? ` op ${row.op} ${row.from_v ?? 'none'}→${row.to_v ?? 'none'}` : '';
      const decision = row.decision ? `, decision ${row.decision}` : '';
      found.printed.push(`${row.id} (${release}, ${row.kind}${op}${decision}, ${row.ts.slice(0, 10)})`);
      found.ids.push(row.id);
      found.dated.push({ id: row.id, date: row.ts.slice(0, 10) });
    }
  }
  return found;
}

async function commentRecords(key: string, req: typeof request, rows: Map<string, OperatorRow>, counts: Counts = isKeepRow): Promise<Found> {
  const found: Found = { printed: [], ids: [], dated: [], unreadable: [] };
  try {
    for (const comment of await fetchAllComments(key, req)) {
      const body = adfToPlainText(comment.body);
      if (body.startsWith('Operator disposition ') && body.includes('verbatim-disposition-')) continue;
      const cited = [...new Set(body.match(TOKEN) ?? [])].filter((id) => {
        const row = rows.get(id);
        return !row || counts(row, key);
      });
      if (cited.length === 0) continue;
      found.printed.push(`comment ${comment.created} cites ${cited.join(', ')}`);
      found.ids.push(...cited);
      for (const id of cited) {
        found.dated.push({ id: `comment ${comment.created}`, date: (rows.get(id)?.ts ?? comment.created).slice(0, 10) });
      }
    }
  } catch (e) {
    found.unreadable.push(`comments of ${key}: ${why(e)}`);
  }
  return found;
}

function checkRefForm(key: string, ref: string): void {
  const m = REF.exec(ref);
  if (m && m[1] === key && LABELS.has(m[3]!)) return;
  throw new KeepUsage(`--ruling takes a one-ticket disposition ref ${key}-<YYYY-MM-DD>-<label>[-<k>] labelled wontdo, wontfix or closed; got ${ref}`);
}

type Resolved = { ok: true; date: string; line: string } | { ok: false; reason: string };

function resolveRuling(key: string, ref: string, newest: Dated | undefined): Resolved {
  let bucket: string;
  try {
    bucket = bucketDefault();
    const record = join(bucket, 'specs', 'decisions', 'dispositions.jsonl');
    if (!existsSync(record)) throw new Error(`${record} is missing`);
  } catch (e) {
    return { ok: false, reason: `no disposition record on this station (${why(e)})` };
  }
  const script = fileURLToPath(new URL('../../../handover/chief-kit/rulings-in-force.sh', import.meta.url));
  let printed = '';
  try {
    printed = execFileSync('bash', [script, 'find', '--bucket', bucket, '--ticket', key],
      { encoding: 'utf8', timeout: 30_000, stdio: ['ignore', 'pipe', 'pipe'] });
  } catch (e) {
    const failed = e as { status?: number | null; stderr?: unknown };
    const nothingBinds = failed.status === 1;
    if (!nothingBinds) {
      return { ok: false, reason: `the rulings record could not be read: ${String(failed.stderr || why(e)).trim().replace(/\s*\n\s*/g, ' ')}` };
    }
  }
  const hit = printed.split('\n').find((l) => l.split(' ')[0] === ref);
  if (!hit) return { ok: false, reason: `no in-force disposition ${ref} binds ${key}` };
  const [, date = '', status = ''] = hit.split(' ');
  if (status !== 'in-force') {
    return { ok: false, reason: `${ref} is done: closed-keys.txt lists ${key}, so the record reads it as closed; run jira mirror, then rulings-in-force.sh closed-keys --bucket ${bucket} --mirror <mirror dir>, then retry the same ref` };
  }
  if (newest && date < newest.date) return { ok: false, reason: `${ref} (${date}) is older than keep record ${newest.id} (${newest.date})` };
  return { ok: true, date, line: hit.slice(`${ref} ${date} ${status} `.length, hit.lastIndexOf(' (verbatim ')) };
}

const run = (cmd: string, args: string[]): string =>
  execFileSync(cmd, args, { cwd: dirname(fileURLToPath(import.meta.url)), encoding: 'utf8', timeout: 20_000, stdio: ['ignore', 'pipe', 'ignore'] });

async function findProof(key: string, ref: string, req: typeof request): Promise<string> {
  if (/^(#?\d{1,6}|https:\/\/github\.com\/[\w.-]+\/[\w.-]+\/pull\/\d+)$/.test(ref)) {
    const pr = JSON.parse(run('gh', ['pr', 'view', ref.replace(/^#/, ''), '--json', 'state,baseRefName,url'])) as { state?: string; baseRefName?: string; url?: string };
    if (pr.state !== 'MERGED' || pr.baseRefName !== 'main') throw new Error('that pull request is not merged into main');
    return `merged pull request ${pr.url}`;
  }
  if (/^[0-9a-f]{7,40}$/i.test(ref)) {
    run('git', ['merge-base', '--is-ancestor', ref, 'origin/main']);
    return `commit ${ref} on main`;
  }
  if (/^[A-Z][A-Z0-9]*-\d+$/.test(ref)) {
    const born = async (k: string) => Date.parse((await req<{ fields?: { created?: string } }>('GET', `/issue/${k}?fields=created`)).fields?.created ?? '');
    if (!((await born(ref)) > (await born(key)))) throw new Error(`${ref} is not newer than ${key}`);
    return `newer ticket ${ref}`;
  }
  if (ref.split('/').includes('..')) throw new Error('that path leaves the tree');
  try {
    if (run('git', ['cat-file', '-t', `origin/main:${ref}`]).trim() !== 'blob') throw new Error('that path is not a file');
    return `file ${ref} on main`;
  } catch (e) {
    const file = join(realpathSync(bucketDefault()), ref);
    if (realpathSync(file) !== file || !lstatSync(file).isFile()) throw e;
    return `file ${ref} in the state repo`;
  }
}

export async function doneCheck(
  named: string,
  t: DropMatch,
  options: { doneBy?: string; merged: () => boolean; req: typeof request; env: Env },
): Promise<string | undefined> {
  const key = named.toUpperCase();
  const { doneBy } = options;
  if (doneBy !== undefined) {
    try {
      return `Proof for a Done close: ${await findProof(key, doneBy, options.req)}.`;
    } catch (e) {
      throw new KeepRecordRefused(`REFUSED ${key} → ${t.name}: --done-by ${doneBy} is no proof: ${why(e).split('\n')[0]}. A commit or file merged a moment ago needs git fetch origin first. ${NOT_SENT}`);
    }
  }
  const ledger = ledgerRecords(key, options.env, isExplicitKeep);
  const comments = await commentRecords(key, options.req, ledger.rows, isExplicitKeep);
  const records = [...ledger.printed, ...comments.printed];
  const unreadable = [...ledger.unreadable, ...comments.unreadable];
  if ((records.length === 0 && unreadable.length === 0) || options.merged()) return undefined;
  throw new KeepRecordRefused([
    `REFUSED ${key} → ${t.name}: ${records.length > 0 ? 'a "keep" record names this ticket, or a comment cites a record this station does not hold' : 'whether the ticket is marked "keep" cannot be read'}, and no merged pull request names it in its title.`,
    ...records.map((r) => `  keep record: ${r}`),
    ...unreadable.map((u) => `  keep record: unknown — ${u}`),
    `It closes as Done with a proof: pass --done-by <a merged pull request, a commit on main, a file on main or in the state repo, or a newer ticket>. ${NOT_SENT}`,
  ].join('\n'));
}

export async function keepCheck(
  named: string,
  t: DropMatch,
  options: { ruling?: string; req: typeof request; env: Env },
): Promise<{ records: string[]; cleared?: string }> {
  const key = named.toUpperCase();
  const { ruling } = options;
  if (ruling !== undefined) checkRefForm(key, ruling);
  const ledger = ledgerRecords(key, options.env);
  const comments = await commentRecords(key, options.req, ledger.rows);
  const records = [...ledger.printed, ...comments.printed];
  const unreadable = [...ledger.unreadable, ...comments.unreadable];
  const head = [
    `REFUSED ${key} → ${t.name}: an operator record names this ticket.`,
    ...records.map((r) => `  keep record: ${r}`),
  ];
  if (unreadable.length > 0) {
    throw new KeepRecordRefused([
      ...head,
      ...unreadable.map((u) => `  keep record: unknown — ${u}`),
      `A record could not be read, so the close cannot be checked. ${NOT_SENT}`,
    ].join('\n'));
  }
  if (ruling === undefined) {
    if (records.length === 0) return { records };
    const label = (DROPS.has(plain(t.to?.name)) ? plain(t.to?.name) : plain(t.name)).replace(/ /g, '');
    throw new KeepRecordRefused([
      ...head,
      `Dropping operator scope is the operator's call. Record the operator's words for this ticket:`,
      `  rulings-in-force.sh dispose new --bucket <bucket> --key ${key} --label ${label} --words-file <file>`,
      '  rulings-in-force.sh dispose --bucket <bucket> --ref <ref> --line "<one line>"',
      `then pass --ruling <ref>. ${NOT_SENT}`,
    ].join('\n'));
  }
  const newest = [...ledger.dated, ...comments.dated].sort((a, b) => b.date.localeCompare(a.date))[0];
  const resolved = resolveRuling(key, ruling, newest);
  if (!resolved.ok) {
    throw new KeepRecordRefused(records.length > 0
      ? [...head, `--ruling ${ruling} does not clear it: ${resolved.reason}. ${NOT_SENT}`].join('\n')
      : `REFUSED ${key} → ${t.name}: --ruling ${ruling} does not resolve: ${resolved.reason}. ${NOT_SENT}`);
  }
  const ids = [...new Set([...ledger.ids, ...comments.ids])];
  return {
    records,
    cleared: records.length > 0
      ? `${key}: keep record ${ids.join(', ')} cleared by operator disposition ${ruling} (${resolved.date}): ${resolved.line}`
      : `${key}: no keep record; disposition ${ruling} (${resolved.date}) resolves`,
  };
}
