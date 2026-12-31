import { describe, it, expect, beforeEach, afterEach, vi } from 'vitest';
import { Command } from 'commander';
import { chmodSync, existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, symlinkSync, writeFileSync } from 'node:fs';
import { execFileSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { tmpdir } from 'node:os';
import { dirname, join, relative } from 'node:path';
import { fileURLToPath } from 'node:url';

vi.mock('node:child_process', async (orig) => {
  const m = await orig<typeof import('node:child_process')>();
  return {
    ...m,
    execFileSync: ((...a: Parameters<typeof m.execFileSync>) => {
      if ((a[1] as string[] | undefined)?.[1] === 'ledger-verify') return '' as never;
      return m.execFileSync(...a);
    }) as typeof m.execFileSync,
  };
});
const fenceTree = vi.hoisted(() => ({ at: null as { procRoot: string; hostNsPath: string } | null }));
vi.mock('../release/engine.js', async (orig) => {
  const m = await orig<typeof import('../release/engine.js')>();
  return {
    ...m,
    operatorFence: ((c) => m.operatorFence(fenceTree.at ? { ...c, ...fenceTree.at } : c)) as typeof m.operatorFence,
  };
});
const goSeen = vi.hoisted(() => ({ out: null as unknown, args: null as unknown }));
vi.mock('../release/go-answer.js', async (orig) => {
  const m = await orig<typeof import('../release/go-answer.js')>();
  return { ...m, goAnswer: ((a, d) => { goSeen.args = a; return (goSeen.out ?? m.goAnswer(a, d)) as ReturnType<typeof m.goAnswer>; }) as typeof m.goAnswer };
});
const repairSeen = vi.hoisted(() => ({ opts: null as { apply?: boolean; refuse?: unknown } | null }));
vi.mock('../release/repair-run.js', async (orig) => {
  const m = await orig<typeof import('../release/repair-run.js')>();
  return { ...m, repairRun: ((c, o) => { repairSeen.opts = o; return m.repairRun(c, o); }) as typeof m.repairRun };
});
vi.mock('../client.js', async (orig) => {
  const m = await orig<typeof import('../client.js')>();
  return {
    ...m,
    request: vi.fn(),
    projectKey: vi.fn(() => 'ACME'),
    baseUrl: vi.fn(() => 'http://127.0.0.1:9'),
    authHeader: vi.fn(() => 'Basic eA=='),
  };
});
vi.mock('../breadcrumb.js', () => ({ writeJiraBreadcrumb: vi.fn() }));
// The proof itself is tested in release/chief-thread.test.ts; here a test may stand in for its answer.
const chiefMock = vi.hoisted(() => ({ answer: undefined as { chief: boolean; thread: string; why: string } | undefined }));
vi.mock('../release/chief-thread.js', async (orig) => {
  const real = await orig<typeof import('../release/chief-thread.js')>();
  return { ...real, chiefCall: () => chiefMock.answer ?? real.chiefCall() };
});
const policyMock = vi.hoisted(() => ({ POLICY: { value: 'chief-default', layer: 'default' } as { value: string; layer: string; reason?: string } }));
vi.mock('../../../lib/policy.mjs', () => ({ specSignerPolicy: () => policyMock.POLICY }));

import { authHeader, baseUrl, projectKey, request } from '../client.js';
import { admissionBudget } from '../release/leaks.js';
import { mechanismOf } from '../release/version-writes.js';
import { backlogAlerts, ctxFor, judgeFor, liveJira, refuseRequest, registerRelease, renderState, repairGetter, runReadbackGate, runSpecCopy, sealedPage, sendSignerAlert } from './release.js';
import * as engineMod from '../release/engine.js';
import { defaultRoot } from './mirror.js';
import { doorJudge } from '../release/door.js';
import { appendChain, loadKey, readChain } from '../release/ledger.js';
import type { OperatorRow } from '../release/types.js';

let out: string[];
let root: string;

async function run(...args: string[]) {
  const p = new Command();
  p.exitOverride();
  registerRelease(p);
  await p.parseAsync(['node', 'jira', 'release', ...args]);
}

beforeEach(() => {
  policyMock.POLICY = { value: 'chief-default', layer: 'default' };
  root = mkdtempSync(join(tmpdir(), 'release-cli-'));
  vi.stubEnv('HIMMEL_RELEASE_STATE_DIR', join(root, 'state'));
  vi.stubEnv('HIMMEL_RELEASE_KEY_DIR', join(root, 'keys'));
  vi.stubEnv('HIMMEL_CONSOLE', '');
  vi.stubEnv('HIMMEL_CONSOLE_LEG', '');
  vi.stubEnv('HIMMEL_RELEASE_MANAGER', '');
  writeFileSync(join(root, 'verbatim.txt'), 'R = v1 + v2\n');
  vi.mocked(request).mockReset();
  vi.mocked(request).mockImplementation((async (_m: string, path: string) => (path.endsWith('?fields=labels,priority,status')
    ? { fields: { labels: [], priority: { name: 'Medium' }, status: { statusCategory: { name: 'To Do' } } } }
    : undefined)) as never);
  out = [];
  repairSeen.opts = null;
  vi.spyOn(console, 'log').mockImplementation((s: string) => { out.push(s); });
});

afterEach(() => {
  vi.unstubAllEnvs();
  process.exitCode = undefined;
  rmSync(root, { recursive: true, force: true });
});

type Held = Map<string, string[]>;
function jiraHolds(held: Held = new Map(), o: { failPut?: boolean } = {}): Held {
  const fallback = vi.mocked(request).getMockImplementation();
  vi.mocked(request).mockImplementation((async (method: string, path: string, body?: { update?: { fixVersions?: Array<Record<string, { name: string }>> } }) => {
    const key = /\/issue\/([A-Z][A-Z0-9]*-\d+)/.exec(path)?.[1];
    if (key && method === 'GET' && path.endsWith('fields=fixVersions')) return { fields: { fixVersions: (held.get(key) ?? []).map((name) => ({ name })) } };
    if (key && method === 'PUT' && body?.update?.fixVersions) {
      if (o.failPut) throw new Error(`PUT /issue/${key} answered 500 boom`);
      for (const change of body.update.fixVersions) {
        const [[op, { name }]] = Object.entries(change);
        held.set(key, op === 'add' ? [...new Set([...(held.get(key) ?? []), name])] : (held.get(key) ?? []).filter((v) => v !== name));
      }
      return undefined;
    }
    if (key && method === 'GET' && path.endsWith('fields=labels')) return { fields: { labels: [] } };
    if (method === 'GET' && path.includes('/comment')) return { comments: [], total: 0 };
    if (method === 'POST' && path.endsWith('/comment')) return { id: '1' };
    return fallback ? fallback(method, path, body as never) : { fields: { labels: [] } };
  }) as never);
  return held;
}

function stubJiraHost(): void {
  vi.stubEnv('JIRA_BASE_URL', 'http://127.0.0.1:9');
  vi.stubEnv('JIRA_ALLOW_HOST', '127.0.0.1:9');
  vi.stubEnv('HIMMEL_ADMISSIONS_LEDGER', join(root, 'ledger.jsonl'));
}

describe('jira release operator go-answer wiring', () => {
  const verb = () => {
    const p = new Command();
    registerRelease(p);
    return ['release', 'operator', 'go-answer'].reduce((c, name) => c.commands.find((x) => x.name() === name) as Command, p);
  };

  it('C1: --help lists the eight flags, and an unknown flag exits non-zero', async () => {
    const help = verb().helpInformation();
    for (const flag of ['--update', '--code', '--asked', '--ttl', '--request', '--request-sha256', '--check', '--lookup']) {
      expect(help).toMatch(new RegExp(`${flag}( |\\n|$)`));
    }
    vi.spyOn(process.stderr, 'write').mockImplementation(() => true);
    await expect(run('operator', 'go-answer', '--request', 'r', '--request-sha256', 's', '--nope')).rejects.toThrow(/unknown option '--nope'/);
  });

  const lookup = () => run('operator', 'go-answer', '--request', 'r', '--request-sha256', 's', '--lookup', '--update', '900000200');

  it.skipIf(process.platform !== 'linux')('a refusal exits 2 with its reason on stderr', async () => {
    const said: string[] = [];
    vi.spyOn(console, 'error').mockImplementation((s: string) => { said.push(s); });
    vi.stubEnv('CLAUDECODE', '1');
    try {
      await lookup();
      expect(process.exitCode).toBe(2);
      expect(said).toEqual([expect.stringMatching(/agent session/)]);
    } finally {
      process.exitCode = 0;
    }
  });

  it('prints the check as two lines and a record as one JSON line, exits 3 with none, and reads the numbers as digits only', async () => {
    try {
      goSeen.out = { mode: 'check', key: 'K-1', from: 'v1', ask: 'the ask' };
      await run('operator', 'go-answer', '--request', 'r', '--request-sha256', 's', '--check', '--code', 'K7P2QX');
      goSeen.out = { mode: 'record', record: { o: 'O-v1-0001', key: 'K-1', from: 'v1', words: 'a\nb' } };
      await run('operator', 'go-answer', '--request', 'r', '--request-sha256', 's', '--update', '900000200', '--code', 'K7P2QX', '--asked', '1e3', '--ttl', '60');
      expect(out).toEqual(['ok key=K-1 from=v1\nask=the ask', '{"o":"O-v1-0001","key":"K-1","from":"v1","words":"a\\nb"}']);
      expect(goSeen.args).toMatchObject({ request: 'r', requestSha256: 's', update: 900000200, asked: Number.NaN, ttl: 60 });
      expect(process.exitCode ?? 0).toBe(0);
      goSeen.out = { mode: 'none' };
      await lookup();
      expect(process.exitCode).toBe(3);
      expect(out).toHaveLength(2);
    } finally {
      goSeen.out = null;
      process.exitCode = 0;
    }
  });

  it('G17 (pin): the desk verb takes no --go flag', async () => {
    vi.spyOn(process.stderr, 'write').mockImplementation(() => true);
    await expect(run('operator', 'decision', 'v1', '--decision', '1', '--keys', 'K-1', '--op', 'remove', '--go', 'x'))
      .rejects.toThrow(/unknown option '--go'/);
  });
});

describe.skipIf(process.platform !== 'linux')('jira release from a test on the station', () => {
  beforeEach(() => {
    vi.stubEnv('HIMMEL_REAL_STATE_ASSUME_STATION', '1');
    vi.stubEnv('HIMMEL_REAL_STATE_EXTRA_ROOTS', root);
  });

  it('refuses every write verb, reads still run', async () => {
    const vf = join(root, 'verbatim.txt');
    await expect(run('operator', 'declare', 'R1', '--versions', 'v1', '--decision', '1', '--verbatim-file', vf)).rejects.toThrow(/refused/);
    await expect(run('request', 'R1', '--verb', 'INTAKE', '--key', 'K-2', '--to', 'v1', '--why', 'x')).rejects.toThrow(/refused/);
    expect(existsSync(join(root, 'state', 'R1'))).toBe(false);
    await run('state', 'R1', '--json', '--mirror-root', join(root, 'no-mirror'));
    await run('bucket-check', '--mirror', join(root, 'no-mirror'), 'K-1');
  });

  it('refuses a key mint at the declare call site once the state dir clears the write door', async () => {
    const state = mkdtempSync(join(tmpdir(), 'release-cli-state-'));
    try {
      vi.stubEnv('HIMMEL_RELEASE_STATE_DIR', state);
      await expect(run('operator', 'declare', 'R1', '--versions', 'v1', '--decision', '1', '--verbatim-file', join(root, 'verbatim.txt')))
        .rejects.toThrow('release operator declare: refused, nothing was written');
      expect(existsSync(join(root, 'keys'))).toBe(false);
    } finally {
      rmSync(state, { recursive: true, force: true });
    }
  });

  it('refuses repair --apply before the repair runs, and lets the dry run past the door', async () => {
    await expect(run('repair', 'R1', '--repo', 'o/r', '--apply', '--mirror-root', join(root, 'no-mirror'))).rejects.toThrow(/release repair: refused, nothing was written/);
    expect(repairSeen.opts).toBeNull();
    expect(existsSync(join(root, 'state', 'R1'))).toBe(false);
    await run('repair', 'R1', '--repo', 'o/r', '--mirror-root', join(root, 'no-mirror')).catch((e: Error) => expect(e.message).not.toMatch(/refused/));
    process.exitCode = undefined;
    expect(repairSeen.opts).toMatchObject({ apply: undefined });
  });
});

describe('jira release', () => {
  it('repair --apply hands the request refusal check to the repair', async () => {
    await run('repair', 'R1', '--repo', 'o/r', '--apply', '--mirror-root', join(root, 'no-mirror')).catch(() => undefined);
    process.exitCode = undefined;
    expect(repairSeen.opts).toMatchObject({ apply: true, refuse: refuseRequest });
  });

  it('declares, freezes, queues a request and reports the state as JSON', async () => {
    const vf = join(root, 'verbatim.txt');
    await run('operator', 'declare', 'R1', '--versions', 'v1,v2', '--decision', '106', '--verbatim-file', vf);
    await run('operator', 'freeze', 'R1', '--version', 'v1', '--keys', 'K-1,K-3', '--decision', '104', '--verbatim-file', vf);
    await run('request', 'R1', '--verb', 'INTAKE', '--key', 'K-2', '--to', 'v1', '--why', 'found work');
    await run('state', 'R1', '--json', '--mirror-root', join(root, 'no-mirror'));
    expect(out.slice(0, 3)).toEqual([
      'DECLARED R1 = v1 + v2 (current v1, observe)',
      'FROZEN baseline-v1-g1 (2 keys)',
      'REQ Q-R1-0001',
    ]);
    const s = JSON.parse(out[3]);
    expect(s).toMatchObject({ release: 'R1', mode: 'observe', versions: ['v1', 'v2'], requests: { open: ['Q-R1-0001'] } });
    expect(s.requests.oldest_open).toMatch(/^\d{4}-\d{2}-\d{2}T/);
    expect(s.inputs.mirror).toBe('UNKNOWN');
    expect(s.burndown.v1.baseline).toBe(2);
  });

  it('state prints unknown when the mirror is UNKNOWN', async () => {
    const vf = join(root, 'verbatim.txt');
    await run('operator', 'declare', 'R1', '--versions', 'v1,v2', '--decision', '106', '--verbatim-file', vf);
    out.length = 0;
    await run('state', 'R1', '--mirror-root', join(root, 'no-mirror'));
    expect(out.join('\n')).toMatch(/^inputs: .*\bmirror=UNKNOWN\b/m);
  });

  it('state prints every unfinished ruling and the remainder line from the ledger it reads, not only the first', async () => {
    const vf = join(root, 'verbatim.txt');
    await run('operator', 'declare', 'R1', '--versions', 'v1,v2', '--decision', '106', '--verbatim-file', vf);
    const doc = '/abs/rm-doc.md';
    const rm = { ...ctxFor('R1', join(root, 'no-mirror')), env: { ...process.env, HIMMEL_RELEASE_MANAGER: '1', HIMMEL_CONSOLE_LEG: '1', HIMMEL_RM_DOC: doc, HIMMEL_RM_RELEASE: 'R1' } };
    const asks = ['K-2', 'K-3'].map((key) => engineMod.request(ctxFor('R1'), { verb: 'INTAKE', key, from_v: null, to_v: 'v1', why: 'w', evidence: {}, from: 'console' }));
    engineMod.leaseAcquire(rm, { expectEpoch: 0, doc, session: 'rm-1' });
    engineMod.claim(rm);
    const rulings = asks.map((q) => engineMod.rule(rm, { req: q.req, outcome: 'ADMIT', op: { kind: 'add', from_v: null, to_v: 'v1' }, sector: 'Planning & tracking',
      ground: 'regression', reason: 'breaks the console', supersedes: [], authority: { kind: 'rm', ref: null } }));
    engineMod.leaseRelease(rm);
    await run('request', 'R1', '--verb', 'INTAKE', '--key', 'C-1', '--to', 'v1', '--why', 'the rest of P-1', '--required-by', 'P-1');
    const child = out.at(-1)?.replace(/^REQ /, '');
    out.length = 0;
    await run('state', 'R1', '--mirror-root', join(root, 'no-mirror'));
    const lines = out.join('\n').split('\n');
    expect(lines.filter((l) => l.startsWith('remainder: '))).toEqual([`remainder: P-1 cannot close without C-1 (open ${child}); release-manager: jira release rm-run R1`]);
    expect(lines.filter((l) => l.startsWith('unfinished: '))).toEqual(rulings.map((r, i) => `unfinished: ${r.id} intent K-${i + 2} add backlog→v1; release-manager runs \`jira release rm-run R1\``));
  });

  it('refuses request evidence that is not a JSON object', async () => {
    const vf = join(root, 'verbatim.txt');
    await run('operator', 'declare', 'R1', '--versions', 'v1,v2', '--decision', '106', '--verbatim-file', vf);
    for (const bad of ['[1]', 'null', '3']) {
      await expect(run('request', 'R1', '--verb', 'INTAKE', '--key', 'K-2', '--to', 'v1', '--why', 'w', '--evidence', bad))
        .rejects.toThrow(/--evidence is a JSON object/);
    }
  });

  it('claim and rule are parked: both refuse with the door message and write nothing (I8)', async () => {
    const vf = join(root, 'verbatim.txt');
    await run('operator', 'declare', 'R1', '--versions', 'v1,v2', '--decision', '106', '--verbatim-file', vf);
    await run('request', 'R1', '--verb', 'INTAKE', '--key', 'K-2', '--to', 'v1', '--why', 'found work');
    const before = readFileSync(join(root, 'state', 'R1', 'requests.jsonl'), 'utf8');
    const door = 'placement is by the door; rm-run rules every request';
    await expect(run('claim', 'R1')).rejects.toThrow(door);
    await expect(run('rule', 'R1', '--req', 'Q-R1-0001', '--outcome', 'ADMIT', '--op', 'add', '--to', 'v1',
      '--sector', 's', '--ground', 'regression', '--authority', 'rm')).rejects.toThrow(door);
    expect(readFileSync(join(root, 'state', 'R1', 'requests.jsonl'), 'utf8')).toBe(before);
    expect(existsSync(join(root, 'state', 'R1', 'rulings.jsonl')) ? readFileSync(join(root, 'state', 'R1', 'rulings.jsonl'), 'utf8') : '').toBe('');
  });

  it('folds a batch file, prints every skipped key with its terminal and resolution, and reopens', async () => {
    const vf = join(root, 'verbatim.txt');
    await run('operator', 'declare', 'R1', '--versions', 'v1,v2', '--decision', '106', '--verbatim-file', vf);
    const mir = join(root, 'mirror');
    mkdirSync(mir);
    writeFileSync(join(mir, '.cursor.json'), JSON.stringify({ lastSync: '2026-10-21T09:00:00.000Z' }));
    const md = (key: string, status: string, resolution: string) => writeFileSync(join(mir, `${key}.md`), [
      '---', `key: "${key}"`, `status: "${status}"`, 'statusCategory: "Done"', 'fixVersions: ["v1"]', `resolution: "${resolution}"`, '---', '',
    ].join('\n'));
    md('K-1', 'Closed', 'Done');
    md('K-2', 'Closed', "Won't Do");
    md('K-3', 'Closed', 'Cannot Reproduce');
    writeFileSync(join(root, 'batch.txt'), '# delivered\nK-1 11\n\nK-2 12\nK-3 13\n');
    out = [];
    await run('fold', 'R1', '--to', 'v1', '--file', join(root, 'batch.txt'), '--mirror-root', mir);
    expect(out).toEqual([
      'FOLD K-1 → v1 (PR 11)',
      'SKIPPED K-2 terminal="Won\'t Do" resolution="Won\'t Do"',
      'SKIPPED K-3 terminal="Other" resolution="Cannot Reproduce"',
      'FOLDED 1, ALREADY 0, SKIPPED 2',
    ]);
    expect(process.exitCode).toBe(2);
    process.exitCode = 0;
    out = [];
    await run('reopen', 'R1', '--key', 'K-1', '--from', 'v1');
    expect(out).toEqual(['REOPEN K-1 ← v1']);
    await expect(run('fold', 'R1', '--to', 'v1', '--key', 'K-1', '--mirror-root', mir)).rejects.toThrow(/--key with --pr, or --file/);
    await expect(run('fold', 'R1', '--to', 'v1', '--file', join(root, 'batch.txt'), '--pr', '1', '--mirror-root', mir)).rejects.toThrow(/--key with --pr, or --file/);
    await expect(run('fold', 'R1', '--to', 'v1', '--key', 'K-1', '--pr', '0x10', '--mirror-root', mir)).rejects.toThrow(/decimal PR number/);
  });

  it('refuses an operator act from a chief-spawned worker', async () => {
    vi.stubEnv('HIMMEL_CONSOLE_LEG', '1');
    await expect(run('operator', 'declare', 'R1', '--versions', 'v1', '--decision', '1', '--verbatim-file', join(root, 'verbatim.txt')))
      .rejects.toThrow(/chief-spawned worker/);
  });

  it('reviewed is refused inside a chief-spawned worker and needs exactly one of --ruling and --through', async () => {
    vi.stubEnv('HIMMEL_CONSOLE_LEG', '1');
    await expect(run('reviewed', 'R1', '--ruling', 'R-R1-0001', '--reason', 'checked')).rejects.toThrow(/chief-spawned worker/);
    vi.stubEnv('HIMMEL_CONSOLE_LEG', '');
    await expect(run('reviewed', 'R1', '--reason', 'checked')).rejects.toThrow(/exactly one of --ruling and --through/);
    await expect(run('reviewed', 'R1', '--ruling', 'R-R1-0001', '--through', 'R-R1-0002', '--reason', 'checked')).rejects.toThrow(/exactly one of --ruling and --through/);
  });
});

describe('jira release rm-run', () => {
  beforeEach(() => {
    vi.stubEnv('JIRA_BASE_URL', 'http://127.0.0.1:9');
    vi.stubEnv('JIRA_ALLOW_HOST', '127.0.0.1:9');
  });

  it('prints nothing pending on an empty queue and makes no judge call', async () => {
    await run('operator', 'declare', 'R1', '--versions', 'v1', '--decision', '1', '--verbatim-file', join(root, 'verbatim.txt'));
    await run('rm-run', 'R1', '--mirror-root', join(root, 'no-mirror'));
    expect(out.at(-1)).toBe('RM-RUN R1: nothing pending');
    expect(out.some((l) => /summary/.test(l))).toBe(false);
  });

  it('rm-run has no count to lift: --ruling, --chief-override and the old --console-override are unknown options', async () => {
    await run('operator', 'declare', 'R1', '--versions', 'v1', '--decision', '1', '--verbatim-file', join(root, 'verbatim.txt'));
    const mirror = join(root, 'no-mirror');
    await run('rm-run', 'R1', '--mirror-root', mirror);
    expect(out.at(-1)).toBe('RM-RUN R1: nothing pending');
    vi.stubEnv('HIMMEL_CONSOLE', '1');
    await expect(run('rm-run', 'R1', '--mirror-root', mirror, '--ruling', '98')).rejects.toThrow(/unknown option '--ruling'/);
    await expect(run('rm-run', 'R1', '--mirror-root', mirror, '--chief-override', 'big pass')).rejects.toThrow(/unknown option '--chief-override'/);
    await expect(run('rm-run', 'R1', '--mirror-root', mirror, '--console-override', 'big pass')).rejects.toThrow(/unknown option '--console-override'/);
  });

});

const FROZEN_DESC = 'frozen: 2026-10-20\nfrozen-keys: K-1';

function writeMirror(...issues: Array<{ key: string; fixVersions: string[]; status?: string; resolved?: string }>): string {
  const dir = join(root, 'mirror');
  mkdirSync(dir);
  writeFileSync(join(dir, '.cursor.json'), JSON.stringify({ lastSync: '2026-10-23T00:00:00Z' }));
  for (const i of issues) {
    writeFileSync(join(dir, `${i.key}.md`), `---\nkey: ${JSON.stringify(i.key)}\nstatus: ${JSON.stringify(i.status ?? 'In Progress')}\n` +
      `type: "Task"\npriority: "Medium"\nfixVersions: ${JSON.stringify(i.fixVersions)}\n` +
      `${i.resolved ? `resolved: ${JSON.stringify(i.resolved)}\n` : ''}---\n`);
  }
  return dir;
}

function jiraAnswers(versions: Array<{ name: string; description?: string }>, comments: unknown[] = []) {
  vi.mocked(request).mockImplementation((async (method: string, path: string) => {
    if (path.endsWith('/versions')) return versions;
    if (path.includes('/comment') && method === 'GET') return { comments, total: comments.length };
    if (method === 'POST') return { id: 'c-1' };
    return undefined;
  }) as never);
}

describe('jira release leaks', () => {
  beforeEach(() => {
    vi.mocked(request).mockReset();
    vi.stubEnv('JIRA_BASE_URL', 'http://127.0.0.1:9');
    vi.stubEnv('JIRA_ALLOW_HOST', '127.0.0.1:9');
    vi.stubEnv('HIMMEL_ADMISSIONS_LEDGER', join(root, 'ledger.jsonl'));
    writeFileSync(join(root, 'ledger.jsonl'), JSON.stringify({
      ts: '2026-10-23T00:00:00.000Z', version: 'v1', key: 'K-3', kind: 'override', actor: 'console',
    }) + '\n');
  });

  it('prints one line per open ticket outside the frozen set and the ledger', async () => {
    jiraAnswers([{ name: 'v1', description: FROZEN_DESC }]);
    const mirror = writeMirror(
      { key: 'K-1', fixVersions: ['v1'] }, { key: 'K-2', fixVersions: ['v1'] }, { key: 'K-3', fixVersions: ['v1'] },
      { key: 'K-4', fixVersions: ['v1'], status: 'Done' }, { key: 'K-5', fixVersions: ['v2'] },
    );
    await run('leaks', 'v1', '--mirror-root', mirror);
    expect(out).toEqual(['LEAK K-2@v1 — carries v1 (frozen 2026-10-20) with no frozen-set membership and no admissions-ledger row']);
    expect(vi.mocked(request).mock.calls.some(([m]) => m === 'POST')).toBe(false);
  });

  it('says none when the version has no leak', async () => {
    jiraAnswers([{ name: 'v1', description: FROZEN_DESC }]);
    await run('leaks', 'v1', '--mirror-root', writeMirror({ key: 'K-1', fixVersions: ['v1'] }));
    expect(out).toEqual(['leaks v1: none (mirror synced 2026-10-23T00:00:00Z)']);
  });

  it('--comment posts one comment on a leak and skips one already commented', async () => {
    jiraAnswers([{ name: 'v1', description: FROZEN_DESC }]);
    const mirror = writeMirror({ key: 'K-2', fixVersions: ['v1'] });
    await run('leaks', 'v1', '--mirror-root', mirror, '--comment');
    const posts = vi.mocked(request).mock.calls.filter(([m]) => m === 'POST');
    expect(posts).toHaveLength(1);
    expect(posts[0][1]).toBe('/issue/K-2/comment');

    vi.mocked(request).mockClear();
    jiraAnswers([{ name: 'v1', description: FROZEN_DESC }], [{ id: 'c-9', body: 'x [intake-leak v1] y' }]);
    await run('leaks', 'v1', '--mirror-root', mirror, '--comment');
    expect(vi.mocked(request).mock.calls.some(([m]) => m === 'POST')).toBe(false);
  });

  it('refuses an unfrozen version and a missing mirror instead of reporting clean', async () => {
    jiraAnswers([{ name: 'v1', description: 'no freeze lines' }, { name: 'v2', description: FROZEN_DESC }]);
    await expect(run('leaks', 'v1', '--mirror-root', writeMirror())).rejects.toThrow(/not frozen/);
    await expect(run('leaks', 'v3', '--mirror-root', join(root, 'mirror'))).rejects.toThrow(/no version named "v3"/);
    await expect(run('leaks', 'v2', '--mirror-root', join(root, 'no-mirror'))).rejects.toThrow(/mirror is missing or unreadable/);
  });
});

describe('jira release drift', () => {
  const vf = () => join(root, 'verbatim.txt');
  const decide = async (decision: string, keys: string, op: string, from: string, to: string) => {
    engineMod.operatorDecision(ctxFor('R1'), {
      decision, keys: keys.split(','), op, from_v: from === 'backlog' ? null : from, to_v: to === 'backlog' ? null : to, verbatim: 'R = v1 + v2',
    });
  };
  const live = (held: Record<string, string[] | 'hang' | 'throw'>) => {
    vi.mocked(request).mockImplementation((async (_m: string, path: string) => {
      const key = /\/issue\/([A-Z]+-\d+)\?fields=fixVersions/.exec(path)?.[1];
      if (key === undefined) return undefined;
      const v = held[key];
      if (v === 'hang') return new Promise(() => undefined);
      if (v === undefined || v === 'throw') throw new Error(`404 ${key}`);
      return { fields: { fixVersions: v.map((name) => ({ name })) } };
    }) as never);
  };
  const reads = () => vi.mocked(request).mock.calls.map((c) => String(c[1])).filter((p) => p.includes('fields=fixVersions'));
  const drift = (...a: string[]) => run('drift', 'R1', '--mirror-root', join(root, 'mirror'), ...a);

  beforeEach(async () => {
    vi.stubEnv('JIRA_BASE_URL', 'http://127.0.0.1:9');
    vi.stubEnv('JIRA_ALLOW_HOST', '127.0.0.1:9');
    await run('operator', 'declare', 'R1', '--versions', 'v1,v2', '--decision', '106', '--verbatim-file', vf());
    out.length = 0;
  });
  afterEach(() => {
    process.exitCode = undefined;
    vi.useRealTimers();
  });

  it('D7: a key landed in the mirror but not live prints a row; --keys prints OK, NONE and TERMINAL; --version drops the other rows', async () => {
    await decide('1', 'K-1,K-2', 'add', 'backlog', 'v1');
    await decide('2', 'K-3', 'add', 'backlog', 'v2');
    await decide('3', 'K-5', 'add', 'backlog', 'v1');
    writeMirror({ key: 'K-1', fixVersions: ['v1'] }, { key: 'K-2', fixVersions: [] }, { key: 'K-3', fixVersions: [] }, { key: 'K-5', fixVersions: [], status: 'Done' });
    live({ 'K-1': [], 'K-2': ['v1'], 'K-3': ['v1'] });
    out.length = 0;
    await drift('--keys', 'K-1,K-2,K-5,K-9');
    expect(out).toEqual([
      expect.stringMatching(/^DRIFT O-R1-\d+ K-1 add backlog→v1 jira=none unfiled$/),
      expect.stringMatching(/^DRIFT O-R1-\d+ K-3 add backlog→v2 jira=v1 unfiled$/),
      expect.stringMatching(/^OK O-R1-\d+ K-2$/),
      'TERMINAL K-5',
      'NONE K-9',
      'DRIFT R1: 2 rows',
    ]);
    expect(process.exitCode).toBe(1);
    expect(reads().some((p) => p.includes('K-5'))).toBe(false);

    out.length = 0;
    await drift('--version', 'v2');
    expect(out).toEqual([expect.stringMatching(/ K-3 add /), 'DRIFT R1 v2: 1 rows']);
  });

  it('exits 0 with the count line when nothing drifts', async () => {
    await decide('1', 'K-1', 'add', 'backlog', 'v1');
    writeMirror({ key: 'K-1', fixVersions: [] });
    live({ 'K-1': ['v1'] });
    out.length = 0;
    await drift();
    expect(out).toEqual(['DRIFT R1: 0 rows']);
    expect(process.exitCode).toBeUndefined();
  });

  it('D5: a key missing live, a read that throws and one that never answers are jira=unknown; the others are still read', async () => {
    await decide('1', 'K-1,K-2,K-3,K-4', 'add', 'backlog', 'v1');
    writeMirror(...['K-1', 'K-2', 'K-3', 'K-4'].map((key) => ({ key, fixVersions: [] })));
    live({ 'K-1': 'throw', 'K-2': 'hang', 'K-4': ['v1'] });
    out.length = 0;
    vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] });
    const done = drift();
    await vi.advanceTimersByTimeAsync(engineMod.LIVE_LOOKUP_MS + 1);
    await done;
    expect(out.filter((l) => l.startsWith('DRIFT O-')).map((l) => l.replace(/^.* (K-\d+) .* jira=(\S+) .*$/, '$1 jira=$2')))
      .toEqual(['K-1 jira=unknown', 'K-2 jira=unknown', 'K-3 jira=unknown']);
    expect(out.at(-1)).toBe('DRIFT R1: 3 rows');
    expect(reads().some((p) => p.includes('K-4'))).toBe(true);
    expect(process.exitCode).toBe(1);
  });

  it('an unreadable mirror prints UNKNOWN mirror and exits 1', async () => {
    await decide('1', 'K-1', 'add', 'backlog', 'v1');
    out.length = 0;
    await run('drift', 'R1', '--mirror-root', join(root, 'no-mirror'));
    expect(out).toEqual(['UNKNOWN mirror']);
    expect(process.exitCode).toBe(1);
  });

  it('D8: a tampered operator.jsonl exits 1 naming the chain fault and reads nothing live', async () => {
    await decide('1', 'K-1', 'add', 'backlog', 'v1');
    writeMirror({ key: 'K-1', fixVersions: [] });
    const file = join(ctxFor('R1').dir, 'operator.jsonl');
    const text = readFileSync(file, 'utf8');
    const at = text.lastIndexOf('R = v1 + v2');
    writeFileSync(file, `${text.slice(0, at)}R = v1 + v3${text.slice(at + 'R = v1 + v2'.length)}`);
    vi.mocked(request).mockClear();
    out.length = 0;
    await drift();
    expect(out).toEqual([expect.stringMatching(/^UNKNOWN the operator chain of R1 could not be verified/)]);
    expect(process.exitCode).toBe(1);
    expect(reads()).toEqual([]);
  });

  it('is read-only: it runs under the test-run guard without a posting refusal', async () => {
    await decide('1', 'K-1', 'add', 'backlog', 'v1');
    writeMirror({ key: 'K-1', fixVersions: ['v1'] });
    live({ 'K-1': ['v1'] });
    await expect(drift()).resolves.toBeUndefined();
    expect(vi.mocked(request).mock.calls.every((c) => c[0] === 'GET')).toBe(true);
  });
});

