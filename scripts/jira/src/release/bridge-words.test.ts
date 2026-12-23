// Promise: a bridge-filed ticket carries the operator's checked words; a forged or stale line records nothing.
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { copyFileSync, existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, symlinkSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { bridgeWords, type BridgeWordsDeps } from './bridge-words.js';
import { declare, leaseAcquire, state, type Ctx, type JiraPort } from './engine.js';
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
let env: Record<string, string>;
let comments: Array<{ key: string; body: string }>;

function procTree(): { procRoot: string; hostNsPath: string } {
  const procRoot = temp();
  for (const [pid, ppid, uid] of [[300, 200, 1000], [200, 100, 1000], [100, 1, 1000], [1, 0, 0]] as const) {
    mkdirSync(join(procRoot, String(pid), 'ns'), { recursive: true });
    writeFileSync(join(procRoot, String(pid), 'status'), `Name:\tp\nPPid:\t${ppid}\nUid:\t${uid}\t${uid}\t${uid}\t${uid}\nNSpid:\t${pid}\n`);
    if (pid !== 1) writeFileSync(join(procRoot, String(pid), 'environ'), 'PATH=/usr/bin\0');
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
  .filter((r) => r.kind === 'decision');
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
  env = { HIMMEL_RELEASE_STATE_DIR: join(root, 'state', 'release'), HIMMEL_RELEASE_KEY_DIR: join(root, 'keys'), BRIDGE_ROOT: join(root, 'bridge') };
  comments = [];
  mkdirSync(env.BRIDGE_ROOT, { recursive: true });
  writeFileSync(join(env.BRIDGE_ROOT, 'poller-epoch'), '1\n');
  writeFileSync(join(root, 'epoch'), '1\n');
  vi.stubEnv('HIMMEL_ADMISSIONS_LEDGER', join(root, 'admissions-ledger.jsonl'));
  declare(ctx(), { project: 'ACME', versions: ['v1.1.3', 'v1.1.4'], decision: '1', verbatim: 'R = v1.1.3 + v1.1.4', mode: 'observe' });
  filed();
});
afterEach(() => {
  vi.unstubAllEnvs();
  for (const d of temps.splice(0)) rmSync(d, { recursive: true, force: true });
});

describe('release operator bridge-words', () => {
  it('records the checked words as a words record that grants no placement, and comments them on the ticket', async () => {
    expect(state(ctx()).requests.words_pending).toBe(1);
    const out = await run();
    expect(out).toEqual({ refused: 0, lines: [`BRIDGE-WORDS ${KEY} update ${UPDATE} → ${records()[0].id}`] });
    expect(records()).toMatchObject([{ keys: [KEY], op: 'none', decision: String(UPDATE), verbatim: WORDS, words: 1 }]);
    expect(files()).toEqual([`verbatim-decision-${UPDATE}-operator-2026-11-26-bridge.txt`]);
    expect(readFileSync(join(decisionsDir(), files()[0]), 'utf8')).toContain(`\n\n${WORDS}\n`);
    expect(comments).toEqual([{ key: KEY, body: expect.stringContaining(`\`\`\`text\n${WORDS}\n\`\`\``) }]);
    expect(state(ctx()).requests.words_pending).toBeUndefined();
    expect((await run()).lines).toEqual([]);
  });

  it('records a line the real verifier accepts and refuses a forwarded one', async () => {
    const home = temp();
    const bridge = join(home, '.claude', 'handover', 'bridge');
    const channel = join(home, '.claude', 'channels', 'telegram');
    mkdirSync(bridge, { recursive: true });
    mkdirSync(channel, { recursive: true });
    copyFileSync(join(repo, 'scripts', 'telegram', 'fixtures', 'operator-words', 'access.json'), join(channel, 'access.json'));
    const forged = { ...line(), forwarded: true, caption: false };
    writeFileSync(join(bridge, 'inbound.jsonl'), `${JSON.stringify(forged)}\n`);
    const real = deps(line(), { verify: (id) => verifyUpdate(id, { env: { PATH: process.env.PATH, HOME: home } }) });
    await refused(/update 900000200 is forwarded/, real);
    writeFileSync(join(bridge, 'inbound.jsonl'), `${JSON.stringify({ ...forged, forwarded: false })}\n`);
    expect((await run(real)).refused).toBe(0);
    expect(records()).toHaveLength(1);
  });

  it.each([
    ['an update that is not in the log', /is not in the poller's log/, line({ update_id: UPDATE + 1 })],
    ['a line older than the window', /outside the 2 hour window/, line({ ts: nowS - 7201 })],
    ['a line newer than the filing', /is not older than the filing/, line({ ts: nowS - 100 })],
    ['another chat than the stamp', /chat stamp is not the chat/, line({ chat_id: 222 })],
    ['words that span a blank line', /span a blank line/, line({ text: 'file it\n\nand this' })],
  ])('refuses %s', async (_name, why, l) => {
    await refused(why, deps(l));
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

  it('refuses a decision file that holds other content', async () => {
    mkdirSync(decisionsDir(), { recursive: true });
    writeFileSync(join(decisionsDir(), `verbatim-decision-${UPDATE}-operator.txt`), 'other\n');
    expect((await run()).lines.join('\n')).toMatch(/exists with other content/);
    expect(records()).toEqual([]);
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
    writeFileSync(join(env.BRIDGE_ROOT, 'poller-epoch'), '0\n');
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

  it('refuses a bridge session before reading, and a stale poller', async () => {
    env.HIMMEL_BRIDGE_SESSION = '1';
    await expect(run()).rejects.toThrow(/inside a Telegram bridge session/);
    delete env.HIMMEL_BRIDGE_SESSION;
    writeFileSync(join(env.BRIDGE_ROOT, 'poller-epoch'), '0\n');
    await expect(run()).rejects.toThrow(/poller predates the bridge envelope/);
    expect(records()).toEqual([]);
  });

  it('ignores a filing with no bridge pointer', async () => {
    rmSync(process.env.HIMMEL_ADMISSIONS_LEDGER as string);
    filed({ evidence: undefined });
    expect((await run()).lines).toEqual([]);
  });
});
