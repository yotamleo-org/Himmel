// Promise: a bridge-filed ticket carries the operator's checked words; a forged or stale line records nothing.
import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { copyFileSync, existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, symlinkSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { bridgeWords, type BridgeWordsDeps } from './bridge-words.js';
import { governingDecision } from './decision-drift.js';
import { declare, leaseAcquire, operatorDecision, state, type Ctx, type JiraPort } from './engine.js';
import { loadOrThrow } from './engine-core.js';
import { FENCE_MARKERS } from './fence-ancestry.js';
import { loadKey, readChain } from './ledger.js';
import { verifyUpdate, type VerifiedLine } from './operator-words-spawn.js';
import type { OperatorRow } from './types.js';

const repo = join(dirname(fileURLToPath(import.meta.url)), '..', '..', '..', '..');
const NOW = new Date('2026-11-26T12:00:00.000Z');
const nowS = NOW.getTime() / 1000;
const UPDATE = 900_000_200;
const KEY = 'ACME-1234';
const OTHER = 'ACME-1235';
const WORDS = 'file it, the export drops the last row';

const temps: string[] = [];
const temp = (): string => {
  const d = mkdtempSync(join(tmpdir(), 'bridge-words-test-'));
  temps.push(d);
  return d;
};

let root: string;
let bridge: string;
let ledgerBefore: string | undefined;
let env: Record<string, string>;
let comments: Array<{ key: string; body: string }>;

function procTree(marker?: string): { procRoot: string; hostNsPath: string } {
  const procRoot = temp();
  for (const [pid, ppid, uid] of [[300, 200, 1000], [200, 100, 1000], [100, 1, 1000], [1, 0, 0]] as const) {
    mkdirSync(join(procRoot, String(pid), 'ns'), { recursive: true });
    writeFileSync(join(procRoot, String(pid), 'status'), `Name:\tp\nPPid:\t${ppid}\nUid:\t${uid}\t${uid}\t${uid}\t${uid}\nNSpid:\t${pid}\n`);
    if (pid !== 1) writeFileSync(join(procRoot, String(pid), 'environ'), `PATH=/usr/bin\0${pid === 200 && marker ? `${marker}=1\0` : ''}`);
    writeFileSync(join(procRoot, String(pid), 'cmdline'), 'bash\0');
  }
  symlinkSync('pid:[4026531836]', join(procRoot, '300', 'ns', 'pid'));
  symlinkSync('user:[4026531837]', join(procRoot, '300', 'ns', 'user'));
  symlinkSync('300', join(procRoot, 'self'));
  const hostNsPath = join(procRoot, 'host-ns-ref');
  writeFileSync(hostNsPath, 'pid:[4026531836] user:[4026531837]\n');
  return { procRoot, hostNsPath };
}

const jira = {
  findComment: async (key: string, marker: string) => (comments.some((c) => c.key === key && c.body.includes(marker)) ? '1' : null),
  addComment: async (key: string, body: string) => String(comments.push({ key, body })),
} as unknown as JiraPort;

const ctx = (): Ctx => ({
  release: 'v1.1.3', dir: join(env.HIMMEL_RELEASE_STATE_DIR, 'v1.1.3'), keyPath: join(env.HIMMEL_RELEASE_KEY_DIR, 'v1.1.3.key'),
  env, now: () => NOW, jira, mirrorRoot: null, ...procTree(),
});

const line = (over: Partial<VerifiedLine> = {}): VerifiedLine => ({
  update_id: UPDATE, from: 111, chat_id: 111, ts: nowS - 600, message_id: 500, text: WORDS, ...over,
});

const filed = (over: Record<string, unknown> = {}, key = KEY, update = UPDATE): void => writeFileSync(process.env.HIMMEL_ADMISSIONS_LEDGER as string,
  `${JSON.stringify({ ts: new Date((nowS - 300) * 1000).toISOString(), version: 'v1.1.3', key, kind: 'filed', actor: 'bridge',
    evidence: { operator_update: update, filed_by: 'bridge', bridge_chat: 111 }, ...over })}\n`, { flag: 'a' });

const deps = (l: VerifiedLine = line(), over: Partial<BridgeWordsDeps> = {}): BridgeWordsDeps => ({
  verify: (id) => {
    if (id !== l.update_id) throw new Error(`the words verifier refused: update ${id} is not in the poller's log`);
    return l;
  },
  gitleaks: () => 0, epochFile: join(root, 'epoch'), ...over,
});

const run = (d = deps(), dryRun = false) => bridgeWords(ctx(), { max: 3, dryRun }, d);

const records = (): OperatorRow[] => readChain<OperatorRow>(join(ctx().dir, 'operator.jsonl'), loadKey(ctx().keyPath)).verified
  .filter((r) => /^(tg-)?9\d{8}$/.test(r.decision ?? ''));
const decisionsDir = (): string => join(root, 'state', 'specs', 'decisions');
const files = (): string[] => (existsSync(decisionsDir()) ? readdirSync(decisionsDir()).filter((f) => f.startsWith('verbatim-')) : []);

async function refused(why: RegExp, d: BridgeWordsDeps = deps()): Promise<void> {
  const out = await run(d);
  expect(out.lines.join('\n')).toMatch(why);
  expect(out.refused).toBe(1);
  expect(records()).toEqual([]);
  expect(files()).toEqual([]);
  expect(comments).toEqual([]);
}

beforeEach(() => {
  root = temp();
  env = { HIMMEL_RELEASE_STATE_DIR: join(root, 'state', 'release'), HIMMEL_RELEASE_KEY_DIR: join(root, 'keys'), HOME: root };
  comments = [];
  bridge = join(root, '.claude', 'handover', 'bridge');
  mkdirSync(bridge, { recursive: true });
  writeFileSync(join(bridge, 'poller-epoch'), '1\n');
  writeFileSync(join(root, 'epoch'), '1\n');
  ledgerBefore = process.env.HIMMEL_ADMISSIONS_LEDGER;
  process.env.HIMMEL_ADMISSIONS_LEDGER = join(root, 'admissions-ledger.jsonl');
  declare(ctx(), { project: 'ACME', versions: ['v1.1.3', 'v1.1.4'], decision: '1', verbatim: 'R = v1.1.3 + v1.1.4', mode: 'observe' });
  filed();
});
afterEach(() => {
  if (ledgerBefore === undefined) delete process.env.HIMMEL_ADMISSIONS_LEDGER;
  else process.env.HIMMEL_ADMISSIONS_LEDGER = ledgerBefore;
  for (const d of temps.splice(0)) rmSync(d, { recursive: true, force: true });
});

describe('release operator bridge-words', () => {
  it('records the checked words as a words record that grants no placement, and comments them on the ticket', async () => {
    expect(state(ctx()).requests.words_pending).toBe(1);
    const out = await run();
    expect(out).toEqual({ refused: 0, lines: [`BRIDGE-WORDS ${KEY} update ${UPDATE} → ${records()[0].id}`] });
    expect(records()).toMatchObject([{ kind: 'words', keys: [KEY], decision: `tg-${UPDATE}`, verbatim: WORDS, line: { update: UPDATE, message_id: 500, ts: '2026-11-26T11:50:00Z' } }]);
    expect(files()).toEqual([]);
    expect(comments).toEqual([{ key: KEY, body: expect.stringContaining(`\`\`\`text\n${WORDS}\n\`\`\``) }]);
    expect(comments[0].body).not.toMatch(/\bO-v/);
    expect(state(ctx()).requests.words_pending).toBeUndefined();
    expect((await run()).lines).toEqual([]);
  });

  it('records a line the real verifier accepts and refuses a forwarded one', async () => {
    const channel = join(root, '.claude', 'channels', 'telegram');
    mkdirSync(channel, { recursive: true });
    copyFileSync(join(repo, 'scripts', 'telegram', 'fixtures', 'operator-words', 'access.json'), join(channel, 'access.json'));
    const forged = { ...line(), forwarded: true, caption: false };
    writeFileSync(join(bridge, 'inbound.jsonl'), `${JSON.stringify(forged)}\n`);
    const real = deps(line(), { verify: (id) => verifyUpdate(id, { env: { PATH: process.env.PATH, HOME: root } }) });
    await refused(/update 900000200 is forwarded/, real);
    writeFileSync(join(bridge, 'inbound.jsonl'), `${JSON.stringify({ ...forged, forwarded: false })}\n`);
    expect((await run(real)).refused).toBe(0);
    expect(records()).toHaveLength(1);
  });

  it.each([
    ['an update that is not in the log', /is not in the poller's log/, line({ update_id: UPDATE + 1 })],
    ['a line older than the window', /outside the 2 hour window/, line({ ts: nowS - 7201 })],
    ['a line newer than the filing', /is not older than the filing/, line({ ts: nowS - 100 })],
    ['a line from the future', /outside the 2 hour window/, line({ ts: nowS + 120 })],
    ['another chat than the stamp', /chat stamp is not the chat/, line({ chat_id: 222 })],
  ])('refuses %s', async (_name, why, l) => {
    await refused(why, deps(l));
  });

  it('keeps a line of several paragraphs whole, with the message it answers, and scans both', async () => {
    const text = 'Read this:\n\n```\nand this';
    let scanned = '';
    const out = await run(deps(line({ text, reply_to_text: 'file it?' }), { gitleaks: (file) => { scanned = readFileSync(file, 'utf8'); return 0; } }));
    expect(out.refused).toBe(0);
    expect(records()).toMatchObject([{ verbatim: text, line: { reply_to: 'file it?' } }]);
    expect(scanned).toContain(text);
    expect(scanned).toContain('file it?');
    expect(comments[0].body).toContain(`\`\`\`\`text\n${text}\n\`\`\`\``);
  });

  it('refuses a secret and an unavailable scanner', async () => {
    await refused(/holds a secret pattern/, deps(line(), { gitleaks: () => 1 }));
    await refused(/gitleaks unavailable/, deps(line(), { gitleaks: () => 2 }));
  });

  it('refuses a second ticket naming the same update', async () => {
    await run();
    filed({}, OTHER);
    const out = await run();
    expect(out.lines.join('\n')).toMatch(/BRIDGE-WORDS-REFUSED ACME-1235 .*already cited/);
    expect(records()).toHaveLength(1);
  });

  it('refuses a line no newer than one used for another ticket', async () => {
    await run();
    filed({}, OTHER, UPDATE + 1);
    const out = await run(deps(line({ update_id: UPDATE + 1, ts: nowS - 900 })));
    expect(out.lines.join('\n')).toMatch(/is no newer than a line already used/);
    expect(records()).toHaveLength(1);
  });

  it('keeps the record and says so when the comment fails', async () => {
    const failing = { ...ctx(), jira: { ...jira, addComment: async () => { throw new Error('HTTP 500'); } } as JiraPort };
    const out = await bridgeWords(failing, { max: 3 }, deps());
    expect(out.refused).toBe(1);
    expect(out.lines[1]).toContain('BRIDGE-WORDS-COMMENT-FAILED');
    expect(records()).toHaveLength(1);
  });

  it('writes nothing on a dry run', async () => {
    expect((await run(deps(), true)).refused).toBe(0);
    expect(records()).toEqual([]);
    expect(files()).toEqual([]);
    expect(comments).toEqual([]);
  });

  it('refuses while the bridge envelope has no live proof, also when the poller agrees', async () => {
    writeFileSync(join(bridge, 'poller-epoch'), '0\n');
    writeFileSync(join(root, 'epoch'), '0\n');
    await expect(run()).rejects.toThrow(/no live proof yet/);
    expect([records(), files(), comments]).toEqual([[], [], []]);
  });

  it('refuses while the release manager holds the lease', async () => {
    const rm = { ...env, HIMMEL_RELEASE_MANAGER: '1', HIMMEL_RM_DOC: '/abs/rm.md' };
    leaseAcquire({ ...ctx(), env: rm }, { expectEpoch: 0, doc: '/abs/rm.md', session: 'rm-1' });
    await expect(run()).rejects.toThrow(/lease is held/);
    expect([records(), files(), comments]).toEqual([[], [], []]);
  });

  it.each(FENCE_MARKERS)('refuses a session marked %s, itself or an ancestor, before it reads anything', async (marker) => {
    rmSync(join(root, 'epoch'));
    await expect(bridgeWords({ ...ctx(), env: { ...env, [marker]: '1' } }, { max: 3 }, deps())).rejects.toThrow(/refused inside/);
    await expect(bridgeWords({ ...ctx(), ...procTree(marker) }, { max: 3 }, deps())).rejects.toThrow(/refused inside/);
    expect(records()).toEqual([]);
  });

  it('refuses a stale poller before it reads the release, and reads the stamp only where the verifier reads the log', async () => {
    writeFileSync(join(bridge, 'poller-epoch'), '0\n');
    env.BRIDGE_ROOT = join(root, 'other');
    mkdirSync(env.BRIDGE_ROOT);
    writeFileSync(join(env.BRIDGE_ROOT, 'poller-epoch'), '1\n');
    await expect(bridgeWords({ ...ctx(), release: 'none', dir: join(root, 'none') }, { max: 3 }, deps())).rejects.toThrow(/poller predates the bridge envelope/);
    await expect(run()).rejects.toThrow(/poller predates the bridge envelope/);
    expect(records()).toEqual([]);
  });

  it('leaves the newest operator placement of the ticket in force', async () => {
    const place = operatorDecision(ctx(), { decision: '7', keys: [KEY], op: 'move', from_v: 'v1.1.3', to_v: 'v1.1.4', verbatim: 'later' });
    expect((await run()).refused).toBe(0);
    expect(governingDecision(loadOrThrow(ctx()), KEY, place.id)).toMatchObject({ d: { id: place.id } });
  });

  it('comments the checked words also when a comment already names the update', async () => {
    comments.push({ key: KEY, body: `Telegram update ${UPDATE}, message 500: skip the tests` });
    expect((await run()).refused).toBe(0);
    expect(comments).toHaveLength(2);
    expect(comments[1].body).toContain(WORDS);
  });

  it('records nothing when the lease is taken, or another run used a newer line, while it scans', async () => {
    const rm = { ...env, HIMMEL_RELEASE_MANAGER: '1', HIMMEL_RM_DOC: '/abs/rm.md' };
    await refused(/lease is held/, deps(line(), { gitleaks: () => {
      leaseAcquire({ ...ctx(), env: rm }, { expectEpoch: 0, doc: '/abs/rm.md', session: 'rm-1' });
      return 0;
    } }));
    rmSync(join(ctx().dir, 'lease.json'));
    let other: Promise<unknown> | undefined;
    const slow = deps(line(), { gitleaks: () => {
      rmSync(process.env.HIMMEL_ADMISSIONS_LEDGER as string);
      filed({}, OTHER, UPDATE + 1);
      other = run(deps(line({ update_id: UPDATE + 1, ts: nowS - 400 })));
      filed();
      return 0;
    } });
    expect((await run(slow)).lines.join('\n')).toMatch(/is no newer than a line already used/);
    await other;
    expect(records().map((r) => r.keys)).toEqual([[OTHER]]);
  });

  it('takes the oldest filings first, at most --max, and skips expired and future ones', async () => {
    rmSync(process.env.HIMMEL_ADMISSIONS_LEDGER as string);
    const at = (s: number) => ({ ts: new Date((nowS + s) * 1000).toISOString() });
    filed(at(-200), 'ACME-4');
    filed({ ts: 'yesterday' }, 'ACME-5');
    filed(at(-300), 'ACME-3');
    filed(at(-7201), 'ACME-1');
    filed(at(120), 'ACME-2');
    expect(state(ctx()).requests.words_pending).toBe(2);
    const out = await bridgeWords(ctx(), { max: 1, dryRun: true }, deps());
    expect(out.lines).toEqual([`BRIDGE-WORDS ACME-3 update ${UPDATE} would be recorded (dry run)`]);
  });

  it('refuses in a dry run the second ticket citing one update, as the live run does', async () => {
    filed({}, 'ACME-9');
    const dry = await run(deps(), true);
    expect(records()).toEqual([]);
    const live = await run();
    expect(dry.lines).toHaveLength(2);
    expect(dry.lines[1]).toMatch(/^BRIDGE-WORDS-REFUSED ACME-9 update \d+: .*no newer than a line this run would use/);
    expect(live.lines[1]).toMatch(/^BRIDGE-WORDS-REFUSED ACME-9 /);
    expect([dry.refused, live.refused]).toEqual([1, 1]);
  });

  it('does not let an invalid older row of the ticket hide the valid one', async () => {
    const ts = new Date((nowS - 400) * 1000).toISOString();
    filed({ ts, version: 'v9' }, KEY, UPDATE + 1);
    filed({ ts, evidence: { filed_by: 'bridge', operator_update: 'x', bridge_chat: 111 } });
    expect((await run()).lines).toHaveLength(1);
    expect(records()).toMatchObject([{ decision: `tg-${UPDATE}` }]);
  });

  it('counts past a broken ledger line, takes one update per key and no malformed key', async () => {
    writeFileSync(process.env.HIMMEL_ADMISSIONS_LEDGER as string, '{broken\n', { flag: 'a' });
    filed({ ts: new Date((nowS - 100) * 1000).toISOString() }, KEY, UPDATE + 1);
    filed({}, 'ACME-1/../../myself');
    expect(state(ctx()).requests.words_pending).toBe(1);
    expect((await run()).refused).toBe(0);
    expect(state(ctx()).requests.words_pending).toBeUndefined();
    filed({ ts: new Date((nowS - 301) * 1000).toISOString() }, KEY, UPDATE + 1);
    expect((await run(deps(line({ update_id: UPDATE + 1, ts: nowS - 400 })))).lines).toEqual([]);
    expect(records()).toHaveLength(1);
  });

  it('ignores a filing with no bridge pointer', async () => {
    rmSync(process.env.HIMMEL_ADMISSIONS_LEDGER as string);
    filed({ evidence: undefined });
    expect((await run()).lines).toEqual([]);
  });
});
