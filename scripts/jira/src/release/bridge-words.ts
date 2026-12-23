import { mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { homedir, tmpdir } from 'node:os';
import { basename, dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { readAdmissionsTolerant, type Admission } from '../commands/admissions-ledger.js';
import { type Ctx, type Loaded, loadOrThrow, operatorFence, readLease } from './engine-core.js';
import { decisionWords, operatorDecision } from './operator-acts.js';
import type { VerifiedLine } from './operator-words-spawn.js';
import type { OperatorRow } from './types.js';
import { checkWords, decisionsDirFor } from './verbatim.js';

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

/** `filed` rows the bridge's create wrote in the last two hours whose update no decision record cites for that key yet, oldest first. */
export function wordsCandidates(l: Loaded, filed: Admission[], now: Date): WordsCandidate[] {
  const out = new Map<string, WordsCandidate>();
  for (const a of [...filed].sort((x, y) => Date.parse(x.ts) - Date.parse(y.ts))) {
    const p = a.evidence as { operator_update?: unknown; filed_by?: unknown; bridge_chat?: unknown } | undefined;
    if (a.kind !== 'filed' || p?.filed_by !== 'bridge' || !Number.isSafeInteger(p.operator_update)) continue;
    if (!l.decl.versions.includes(a.version) || !a.key.startsWith(`${l.decl.project}-`) || out.has(a.key)) continue;
    const age = now.getTime() - Date.parse(a.ts);
    if (!(age >= -SKEW_MS && age <= WINDOW_MS)) continue;
    const update = p.operator_update as number;
    if (l.operator.verified.some((o) => o.kind === 'decision' && o.decision === String(update) && o.keys?.includes(a.key))) continue;
    out.set(a.key, { key: a.key, version: a.version, update, bridge_chat: p.bridge_chat, filed: a.ts });
  }
  return [...out.values()];
}

function checkEpoch(ctx: Ctx, d: BridgeWordsDeps): void {
  const stale = () => new Error('release operator bridge-words: the poller predates the bridge envelope; restart it (himmel-update)');
  const root = ctx.env.BRIDGE_ROOT ?? join(ctx.env.HOME ?? homedir(), '.claude', 'handover', 'bridge');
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

const decisionsFile = (ctx: Ctx, rec: OperatorRow): string => join(decisionsDirFor(ctx.dir), basename(rec.decision_file as string));
const iso = (ts: number): string => new Date(ts * 1000).toISOString().replace('.000Z', 'Z');

/** The newest operator line time already used for another key, read from the bridge-sourced records and their files. */
function newestUsed(ctx: Ctx, l: Loaded, key: string): number {
  let newest = -Infinity;
  for (const rec of l.operator.verified) {
    if (!rec.decision_file?.endsWith('-bridge.txt') || rec.keys?.includes(key)) continue;
    const at = Date.parse(/typed in the operator's DM at (\S+?), from=/.exec(readFileSync(decisionsFile(ctx, rec), 'utf8'))?.[1] ?? '');
    if (!Number.isFinite(at)) throw new Error(`${rec.id}'s decision file names no time, so the order of the operator's lines cannot be checked`);
    newest = Math.max(newest, at);
  }
  return newest;
}

function bind(ctx: Ctx, l: Loaded, c: WordsCandidate, line: VerifiedLine): void {
  const at = line.ts * 1000;
  const now = ctx.now().getTime();
  if (!(at >= now - WINDOW_MS && at <= now + SKEW_MS)) throw new Error(`update ${c.update} is outside the 2 hour window of this clock`);
  if (!(at <= Date.parse(c.filed) && Date.parse(c.filed) <= now + SKEW_MS)) throw new Error(`update ${c.update} is not older than the filing of ${c.key}`);
  if (c.bridge_chat !== line.chat_id) throw new Error(`the filing's chat stamp is not the chat of update ${c.update}`);
  const other = l.operator.verified.find((o) => o.kind === 'decision' && o.decision === String(c.update) && !o.keys?.includes(c.key));
  if (other) throw new Error(`update ${c.update} is already cited by ${other.id} for ${(other.keys ?? []).join(',')}`);
  if (!(at > newestUsed(ctx, l, c.key))) throw new Error(`update ${c.update} is no newer than a line already used for another ticket`);
}

function draftOf(c: WordsCandidate, line: VerifiedLine): string {
  const head = `Decision ${c.update}, operator, Telegram update ${c.update}, message ${line.message_id}, typed in the operator's DM at ${iso(line.ts)}, from=${line.from}. `
    + `Filed by the bridge as ${c.key}, into ${c.version}. Written by jira release operator bridge-words from the poller's inbound log; the paragraph below is the message text byte for byte.`;
  const context = line.reply_to_text !== undefined && !line.reply_to_text.includes(line.text)
    ? `\n\nContext: the operator was replying to the bridge's message: ${line.reply_to_text}` : '';
  const draft = `${head}\n\n${line.text}${context}\n`;
  if (Buffer.from(draft, 'utf8').toString('utf8') !== draft) throw new Error(`update ${c.update} does not survive a UTF-8 round trip`);
  const ok = checkWords(draft, line.text);
  if (!ok.ok) throw new Error(ok.why);
  return draft;
}

/** True when the decision file already holds exactly this draft; throws when it holds anything else. */
function written(dir: string, n: number, draft: string): boolean {
  let names: string[] = [];
  try {
    names = readdirSync(dir).filter((x) => x.startsWith(`verbatim-decision-${n}-`));
  } catch {
    return false;
  }
  if (!names.length) return false;
  if (names.length === 1 && readFileSync(join(dir, names[0]), 'utf8') === draft) return true;
  throw new Error(`decision ${n} exists with other content`);
}

function scan(draft: string, c: WordsCandidate, d: BridgeWordsDeps): void {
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

const commentOf = (c: WordsCandidate, line: VerifiedLine, record: string): string => {
  const fence = '`'.repeat(Math.max(3, ...(line.text.match(/`+/g) ?? []).map((m) => m.length + 1)));
  return `Operator's words, checked (Telegram update ${c.update}, message ${line.message_id}, ${iso(line.ts)}; record ${record}):\n\n${fence}text\n${line.text}\n${fence}`;
};

export interface BridgeWordsOut { lines: string[]; refused: number }

/** The chief's act: turn each bridge-filed ticket's named update into an operator record and a comment on the ticket. */
export async function bridgeWords(ctx: Ctx, o: { max: number; dryRun?: boolean }, d: BridgeWordsDeps): Promise<BridgeWordsOut> {
  operatorFence(ctx);
  checkEpoch(ctx, d);
  const l = loadOrThrow(ctx);
  if (!readLease(ctx, l.k).released) throw new Error('release operator bridge-words: the release manager lease is held; run it after the run ends');
  const out: BridgeWordsOut = { lines: [], refused: 0 };
  for (const c of wordsCandidates(l, readAdmissionsTolerant(), ctx.now()).slice(0, o.max)) {
    try {
      const fresh = loadOrThrow(ctx);
      const line = d.verify(c.update);
      bind(ctx, fresh, c, line);
      const draft = draftOf(c, line);
      const dir = decisionsDirFor(ctx.dir);
      const exists = written(dir, c.update, draft);
      scan(draft, c, d);
      if (o.dryRun) {
        out.lines.push(`BRIDGE-WORDS ${c.key} update ${c.update} would be recorded (dry run)`);
        continue;
      }
      if (!exists) {
        mkdirSync(dir, { recursive: true });
        try {
          writeFileSync(join(dir, `verbatim-decision-${c.update}-operator-${iso(line.ts).slice(0, 10)}-bridge.txt`), draft, { flag: 'wx' });
        } catch (e) {
          if ((e as NodeJS.ErrnoException).code !== 'EEXIST' || !written(dir, c.update, draft)) throw e;
        }
      }
      const rec = operatorDecision(ctx, {
        decision: String(c.update), keys: [c.key], op: 'none', from_v: null, to_v: null, verbatim: line.text,
        ...decisionWords(ctx, String(c.update), line.text),
      });
      out.lines.push(`BRIDGE-WORDS ${c.key} update ${c.update} → ${rec.id}`);
      try {
        const marker = `Telegram update ${c.update}, message ${line.message_id}`;
        if (await ctx.jira.findComment(c.key, marker) === null) await ctx.jira.addComment(c.key, commentOf(c, line, rec.id));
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