describe('jira release state admissions budget', () => {
  const stateOut = (n: number) => ({
    release: 'R1', status: 'OK', mode: 'observe', inputs: {}, burndown: {}, admissions_today: { v1: n },
    leaks: { unauthorized: [], ruled_in_non_member: [] }, requests: { open: [], claimed: [] }, integrity: [],
  }) as never;

  it('shows the count alone without a budget, and the budget with an over-budget marker', () => {
    expect(renderState(stateOut(3))).toContain('operator admissions today: v1 3');
    expect(renderState(stateOut(3))).not.toContain('of ');
    expect(renderState(stateOut(3), { v1: 5 })).toContain('operator admissions today: v1 3 of 5');
    expect(renderState(stateOut(3), { v1: 5 })).not.toContain('OVER BUDGET');
    expect(renderState(stateOut(6), { v1: 5 })).toContain('operator admissions today: v1 6 of 5 OVER BUDGET');
  });

  it('8731 prints each unfinished ruling with its owner and next action, and nothing when none is owed', () => {
    const base = JSON.parse(JSON.stringify({ ...(stateOut(0) as object) })) as Record<string, unknown>;
    const u = { ruling: 'R-R1-0003', req: 'Q-R1-0003', key: 'K-2', phase: 'applied', op: 'add backlog→v1', owner: 'release-manager', next: 'jira release rm-run R1' };
    expect(renderState({ ...base, unfinished_rulings: [u] } as never)).toContain('unfinished: R-R1-0003 applied K-2 add backlog→v1; release-manager runs `jira release rm-run R1`');
    expect(renderState({ ...base, unfinished_rulings: [] } as never)).not.toContain('unfinished:');
  });

  it('prints blocked membership and the chief remedy without pretending prose is a command', () => {
    const blocked = { ruling: 'R-R1-0003', req: 'Q-R1-0003', key: 'K-2', phase: 'intent',
      op: 'move v1→v2', status: 'blocked', owner: 'chief', observed: 'K-2 is in v1, v2',
      next: 'choose finish or restore after checking live membership' };
    const output = renderState({ ...stateOut(0), unfinished_rulings: [blocked] } as never);
    expect(output).toContain('blocked: K-2 is in v1, v2; chief: choose finish or restore after checking live membership');
    expect(output).not.toContain('chief runs `choose');
  });

  it('reads admission-budget:N from the version description into the JSON state', async () => {
    const vf = join(root, 'verbatim.txt');
    await run('operator', 'declare', 'R1', '--versions', 'v1', '--decision', '106', '--verbatim-file', vf);
    vi.mocked(request).mockReset();
    jiraAnswers([{ name: 'v1', description: 'notes\nadmission-budget: 4\n' }]);
    out = [];
    await run('state', 'R1', '--json', '--mirror-root', join(root, 'no-mirror'));
    expect(JSON.parse(out[0]).admission_budget).toEqual({ v1: 4 });
  });

  it('keeps the required-project-key error instead of printing the count alone', async () => {
    const vf = join(root, 'verbatim.txt');
    await run('operator', 'declare', 'R1', '--versions', 'v1', '--decision', '106', '--verbatim-file', vf);
    vi.mocked(projectKey).mockImplementationOnce(() => { throw new Error('JIRA_PROJECT_KEY is required'); });
    await expect(run('state', 'R1', '--json', '--mirror-root', join(root, 'no-mirror'))).rejects.toThrow(/JIRA_PROJECT_KEY is required/);
  });

  it('parses only a whole admission-budget line', () => {
    expect(admissionBudget('a\nadmission-budget: 12\nb')).toBe(12);
    expect(admissionBudget('admission-budget:x')).toBeUndefined();
    expect(admissionBudget('see admission-budget: 3 here')).toBeUndefined();
    expect(admissionBudget(undefined)).toBeUndefined();
  });
});

