// A close that drops scope on a ticket the operator acted on needs a disposition recorded for that one ticket.
// It reads two sources (the signed operator ledger and the ticket's comments). A source that is there and cannot
// be read refuses, because it could hold a newer record than the ruling was checked against.
import { execFileSync } from 'node:child_process';
import { existsSync, readdirSync } from 'node:fs';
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
export const openOnly = (key: string, status: string | undefined): string =>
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

const why = (e: unknown): string => (e as Error).message;

function listDir(dir: string): string[] {
  try {
    return readdirSync(dir);
  } catch (e) {
    if ((e as NodeJS.ErrnoException).code === 'ENOENT') return [];
    throw e;
  }
}

function ledgerRecords(key: string, env: Env): Found & { rows: Map<string, OperatorRow> } {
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
      if (!isKeepRow(row, key)) continue;
      const op = row.op ? ` op ${row.op} ${row.from_v ?? 'none'}→${row.to_v ?? 'none'}` : '';
      const decision = row.decision ? `, decision ${row.decision}` : '';
      found.printed.push(`${row.id} (${release}, ${row.kind}${op}${decision}, ${row.ts.slice(0, 10)})`);
      found.ids.push(row.id);
      found.dated.push({ id: row.id, date: row.ts.slice(0, 10) });
    }
  }
  return found;
}

async function commentRecords(key: string, req: typeof request, rows: Map<string, OperatorRow>): Promise<Found> {
  const found: Found = { printed: [], ids: [], dated: [], unreadable: [] };
  try {
    for (const comment of await fetchAllComments(key, req)) {
      const body = adfToPlainText(comment.body);
      if (body.startsWith('Operator disposition ') && body.includes('verbatim-disposition-')) continue;
      const cited = [...new Set(body.match(TOKEN) ?? [])].filter((id) => {
        const row = rows.get(id);
        return !row || isKeepRow(row, key);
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

/** Returns what let a drop close of `key` through; throws KeepRecordRefused, or KeepUsage on a malformed --ruling. */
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
