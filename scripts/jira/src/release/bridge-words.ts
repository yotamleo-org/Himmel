import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { homedir, tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { readAdmissionsTolerant, type Admission } from '../commands/admissions-ledger.js';
import { appendOperator, type Ctx, type Loaded, loadOrThrow, locked, operatorFence, readLease } from './engine-core.js';
import { ISSUE_KEY } from './operator-acts.js';
import type { VerifiedLine } from './operator-words-spawn.js';
import type { OperatorRow } from './types.js';

const repo = join(dirname(fileURLToPath(import.meta.url)), '..', '..', '..', '..');
const WINDOW_MS = 2 * 60 * 60 * 1000;
const SKEW_MS = 60_000;

export interface BridgeWordsDeps {
  verify: (update: number) => VerifiedLine;
  gitleaks: (file: string) => number | null;
  /** The committed envelope epoch; a test points it at a scratch file. */
  epochFile?: string;
}

export interface WordsCandidate { key: string; version: string; update: number; bridge_chat: unknown; filed: string }

const cite = (update: number): string => `tg-${update}`;

/** Valid `filed` rows of the bridge's create from the last two hours whose ticket has no words yet, oldest first and one per ticket. */
export function wordsCandidates(l: Loaded, filed: Admission[], now: Date): WordsCandidate[] {
  const out = new Map<string, WordsCandidate>();
  const rows = filed.flatMap((a): WordsCandidate[] => {
    const p = a.evidence as { operator_update?: unknown; filed_by?: unknown; bridge_chat?: unknown } | undefined;
    const age = now.getTime() - Date.parse(a.ts);
    if (a.kind !== 'filed' || p?.filed_by !== 'bridge' || !Number.isSafeInteger(p.operator_update)) return [];
    if (!ISSUE_KEY.test(a.key) || !a.key.startsWith(`${l.decl.project}-`) || !l.decl.versions.includes(a.version)) return [];
    if (!(age >= -SKEW_MS && age <= WINDOW_MS)) return [];
    return [{ key: a.key, version: a.version, update: p.operator_update as number, bridge_chat: p.bridge_chat, filed: a.ts }];
  });
  for (const c of rows.sort((x, y) => Date.parse(x.filed) - Date.parse(y.filed))) {
    if (out.has(c.key) || l.operator.verified.some((o) => (o.kind === 'words' || o.decision === cite(c.update)) && o.keys?.includes(c.key))) continue;
    out.set(c.key, c);
  }
  return [...out.values()];
}

function checkEpoch(ctx: Ctx, d: BridgeWordsDeps): void {
  const stale = () => new Error('release operator bridge-words: the poller predates the bridge envelope; restart it (himmel-update)');
  const root = join(ctx.env.HOME ?? homedir(), '.claude', 'handover', 'bridge');
  let want: string;
  let got: string;
  try {
    want = readFileSync(d.epochFile ?? join(repo, 'scripts', 'telegram', 'bridge-envelope-epoch.txt'), 'utf8').trim();
    got = readFileSync(join(root, 'poller-epoch'), 'utf8').trim();
  } catch {
    throw stale();
  }
  if (!/^\d+$/.test(want) || got !== want) throw stale();
  if (Number(want) < 1) throw new Error('release operator bridge-words: the bridge envelope has no live proof yet (bridge-envelope-epoch.txt is 0)');
}

const iso = (ts: number): string => new Date(ts * 1000).toISOString().replace('.000Z', 'Z');

/** The newest operator line time already used for another ticket. */
const newestUsed = (l: Loaded, key: string): number =>
  Math.max(-Infinity, ...l.operator.verified.filter((o) => o.kind === 'words' && !o.keys?.includes(key)).map((o) => Date.parse(o.line?.ts ?? '')));

function bind(ctx: Ctx, l: Loaded, c: WordsCandidate, line: VerifiedLine): void {
  const at = line.ts * 1000;
  const now = ctx.now().getTime();
  if (!(at >= now - WINDOW_MS && at <= now + SKEW_MS)) throw new Error(`update ${c.update} is outside the 2 hour window of this clock`);
  if (!(at <= Date.parse(c.filed) && Date.parse(c.filed) <= now + SKEW_MS)) throw new Error(`update ${c.update} is not older than the filing of ${c.key}`);
  if (c.bridge_chat !== line.chat_id) throw new Error(`the filing's chat stamp is not the chat of update ${c.update}`);
  const other = l.operator.verified.find((o) => o.decision === cite(c.update) && !o.keys?.includes(c.key));
  if (other) throw new Error(`update ${c.update} is already cited by ${other.id} for ${(other.keys ?? []).join(',')}`);
  if (!(at > newestUsed(l, c.key))) throw new Error(`update ${c.update} is no newer than a line already used for another ticket`);
}

function scan(c: WordsCandidate, line: VerifiedLine, d: BridgeWordsDeps): void {
  const draft = `${line.text}\n\n${line.reply_to_text ?? ''}\n`;
  if (Buffer.from(draft, 'utf8').toString('utf8') !== draft) throw new Error(`update ${c.update} does not survive a UTF-8 round trip`);
  const tmp = mkdtempSync(join(tmpdir(), 'bridge-words-'));
  try {
    const file = join(tmp, 'words.txt');
    writeFileSync(file, draft, { mode: 0o600 });
    const rc = d.gitleaks(file);
    if (rc === 2) throw new Error('gitleaks unavailable; nothing written');
    if (rc !== 0) throw new Error(`update ${c.update} holds a secret pattern; the chief records it by hand`);
  } finally {
    rmSync(tmp, { recursive: true, force: true });
  }
}

const commentOf = (c: WordsCandidate, line: VerifiedLine): string => {
  const fence = '`'.repeat(Math.max(3, ...(line.text.match(/`+/g) ?? []).map((m) => m.length + 1)));
  return `Operator's words, checked and recorded (Telegram update ${c.update}, message ${line.message_id}, ${iso(line.ts)}):\n\n${fence}text\n${line.text}\n${fence}`;
};

function checkLease(ctx: Ctx, l: Loaded): void {
  if (!readLease(ctx, l.k).released) throw new Error('release operator bridge-words: the release manager lease is held; run it after the run ends');
}

/** Under the release lock: every check that another process can change since the scan, then the record. */
function record(ctx: Ctx, l: Loaded, c: WordsCandidate, line: VerifiedLine): OperatorRow {
  checkLease(ctx, l);
  if (!wordsCandidates(l, readAdmissionsTolerant(), ctx.now()).some((x) => x.key === c.key && x.update === c.update)) throw new Error(`${c.key} no longer waits for update ${c.update}`);
  bind(ctx, l, c, line);
  return appendOperator(ctx, l.k, {
    kind: 'words', decision: cite(c.update), keys: [c.key], verbatim: line.text,
    line: { update: c.update, message_id: line.message_id, ts: iso(line.ts), ...(line.reply_to_text === undefined ? {} : { reply_to: line.reply_to_text }) },
  });
}

export interface BridgeWordsOut { lines: string[]; refused: number }

/** The chief's act: turn each bridge-filed ticket's named update into an operator record and a comment on the ticket. */
export async function bridgeWords(ctx: Ctx, o: { max: number; dryRun?: boolean }, d: BridgeWordsDeps): Promise<BridgeWordsOut> {
  operatorFence(ctx);
  checkEpoch(ctx, d);
  const l = loadOrThrow(ctx);
  checkLease(ctx, l);
  const out: BridgeWordsOut = { lines: [], refused: 0 };
  let planned = -Infinity;
  for (const c of wordsCandidates(l, readAdmissionsTolerant(), ctx.now()).slice(0, o.max)) {
    try {
      const line = d.verify(c.update);
      bind(ctx, loadOrThrow(ctx), c, line);
      if (o.dryRun && !(line.ts > planned)) throw new Error(`update ${c.update} is no newer than a line this run would use for another ticket`);
      scan(c, line, d);
      if (o.dryRun) {
        planned = line.ts;
        out.lines.push(`BRIDGE-WORDS ${c.key} update ${c.update} would be recorded (dry run)`);
        continue;
      }
      const rec = locked(ctx, (now) => record(ctx, now, c, line));
      out.lines.push(`BRIDGE-WORDS ${c.key} update ${c.update} → ${rec.id}`);
      try {
        await ctx.jira.addComment(c.key, commentOf(c, line));
      } catch (e) {
        out.refused += 1;
        out.lines.push(`BRIDGE-WORDS-COMMENT-FAILED ${c.key} update ${c.update}: ${(e as Error).message} (the record ${rec.id} stands)`);
      }
    } catch (e) {
      out.refused += 1;
      out.lines.push(`BRIDGE-WORDS-REFUSED ${c.key} update ${c.update}: ${(e as Error).message}`);
    }
  }
  return out;
}