describe('jira release state prints the version lines', () => {
  const base = {
    release: 'R1', status: 'OK', mode: 'observe', inputs: {}, admissions_today: {},
    leaks: { unauthorized: [], ruled_in_non_member: [] }, requests: { open: [], claimed: [] }, integrity: [],
  };
  const dayOf = (n: number, came: number, done: number, left = 0, extra: Record<string, unknown> = {}) => ({
    day: `2026-10-${String(n).padStart(2, '0')}`, came_in: came, done, left, open: came - done - left,
    closed_undelivered: 0, arrived: {}, arrived_serious: 0, ...extra,
  });
  const lines = (days: unknown[], extra: Record<string, unknown> = {}) => ({
    status: 'OK', as_of: (days.at(-1) as { day: string }).day, days, left: [], done_undated: 0,
    open_by_priority: {}, oldest_untouched: null, unrecorded: { open: [], closed: [] },
    jira: { synced: '2026-10-09T00:00:00.000Z', open: 0, closed: 0 },
    apart: { left_member: { open: [], closed: [] }, counted_not_member: { open: [], closed: [] }, admitted: { open: [], closed: [] } },
    ...extra,
  });

  it('prints every line kind, with the seven-day rise and the as-of day', () => {
    const days = [
      dayOf(1, 2, 0, 0, { arrived: { baseline: 2 } }), dayOf(2, 3, 0, 0, { arrived: { regression: 1 } }),
      dayOf(3, 4, 1, 0, { arrived: { fold: 1 } }), dayOf(4, 4, 1, 0), dayOf(5, 5, 1, 0, { arrived: { regression: 1 }, arrived_serious: 1 }),
      dayOf(6, 6, 2, 1, { arrived: { 'door:repair': 1 } }), dayOf(7, 6, 2, 1), dayOf(8, 7, 3, 1, { arrived: { regression: 1 } }),
      dayOf(9, 7, 4, 1, { closed_undelivered: 1 }),
    ];
    const text = renderState({ ...base, burndown: {}, version_lines: { v1: lines(days, {
      left: [{ key: 'K-6', day: '2026-10-06', authority: 'rm' }], done_undated: 1,
      open_by_priority: { none: 1, High: 1 }, oldest_untouched: { key: 'K-3', since: '2026-10-02', days: 7 },
      unrecorded: { open: ['K-9'], closed: [] },
      jira: { synced: '2026-10-09T00:00:00.000Z', open: 4, closed: 4 },
      apart: { left_member: { open: ['K-20'], closed: [] }, counted_not_member: { open: [], closed: [] }, admitted: { open: ['K-9'], closed: [] } },
    }) } } as never);
    expect(text.split('\n').filter((l) => l.startsWith('v1 '))).toEqual([
      'v1 as of 2026-10-09: came in 7 (+4 in 7 days), done 4 (+4; 1 closed without delivery), left 1 (1 not by the operator), open 2 (came in, not done, not left), Jira open 4',
      'v1 arrived in 7 days: regression 2, door:repair 1, fold 1',
      'v1 arrived serious in 7 days: 1',
      'v1 open by priority: High 1, none 1',
      'v1 oldest untouched: K-3, waiting 7 days since 2026-10-02',
      'v1 against Jira (mirror 2026-10-09T00:00:00.000Z): open 4 = 2 counted + 1 with no ledger record (1 with a counted admissions row) + 1 left (by a ruling or a re-freeze), still in Jira - 0 counted, no longer in Jira; closed 4 = 4 + 0 (0) + 0 - 0',
      'v1 done with no date: 1',
    ]);
  });

  it('prints the Jira line on a version with no gap, and the Jira count beside an empty series', () => {
    const synced = '2026-10-09T00:00:00.000Z';
    const full = renderState({ ...base, burndown: {}, version_lines: { v1: lines([dayOf(1, 2, 0)], { jira: { synced, open: 2, closed: 0 } }) } } as never);
    expect(full).toContain('open 2 (came in, not done, not left), Jira open 2\n');
    expect(full).toContain(`v1 against Jira (mirror ${synced}): open 2 = 2 counted + 0 with no ledger record (0 with a counted admissions row) + 0 left (by a ruling or a re-freeze), still in Jira - 0 counted, no longer in Jira; closed 0 = 0 + 0 (0) + 0 - 0`);
    expect(full).not.toContain('in Jira with no ledger record');
    const empty = renderState({ ...base, burndown: {}, version_lines: { v1: {
      ...lines([dayOf(1, 0, 0)], { jira: { synced, open: 3, closed: 1 }, unrecorded: { open: ['K-1', 'K-2', 'K-3'], closed: ['K-4'] } }), days: [], as_of: '2026-10-09',
    } } } as never);
    expect(empty).toContain('open 0 (came in, not done, not left), Jira open 3');
    expect(empty).toContain(`v1 against Jira (mirror ${synced}): open 3 = 0 counted + 3 with no ledger record (0 with a counted admissions row) + 0 left (by a ruling or a re-freeze), still in Jira - 0 counted, no longer in Jira; closed 1 = 0 + 1 (0) + 0 - 0`);
  });

  it('a three-day series prints its real span', () => {
    const text = renderState({ ...base, burndown: {}, version_lines: { v1: lines([dayOf(1, 1, 0), dayOf(2, 2, 0), dayOf(3, 3, 1)]) } } as never);
    expect(text).toContain('v1 as of 2026-10-03: came in 3 (+3 in 3 days), done 1 (+1;');
    expect(text).toContain('v1 arrived in 3 days: none');
    expect(text).toContain('v1 oldest untouched: none');
    expect(text).not.toContain('in 7 days');
  });

  it('prints the burn-down\'s admitted open and the lines\' open each with its label', () => {
    const burndown = { v1: { baseline: 1, baseline_open: 0, admitted_open: 0, emergency_open: 0, deferred_out: 0 } };
    const text = renderState({ ...base, burndown, version_lines: { v1: lines([dayOf(1, 1, 0), dayOf(2, 2, 1)]) } } as never);
    expect(text).toContain('v1: baseline 1 (open 0), admitted open 0,');
    expect(text).toContain('open 1 (came in, not done, not left)');
  });

  it('prints an unknown version as UNKNOWN with its reason and no number', () => {
    const text = renderState({ ...base, burndown: {}, version_lines: { v1: { status: 'UNKNOWN', reason: 'the Jira mirror is unknown' } } } as never);
    expect(text.split('\n').filter((l) => l.startsWith('v1 '))).toEqual(['v1 lines: UNKNOWN (the Jira mirror is unknown)']);
  });

  it('renderState prints the state\'s figures, never a recount', () => {
    const records = ['K-1', 'K-2', 'K-3'].map((key) => ({ key, version: 'v1', placement: 'in', actual_member: true }));
    const burndown = { v1: { baseline: 3, baseline_open: 3, admitted_open: 1, emergency_open: 0, deferred_out: 0 } };
    const text = renderState({ ...base, records, burndown, version_lines: { v1: lines([dayOf(1, 7, 2)]) } } as never);
    expect(text).toContain('came in 7');
    expect(text).toContain('open 5 (came in, not done, not left)');
    expect(text).not.toContain('came in 3');
  });

  it.each(['2026-10-22T08:00:00.000+0000', ''])('the state command exits 0 with a resolved date of %j', async (resolved) => {
    const vf = join(root, 'verbatim.txt');
    await run('operator', 'declare', 'R1', '--versions', 'v1', '--decision', '106', '--verbatim-file', vf);
    await run('operator', 'freeze', 'R1', '--version', 'v1', '--keys', 'K-1', '--decision', '104', '--verbatim-file', vf);
    const mir = writeMirror({ key: 'K-1', fixVersions: ['v1'], status: 'Done', resolved });
    process.exitCode = undefined;
    out = [];
    await run('state', 'R1', '--mirror-root', mir);
    expect(process.exitCode).toBeUndefined();
    expect(out.join('\n')).toMatch(/v1 as of \d{4}-\d\d-\d\d: came in 1 .*, done 1 /);
  });
});

describe('jira release request refuses junk', () => {
  const vf = () => join(root, 'verbatim.txt');
  const declared = () => run('operator', 'declare', 'R1', '--versions', 'v1,v2', '--decision', '106', '--verbatim-file', vf());
  const ask = (mirror: string, ...a: string[]) => run('request', 'R1', '--mirror-root', mirror, ...a);

  it('refuses a placeholder why', async () => {
    await declared();
    const mir = writeMirror();
    for (const why of ['w', 'tbd', 'filed to the backlog: x', 'filed to the backlog: test']) {
      await expect(ask(mir, '--verb', 'INTAKE', '--key', 'K-2', '--to', 'v1', '--why', why)).rejects.toThrow(/placeholder/);
    }
    await ask(mir, '--verb', 'INTAKE', '--key', 'K-2', '--to', 'v1', '--why', 'filed to the backlog: the console loses a worker');
    expect(out.at(-1)).toBe('REQ Q-R1-0001');
  });

  it('refuses an INTAKE for a closed ticket outside the release', async () => {
    await declared();
    const mir = writeMirror({ key: 'K-77', fixVersions: ['v0.9'], status: 'Done' }, { key: 'K-1', fixVersions: [], status: 'Done' });
    await expect(ask(mir, '--verb', 'INTAKE', '--key', 'K-77', '--to', 'v1', '--why', 'filed to the backlog: found work'))
      .rejects.toThrow(/K-77 is closed .*outside R1/);
    await expect(ask(mir, '--verb', 'INTAKE', '--key', 'K-1', '--to', 'v1', '--why', 'filed to the backlog: found work'))
      .rejects.toThrow(/K-1 is closed/);
    await expect(ask(mir, '--verb', 'INTAKE', '--key', 'K-1', '--to', 'v1', '--why', 'merged in PR #12: Done folds into v1', '--evidence', '{"pr":true}'))
      .rejects.toThrow(/K-1 is closed/);
    await ask(mir, '--verb', 'INTAKE', '--key', 'K-1', '--to', 'v1', '--why', 'merged in PR #12: Done folds into v1', '--evidence', '{"pr":12}');
    expect(out.at(-1)).toBe('REQ Q-R1-0001');
  });

  it('refuses a REVERSION from a version the mirror does not hold the key in', async () => {
    await declared();
    const mir = writeMirror({ key: 'K-5', fixVersions: ['v2'] });
    await expect(ask(mir, '--verb', 'REVERSION', '--key', 'K-5', '--from', 'v1', '--why', 'moves out of the version'))
      .rejects.toThrow(/K-5 is in v2, not v1.*jira mirror/);
    await ask(mir, '--verb', 'REVERSION', '--key', 'K-5', '--from', 'v2', '--why', 'moves out of the version');
    expect(out.at(-1)).toBe('REQ Q-R1-0001');
  });

  function jiraLabels(held: string[], stuck: string[] = []) {
    const now = { labels: [...held] };
    vi.mocked(request).mockImplementation((async (method: string, _path: string, body?: { update: { labels: Array<{ remove: string }> } }) => {
      if (method === 'PUT') {
        const gone = body!.update.labels.map((l) => l.remove);
        now.labels = now.labels.filter((l) => !gone.includes(l) || stuck.includes(l));
        return {};
      }
      return { fields: { labels: [...now.labels] } };
    }) as never);
    return now;
  }
  const puts = () => vi.mocked(request).mock.calls.filter((c) => c[0] === 'PUT');

  it('withdraws a request from the CLI', async () => {
    await declared();
    const mir = writeMirror();
    await ask(mir, '--verb', 'INTAKE', '--key', 'K-2', '--to', 'v1', '--why', 'filed to the backlog: found work');
    jiraLabels([]);
    await run('withdraw', 'R1', '--req', 'Q-R1-0001', '--reason', 'junk from a test run');
    expect(out.at(-1)).toBe('WITHDRAWN Q-R1-0001 (withdrawn:console): junk from a test run');
    expect(puts()).toHaveLength(0);
  });

  it('a withdrawn INTAKE loses its proposed-* labels and keeps backlog, phase:* and held', async () => {
    await declared();
    const mir = writeMirror();
    await ask(mir, '--verb', 'INTAKE', '--key', 'K-2', '--to', 'v1', '--why', 'filed to the backlog: found work');
    const jira = jiraLabels(['backlog', 'proposed-v1.2', 'phase:build', 'held']);
    await run('withdraw', 'R1', '--req', 'Q-R1-0001', '--reason', 'junk from a test run');
    expect(jira.labels).toEqual(['backlog', 'phase:build', 'held']);
    expect(puts().map((c) => [c[1], c[2]])).toEqual([['/issue/K-2', { update: { labels: [{ remove: 'proposed-v1.2' }] } }]]);
  });

  it('a withdrawn INTAKE whose label survives the removal fails loud, naming the label', async () => {
    await declared();
    const mir = writeMirror();
    await ask(mir, '--verb', 'INTAKE', '--key', 'K-2', '--to', 'v1', '--why', 'filed to the backlog: found work');
    jiraLabels(['proposed-v1.2'], ['proposed-v1.2']);
    await expect(run('withdraw', 'R1', '--req', 'Q-R1-0001', '--reason', 'junk from a test run')).rejects.toThrow(/K-2 still carries proposed-v1\.2/);
  });

  it('a withdrawn REVERSION touches no label', async () => {
    await declared();
    const mir = writeMirror({ key: 'K-5', fixVersions: ['v2'] });
    await ask(mir, '--verb', 'REVERSION', '--key', 'K-5', '--from', 'v2', '--why', 'moves out of the version');
    vi.mocked(request).mockClear();
    await run('withdraw', 'R1', '--req', 'Q-R1-0001', '--reason', 'junk from a test run');
    expect(request).not.toHaveBeenCalled();
  });
});

describe('jira release pull', () => {
  const issue = (key: string, fixVersions: string[], blockedBy: string[] = []) =>
    writeFileSync(join(root, 'mirror', `${key}.md`), [
      '---', `key: "${key}"`, 'type: "Task"', 'status: "To Do"', 'priority: "Medium"', `fixVersions: ${JSON.stringify(fixVersions)}`,
      'resolution: null', 'links:', '  blocks: []', `  blocked_by: ${JSON.stringify(blockedBy)}`, '  relates: []', '---', '',
    ].join('\n'));

  it('lists each blocker, files one INTAKE for it, and a re-run files none', async () => {
    await run('operator', 'declare', 'R1', '--versions', 'v1,v2', '--decision', '106', '--verbatim-file', join(root, 'verbatim.txt'));
    mkdirSync(join(root, 'mirror'));
    writeFileSync(join(root, 'mirror', '.cursor.json'), JSON.stringify({ lastSync: '2026-10-21T09:00:00.000Z' }));
    issue('K-1', ['v1'], ['K-2']);
    issue('K-2', ['v2']);
    const mirrorRoot = join(root, 'mirror');
    await run('pull', 'R1', '--mirror-root', mirrorRoot, '--dry-run');
    await run('pull', 'R1', '--mirror-root', mirrorRoot);
    await run('pull', 'R1', '--mirror-root', mirrorRoot);
    expect(out.slice(1)).toEqual(['PULL K-2 for K-1 from v2 to v1', 'PULL K-2 for K-1 from v2 to v1 REQ Q-R1-0001']);
  });

  it('refuses a second standing record and an unknown kind', async () => {
    await run('operator', 'declare', 'R1', '--versions', 'v1,v2', '--decision', '106', '--verbatim-file', join(root, 'verbatim.txt'));
    await expect(run('operator', 'standing', 'R1', '--kind', 'blocker-pull', '--decision', '385', '--verbatim-file', join(root, 'verbatim.txt')))
      .rejects.toThrow(/already recorded/);
    await expect(run('operator', 'standing', 'R1', '--kind', 'other', '--decision', '385', '--verbatim-file', join(root, 'verbatim.txt')))
      .rejects.toThrow(/--kind is blocker-pull/);
  });

  it('ctxFor wires the merged-PR lookup to gh, so rule and rm-run verify merge evidence', () => {
    const bin = join(root, 'bin');
    mkdirSync(bin);
    writeFileSync(join(bin, 'gh'), '#!/bin/sh\necho \'[{"number":77,"url":"https://github.com/o/r/pull/77","title":"fix: [K-9] a thing"}]\'\n');
    chmodSync(join(bin, 'gh'), 0o755);
    vi.stubEnv('PATH', `${bin}:${process.env.PATH}`);
    const lookup = ctxFor('R1').deliveredPr;
    expect(lookup?.('K-9')).toBe(77);
    expect(lookup?.('K-8')).toBeUndefined();
  });

  it('records delivered-follows-merge once on a release declared before it existed, and refuses a second', async () => {
    await run('operator', 'declare', 'R1', '--versions', 'v1,v2', '--decision', '106', '--verbatim-file', join(root, 'verbatim.txt'));
    await expect(run('operator', 'standing', 'R1', '--kind', 'delivered-follows-merge', '--decision', '929', '--verbatim-file', join(root, 'verbatim.txt')))
      .rejects.toThrow(/O-R1-delivered-follows-merge is already recorded/);
    const c = ctxFor('R1');
    const k = loadKey(c.keyPath);
    const path = join(c.dir, 'operator.jsonl');
    const kept = readChain<OperatorRow>(path, k).verified.filter((r) => r.id !== 'O-R1-delivered-follows-merge').map(({ prev: _p, mac: _m, ...r }) => r);
    rmSync(path);
    for (const r of kept) appendChain(path, k, r);
    out = [];
    await run('operator', 'standing', 'R1', '--kind', 'delivered-follows-merge', '--decision', '929', '--verbatim-file', join(root, 'verbatim.txt'));
    expect(out).toEqual([expect.stringMatching(/^O-R1-delivered-follows-merge recorded/)]);
    await expect(run('operator', 'standing', 'R1', '--kind', 'delivered-follows-merge', '--decision', '929', '--verbatim-file', join(root, 'verbatim.txt')))
      .rejects.toThrow(/already recorded/);
  });
});

describe('jira release under vitest', () => {
  it('refuses a release state dir outside the temp dir', async () => {
    vi.stubEnv('HIMMEL_RELEASE_STATE_DIR', '/srv/handovers/release');
    await expect(run('state', 'R1')).rejects.toThrow(/outside the temp dir/);
  });
});

describe.skipIf(process.platform !== 'linux')('jira release posting verbs from a test on the station', () => {
  const failure = async (...args: string[]): Promise<string> => {
    try {
      await run(...args);
      return '';
    } catch (e) {
      return (e as Error).message;
    }
  };

  beforeEach(() => {
    vi.stubEnv('HIMMEL_REAL_STATE_ASSUME_STATION', '1');
  });

  it('refuses apply and rm-run against a real Jira host before any post', async () => {
    vi.stubEnv('JIRA_BASE_URL', 'https://jira.invalid');
    vi.stubEnv('JIRA_ALLOW_HOST', 'jira.invalid');
    expect(await failure('apply', 'R1', 'RU-1')).toMatch(/release apply: refused, nothing was posted/);
    expect(await failure('rm-run', 'R1')).toMatch(/release rm-run: refused, nothing was posted/);
    expect(request).not.toHaveBeenCalled();
  });

  it('lets apply and rm-run past the door against a loopback Jira', async () => {
    vi.stubEnv('JIRA_BASE_URL', 'http://127.0.0.1:9');
    vi.stubEnv('JIRA_ALLOW_HOST', '127.0.0.1:9');
    expect(await failure('apply', 'R1', 'RU-1')).toMatch(/release R1 is UNKNOWN/);
    expect(await failure('rm-run', 'R1')).toMatch(/release R1 is UNKNOWN/);
  });
});

describe('liveJira.newestFixVersionEntry', () => {
  type Entry = { id: string; created: string; items: Array<{ field: string }> };
  const FIXTURES = join(dirname(fileURLToPath(import.meta.url)), '..', 'release', 'fixtures', 'repair');
  const real = (n: number): Entry[] => (JSON.parse(readFileSync(join(FIXTURES, `ACME-${n}.json`), 'utf8')) as { changelog: Entry[] }).changelog;
  const serve = (all: Entry[]) =>
    vi.mocked(request).mockImplementation((async (_m: string, path: string) => {
      const start = Number(/startAt=(\d+)/.exec(path)?.[1] ?? 0);
      return { startAt: start, maxResults: 100, total: all.length, values: all.slice(start, start + 100) };
    }) as never);

  it('adapter picks the newest of several entries', async () => {
    const all = real(3084);
    serve(all);
    const newest = all.find((e) => e.id === '57628') as Entry;
    expect(await liveJira.newestFixVersionEntry('ACME-3084')).toEqual({ id: '57628', ts: newest.created });
  });

  it('adapter returns create with no Fix Version entry', async () => {
    serve([]);
    expect(await liveJira.newestFixVersionEntry('ACME-1')).toEqual({ id: 'create', ts: '' });
  });

  it('adapter returns create when only other fields changed', async () => {
    serve(real(8706));
    expect(await liveJira.newestFixVersionEntry('ACME-8706')).toEqual({ id: 'create', ts: '' });
  });

  it('adapter reads the last page', async () => {
    const filler: Entry[] = Array.from({ length: 100 }, (_, i) => ({ id: String(i + 1), created: 'c', items: [{ field: 'summary' }] }));
    const all = [...filler, ...real(3084)];
    expect(all.length).toBeGreaterThan(100);
    serve(all);
    expect((await liveJira.newestFixVersionEntry('ACME-3084')).id).toBe('57628');
    expect(vi.mocked(request).mock.calls.some((c) => String(c[1]).includes('startAt=100'))).toBe(true);
  });
});

describe('judgeFor', () => {
  it('the door places every mirror, with HIMMEL_RM_JUDGE=model set or not', () => {
    const mirrors = [defaultRoot('HIMMEL'), defaultRoot('SALUS'), join(root, 'no-mirror')];
    for (const m of mirrors) expect(judgeFor(ctxFor('R1', m))).toBe(doorJudge);
    vi.stubEnv('HIMMEL_RM_JUDGE', 'model');
    for (const m of mirrors) expect(judgeFor(ctxFor('R1', m))).toBe(doorJudge);
  });
});

describe('liveJira labels', () => {
  it('reads the labels and removes them with one update call', async () => {
    vi.mocked(request).mockReset();
    vi.mocked(request).mockImplementation((async () => ({ fields: { labels: ['backlog', 'proposed-v1'] } })) as never);
    expect(await liveJira.labels('ACME-1')).toEqual(['backlog', 'proposed-v1']);
    expect(vi.mocked(request).mock.calls[0].slice(0, 2)).toEqual(['GET', '/issue/ACME-1?fields=labels']);
    await liveJira.removeLabels('ACME-1', ['proposed-v1', 'proposed-v2']);
    expect(vi.mocked(request).mock.calls[1]).toEqual(['PUT', '/issue/ACME-1', { update: { labels: [{ remove: 'proposed-v1' }, { remove: 'proposed-v2' }] } }]);
  });
});

describe('RM apply names its writer', () => {
  it('RM apply names rm-apply', async () => {
    vi.mocked(request).mockImplementation((async (method: string) =>
      method === 'GET' ? { fields: { fixVersions: [{ name: 'v1' }] } } : {}) as never);
    await liveJira.setFixVersion('ACME-1', 'add', 'v1');
    const put = vi.mocked(request).mock.calls.find((c) => c[0] === 'PUT');
    expect(put?.[3]).toBe('rm-apply');
  });

  it('RM apply names the release and the ruling in the writer when the engine binds the write', async () => {
    vi.mocked(request).mockImplementation((async (method: string) =>
      method === 'GET' ? { fields: { fixVersions: [{ name: 'v1' }] } } : {}) as never);
    await liveJira.setFixVersion('ACME-1', 'add', 'v1', undefined, { release: 'R1', ruling: 'R-R1-0001' });
    const put = vi.mocked(request).mock.calls.find((c) => c[0] === 'PUT');
    expect(put?.[3]).toBe('rm-apply@R1/R-R1-0001');
    expect(mechanismOf(put?.[3] as string, {})).toBe('rm-apply');
  });

  it('RM apply passes the ruling\'s record on to the client', async () => {
    vi.mocked(request).mockImplementation((async (method: string) =>
      method === 'GET' ? { fields: { fixVersions: [] } } : {}) as never);
    const op = { kind: 'move' as const, from_v: 'v1', to_v: null };
    await liveJira.setFixVersion('ACME-1', 'remove', 'v1', { by: 'O-R-0001', op });
    const put = vi.mocked(request).mock.calls.find((c) => c[0] === 'PUT');
    expect(put?.[3]).toBe('rm-apply');
    expect(put?.[4]).toEqual({ leave: { by: 'O-R-0001', op } });
  });
});

describe('jira release bucket-check', () => {
  const vf = () => join(root, 'verbatim.txt');
  const declared = () => run('operator', 'declare', 'R1', '--versions', 'v1.1.9,v1.1.10', '--decision', '106', '--verbatim-file', vf());
  function projectMirror(...issues: Array<{ key: string; fixVersions: string[]; category?: string }>): string {
    const dir = join(root, 'jira-mirror', 'ACME');
    mkdirSync(dir, { recursive: true });
    writeFileSync(join(dir, '.cursor.json'), JSON.stringify({ lastSync: '2026-11-08T00:00:00Z' }));
    for (const i of issues) {
      writeFileSync(join(dir, `${i.key}.md`), `---\nkey: ${JSON.stringify(i.key)}\nstatus: "x"\nstatusCategory: ${JSON.stringify(i.category ?? 'To Do')}\n`
        + `type: "Task"\npriority: "Medium"\nfixVersions: ${JSON.stringify(i.fixVersions)}\n---\n`);
    }
    writeFileSync(`${dir}.versions.tsv`, 'v1.1.9\tfalse\t\tfalse\nv1.1.10\tfalse\t\tfalse\n');
    return dir;
  }
  const approve = (key: string, decision: string, ageDays: number) => appendChain(join(root, 'state', 'R1', 'operator.jsonl'), loadKey(join(root, 'keys', 'R1.key')), {
    id: `O-R1-ov-${decision}`, kind: 'out-of-version', decision, keys: [key], ts: new Date(Date.now() - ageDays * 86_400_000).toISOString(),
  });

  it('prints one verdict line per key in the order given', async () => {
    await declared();
    const mir = projectMirror({ key: 'ACME-1', fixVersions: ['v1.1.9'] }, { key: 'ACME-2', fixVersions: ['v1.1.10'], category: 'Done' });
    out = [];
    await run('bucket-check', '--mirror', mir, 'ACME-2', 'ACME-1');
    expect(out).toEqual(['DONE ACME-2', 'IN ACME-1 current=v1.1.9 via=mirror']);
    expect(process.exitCode ?? 0).toBe(0);
  });

  it('with no --mirror exits non-zero and prints no verdict line, whether JIRA_PROJECT_KEY is set or not', async () => {
    await declared();
    projectMirror({ key: 'ACME-1', fixVersions: ['v1.1.9'] });
    out = [];
    for (const pk of ['ACME', '']) {
      vi.stubEnv('JIRA_PROJECT_KEY', pk);
      await expect(run('bucket-check', 'ACME-1')).rejects.toMatchObject({ exitCode: 1, code: 'commander.missingMandatoryOptionValue' });
    }
    expect(out).toEqual([]);
  });

  it('a key the mirror does not hold in current asks Jira, and a failed read is FAILED by name', async () => {
    await declared();
    const mir = projectMirror({ key: 'ACME-5', fixVersions: ['v1.1.10'] });
    out = [];
    await run('bucket-check', '--mirror', mir, 'ACME-5');
    expect(out).toHaveLength(1);
    expect(out[0]).toBe('FAILED ACME-5 the live read of ACME-5 failed: cannot reach 127.0.0.1:9: blocked port');
  });

  it('repairGetter names the host and cause on refused connection, redirect refusal, mid-body drop and unknown host without leaking queries or masking auth errors', async () => {
    const { createServer } = await import('node:http');
    const probe = createServer();
    await new Promise<void>((ok) => probe.listen(0, '127.0.0.1', ok));
    const port = (probe.address() as { port: number }).port;
    await new Promise<void>((ok) => probe.close(() => ok()));
    const host = `127.0.0.1:${port}`;
    vi.mocked(baseUrl).mockReturnValueOnce(`http://${host}`);
    let refusedMsg = '';
    try {
      await repairGetter()('/issue/ACME-5?fields=secret-query');
    } catch (e) {
      refusedMsg = (e as Error).message;
    }
    expect(refusedMsg).toBe(`cannot reach ${host}: connection refused`);
    expect(refusedMsg).not.toContain('secret-query');

    vi.mocked(baseUrl).mockReturnValueOnce('https://origin.atlassian.net');
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      if (String(input).startsWith('https://origin.atlassian.net/')) {
        return new Response(null, { status: 302, headers: { location: 'https://cdn-down.invalid/issue/ACME-5' } });
      }
      const cause = Object.assign(new Error('connect ECONNREFUSED 203.0.113.5:443'), { code: 'ECONNREFUSED', address: '203.0.113.5', port: 443 });
      throw new TypeError('fetch failed', { cause });
    }));
    let redirMsg = '';
    try {
      await repairGetter()('/issue/ACME-5?fields=secret-query');
    } catch (e) {
      redirMsg = (e as Error).message;
    } finally {
      vi.unstubAllGlobals();
    }
    expect(redirMsg).toBe('cannot reach cdn-down.invalid: connection refused');
    expect(redirMsg).not.toContain('secret-query');

    vi.mocked(baseUrl).mockReturnValueOnce('https://origin.atlassian.net');
    vi.stubGlobal('fetch', vi.fn(async (input: RequestInfo | URL) => {
      if (String(input).startsWith('https://origin.atlassian.net/')) {
        return new Response(null, { status: 302, headers: { location: 'https://cdn-body.invalid/issue/ACME-5' } });
      }
      return {
        ok: true,
        status: 200,
        headers: new Headers(),
        text: async () => { throw new TypeError('terminated'); },
      };
    }));
    let dropMsg = '';
    try {
      await repairGetter()('/issue/ACME-5?fields=secret-query');
    } catch (e) {
      dropMsg = (e as Error).message;
    } finally {
      vi.unstubAllGlobals();
    }
    expect(dropMsg).toBe('cannot reach cdn-body.invalid: connection closed unexpectedly');
    expect(dropMsg).not.toContain('origin.atlassian.net');
    expect(dropMsg).not.toContain('secret-query');

    vi.mocked(baseUrl).mockReturnValueOnce('https://origin.atlassian.net');
    vi.mocked(authHeader).mockImplementationOnce(() => { throw new Error('JIRA_API_TOKEN is not set'); });
    await expect(repairGetter()('/issue/ACME-5?fields=secret-query')).rejects.toThrow('JIRA_API_TOKEN is not set');

    const cause = Object.assign(new Error('getaddrinfo ENOTFOUND no-such-release-host.invalid'), { code: 'ENOTFOUND', hostname: 'no-such-release-host.invalid' });
    vi.stubGlobal('fetch', vi.fn(async () => { throw new TypeError('fetch failed', { cause }); }));
    let unknownMsg = '';
    try {
      await repairGetter()('/issue/ACME-5?fields=secret-query');
    } catch (e) {
      unknownMsg = (e as Error).message;
    } finally {
      vi.unstubAllGlobals();
    }
    expect(unknownMsg).toBe('cannot reach no-such-release-host.invalid: host not found');
    expect(unknownMsg).not.toContain('secret-query');
  });

  it('an approved key is queued like any other: an INTAKE, an INTAKE on an expired approval and a REVERSION each file their own request', async () => {
    await declared();
    const mir = projectMirror({ key: 'ACME-7', fixVersions: ['v1.1.10'] });
    approve('ACME-7', '901', 1);
    vi.mocked(request).mockReset();
    vi.mocked(request).mockImplementation((async () => ({ fields: { labels: [] } })) as never);
    out = [];
    await run('request', 'R1', '--mirror-root', mir, '--verb', 'INTAKE', '--key', 'ACME-7', '--from', 'v1.1.10', '--to', 'v1.1.9', '--why', 'worked under the chief: fold it in');
    expect(out).toEqual(['REQ Q-R1-0001']);
    expect(existsSync(join(root, 'state', 'R1', 'requests.jsonl'))).toBe(true);
    approve('ACME-8', '902', 15);
    await run('request', 'R1', '--mirror-root', mir, '--verb', 'INTAKE', '--key', 'ACME-8', '--to', 'v1.1.9', '--why', 'worked under the chief: fold it in');
    expect(out.at(-1)).toBe('REQ Q-R1-0002');
    await run('request', 'R1', '--mirror-root', mir, '--verb', 'REVERSION', '--key', 'ACME-7', '--from', 'v1.1.10', '--to', 'backlog', '--why', 'moves out of the version');
    expect(out.at(-1)).toBe('REQ Q-R1-0003');
  });

  it('an approved INTAKE touches no label: the proposal ends with its ruling, never with a request', async () => {
    await declared();
    const mir = projectMirror({ key: 'ACME-7', fixVersions: ['v1.1.10'] });
    approve('ACME-7', '901', 1);
    vi.mocked(request).mockReset();
    vi.mocked(request).mockImplementation((async () => ({ fields: { labels: ['core', 'proposed-v1.1.9'] } })) as never);
    out = [];
    await run('request', 'R1', '--mirror-root', mir, '--verb', 'INTAKE', '--key', 'ACME-7', '--to', 'v1.1.9', '--why', 'worked under the chief: fold it in');
    expect(out).toEqual(['REQ Q-R1-0001']);
    expect(vi.mocked(request).mock.calls.find((c) => c[0] === 'PUT')).toBeUndefined();
  });
});

describe('jira release operator out-of-version', () => {
  const decisions = () => join(root, 'specs', 'decisions');
  const header = 'Decision 699, operator, 2026-11-06, relayed by the bridge chat to chief TA.';
  const reading = 'Reading is the bridge\'s, unconfirmed: signs ACME-9001 v2.';
  let mir: string;
  let sent: string;

  function decisionFile(name: string, text: string, dir = decisions()): string {
    mkdirSync(dir, { recursive: true });
    writeFileSync(join(dir, name), text);
    return join(dir, name);
  }
  const f699 = () => decisionFile('verbatim-decision-699-operator-11-06-TA.txt', `${header}\n\nVerbatim:\n"9001 signed"\n\n${reading}\n`);
  const grant = (...extra: string[]) => {
    const args = ['--key', 'ACME-7', '--decision', '699', '--verbatim-file', f699(), '--reason', 'the operator wants it this week', '--mirror-root', mir];
    for (let i = 0; i < extra.length; i += 2) {
      const at = args.indexOf(extra[i]);
      if (at >= 0) args.splice(at, 2);
      if (extra[i + 1] !== undefined) args.push(extra[i], extra[i + 1]);
    }
    return run('operator', 'out-of-version', 'R1', ...args);
  };
  const rows = () => {
    const p = join(root, 'state', 'R1', 'operator.jsonl');
    return readFileSync(p, 'utf8').trim().split('\n').map((l) => JSON.parse(l) as Record<string, unknown>).filter((r) => r.kind === 'out-of-version');
  };
  const sender = (body: string) => {
    writeFileSync(join(root, 'sender.sh'), `#!/usr/bin/env bash\n${body}\n`);
    chmodSync(join(root, 'sender.sh'), 0o755);
  };

  beforeEach(async () => {
    await run('operator', 'declare', 'R1', '--versions', 'v1.1.9,v1.1.10', '--decision', '106', '--verbatim-file', join(root, 'verbatim.txt'));
    mir = join(root, 'jira-mirror', 'ACME');
    mkdirSync(mir, { recursive: true });
    writeFileSync(join(mir, '.cursor.json'), JSON.stringify({ lastSync: '2026-11-08T00:00:00Z' }));
    for (const k of ['ACME-7', 'ACME-8']) {
      writeFileSync(join(mir, `${k}.md`), `---\nkey: "${k}"\nstatus: "x"\nstatusCategory: "To Do"\ntype: "Task"\npriority: "Medium"\nfixVersions: ["v1.1.10"]\n---\n`);
    }
    writeFileSync(`${mir}.versions.tsv`, 'v1.1.9\tfalse\t\tfalse\nv1.1.10\tfalse\t\tfalse\n');
    sent = join(root, 'sent.txt');
    sender(`printf '%s' "$2" > ${JSON.stringify(sent)}`);
    writeFileSync(join(root, 'access.json'), '{"allowFrom":["4242"]}\n');
    vi.stubEnv('TELEGRAM_ACCESS_PATH', join(root, 'access.json'));
    vi.stubEnv('MERGE_BLOCK_ALERT_CMD', join(root, 'sender.sh'));
    vi.stubEnv('HIMMEL_TEST_FIXTURE', '1');
    vi.stubEnv('BRIDGE_ROOT', '');
    out = [];
  });

  it('a good send signs one row; the phone gets the block\'s words and not the chief\'s header or reading; bucket-check then reads APPROVED', async () => {
    await grant();
    const [row] = rows();
    expect(rows()).toHaveLength(1);
    expect(row).toMatchObject({ kind: 'out-of-version', decision: '699', keys: ['ACME-7'], version: 'v1.1.10', reason: 'the operator wants it this week' });
    expect(row.verbatim).toBe(readFileSync(f699(), 'utf8').trim());
    expect(out.at(-1)).toMatch(new RegExp(`^${String(row.id)} out-of-version for ACME-7 \\(decision 699\\), valid until \\d{4}-`));
    const text = readFileSync(sent, 'utf8');
    expect(text).toContain('"9001 signed"');
    expect(text).toContain('ACME-7 (in v1.1.10), decision 699');
    expect(text).toContain('1 approvals open');
    expect(text).not.toContain(header);
    expect(text).not.toContain('Reading is');
    out = [];
    await run('bucket-check', '--mirror', mir, 'ACME-7');
    expect(out).toEqual([`APPROVED ACME-7 decision=699 record=${String(row.id)}`]);
  });

  it('the open count on the line counts the approvals still open, this one included', async () => {
    await grant();
    await grant('--key', 'ACME-8');
    expect(rows()).toHaveLength(2);
    expect(readFileSync(sent, 'utf8')).toContain('ACME-8 (in v1.1.10), decision 699, for 14 days; 2 approvals open');
  });

  it('a sender that exits 1 leaves no row', async () => {
    sender('exit 1');
    await expect(grant()).rejects.toThrow('release operator out-of-version: the operator alert exited 1; no record written');
    expect(rows()).toEqual([]);
  });

  it('a refused send, which the alert reports as 77, leaves no row', async () => {
    vi.stubEnv('MERGE_BLOCK_ALERT_CMD', '');
    await expect(grant()).rejects.toThrow('the operator alert exited 77 (the send was refused); no record written');
    expect(rows()).toEqual([]);
  });

  it('no operator chat id leaves no row', async () => {
    vi.stubEnv('TELEGRAM_ACCESS_PATH', join(root, 'absent.json'));
    await expect(grant()).rejects.toThrow('the operator alert exited 1; no record written');
    expect(rows()).toEqual([]);
  });

  it.each([
    ['inside a worker', () => vi.stubEnv('HIMMEL_CONSOLE_LEG', '1'), [] as string[], /refused inside a chief-spawned worker/],
    ['inside the release manager', () => vi.stubEnv('HIMMEL_RELEASE_MANAGER', '1'), [], /refused inside a chief-spawned worker/],
    ['two keys in one record', () => undefined, ['--key', 'ACME-7,ACME-8'], /'ACME-7,ACME-8' is not one ticket key/],
    ['a file outside specs/decisions', () => undefined,
      ['--verbatim-file', 'OUTSIDE'], /is not a verbatim-decision-<n>-\* file in .*\/specs\/decisions$/],
    ['a decisions file not named verbatim-decision-<n>-*', () => undefined, ['--verbatim-file', 'UNNAMED'], /is not a verbatim-decision-<n>-\* file/],
    ['a file numbered other than --decision', () => undefined, ['--decision', '700'], /verbatim-decision-699-operator-11-06-TA\.txt is decision 699, not --decision 700/],
    ['a file with no Verbatim: block', () => undefined, ['--decision', '684', '--verbatim-file', 'NOBLOCK'], /no line starting 'Verbatim:'/],
    ['the reason tbd', () => undefined, ['--reason', 'tbd'], /"tbd" is a placeholder reason/],
    ['the reason urgent, by the length check alone', () => undefined, ['--reason', 'urgent'], /the reason "urgent" is under 8 characters/],
    ['the reason xxxxxxxxxx, by the placeholder check alone', () => undefined, ['--reason', 'xxxxxxxxxx'], /"xxxxxxxxxx" is a placeholder reason/],
    ['an empty reason', () => undefined, ['--reason', '  '], /under 8 characters/],
  ])('refuses %s and sends nothing and leaves no row', async (_name, setup, extra, want) => {
    const files: Record<string, string> = {
      OUTSIDE: decisionFile('verbatim-decision-699-operator-11-06-TA.txt', `Verbatim: "9001 signed"\n`, join(root, 'elsewhere')),
      UNNAMED: decisionFile('decision-699-notes.txt', `Verbatim: "9001 signed"\n`),
      NOBLOCK: decisionFile('verbatim-decision-684-operator-11-06-SQ.txt', 'when fallback is enabled, in general we don\'t auto move things to api\n'),
    };
    setup();
    await expect(grant(...extra.map((a) => files[a] ?? a))).rejects.toThrow(want);
    expect(existsSync(sent)).toBe(false);
    expect(rows()).toEqual([]);
  });

  it('refuses with no --reason at all', async () => {
    await expect(run('operator', 'out-of-version', 'R1', '--key', 'ACME-7', '--decision', '699', '--verbatim-file', f699(), '--mirror-root', mir))
      .rejects.toMatchObject({ code: 'commander.missingMandatoryOptionValue' });
    expect(rows()).toEqual([]);
  });

  it('refuses a key the mirror does not hold, before any send', async () => {
    await expect(grant('--key', 'ACME-99')).rejects.toThrow('ACME-99 is not in the mirror; sync it first (jira mirror)');
    expect(existsSync(sent)).toBe(false);
    expect(rows()).toEqual([]);
  });
});

describe('a request for operator work carries the operator\'s words', () => {
  const FILE = 'Operator, verbatim:\n\n"Approved one more round"\n\nAnswering the ask on ACME-1: stop and park.\n';
  const WORDS = 'Approved one more round';
  const declared = () => run('operator', 'declare', 'v1.1.3', '--versions', 'v1.1.3,v1.1.4', '--decision', '106', '--verbatim-file', join(root, 'verbatim.txt'));
  const decisionFile = () => {
    mkdirSync(join(root, 'specs', 'decisions'), { recursive: true });
    writeFileSync(join(root, 'specs', 'decisions', 'verbatim-decision-9-op.txt'), FILE);
  };
  type Issue = { key: string; labels?: string[]; priority?: string; status?: string; category?: string; fixVersions?: string[] };
  const gateMirror = (...issues: Issue[]): string => {
    const dir = join(root, 'gate-mirror');
    mkdirSync(dir, { recursive: true });
    writeFileSync(join(dir, '.cursor.json'), JSON.stringify({ lastSync: '2026-11-10T00:00:00Z' }));
    for (const i of issues) {
      writeFileSync(join(dir, `${i.key}.md`), `---\nkey: ${JSON.stringify(i.key)}\nstatus: ${JSON.stringify(i.status ?? 'To Do')}\n`
        + `statusCategory: ${JSON.stringify(i.category ?? 'To Do')}\ntype: "Task"\npriority: ${JSON.stringify(i.priority ?? 'Medium')}\n`
        + `labels: ${JSON.stringify(i.labels ?? [])}\nfixVersions: ${JSON.stringify(i.fixVersions ?? [])}\n---\n`);
    }
    return dir;
  };
  const ask = (mir: string, ...a: string[]) => run('request', 'v1.1.3', '--mirror-root', mir, ...a);
  const intake = (key: string, to = 'v1.1.3') => ['--verb', 'INTAKE', '--key', key, '--from', 'backlog', '--to', to, '--why', 'the operator asked for it in the chief window'];
  const refusal = async (p: Promise<unknown>): Promise<string> => {
    try {
      await p;
    } catch (e) {
      return (e as Error).message;
    }
    throw new Error('expected a refusal');
  };
  const requestsFile = () => join(root, 'state', 'v1.1.3', 'requests.jsonl');
  const operatorRows = () => readFileSync(join(root, 'state', 'v1.1.3', 'operator.jsonl'), 'utf8').trim().split('\n').map((l) => JSON.parse(l) as Record<string, unknown>);
  const operatorDirected = { key: 'ACME-1', labels: ['operator-directed', 'standalone'] };

  let held: Held;
  const lead = () => out.filter((l) => !/^(APPLIED|SUPERSEDED|SKIPPED) /.test(l));
  beforeEach(() => {
    vi.stubEnv('HIMMEL_CONSOLE_LEG', '');
    stubJiraHost();
    held = jiraHolds();
  });

  it('an operator-directed INTAKE with no --decision files, and the door rules it', async () => {
    await declared();
    await ask(gateMirror(operatorDirected), ...intake('ACME-1'));
    expect(out.at(-1)).toBe('REQ Q-v1.1.3-0001');
    expect(existsSync(requestsFile())).toBe(true);
  });

  it('a High or Highest ticket files with no words, an INTAKE and a REVERSION alike', async () => {
    await declared();
    const mir = gateMirror({ key: 'ACME-2', priority: 'High' }, { key: 'ACME-3', priority: 'Highest', labels: ['operator-directed'] });
    await ask(mir, ...intake('ACME-2'));
    expect(out.at(-1)).toBe('REQ Q-v1.1.3-0001');
    await ask(mir, ...intake('ACME-3'));
    expect(out.at(-1)).toBe('REQ Q-v1.1.3-0002');
    await ask(mir, '--verb', 'REVERSION', '--key', 'ACME-2', '--from', 'backlog', '--to', 'v1.1.4', '--why', 'moves into the next version');
    expect(out.at(-1)).toBe('REQ Q-v1.1.3-0003');
  });

  it('a backlog target is not gated', async () => {
    await declared();
    await ask(gateMirror(operatorDirected), ...intake('ACME-1', 'backlog'));
    expect(out.at(-1)).toBe('REQ Q-v1.1.3-0001');
  });

  it('a closed ticket is not gated', async () => {
    await declared();
    const mir = gateMirror({ ...operatorDirected, status: 'Done', category: 'Done' });
    await ask(mir, ...intake('ACME-1'), '--evidence', '{"pr":12}');
    expect(out.at(-1)).toBe('REQ Q-v1.1.3-0001');
  });

  it('a Medium unlabelled ticket is not gated, whatever its why says', async () => {
    await declared();
    await ask(gateMirror({ key: 'ACME-4' }), '--verb', 'INTAKE', '--key', 'ACME-4', '--to', 'v1.1.3', '--why', 'operator-directed: the operator asked for it, decision 900');
    expect(out.at(-1)).toBe('REQ Q-v1.1.3-0001');
  });

  it('no origin is gated: cli, create, close-fold and repair all pass an operator-directed ask', async () => {
    await declared();
    const ctx = ctxFor('v1.1.3', gateMirror(operatorDirected));
    const row = { verb: 'INTAKE' as const, key: 'ACME-1', from_v: null, to_v: 'v1.1.3', why: 'closed into frozen v1.1.3 with no version of its own' };
    const ticket = { labels: ['operator-directed'], priority: 'Medium', open: true };
    for (const origin of ['cli', 'create', 'close-fold', 'repair'] as const) expect(() => refuseRequest(ctx, { ...row, origin, ticket })).not.toThrow();
  });

  it('inside HIMMEL_CONSOLE_LEG=1 the gate files as today', async () => {
    await declared();
    vi.stubEnv('HIMMEL_CONSOLE_LEG', '1');
    await ask(gateMirror(operatorDirected), ...intake('ACME-1'));
    expect(out.at(-1)).toBe('REQ Q-v1.1.3-0001');
  });

  it('a key the mirror lacks files with no live read of its labels', async () => {
    await declared();
    vi.mocked(request).mockReset();
    vi.mocked(request).mockImplementation((async () => { throw new Error('HTTP 503'); }) as never);
    await ask(gateMirror(), ...intake('ACME-6'));
    expect(out.at(-1)).toBe('REQ Q-v1.1.3-0001');
    expect(vi.mocked(request).mock.calls.find((c) => String(c[1]).startsWith('/issue/ACME-6'))).toBeUndefined();
  });

  it('request --decision --words records the words and files the request citing them', async () => {
    await declared();
    decisionFile();
    await ask(gateMirror(operatorDirected), ...intake('ACME-1'), '--decision', '9', '--words', WORDS);
    const id = /^OPERATOR (O-v1\.1\.3-\d{4}) /.exec(lead().at(-2) ?? '')?.[1];
    expect(id).toBeDefined();
    expect(lead().at(-1)).toBe('REQ Q-v1.1.3-0001');
    const req = JSON.parse(readFileSync(requestsFile(), 'utf8').trim().split('\n').at(-1) ?? '{}');
    expect(req.evidence).toEqual({ operator: id, operator_record: id });
    expect(out.at(-1)).toMatch(new RegExp(`^APPLIED ${id} ACME-1 R-v1\\.1\\.3-\\d{4}$`));
    expect(held.get('ACME-1')).toEqual(['v1.1.3']);
  });

  describe('9818 an out-of-version approval and an explicit placement', () => {
    const approve = (key: string, ageDays = 1) => appendChain(join(root, 'state', 'v1.1.3', 'operator.jsonl'), loadKey(join(root, 'keys', 'v1.1.3.key')), {
      id: `O-v1.1.3-ov-${key}`, kind: 'out-of-version', decision: '518', keys: [key], ts: new Date(Date.now() - ageDays * 86_400_000).toISOString(),
    });
    const quiet = () => {
      vi.mocked(request).mockReset();
      held = jiraHolds();
    };
    const queued = () => (existsSync(requestsFile()) ? readFileSync(requestsFile(), 'utf8').trim().split('\n').map((l) => JSON.parse(l) as Record<string, unknown>) : []);

    it('RED: a 14-day approval plus new words queues the request carrying them, never REQ approved', async () => {
      await declared();
      decisionFile();
      approve('ACME-1');
      quiet();
      await ask(gateMirror(operatorDirected), ...intake('ACME-1'), '--decision', '9', '--words', WORDS);
      expect(out.join('\n')).not.toMatch(/approved/);
      const id = /^OPERATOR (O-v1\.1\.3-\d{4}) /.exec(lead().at(-2) ?? '')?.[1];
      expect(id).toBeDefined();
      expect(lead().at(-1)).toBe('REQ Q-v1.1.3-0001');
      expect(queued().at(-1)).toMatchObject({ key: 'ACME-1', verb: 'INTAKE', to_v: 'v1.1.3', evidence: { operator: id } });
    });

    it('seed from the correction audit: ACME-10208 with the old approval O-v1.1.3-0518 queues the new placement with its words and prints no approval', async () => {
      const seed = JSON.parse(readFileSync(join(dirname(fileURLToPath(import.meta.url)), '..', 'release', 'fixtures', 'correction-audit-2026-11-16.json'), 'utf8')) as {
        old_work_approval_case: { key: string; approval_record: string; returned: string };
      };
      const c = seed.old_work_approval_case;
      await declared();
      decisionFile();
      appendChain(join(root, 'state', 'v1.1.3', 'operator.jsonl'), loadKey(join(root, 'keys', 'v1.1.3.key')), {
        id: c.approval_record, kind: 'out-of-version', decision: '518', keys: [c.key], ts: new Date(Date.now() - 86_400_000).toISOString(),
      });
      quiet();
      await ask(gateMirror({ key: c.key, labels: ['operator-directed', 'standalone'] }), ...intake(c.key), '--decision', '9', '--words', WORDS);
      expect(out.join('\n')).not.toContain(c.returned);
      expect(out.join('\n')).not.toMatch(/approved/);
      const id = /^OPERATOR (O-v1\.1\.3-\d{4}) /.exec(lead().at(-2) ?? '')?.[1];
      expect(id).toBeDefined();
      expect(lead().at(-1)).toBe('REQ Q-v1.1.3-0001');
      expect(queued().at(-1)).toMatchObject({ key: c.key, verb: 'INTAKE', to_v: 'v1.1.3', evidence: { operator: id } });
      expect(operatorRows().find((o) => o.id === c.approval_record)).toMatchObject({ kind: 'out-of-version', keys: [c.key] });
    });

    it('RED: an approval on an ordinary ungated key still files the INTAKE through normal placement; the approval is only work permission', async () => {
      await declared();
      approve('ACME-4');
      quiet();
      out = [];
      await ask(gateMirror({ key: 'ACME-4' }), ...intake('ACME-4'));
      expect(out).toEqual(['REQ Q-v1.1.3-0001']);
      expect(queued()).toMatchObject([{ key: 'ACME-4', verb: 'INTAKE', to_v: 'v1.1.3', state: 'open' }]);
      expect(vi.mocked(request).mock.calls.find((c) => c[0] === 'PUT')).toBeUndefined();
    });

    it('an approval is no placement: an operator-directed key with no words files a plain request that names no record', async () => {
      await declared();
      approve('ACME-1');
      quiet();
      out = [];
      await ask(gateMirror(operatorDirected), ...intake('ACME-1'));
      expect(out).toEqual(['REQ Q-v1.1.3-0001']);
      expect(queued()).toMatchObject([{ key: 'ACME-1', state: 'open', evidence: {} }]);
      expect(vi.mocked(request).mock.calls.find((c) => c[0] === 'PUT')).toBeUndefined();
    });

    it('an approved key repeating its ask returns the same open request (the normal dedupe), never a second Q', async () => {
      await declared();
      approve('ACME-4');
      quiet();
      await ask(gateMirror({ key: 'ACME-4' }), ...intake('ACME-4'));
      await ask(gateMirror({ key: 'ACME-4' }), ...intake('ACME-4'));
      expect(out.slice(-2)).toEqual(['REQ Q-v1.1.3-0001', 'REQ Q-v1.1.3-0001']);
      expect(queued()).toHaveLength(1);
    });

    it('malformed new authority still refuses with an approval live: --decision without --words, and a gloss', async () => {
      await declared();
      decisionFile();
      approve('ACME-1');
      quiet();
      out = [];
      expect(await refusal(ask(gateMirror(operatorDirected), ...intake('ACME-1'), '--decision', '9'))).toMatch(/--decision needs --words/);
      expect(await refusal(ask(gateMirror(operatorDirected), ...intake('ACME-1'), '--words', WORDS))).toMatch(/--words needs --decision/);
      expect(await refusal(ask(gateMirror(operatorDirected), ...intake('ACME-1'), '--decision', '9', '--words', 'stop and park'))).toMatch(/not the operator's/);
      expect(queued()).toEqual([]);
      expect(out).toEqual([]);
    });

    it('an approval for another key or an expired one does not change the explicit path or the ordinary path', async () => {
      await declared();
      decisionFile();
      approve('ACME-2');
      approve('ACME-3', 15);
      quiet();
      await ask(gateMirror(operatorDirected, { key: 'ACME-3' }), ...intake('ACME-3'));
      expect(out.at(-1)).toBe('REQ Q-v1.1.3-0001');
      await ask(gateMirror(operatorDirected), ...intake('ACME-1'), '--decision', '9', '--words', WORDS);
      expect(lead().at(-1)).toBe('REQ Q-v1.1.3-0002');
    });
  });

  describe('a words record on file is not cited at the request: the ask files plain', () => {
    const record = async (key: string, kind: string, from: string, to: string, words = WORDS) => {
      const ctx = ctxFor('v1.1.3');
      engineMod.operatorDecision(ctx, {
        decision: '9', keys: [key], op: kind, from_v: from === 'backlog' ? null : from, to_v: to === 'backlog' ? null : to,
        verbatim: words, ...engineMod.decisionWords(ctx, '9', words),
      });
    };
    const queued = () => (existsSync(requestsFile()) ? readFileSync(requestsFile(), 'utf8').trim().split('\n').map((l) => JSON.parse(l) as Record<string, unknown>) : []);
    const lastId = () => String(operatorRows().at(-1)?.id);

    it('files with no --decision, prints no OPERATOR line, names no record and records no operator row', async () => {
      await declared();
      decisionFile();
      await record('ACME-1', 'add', 'backlog', 'v1.1.3');
      const rows = operatorRows().length;
      out = [];
      await ask(gateMirror(operatorDirected), ...intake('ACME-1'));
      expect(out).toEqual(['REQ Q-v1.1.3-0001']);
      expect(queued()).toMatchObject([{ key: 'ACME-1', verb: 'INTAKE', from_v: null, to_v: 'v1.1.3', state: 'open', evidence: {} }]);
      expect(operatorRows()).toHaveLength(rows);
    });

    it('a REVERSION with a move record on file files plain', async () => {
      await declared();
      decisionFile();
      await record('ACME-1', 'move', 'backlog', 'v1.1.4');
      await ask(gateMirror(operatorDirected), '--verb', 'REVERSION', '--key', 'ACME-1', '--from', 'backlog', '--to', 'v1.1.4', '--why', 'moves into the next version');
      expect(queued()).toMatchObject([{ key: 'ACME-1', verb: 'REVERSION', to_v: 'v1.1.4', evidence: {} }]);
    });

    it('a repeat of the ask returns the same open request and queues nothing more', async () => {
      await declared();
      decisionFile();
      await record('ACME-1', 'add', 'backlog', 'v1.1.3');
      await ask(gateMirror(operatorDirected), ...intake('ACME-1'));
      out = [];
      await ask(gateMirror(operatorDirected), ...intake('ACME-1'));
      expect(out).toEqual(['REQ Q-v1.1.3-0001']);
      expect(queued()).toHaveLength(1);
    });

    it('the request reads no record: coveringRecord is never called', async () => {
      await declared();
      decisionFile();
      await record('ACME-1', 'add', 'backlog', 'v1.1.3');
      const spy = vi.spyOn(engineMod, 'coveringRecord');
      try {
        await ask(gateMirror(operatorDirected), ...intake('ACME-1'));
        expect(spy).not.toHaveBeenCalled();
      } finally {
        spy.mockRestore();
      }
    });

    it('an operator claim in --evidence files as the filer wrote it and adds no operator row', async () => {
      await declared();
      decisionFile();
      await record('ACME-2', 'add', 'backlog', 'v1.1.3');
      const rows = operatorRows().length;
      await ask(gateMirror(operatorDirected), ...intake('ACME-1'), '--evidence', JSON.stringify({ operator: lastId() }));
      expect(queued()).toMatchObject([{ key: 'ACME-1', evidence: { operator: lastId() } }]);
      expect(operatorRows()).toHaveLength(rows);
    });

    it('a ticket that is not gated files plain and cites nothing, even when a record on file names its key', async () => {
      await declared();
      decisionFile();
      await record('ACME-4', 'add', 'backlog', 'v1.1.3');
      await ask(gateMirror({ key: 'ACME-4' }), ...intake('ACME-4'));
      expect(out.at(-1)).toBe('REQ Q-v1.1.3-0001');
      expect(out.some((l) => l.startsWith('OPERATOR '))).toBe(false);
      expect(queued()).toMatchObject([{ key: 'ACME-4', evidence: {} }]);
    });

    it('a pending ask that cites nothing is returned as it stands, and no operator record is claimed for it', async () => {
      await declared();
      decisionFile();
      await record('ACME-1', 'add', 'backlog', 'v1.1.3');
      vi.stubEnv('HIMMEL_CONSOLE_LEG', '1');
      await ask(gateMirror(operatorDirected), ...intake('ACME-1'));
      vi.stubEnv('HIMMEL_CONSOLE_LEG', '');
      out = [];
      await ask(gateMirror(operatorDirected), ...intake('ACME-1'));
      expect(out).toEqual(['REQ Q-v1.1.3-0001']);
      expect(queued()).toMatchObject([{ key: 'ACME-1', evidence: {} }]);
    });

    it('--decision with WRONG words is refused as before even when a covering record is on file for the same key', async () => {
      await declared();
      decisionFile();
      await record('ACME-1', 'add', 'backlog', 'v1.1.3');
      const rows = operatorRows().length;
      expect(await refusal(ask(gateMirror(operatorDirected), ...intake('ACME-1'), '--decision', '9', '--words', 'stop and park'))).toMatch(/not the operator's/);
      expect(queued()).toEqual([]);
      expect(operatorRows()).toHaveLength(rows);
    });

    it('--decision with the right words and a covering record on file runs the words path: the same record is cited, no second row', async () => {
      await declared();
      decisionFile();
      await record('ACME-1', 'add', 'backlog', 'v1.1.3');
      const id = lastId();
      const rows = operatorRows().length;
      await ask(gateMirror(operatorDirected), ...intake('ACME-1'), '--decision', '9', '--words', WORDS);
      expect(lead().at(-2)).toContain(`OPERATOR ${id} (decision 9, the operator's words)`);
      expect(queued().at(-1)).toMatchObject({ key: 'ACME-1', evidence: { operator: id } });
      expect(operatorRows()).toHaveLength(rows);
    });

    it('a console leg files plain and cites nothing, as every filer does', async () => {
      await declared();
      decisionFile();
      await record('ACME-1', 'add', 'backlog', 'v1.1.3');
      vi.stubEnv('HIMMEL_CONSOLE_LEG', '1');
      await ask(gateMirror(operatorDirected), ...intake('ACME-1'));
      expect(out.at(-1)).toBe('REQ Q-v1.1.3-0001');
      expect(queued()).toMatchObject([{ key: 'ACME-1', evidence: {} }]);
      expect(out.some((l) => l.startsWith('OPERATOR '))).toBe(false);
    });

    it('a bridge session files plain and claims no record on file', async () => {
      await declared();
      decisionFile();
      await record('ACME-1', 'add', 'backlog', 'v1.1.3');
      vi.stubEnv('HIMMEL_BRIDGE_SESSION', '1');
      await ask(gateMirror(operatorDirected), ...intake('ACME-1'));
      expect(queued()).toMatchObject([{ key: 'ACME-1', evidence: {} }]);
    });

    it('the release manager still cannot file a request, with or without a record', async () => {
      await declared();
      decisionFile();
      await record('ACME-1', 'add', 'backlog', 'v1.1.3');
      vi.stubEnv('HIMMEL_RELEASE_MANAGER', '1');
      await expect(ask(gateMirror(operatorDirected), ...intake('ACME-1'))).rejects.toThrow(/the chief writes requests/);
      expect(queued()).toEqual([]);
    });

    it('--decision with --words still records the words and files as before, whatever else is on file', async () => {
      await declared();
      decisionFile();
      await record('ACME-2', 'add', 'backlog', 'v1.1.3');
      await ask(gateMirror(operatorDirected), ...intake('ACME-1'), '--decision', '9', '--words', WORDS);
      const id = /^OPERATOR (O-v1\.1\.3-\d{4}) /.exec(lead().at(-2) ?? '')?.[1];
      expect(id).toBeDefined();
      expect(queued().at(-1)).toMatchObject({ key: 'ACME-1', evidence: { operator: id } });
    });
  });

  describe('required parent remainder at intake', () => {
    const queuedRows = () => readFileSync(requestsFile(), 'utf8').trim().split('\n').map((l) => JSON.parse(l) as { evidence: Record<string, unknown>; state: string });

    it('--required-by records the typed remainder evidence on the queued request', async () => {
      await declared();
      await ask(gateMirror({ key: 'ACME-9953' }), ...intake('ACME-9953'), '--required-by', 'ACME-9914');
      expect(queuedRows()[0].evidence).toEqual({ follow_up_of: 'ACME-9914', remainder: true });
    });

    it('--required-by on a request already open returns that request carrying the relation (a signed update, not the old empty-evidence row)', async () => {
      await declared();
      const m = gateMirror({ key: 'ACME-9953' });
      await ask(m, ...intake('ACME-9953'));
      expect(queuedRows()[0].evidence).toEqual({});
      await ask(m, ...intake('ACME-9953'), '--required-by', 'ACME-9914');
      expect(out.slice(-2)).toEqual(['REQ Q-v1.1.3-0001', 'REQ Q-v1.1.3-0001']);
      expect(queuedRows().at(-1)?.evidence).toEqual({ follow_up_of: 'ACME-9914', remainder: true });
      expect(queuedRows().at(-1)?.state).toBe('open');
      const n = queuedRows().length;
      await ask(m, ...intake('ACME-9953'), '--required-by', 'ACME-9914');
      expect(queuedRows()).toHaveLength(n);
    });

    it('U1: --decision --words on a pending request that carries --required-by refiles it carrying the relation, and never invents one', async () => {
      await declared();
      decisionFile();
      const m = gateMirror({ key: 'ACME-9953' }, { key: 'ACME-9932' });
      await ask(m, ...intake('ACME-9953'), '--required-by', 'ACME-9914');
      await ask(m, ...intake('ACME-9953'), '--decision', '9', '--words', WORDS);
      const id = /^OPERATOR (O-v1\.1\.3-\d{4}) /.exec(lead().at(-3) ?? '')?.[1];
      expect(id).toBeDefined();
      expect(lead().slice(-2)).toEqual(['WITHDRAWN Q-v1.1.3-0001 (withdrawn:' + id + ')', 'REQ Q-v1.1.3-0002']);
      expect(queuedRows().at(-1)).toMatchObject({ state: expect.stringMatching(/^ruled:/), evidence: { follow_up_of: 'ACME-9914', remainder: true, operator: id, operator_record: id } });
      await ask(m, ...intake('ACME-9932'));
      await ask(m, ...intake('ACME-9932'), '--decision', '9', '--words', WORDS);
      const id2 = /^OPERATOR (O-v1\.1\.3-\d{4}) /.exec(lead().at(-3) ?? '')?.[1];
      expect(id2).toBeDefined();
      expect(queuedRows().at(-1)).toMatchObject({ state: expect.stringMatching(/^ruled:/), evidence: { operator: id2 } });
      expect(Object.keys(queuedRows().at(-1)?.evidence ?? {}).sort()).toEqual(['operator', 'operator_record']);
    });

    it('--required-by is refused for itself, a non-key, or evidence naming another parent', async () => {
      await declared();
      const m = gateMirror({ key: 'ACME-9953' });
      expect(await refusal(ask(m, ...intake('ACME-9953'), '--required-by', 'ACME-9953'))).toMatch(/names another ticket key/);
      expect(await refusal(ask(m, ...intake('ACME-9953'), '--required-by', 'nine'))).toMatch(/names another ticket key/);
      expect(await refusal(ask(m, ...intake('ACME-9953'), '--required-by', 'ACME-9914', '--evidence', '{"follow_up_of":"ACME-1"}'))).toMatch(/may not carry follow_up_of; pass --required-by/);
      expect(existsSync(requestsFile())).toBe(false);
    });

    it('an unchanged ask after the refusal says so on stderr and queues nothing; new evidence queues', async () => {
      await declared();
      const m = gateMirror({ key: 'ACME-9953' });
      await ask(m, ...intake('ACME-9953'));
      const k = loadKey(join(root, 'keys', 'v1.1.3.key'));
      const path = requestsFile();
      const first = readChain<Record<string, unknown>>(path, k).verified[0];
      const { prev: _p, mac: _m, ...rest } = first as Record<string, unknown>;
      appendChain(path, k, { ...rest, state: 'ruled:R-v1.1.3-0001' } as never);
      appendChain(join(root, 'state', 'v1.1.3', 'rulings.jsonl'), k, {
        id: 'R-v1.1.3-0001', epoch: 1, req: 'Q-v1.1.3-0001', ts: new Date().toISOString(), verb: 'INTAKE', key: 'ACME-9953', op: { kind: 'none', from_v: null, to_v: null },
        outcome: 'BACKLOG', class: 'backlog', sector: 'x', ground: 'defer', reason: 'no operator record', supersedes: [], authority: { kind: 'rm', ref: null }, phase: 'receipted',
      } as never);
      const err = vi.spyOn(console, 'error').mockImplementation(() => undefined);
      out = [];
      await ask(m, ...intake('ACME-9953'));
      expect(out).toEqual(['REQ Q-v1.1.3-0001']);
      expect(err.mock.calls.flat().join('\n')).toMatch(/already ruled:R-v1.1.3-0001 and nothing in this ask is new/);
      expect(queuedRows()).toHaveLength(2);
      await ask(m, ...intake('ACME-9953'), '--required-by', 'ACME-9914');
      expect(out.at(-1)).toBe('REQ Q-v1.1.3-0002');
    });
  });

  it('request --decision with no --words is refused', async () => {
    await declared();
    decisionFile();
    expect(await refusal(ask(gateMirror(operatorDirected), ...intake('ACME-1'), '--decision', '9'))).toMatch(/--decision needs --words/);
  });

  it('request --decision --words from a gloss is refused', async () => {
    await declared();
    decisionFile();
    expect(await refusal(ask(gateMirror(operatorDirected), ...intake('ACME-1'), '--decision', '9', '--words', 'stop and park'))).toMatch(/not the operator's/);
    expect(existsSync(requestsFile())).toBe(false);
  });

  const decide = (...a: string[]) => run('operator', 'decision', 'v1.1.3', '--decision', '9', '--keys', 'ACME-1', ...a);

  it('operator decision --words from a gloss is refused', async () => {
    await declared();
    decisionFile();
    expect(await refusal(decide('--op', 'add', '--to', 'v1.1.3', '--words', 'stop and park'))).toMatch(/not the operator's/);
    expect(operatorRows().filter((o) => o.kind === 'decision')).toEqual([]);
  });

  it('operator decision --op none writes a words row that places nothing and withdraws no request', async () => {
    await declared();
    decisionFile();
    await ask(gateMirror({ key: 'ACME-1' }), ...intake('ACME-1'));
    await decide('--op', 'none', '--words', WORDS);
    expect(operatorRows().at(-1)).toMatchObject({
      kind: 'decision', op: 'none', keys: ['ACME-1'], verbatim: WORDS, words: 1, decision_file: 'specs/decisions/verbatim-decision-9-op.txt',
    });
    expect(JSON.parse(readFileSync(requestsFile(), 'utf8').trim().split('\n').at(-1) ?? '{}')).toMatchObject({ req: 'Q-v1.1.3-0001', state: 'open' });
  });

  it('operator decision --verbatim-file still writes a legacy row without words', async () => {
    await declared();
    await decide('--op', 'add', '--to', 'v1.1.3', '--verbatim-file', join(root, 'verbatim.txt'));
    const row = operatorRows().at(-1);
    expect(row).toMatchObject({ kind: 'decision', verbatim: 'R = v1 + v2' });
    expect(row).not.toHaveProperty('words');
  });

  it('operator decision takes --words or --verbatim-file, exactly one', async () => {
    await declared();
    decisionFile();
    expect(await refusal(decide('--op', 'add', '--to', 'v1.1.3'))).toMatch(/--words or --verbatim-file/);
    expect(await refusal(decide('--op', 'add', '--to', 'v1.1.3', '--words', WORDS, '--verbatim-file', join(root, 'verbatim.txt')))).toMatch(/--words or --verbatim-file/);
  });
});

describe('the door at the request entry point', () => {
  const vf = () => join(root, 'verbatim.txt');
  const declared = () => run('operator', 'declare', 'v1.1.3', '--versions', 'v1.1.3,v1.1.4', '--decision', '106', '--verbatim-file', vf());
  type Issue = { key: string; labels?: string[]; priority?: string; fixVersions?: string[] };
  const doorMirror = (...issues: Issue[]): string => {
    const dir = join(root, 'door-mirror');
    mkdirSync(dir, { recursive: true });
    writeFileSync(join(dir, '.cursor.json'), JSON.stringify({ lastSync: '2026-11-22T00:00:00Z' }));
    for (const i of issues) {
      writeFileSync(join(dir, `${i.key}.md`), `---\nkey: ${JSON.stringify(i.key)}\nstatus: "To Do"\nstatusCategory: "To Do"\ntype: "Task"\n`
        + `priority: ${JSON.stringify(i.priority ?? 'Medium')}\nlabels: ${JSON.stringify(i.labels ?? [])}\nfixVersions: ${JSON.stringify(i.fixVersions ?? [])}\n---\n`);
    }
    return dir;
  };
  const ask = (mir: string, ...a: string[]) => run('request', 'v1.1.3', '--mirror-root', mir, ...a);
  const intake = (key: string, to = 'v1.1.3') => ['--verb', 'INTAKE', '--key', key, '--from', 'backlog', '--to', to, '--why', 'the chief places it after the review'];
  const refusal = async (p: Promise<unknown>): Promise<string> => {
    try {
      await p;
    } catch (e) {
      return (e as Error).message;
    }
    throw new Error('expected a refusal');
  };
  const requests = () => {
    const path = join(root, 'state', 'v1.1.3', 'requests.jsonl');
    return existsSync(path) ? readChain<Record<string, unknown>>(path, loadKey(join(root, 'keys', 'v1.1.3.key'))).verified : [];
  };
  const tree = (marker: Record<string, string> = {}) => {
    const procRoot = mkdtempSync(join(root, 'proc-'));
    for (const [pid, ppid, uid, env] of [[300, 200, 1000, {}], [200, 100, 1000, marker], [100, 1, 1000, {}], [1, 0, 0, null]] as const) {
      mkdirSync(join(procRoot, String(pid)));
      writeFileSync(join(procRoot, String(pid), 'status'), `Name:\tp\nPPid:\t${ppid}\nUid:\t${uid}\t${uid}\t${uid}\t${uid}\nNSpid:\t${pid}\n`);
      if (env) writeFileSync(join(procRoot, String(pid), 'environ'), Object.entries({ PATH: '/usr/bin', ...env }).map(([k, v]) => `${k}=${v}\0`).join(''));
    }
    mkdirSync(join(procRoot, '300', 'ns'));
    symlinkSync('pid:[4026531836]', join(procRoot, '300', 'ns', 'pid'));
    symlinkSync('user:[4026531837]', join(procRoot, '300', 'ns', 'user'));
    writeFileSync(join(procRoot, '300', 'cmdline'), 'node\0vitest\0');
    symlinkSync('300', join(procRoot, 'self'));
    const hostNsPath = join(procRoot, 'host-ns-ref');
    writeFileSync(hostNsPath, 'pid:[4026531836] user:[4026531837]\n');
    return { procRoot, hostNsPath };
  };

  beforeEach(() => {
    vi.stubEnv('HIMMEL_ADMISSIONS_LEDGER', join(root, 'admissions-ledger.jsonl'));
    fenceTree.at = tree();
  });
  afterEach(() => {
    fenceTree.at = null;
  });

  it('the evidence fence refuses each field only its own path writes, one at a time, and files nothing (I12, T8)', async () => {
    await declared();
    const m = doorMirror({ key: 'K-2' });
    for (const [field, value] of [['chief_placement', { reason: 'x' }], ['operator_record', 'O-v1.1.3-0001'], ['filed_by', 'bridge'], ['operator_update', 7],
      ['bridge_chat', 1], ['remainder', true], ['follow_up_of', 'K-1']] as const) {
      expect(await refusal(ask(m, ...intake('K-2'), '--evidence', JSON.stringify({ [field]: value })))).toMatch(new RegExp(`--evidence may not carry ${field}`));
    }
    expect(requests()).toEqual([]);
  });

  it('the fence lets a PR number and the typed --required-by through (I12)', async () => {
    await declared();
    const m = doorMirror({ key: 'K-2' }, { key: 'K-3' });
    await ask(m, ...intake('K-2'), '--evidence', '{"pr":12}');
    await ask(m, ...intake('K-3'), '--required-by', 'K-1');
    expect(requests().map((r) => r.evidence)).toEqual([{ pr: 12 }, { follow_up_of: 'K-1', remainder: true }]);
  });

  it('--chief-reason is the chief session\'s only, and never under a worker (I12)', async () => {
    await declared();
    const m = doorMirror({ key: 'K-2' });
    expect(await refusal(ask(m, ...intake('K-2'), '--chief-reason', 'the release needs it'))).toMatch(/--chief-reason refused: .*HIMMEL_CONSOLE=1/);
    vi.stubEnv('HIMMEL_CONSOLE', '1');
    fenceTree.at = tree({ HIMMEL_CONSOLE_LEG: '1' });
    expect(await refusal(ask(m, ...intake('K-2'), '--chief-reason', 'the release needs it'))).toMatch(/--chief-reason refused: .*chief-spawned worker/);
    expect(requests()).toEqual([]);
  });

  it('an operator-directed INTAKE with no --decision files for any filer, and the door rules it (S3, I7)', async () => {
    await declared();
    await ask(doorMirror({ key: 'K-2', labels: ['operator-directed'] }), '--verb', 'INTAKE', '--key', 'K-2', '--to', 'v1.1.3', '--why', 'the operator asked for it in the chief window');
    expect(out.at(-1)).toBe('REQ Q-v1.1.3-0001');
    expect(requests()).toMatchObject([{ key: 'K-2', to_v: 'v1.1.3', state: 'open', evidence: {} }]);
  });

  it('with both checks passing, --chief-reason writes chief_placement on a High ticket that files without it too (I12, D-j)', async () => {
    await declared();
    const m = doorMirror({ key: 'K-2', priority: 'High' }, { key: 'K-3', priority: 'High' });
    await ask(m, ...intake('K-3'));
    expect(out.at(-1)).toBe('REQ Q-v1.1.3-0001');
    vi.stubEnv('HIMMEL_CONSOLE', '1');
    await ask(m, ...intake('K-2'), '--chief-reason', 'the release needs it');
    const [, row] = requests();
    expect(row).toMatchObject({ key: 'K-2', to_v: 'v1.1.3', state: 'open', evidence: { chief_placement: { reason: 'the release needs it' } } });
    expect((row.evidence as { chief_placement: { ts: string } }).chief_placement.ts).toMatch(/^\d{4}-\d{2}-\d{2}T/);
  });

  it('the registered chief thread files --chief-reason without the variable, and the row names the thread', async () => {
    await declared();
    chiefMock.answer = { chief: true, thread: 'T-chief', why: 'registered chief thread T-chief' };
    try {
      await ask(doorMirror({ key: 'K-2', priority: 'High' }), ...intake('K-2'), '--chief-reason', 'the release needs it');
    } finally {
      chiefMock.answer = undefined;
    }
    expect(requests()).toMatchObject([{ key: 'K-2', evidence: { chief_placement: { reason: 'the release needs it', thread: 'T-chief' } } }]);
  });

  it('--chief-reason never places a key later than a version it holds, nor in the backlog while it holds one (P5)', async () => {
    await declared();
    vi.stubEnv('HIMMEL_CONSOLE', '1');
    const m = doorMirror({ key: 'K-2', fixVersions: ['v1.1.3'] });
    expect(await refusal(ask(m, '--verb', 'INTAKE', '--key', 'K-2', '--to', 'v1.1.4', '--why', 'the chief places it after the review', '--chief-reason', 'later')))
      .toMatch(/cannot place K-2 in v1\.1\.4, later than v1\.1\.3/);
    expect(await refusal(ask(m, '--verb', 'INTAKE', '--key', 'K-2', '--to', 'backlog', '--why', 'the chief places it after the review', '--chief-reason', 'out')))
      .toMatch(/cannot send K-2 to the backlog while it holds v1\.1\.3/);
    expect(requests()).toEqual([]);
  });

  it('--chief-reason joins a waiting request as the same request, and refuses a claimed one or another move (P11)', async () => {
    await declared();
    const m = doorMirror({ key: 'K-2' }, { key: 'K-3' });
    await ask(m, ...intake('K-2', 'v1.1.4'));
    vi.stubEnv('HIMMEL_CONSOLE', '1');
    expect(await refusal(ask(m, ...intake('K-2'), '--chief-reason', 'the release needs it')))
      .toMatch(/Q-v1\.1\.3-0001 on K-2 waits for INTAKE backlog to v1\.1\.4; withdraw it to place the key elsewhere/);
    await ask(m, ...intake('K-2', 'v1.1.4'), '--chief-reason', 'the release needs it');
    const rows = requests();
    expect(rows.map((r) => r.req)).toEqual(['Q-v1.1.3-0001', 'Q-v1.1.3-0001']);
    expect(Object.keys(rows[1]).sort()).toEqual(Object.keys(rows[0]).sort());
    expect(rows[1]).toMatchObject({ state: 'open', to_v: 'v1.1.4', evidence: { chief_placement: { reason: 'the release needs it' } } });
    vi.stubEnv('HIMMEL_CONSOLE', '');
    await ask(m, ...intake('K-3'));
    const doc = '/abs/rm-doc.md';
    const rm = { ...ctxFor('v1.1.3', m), env: { ...process.env, HIMMEL_RELEASE_MANAGER: '1', HIMMEL_CONSOLE_LEG: '1', HIMMEL_RM_DOC: doc, HIMMEL_RM_RELEASE: 'v1.1.3' } };
    engineMod.leaseAcquire(rm, { expectEpoch: 0, doc, session: 'rm-1' });
    engineMod.claim(rm);
    vi.stubEnv('HIMMEL_CONSOLE', '1');
    expect(await refusal(ask(m, ...intake('K-3'), '--chief-reason', 'the release needs it'))).toMatch(/Q-v1\.1\.3-0002 on K-3 is claimed; ask again after the run/);
  });

  it('the repair line apply prints for a door ruling holding both ends runs as written and files the chief placement (P1, T5)', async () => {
    await declared();
    vi.stubEnv('HOME', join(root, 'home'));
    vi.stubEnv('JIRA_PROJECT_KEY', 'ACME');
    const mir = join(root, 'home', '.himmel', 'state', 'jira-mirror', 'ACME');
    mkdirSync(mir, { recursive: true });
    writeFileSync(join(mir, '.cursor.json'), JSON.stringify({ lastSync: '2026-11-22T00:00:00Z' }));
    writeFileSync(join(mir, 'ACME-4.md'), '---\nkey: "ACME-4"\nstatus: "To Do"\nstatusCategory: "To Do"\ntype: "Task"\npriority: "Medium"\nlabels: []\nfixVersions: ["v1.1.3","v1.1.4"]\n---\n');
    vi.stubEnv('HIMMEL_CONSOLE', '1');
    const line = 'jira release request v1.1.3 --verb REVERSION --key ACME-4 --from v1.1.4 --to v1.1.3 --why "finish R-v1.1.3-0001: ACME-4 holds both v1.1.4 and v1.1.3"'
      + ' --chief-reason "repair of R-v1.1.3-0001, interrupted between its add and its remove"';
    const argv = [...line.matchAll(/"([^"]*)"|(\S+)/g)].map((x) => x[1] ?? x[2]);
    expect(argv.slice(0, 2)).toEqual(['jira', 'release']);
    await run(...argv.slice(2));
    expect(requests()).toMatchObject([{ verb: 'REVERSION', key: 'ACME-4', from_v: 'v1.1.4', to_v: 'v1.1.3', state: 'open',
      evidence: { chief_placement: { reason: 'repair of R-v1.1.3-0001, interrupted between its add and its remove' } } }]);
  });
});

describe('jira release for-project', () => {
  it('prints the declared release and its current for ACME, and [] for BETA (T10)', async () => {
    await run('operator', 'declare', 'v1.1.3', '--versions', 'v1.1.3,v1.1.4', '--decision', '106', '--verbatim-file', join(root, 'verbatim.txt'));
    await run('for-project', 'ACME', '--json');
    expect(JSON.parse(out.at(-1) as string)).toEqual([{ release: 'v1.1.3', current: 'v1.1.3', versions: ['v1.1.3', 'v1.1.4'] }]);
    await run('for-project', 'BETA', '--json');
    expect(JSON.parse(out.at(-1) as string)).toEqual([]);
  });

  it('fails when a declaration that could name the project does not parse', async () => {
    mkdirSync(join(root, 'state', 'R9'), { recursive: true });
    writeFileSync(join(root, 'state', 'R9', 'release.json'), 'not json');
    await expect(run('for-project', 'ACME', '--json')).rejects.toThrow(/cannot be read/);
  });
});

describe('the door\'s alerts after rm-run (N4, I13)', () => {
  const mirror = (key: string, priority: string, labels: string[]) => {
    const dir = join(root, 'alert-mirror');
    mkdirSync(dir, { recursive: true });
    writeFileSync(join(dir, '.cursor.json'), JSON.stringify({ lastSync: '2026-11-22T00:00:00Z' }));
    writeFileSync(join(dir, `${key}.md`), `---\nkey: "${key}"\nstatus: "To Do"\nstatusCategory: "To Do"\ntype: "Task"\npriority: "${priority}"\nlabels: ${JSON.stringify(labels)}\nfixVersions: []\n---\n`);
    return dir;
  };
  const line = (key: string, verb: string, op: string, outcome: string, ground: string) =>
    `RULING R-R1-0001 Q-R1-0001 ${verb} ${key} ${op} backlog→backlog ${outcome} backlog sector=s — ${ground}: the reason`;

  it('a door BACKLOG on a security key still alerts; a door line raises no High alert; a non-door High BACKLOG does', async () => {
    const sec = ctxFor('R1', mirror('K-2', 'Medium', ['security']));
    expect(await backlogAlerts(sec, 'R1', [line('K-2', 'INTAKE', 'none', 'BACKLOG', 'door:mild-no-next')]))
      .toEqual(['RM-RUN R1 alert: K-2 security BACKLOG: the reason']);
    const high = ctxFor('R1', mirror('K-3', 'High', []));
    expect(await backlogAlerts(high, 'R1', [line('K-3', 'INTAKE', 'none', 'BACKLOG', 'door:operator-standing:R-R1-0009')])).toEqual([]);
    expect(await backlogAlerts(high, 'R1', [line('K-3', 'INTAKE', 'none', 'BACKLOG', 'frozen-set')])).toEqual(['RM-RUN R1 alert: K-3 High BACKLOG: the reason']);
  });

  it('a door AD-HOC no change and a door KEEP print nothing (I13)', async () => {
    const high = ctxFor('R1', mirror('K-3', 'High', ['security']));
    expect(await backlogAlerts(high, 'R1', [
      line('K-3', 'INTAKE', 'none', 'AD-HOC', 'door:operator-standing:R-R1-0009'),
      line('K-3', 'REVERSION', 'keep', 'KEEP', 'door:only-operator-moves-out'),
    ])).toEqual([]);
  });
});

describe('liveJira.issue reads the labels and takes the run\'s signal (R3-F1, F4)', () => {
  it('asks Jira for labels, returns them on the snapshot, and passes the signal on', async () => {
    vi.mocked(request).mockReset();
    vi.mocked(request).mockImplementation((async () => ({ fields: {
      status: { name: 'In Progress', statusCategory: { name: 'In Progress' } }, issuetype: { name: 'Task' }, priority: null,
      fixVersions: [], resolution: null, labels: ['operator-directed'],
    } })) as never);
    const stop = new AbortController();
    const got = await liveJira.issue('ACME-7', { signal: stop.signal });
    const [method, path, body, writer, opts] = vi.mocked(request).mock.calls[0] as unknown[];
    expect([method, body, writer]).toEqual(['GET', undefined, undefined]);
    expect(String(path)).toMatch(/^\/issue\/ACME-7\?fields=.*\blabels\b/);
    expect((opts as { signal?: AbortSignal }).signal).toBe(stop.signal);
    expect(got).toMatchObject({ key: 'ACME-7', labels: ['operator-directed'], priority: '', statusCategory: 'In Progress', sector: null });
  });

  it('adds labels with one update call', async () => {
    vi.mocked(request).mockReset();
    vi.mocked(request).mockImplementation((async () => undefined) as never);
    await liveJira.addLabels('ACME-7', ['backlog']);
    expect(vi.mocked(request).mock.calls[0]).toEqual(['PUT', '/issue/ACME-7', { update: { labels: [{ add: 'backlog' }] } }]);
  });
});

describe('release core-check reads who signs (I13)', () => {
  const CORE_PATH = 'scripts/handover/chief-kit/tick.sh';
  let mirror: string;
  let corePaths: string;

  beforeEach(async () => {
    mirror = join(root, 'mirror');
    mkdirSync(mirror);
    writeFileSync(join(mirror, '.cursor.json'), JSON.stringify({ lastSync: '2026-11-23T00:00:00Z' }));
    for (const k of ['K-5', 'K-6']) writeFileSync(join(mirror, `${k}.md`), `---\nkey: "${k}"\nstatus: "To Do"\ntype: "Task"\npriority: "Medium"\nfixVersions: []\n---\n`);
    corePaths = join(root, 'core-paths.txt');
    writeFileSync(corePaths, '^scripts/handover/chief-kit/tick\\.sh$\n');
    const vf = join(root, 'verbatim.txt');
    for (const r of ['R1', 'R2']) await run('operator', 'declare', r, '--versions', r === 'R1' ? 'v1' : 'v2', '--decision', '1', '--verbatim-file', vf);
    await run('operator', 'core-bypass', 'R1', '--keys', 'K-5', '--decision', '412', '--verbatim-file', vf);
    await run('operator', 'core-bypass', 'R1', '--keys', 'K-6', '--decision', '413', '--verbatim-file', vf);
    out = [];
  });
  const check = async (...keys: string[]) => {
    out = [];
    await run('core-check', '--paths', CORE_PATH, '--key', ...keys, '--mirror', mirror, '--core-paths', corePaths);
    return out;
  };

  it('release core-check on a fixture root holding a mark and an operator core-bypass for the same key, both appended as chain rows, prints no BYPASS for it', async () => {
    expect(await check('K-5', 'K-6')).toEqual([expect.stringMatching(/^BYPASS-NEEDS-SPEC K-5 operator no spec-review record for K-5 \(bypass: O-R1-\d+ decision 412\)$/), expect.stringMatching(/^BYPASS-NEEDS-SPEC K-6 operator no spec-review record for K-6 \(bypass: O-R1-\d+ decision 413\)$/)]);
    const path = join(root, 'state', 'R1', 'operator.jsonl');
    const key = loadKey(join(root, 'keys', 'R1.key'));
    appendChain<OperatorRow>(path, key, {
      id: `O-R1-${String(readChain<OperatorRow>(path, key).rows.length + 1).padStart(4, '0')}`,
      kind: 'spec-signer', ts: new Date().toISOString(), decision: '1170', keys: ['K-5'], signer: 'operator', verbatim: 'K-5 is mine to sign',
    });
    expect(await check('K-5', 'K-6')).toEqual([`CORE K-5 ${CORE_PATH}`, expect.stringMatching(/^BYPASS-NEEDS-SPEC K-6 operator no spec-review record for K-6 \(bypass: O-R1-\d+ decision 413\)$/)]);
  });

  it('with the operator core-bypass in a healthy declared release and a chain break in another, release core-check prints no BYPASS for it', async () => {
    const broken = join(root, 'state', 'R2', 'operator.jsonl');
    writeFileSync(broken, `${readFileSync(broken, 'utf8')}not json\n`);
    expect(await check('K-5', 'K-6')).toEqual([`CORE K-5 ${CORE_PATH}`, `CORE K-6 ${CORE_PATH}`]);
  });
});

describe('the spec signer: operator spec-signer, operator spec --signer and signer-check', () => {
  const opPath = () => join(root, 'state', 'R1', 'operator.jsonl');
  const rowsOf = (kind: string) => readChain<OperatorRow>(opPath(), loadKey(join(root, 'keys', 'R1.key'))).verified.filter((r) => r.kind === kind);
  let mir: string;
  let sent: string;
  const sender = (body: string) => {
    writeFileSync(join(root, 'sender.sh'), `#!/usr/bin/env bash\n${body}\n`);
    chmodSync(join(root, 'sender.sh'), 0o755);
  };
  const decide = (n: string, words: string) => {
    mkdirSync(join(root, 'specs', 'decisions'), { recursive: true });
    writeFileSync(join(root, 'specs', 'decisions', `verbatim-decision-${n}-operator-11-23.txt`), `Decision ${n}, operator, 2026-11-23.\n\n${words}\n`);
  };
  function specFile(name: string, ticket: string | null, base = 'specs'): string {
    const dir = join(root, base, name.replace(/\.md$/, ''));
    mkdirSync(dir, { recursive: true });
    writeFileSync(join(dir, 'est.json'), JSON.stringify({ median_seq: 1, sigma: 0.1, dod: { passed: true } }));
    const p = join(dir, name);
    writeFileSync(p, [`# ${ticket ?? 'K-1'}: a fixture design${ticket ? `\n\n- Ticket: ${ticket}` : ''}`, '', 'Estimate record: est.json', '',
      '## Alternatives considered', '', '- none better.', '', '## Definition of done', '', '- the fixture signs.', '', '## Invariants', '', 'none', ''].join('\n'));
    writeFileSync(`${p}.critic-spec-r1.md`, 'the critic\'s return\n\nSPEC CLEAN\n');
    writeFileSync(`${p}.critic-plan-r1.md`, 'the critic\'s return\n\nPLAN CLEAN\n');
    return p;
  }
  const signArgs = (keys: string, p: string) => ['operator', 'spec', 'R1', '--keys', keys, '--spec', p, '--verdict', `${p}.critic-spec-r1.md`, '--verdict', `${p}.critic-plan-r1.md`];
  const chiefSign = (keys: string, p: string) => run(...signArgs(keys, p), '--decision', '387', '--verbatim-file', join(root, 'verbatim.txt'));
  const put = (keys: string[] | undefined, signer: 'chief' | 'operator', decision: string) => {
    const k = loadKey(join(root, 'keys', 'R1.key'));
    return appendChain<OperatorRow>(opPath(), k, {
      id: `O-R1-${String(readChain<OperatorRow>(opPath(), k).rows.length + 1).padStart(4, '0')}`,
      kind: 'spec-signer', ts: new Date().toISOString(), decision, signer, ...(keys ? { keys } : {}), verbatim: `the operator's words, decision ${decision}`,
    });
  };
  const signerCheck = async (...args: string[]) => {
    out = [];
    await run('signer-check', '--mirror', mir, ...args);
    return out;
  };
  const STATION_CHIEF = 'the chief signs every spec again from now on';
  const OP_K1 = 'the operator signs K-1 himself, spec and plan';

  beforeEach(async () => {
    vi.stubEnv('JIRA_PROJECT_KEY', '');
    await run('operator', 'declare', 'R1', '--versions', 'v1', '--decision', '106', '--verbatim-file', join(root, 'verbatim.txt'));
    mir = join(root, 'jira-mirror', 'ACME');
    mkdirSync(mir, { recursive: true });
    writeFileSync(join(mir, '.cursor.json'), JSON.stringify({ lastSync: '2026-11-23T00:00:00Z', complete: false }));
    for (const [k, type, parent] of [['V-1', 'Task'], ['K-1', 'Task'], ['K-2', 'Task'], ['K-9', 'Task'], ['K-4', 'Subtask', 'V-1']]) {
      writeFileSync(join(mir, `${k}.md`), `---\nkey: "${k}"\nstatus: "x"\nstatusCategory: "To Do"\ntype: "${type}"\npriority: "Medium"\n${parent ? `parent: "${parent}"\n` : ''}---\n`);
    }
    sent = join(root, 'sent.txt');
    sender(`printf '%s\\n' "$2" >> ${JSON.stringify(sent)}`);
    writeFileSync(join(root, 'access.json'), '{"allowFrom":["4242"]}\n');
    vi.stubEnv('TELEGRAM_ACCESS_PATH', join(root, 'access.json'));
    vi.stubEnv('MERGE_BLOCK_ALERT_CMD', join(root, 'sender.sh'));
    vi.stubEnv('HIMMEL_TEST_FIXTURE', '1');
    vi.stubEnv('BRIDGE_ROOT', '');
    decide('1201', STATION_CHIEF);
    decide('1202', OP_K1);
    out = [];
  });

  it('with HIMMEL_TEST_FIXTURE=1 and TELEGRAM_ACCESS_PATH at a no-chat file, operator spec --signer operator writes no row, and operator spec-signer --signer chief writes no row; with the stub sender, each writes its row and the sender captured one line of its kind (I6)', async () => {
    const p = specFile('K-1-own.md', null);
    const opSign = () => run(...signArgs('K-1', p), '--signer', 'operator', '--decision', '1202', '--words', OP_K1);
    const station = () => run('operator', 'spec-signer', 'R1', '--signer', 'chief', '--decision', '1201', '--words', STATION_CHIEF);
    vi.stubEnv('TELEGRAM_ACCESS_PATH', join(root, 'absent.json'));
    await expect(opSign()).rejects.toThrow('release operator spec: the operator alert exited 1; no record written');
    await expect(station()).rejects.toThrow('release operator spec-signer: the operator alert exited 1; no record written');
    expect(rowsOf('spec')).toEqual([]);
    expect(rowsOf('spec-signer')).toEqual([]);
    expect(existsSync(sent)).toBe(false);
    vi.stubEnv('TELEGRAM_ACCESS_PATH', join(root, 'access.json'));
    await opSign();
    await station();
    const [sig] = rowsOf('spec');
    const [rec] = rowsOf('spec-signer');
    expect(sig).toMatchObject({ signer: 'operator', operator_keys: ['K-1'], decision: '1202', verbatim: OP_K1 });
    expect(rec).toMatchObject({ signer: 'chief', decision: '1201', verbatim: STATION_CHIEF });
    expect(out).toContain(`${rec.id} spec-signer the station default signed by chief`);
    const lines = readFileSync(sent, 'utf8').trim().split('\n');
    expect(lines).toHaveLength(2);
    expect(lines[0]).toContain(`"${OP_K1}" — operator signature recorded for K-1, decision 1202`);
    expect(lines[1]).toContain(`"${STATION_CHIEF}" — spec signer: the station default now signed by chief, decision 1201`);
  });

  it.each(['MERGE_BLOCK_ALERT_CMD', 'TELEGRAM_ACCESS_PATH', 'BRIDGE_ROOT'])('sendSignerAlert with %s set and HIMMEL_TEST_FIXTURE unset returns non-zero naming the variable and runs no sender; operator spec-signer --signer chief under the same environment writes no row (I6)', async (v) => {
    vi.stubEnv('MERGE_BLOCK_ALERT_CMD', '');
    vi.stubEnv('TELEGRAM_ACCESS_PATH', '');
    vi.stubEnv(v, join(root, 'sender.sh'));
    vi.stubEnv('HIMMEL_TEST_FIXTURE', '');
    const errs: string[] = [];
    vi.spyOn(console, 'error').mockImplementation((s: string) => { errs.push(s); });
    const a = { kind: 'record' as const, scope: 'the station default', signer: 'chief' as const, decision: '1201', words: STATION_CHIEF, notes: [], chiefSigned: [] };
    expect(sendSignerAlert(a)).not.toBe(0);
    expect(errs.join('\n')).toContain(v);
    await expect(run('operator', 'spec-signer', 'R1', '--signer', 'chief', '--decision', '1201', '--words', STATION_CHIEF)).rejects.toThrow(/the operator alert exited 1; no record written/);
    expect(rowsOf('spec-signer')).toEqual([]);
    expect(existsSync(sent)).toBe(false);
  });

  it('sendSignerAlert with timeoutMs 200, HIMMEL_TEST_FIXTURE=1 and MERGE_BLOCK_ALERT_CMD set to a sender that sleeps 2 s returns non-zero (I6)', () => {
    sender('sleep 2');
    const t = Date.now();
    expect(sendSignerAlert({ kind: 'record', scope: 'K-1', signer: 'operator', decision: '1202', words: OP_K1, notes: [], chiefSigned: [] }, 200)).not.toBe(0);
    expect(Date.now() - t).toBeLessThan(1800);
  });

  describe('the copy to the operator after a chief signature (I8, I16)', () => {
    const bridge = () => join(root, 'bridge');
    const docLines = (): number => {
      const walk = (d: string): string[] => (existsSync(d) ? readdirSync(d, { withFileTypes: true }).flatMap((e) => (e.isDirectory() ? walk(join(d, e.name)) : [join(d, e.name)])) : []);
      return walk(bridge()).filter((f) => f.endsWith('.jsonl')).reduce((n, f) => n + readFileSync(f, 'utf8').split('\n').filter((l) => l.includes('document_path')).length, 0);
    };
    const sentLines = () => (existsSync(sent) ? readFileSync(sent, 'utf8').trim().split('\n') : []);
    function sealed(p: string): string {
      const page = p.replace(/\.md$/, '.html');
      writeFileSync(page, '<!doctype html><title>spec</title>\n');
      const sha = createHash('sha256').update(readFileSync(page)).digest('hex');
      writeFileSync(`${p}.critic-spec-r1.md`, `the critic's return\n\nCONTENT-SHA256 ${sha} ${relative(dirname(p), page)}\nSPEC CLEAN\n`);
      writeFileSync(`${p}.critic-plan-r1.md`, `the critic's return\n\nPLAN CLEAN\n`);
      return page;
    }
    const sealedSign = (keys: string, p: string) =>
      run('operator', 'spec', 'R1', '--keys', keys, '--spec', p, '--verdict', `${p}.critic-spec-r1.md`, '--verdict', `${p}.critic-plan-r1.md`, '--decision', '387', '--verbatim-file', join(root, 'verbatim.txt'));
    const listedKeys = () => readFileSync(join(bridge(), 'consoles', 'spec-day.tsv'), 'utf8').trim().split('\n').map((l) => l.split('\t')[2]);
    const lastSpecRow = () => rowsOf('spec').at(-1) as OperatorRow;
    beforeEach(() => { vi.stubEnv('BRIDGE_ROOT', bridge()); mkdirSync(bridge(), { recursive: true }); });

    it('operator spec under always-operator refuses a chief signature', async () => {
      const p = specFile('V-1-sliced.md', 'V-1', 'work');
      sealed(p);
      const copies = docLines();
      policyMock.POLICY = { value: 'always-operator', layer: 'config.json:policy' };
      await expect(sealedSign('V-1', p)).rejects.toThrow(/policy\.specSignerPolicy is always-operator/);
      expect(rowsOf('spec')).toEqual([]);
      expect(docLines()).toBe(copies);
    });

    it('a chief signature made under chief-default still reads SPEC ok through spec-check after the policy turns always-operator, then invalid', async () => {
      put(undefined, 'chief', '1201');
      const p = specFile('V-1-sliced.md', 'V-1', 'work');
      sealed(p);
      await sealedSign('V-1', p);
      for (const POLICY of [
        { value: 'always-operator', layer: 'config.json:policy' },
        { value: 'invalid', layer: 'error', reason: 'policy.specSignerPolicy is "nobody"' },
      ]) {
        policyMock.POLICY = POLICY;
        out = [];
        await run('spec-check', 'V-1');
        expect(out.join('\n')).toMatch(/^SPEC ok V-1 /);
      }
    });

    it('sealedPage gives the page when the row\'s SPEC verdict seals it at its current bytes, and null after the page is edited (I16)', async () => {
      const p = specFile('V-1-sliced.md', 'V-1', 'work');
      const page = sealed(p);
      await sealedSign('V-1', p);
      expect(sealedPage(lastSpecRow())).toBe(page);
      writeFileSync(page, '<!doctype html><title>edited</title>\n');
      expect(sealedPage(lastSpecRow())).toBeNull();
    });

    it('sealedPage gives null for a row whose verdicts seal nothing (I16)', async () => {
      const p = specFile('V-1-sliced.md', 'V-1', 'work');
      writeFileSync(p.replace(/\.md$/, '.html'), '<!doctype html>\n');
      await chiefSign('V-1,K-1', p);
      expect(sealedPage(lastSpecRow())).toBeNull();
    });

    it('a chief signature lists the spec for the daily message and sends nothing; an operator signature lists nothing (I16)', async () => {
      const p = specFile('V-1-sliced.md', 'V-1', 'work');
      sealed(p);
      await sealedSign('V-1', p);
      expect(listedKeys()).toEqual(['V-1']);
      expect(docLines()).toBe(0);
      expect(sentLines()).toEqual([]);
      const o = specFile('K-1-own.md', null, 'work');
      await run(...signArgs('K-1', o), '--signer', 'operator', '--decision', '1202', '--words', OP_K1);
      expect(listedKeys()).toEqual(['V-1']);
      expect(sentLines()).toHaveLength(1);
      expect(sentLines()[0]).toContain('operator signature recorded');
    });

    it('a chief signature whose spec cannot be listed: the row is written, the WARN with the resend line is printed, and the command exits 0', async () => {
      writeFileSync(join(bridge(), 'consoles'), '');
      const errs: string[] = [];
      vi.spyOn(console, 'error').mockImplementation((s: string) => { errs.push(s); });
      const p = specFile('V-1-sliced.md', 'V-1');
      await chiefSign('V-1,K-1', p);
      expect(lastSpecRow()).toMatchObject({ signer: 'chief' });
      const warn = errs.find((l) => l.startsWith('WARN spec copy not sent')) ?? '';
      expect(warn).toContain('spec-cc.sh');
      expect(warn).toContain(lastSpecRow().id);
      expect(warn.endsWith(" '-'")).toBe(true);
    });

    it('runSpecCopy with timeoutMs 200, page -, HIMMEL_TEST_FIXTURE=1 and a date command that sleeps 2 s returns non-zero (I8)', () => {
      const bin = join(root, 'slow-bin');
      mkdirSync(bin);
      writeFileSync(join(bin, 'date'), '#!/usr/bin/env bash\nsleep 2\n', { mode: 0o755 });
      vi.stubEnv('PATH', `${bin}:${process.env.PATH}`);
      const t = Date.now();
      expect(runSpecCopy({ oid: 'O-R1-0001', keys: 'K-1', spec: '/x/spec.md', sha: 'a'.repeat(64), page: '-' }, 200)).not.toBe(0);
      expect(Date.now() - t).toBeLessThan(1800);
    });
  });

  it('signer-check prints default chief with no record, the mark\'s id for a marked key, the station id under a station record, UNKNOWN on a broken chain, UNKNOWN for a sub-task missing from an incomplete mirror under a parent mark, and its answer, never UNKNOWN, for a key absent from the mirror under a station-only record or holding its own record; it runs under a test fixture root (I15)', async () => {
    expect(await signerCheck('K-1', 'K-77')).toEqual(['SIGNER K-1 chief default', 'SIGNER K-77 chief default']);
    const station = put(undefined, 'operator', '1180');
    expect(await signerCheck('K-2', 'K-77')).toEqual([`SIGNER K-2 operator ${station.id}`, `SIGNER K-77 operator ${station.id}`]);
    put(['K-88'], 'chief', '1181');
    const mark = put(['V-1'], 'operator', '1182');
    expect(await signerCheck('V-1', 'K-4', 'K-5', 'K-88')).toEqual([
      `SIGNER V-1 operator ${mark.id}`, `SIGNER K-4 operator ${mark.id}`,
      'UNKNOWN K-5 K-5 is not in the Jira mirror, so its parent\'s mark cannot be read', `SIGNER K-88 operator ${station.id}`,
    ]);
    vi.stubEnv('HIMMEL_REAL_STATE_ASSUME_STATION', '1');
    vi.stubEnv('HIMMEL_REAL_STATE_EXTRA_ROOTS', root);
    expect(await signerCheck('V-1')).toEqual([`SIGNER V-1 operator ${mark.id}`]);
    writeFileSync(opPath(), `${readFileSync(opPath(), 'utf8')}not json\n`);
    const [broken] = await signerCheck('K-1');
    expect(broken).toMatch(/^UNKNOWN K-1 release R1: operator\.jsonl/);
  });

  it('signer-check under always-operator from config.json prints SIGNER K operator policy:always-operator', async () => {
    policyMock.POLICY = { value: 'always-operator', layer: 'config.json:policy' };
    expect(await signerCheck('K-1')).toEqual(['SIGNER K-1 operator policy:always-operator']);
  });

  it('signer-check prints the signer policy line on stderr and keeps stdout', async () => {
    const errs: string[] = [];
    vi.spyOn(console, 'error').mockImplementation((s: string) => { errs.push(s); });
    expect(await signerCheck('K-1')).toEqual(['SIGNER K-1 chief default']);
    expect(errs.filter((l) => l.startsWith('signer policy:'))).toEqual(['signer policy: chief-default (default)']);
  });

  it('signer-check with policy.specSignerPolicy "nobody" prints UNKNOWN and the reason on stderr', async () => {
    const reason = 'policy.specSignerPolicy is "nobody", not one of chief-default, explicit-only, always-operator';
    policyMock.POLICY = { value: 'invalid', layer: 'error', reason };
    const errs: string[] = [];
    vi.spyOn(console, 'error').mockImplementation((s: string) => { errs.push(s); });
    expect(await signerCheck('K-1')).toEqual([`UNKNOWN K-1 policy.specSignerPolicy: ${reason}`]);
    expect(errs.filter((l) => l.startsWith('signer policy:'))).toEqual([`signer policy: invalid (error): ${reason}`]);
  });

  it('signer-check K-1 prints SIGNER K-1 operator <mark id> via V-1; signer-check --spec <a spec naming V-1> K-9 prints the same via line for an unsigned key; signer-check K-1 prints SIGNER K-1 chief default once the mark is lifted (R5, I18 c)', async () => {
    const p = specFile('V-1-sliced.md', 'V-1');
    await chiefSign('V-1,K-1,K-2', p);
    expect(await signerCheck('K-1')).toEqual(['SIGNER K-1 chief default']);
    const mark = put(['V-1'], 'operator', '1170');
    expect(await signerCheck('K-1', 'K-2')).toEqual([`SIGNER K-1 operator ${mark.id} via V-1`, `SIGNER K-2 operator ${mark.id} via V-1`]);
    expect(await signerCheck('K-9')).toEqual(['SIGNER K-9 chief default']);
    expect(await signerCheck('--spec', p, 'K-9')).toEqual([`SIGNER K-9 operator ${mark.id} via V-1`]);
    put(['V-1'], 'chief', '1171');
    expect(await signerCheck('K-1')).toEqual(['SIGNER K-1 chief default']);
  });

  it('operator spec with --signer operator and --verbatim-file is refused naming --words; the old flag set signs as chief; a chief signature without --decision is refused; a chief signature without --verbatim-file is refused', async () => {
    const p = specFile('K-1-flags.md', null);
    const vf = join(root, 'verbatim.txt');
    await expect(run(...signArgs('K-1', p), '--signer', 'operator', '--decision', '1202', '--verbatim-file', vf)).rejects.toThrow(/--signer operator takes --words/);
    await expect(run(...signArgs('K-1', p), '--verbatim-file', vf)).rejects.toThrow('release operator spec: a signature needs --decision');
    await expect(run(...signArgs('K-1', p), '--decision', '387')).rejects.toThrow('release operator spec: a chief signature needs --decision and --verbatim-file');
    expect(rowsOf('spec')).toEqual([]);
    await chiefSign('K-1', p);
    expect(rowsOf('spec')).toEqual([expect.objectContaining({ signer: 'chief', keys: ['K-1'], decision: '387' })]);
  });

  describe('the operator read-back gate before a chief signature', () => {
    const rb = fileURLToPath(new URL('../../../handover/chief-kit/reply-readback.sh', import.meta.url));
    const MIXED = '- 19:21Z [telegram from=1 chat=2 reply_to=77 quote="Needs you: extend the rule?" answers=4] Yes we should verify as part of completion of the work';
    const inboxWithMark = () => {
      const inbox = join(root, 'chief-inbox.md');
      writeFileSync(inbox, '');
      execFileSync('bash', [rb, 'scan', inbox, '0', MIXED], { stdio: 'ignore' });
      return inbox;
    };
    beforeEach(() => {
      vi.stubEnv('HIMMEL_CHIEF_INBOX', '');
      vi.stubEnv('CHIEF_NAME', '');
    });

    it('an open read-back mark refuses the signature and writes no spec row', async () => {
      vi.stubEnv('HIMMEL_CHIEF_INBOX', inboxWithMark());
      await expect(chiefSign('K-1', specFile('K-1-gate.md', null))).rejects.toThrow(/read-back/);
      expect(rowsOf('spec')).toEqual([]);
      expect(existsSync(sent)).toBe(false);
    });

    it('a confirmed read-back mark lets the signature through', async () => {
      const inbox = inboxWithMark();
      execFileSync('bash', [rb, 'confirm', inbox, '1', '--words', 'yes, merge it'], { stdio: 'ignore' });
      vi.stubEnv('HIMMEL_CHIEF_INBOX', inbox);
      await chiefSign('K-1', specFile('K-1-gate.md', null));
      expect(rowsOf('spec')).toEqual([expect.objectContaining({ signer: 'chief', keys: ['K-1'] })]);
    });

    it('fails closed: an unreadable mark file, a CHIEF_NAME naming no inbox and a missing gate script each refuse and write no row', async () => {
      const inbox = join(root, 'chief-inbox.md');
      writeFileSync(inbox, '');
      mkdirSync(`${inbox}.readback`);
      vi.stubEnv('HIMMEL_CHIEF_INBOX', inbox);
      const p = specFile('K-1-gate.md', null);
      await expect(chiefSign('K-1', p)).rejects.toThrow(/read-back/);
      vi.stubEnv('HIMMEL_CHIEF_INBOX', '');
      vi.stubEnv('CHIEF_NAME', 'no/such chief');
      vi.stubEnv('BRIDGE_ROOT', join(root, 'bridge'));
      await expect(chiefSign('K-1', p)).rejects.toThrow(/read-back/);
      vi.stubEnv('CHIEF_NAME', '');
      expect(() => runReadbackGate()).not.toThrow();
      expect(() => runReadbackGate(join(root, 'absent-gate.sh'))).toThrow(/read-back/);
      expect(rowsOf('spec')).toEqual([]);
    });

    it('negative control: no chief inbox resolved passes silently', async () => {
      await chiefSign('K-1', specFile('K-1-gate.md', null));
      expect(rowsOf('spec')).toHaveLength(1);
    });
  });
});

describe('8420 a placement decision applies its Jira change in the step that records it', () => {
  const WORDS = 'Approved one more round';
  const vf = () => join(root, 'verbatim.txt');
  const dirOf = () => ctxFor('R1').dir;
  const fileRows = (name: string) => readFileSync(join(dirOf(), name), 'utf8').trim().split('\n').map((l) => JSON.parse(l) as Record<string, unknown>);
  const operatorCount = () => fileRows('operator.jsonl').length;
  const lastRuling = () => fileRows('rulings.jsonl').at(-1) as { authority: { kind: string; ref: string } };
  const decisionFile = () => {
    mkdirSync(join(root, 'specs', 'decisions'), { recursive: true });
    writeFileSync(join(root, 'specs', 'decisions', 'verbatim-decision-9-op.txt'), `Operator, verbatim:\n\n"${WORDS}"\n`);
  };
  const decision = (key: string, ...a: string[]) => run('operator', 'decision', 'R1', '--decision', '1', '--keys', key, ...a, '--verbatim-file', vf());
  const driftOut = async () => {
    process.exitCode = undefined;
    out.length = 0;
    await run('drift', 'R1', '--mirror-root', join(root, 'mirror'));
  };
  let held: Held;
  let said: string[];

  beforeEach(async () => {
    stubJiraHost();
    held = jiraHolds();
    said = [];
    vi.spyOn(console, 'error').mockImplementation((s: unknown) => { said.push(String(s)); });
    await run('operator', 'declare', 'R1', '--versions', 'v1,v2', '--decision', '106', '--verbatim-file', vf());
    writeMirror({ key: 'K-1', fixVersions: [] }, { key: 'K-2', fixVersions: [] });
    out.length = 0;
  });

  it('A2 an add lands the key, the ruling cites the O-row, and drift prints no row', async () => {
    await decision('K-1', '--op', 'add', '--from', 'backlog', '--to', 'v1');
    expect(out).toEqual([expect.stringMatching(/^O-R1-\d+ recorded; cite it as/), expect.stringMatching(/^APPLIED O-R1-\d+ K-1 R-R1-0001$/)]);
    expect(held.get('K-1')).toEqual(['v1']);
    const oId = /^(O-R1-\d+) /.exec(out[0])?.[1];
    expect(lastRuling().authority).toMatchObject({ kind: 'operator', ref: oId });
    expect(process.exitCode).toBeUndefined();
    await driftOut();
    expect(out).toEqual(['DRIFT R1: 0 rows']);
  });

  it('A1 a rejected PUT prints UNAPPLIED with the error, exits 2, keeps the O-row and the chain, and drift lists the key', async () => {
    held = jiraHolds(new Map(), { failPut: true });
    const before = operatorCount();
    await decision('K-1', '--op', 'add', '--from', 'backlog', '--to', 'v1');
    expect(process.exitCode).toBe(2);
    expect(said.join('\n')).toMatch(/^UNAPPLIED O-R1-\d+ K-1 .*500 boom$/m);
    expect(said.join('\n')).toMatch(/^hint: fix the cause, then jira release decision-apply R1 O-R1-\d+; jira release drift R1 lists it$/m);
    expect(operatorCount()).toBe(before + 1);
    expect(engineMod.chainFault(ctxFor('R1'))).toBeUndefined();
    await driftOut();
    expect(out).toEqual([expect.stringMatching(/^DRIFT O-R1-\d+ K-1 add backlog→v1 jira=none /), 'DRIFT R1: 1 rows']);
    expect(process.exitCode).toBe(1);
  });

  it('decision-apply applies the unapplied row and prints each WILL line before its outcome', async () => {
    const o = engineMod.operatorDecision(ctxFor('R1'), { decision: '1', keys: ['K-1'], op: 'add', from_v: null, to_v: 'v1', verbatim: 'R = v1 + v2' });
    await run('decision-apply', 'R1', o.id);
    expect(out).toEqual([`WILL ${o.id} K-1 jira=none → add backlog→v1`, expect.stringMatching(new RegExp(`^APPLIED ${o.id} K-1 R-R1-0001$`))]);
    expect(held.get('K-1')).toEqual(['v1']);
    out.length = 0;
    await run('decision-apply', 'R1', o.id);
    expect(out).toEqual([expect.stringMatching(new RegExp(`^APPLIED ${o.id} K-1 R-R1-0001$`))]);
  });

  it('A7 request --decision --words applies the key in the same command and writes one request citing the O-row twice', async () => {
    decisionFile();
    await run('request', 'R1', '--verb', 'INTAKE', '--key', 'K-2', '--to', 'v1', '--why', 'the operator asked', '--decision', '9', '--words', WORDS);
    expect(held.get('K-2')).toEqual(['v1']);
    const oId = /^OPERATOR (O-R1-\d+) /.exec(out[0])?.[1];
    expect(out.at(-1)).toMatch(new RegExp(`^APPLIED ${oId} K-2 R-R1-0001$`));
    const asks = new Set(fileRows('requests.jsonl').filter((r) => r['key'] === 'K-2').map((r) => r['req']));
    expect(asks.size).toBe(1);
    expect(fileRows('requests.jsonl').at(0)).toMatchObject({ evidence: { operator: oId, operator_record: oId } });
  });

  it('A13 a keep and a none decision touch no Jira, take no lease and write no run doc', async () => {
    vi.mocked(request).mockClear();
    await decision('K-1', '--op', 'keep', '--from', 'v1', '--to', 'v1');
    await decision('K-2', '--op', 'none');
    expect(vi.mocked(request)).not.toHaveBeenCalled();
    expect(existsSync(join(dirOf(), 'rm-runs'))).toBe(false);
    expect(process.exitCode).toBeUndefined();
    expect(out.filter((l) => /^(APPLIED|UNAPPLIED|WILL) /.test(l))).toEqual([]);
  });

  it('A20 a DISCHARGE request with words records and queues as before and runs nothing', async () => {
    decisionFile();
    await run('request', 'R1', '--verb', 'DISCHARGE', '--key', 'K-2', '--from', 'v1', '--to', 'v1', '--why', 'resolved', '--decision', '9', '--words', WORDS);
    expect(out.some((l) => l.startsWith('OPERATOR '))).toBe(true);
    expect(out.some((l) => /^(APPLIED|UNAPPLIED) /.test(l))).toBe(false);
    expect(existsSync(join(dirOf(), 'rm-runs'))).toBe(false);
    expect(process.exitCode).toBeUndefined();
    expect(vi.mocked(request).mock.calls.some((c) => c[0] === 'PUT')).toBe(false);
  });

  describe.skipIf(process.platform !== 'linux')('A12 with the test-run guard armed', () => {
    it('operator decision, request --decision --words and decision-apply are refused before any O-row or Jira post', async () => {
      vi.stubEnv('JIRA_BASE_URL', '');
      vi.stubEnv('HIMMEL_REAL_STATE_ASSUME_STATION', '1');
      decisionFile();
      const before = operatorCount();
      vi.mocked(request).mockClear();
      await expect(decision('K-1', '--op', 'add', '--from', 'backlog', '--to', 'v1')).rejects.toThrow(/refused/);
      await expect(run('request', 'R1', '--verb', 'INTAKE', '--key', 'K-2', '--to', 'v1', '--why', 'the operator asked for it', '--decision', '9', '--words', WORDS)).rejects.toThrow(/refused/);
      await expect(run('decision-apply', 'R1', 'O-R1-0002')).rejects.toThrow(/refused/);
      expect(operatorCount()).toBe(before);
      expect(vi.mocked(request).mock.calls.some((c) => c[0] === 'PUT' || c[0] === 'POST')).toBe(false);
    });
  });
});

describe('the allowance kinds: inert to the release reducer, and the two verbs\' wiring', () => {
  const stateJson = () => {
    const s = engineMod.state(ctxFor('R1'));
    return JSON.stringify({ ...s, heads: { ...s.heads, operator: null } });
  };
  const append = (row: Record<string, unknown>) => {
    const c = ctxFor('R1');
    const path = join(c.dir, 'operator.jsonl');
    const k = loadKey(c.keyPath);
    const n = readChain<OperatorRow>(path, k).rows.length;
    appendChain(path, k, { id: `O-R1-${100 + n}`, ts: '2026-11-26T10:00:00.000Z', ...row });
  };

  it('a chain holding allowance rows reduces to the same state as without them; a decision row changes it', async () => {
    await run('operator', 'declare', 'R1', '--versions', 'v1,v2', '--decision', '106', '--verbatim-file', join(root, 'verbatim.txt'));
    const before = stateJson();
    append({ kind: 'allowance', decision: '1', version: 'v1', usd: '60.000000', proofs: ['ACME-1'], verbatim: 'w' });
    append({ kind: 'allowance-top-up', decision: '2', version: 'v1', proof: 'ACME-2', usd: '5.000000', verbatim: 'w' });
    expect(stateJson()).toBe(before);
    append({ kind: 'decision', decision: '3', keys: ['ACME-1'], op: 'add', from_v: null, to_v: 'v1', verbatim: 'w', ts: new Date().toISOString() });
    expect(stateJson()).not.toBe(before);
  });

  it.skipIf(process.platform !== 'linux')('operator allowance exits 2 inside a Claude session and writes nothing, and allowance-status reads a signed row back', async () => {
    await run('operator', 'declare', 'R1', '--versions', 'v1,v2', '--decision', '106', '--verbatim-file', join(root, 'verbatim.txt'));
    const said: string[] = [];
    vi.spyOn(console, 'error').mockImplementation((s: string) => { said.push(s); });
    const args = ['operator', 'allowance', 'R1', '--version', 'v1', '--usd', '60', '--proof', 'ACME-1', 'ACME-2', '--decision', '1394', '--words', 'sixty'];
    vi.stubEnv('CLAUDECODE', '1');
    await run(...args);
    expect(process.exitCode).toBe(2);
    expect(said.join('\n')).toMatch(/an agent session cannot set a spend allowance/);
    await run('allowance-status', '--version', 'v1', '--json');
    expect(JSON.parse(out.at(-1) ?? '')).toMatchObject({ state: 'absent', anchor: { rows: 0 } });
    append({ kind: 'allowance', decision: '1394', version: 'v1', usd: '60.000000', proofs: ['ACME-1', 'ACME-2'], verbatim: 'sixty' });
    await run('allowance-status', '--version', 'v1', '--json');
    expect(JSON.parse(out.at(-1) ?? '')).toMatchObject({ state: 'valid', usd: '60.000000', proofs: ['ACME-1', 'ACME-2'], seam_moved: true, root: join(root, 'state') });
  });
});
