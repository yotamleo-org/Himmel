import { describe, it, expect, beforeEach, afterEach, vi } from 'vitest';
import { Command } from 'commander';
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

vi.mock('../client.js', () => ({ request: vi.fn(), projectKey: () => 'ACME' }));
vi.mock('../breadcrumb.js', () => ({ writeJiraBreadcrumb: vi.fn() }));

import {
  findTransitionByName,
  prependSupersedesNote,
  registerMove,
  safeContent,
  wrapMovedComment,
  type AdfDoc,
  type JiraComment,
} from './move.js';
import { registerRelease } from './release.js';
import { appendChain, loadKey } from '../release/ledger.js';
import { makeNdStub } from '../operations/testlib-readiness-stub.js';
import { request } from '../client.js';
import { markdownToAdf } from '../adf.js';
import { PLAIN_BLOCK_TEMPLATE } from '../plain-block.js';
import type { JiraTransition } from '../types.js';

const fixedNow = new Date('2026-05-27T08:00:00.000Z');

describe('safeContent', () => {
  it('returns [] for null', () => {
    expect(safeContent(null)).toEqual([]);
  });

  it('returns [] for undefined', () => {
    expect(safeContent(undefined)).toEqual([]);
  });

  it('returns [] when content is missing', () => {
    expect(safeContent({})).toEqual([]);
  });

  it('returns [] when content is not an array (malformed legacy ADF)', () => {
    expect(safeContent({ content: 'some legacy text' } as { content: unknown })).toEqual([]);
  });

  it('returns the array when content is well-formed', () => {
    const arr = [{ type: 'paragraph' }];
    expect(safeContent({ content: arr } as { content: unknown })).toEqual(arr);
  });
});

describe('prependSupersedesNote', () => {
  it('prepends a supersedes paragraph to an existing description', () => {
    const original: AdfDoc = {
      type: 'doc',
      version: 1,
      content: [
        {
          type: 'paragraph',
          content: [{ type: 'text', text: 'Existing body line.' }],
        },
      ],
    };
    const result = prependSupersedesNote('ACME-180', original, fixedNow);
    expect(result.type).toBe('doc');
    expect(result.version).toBe(1);
    expect(result.content).toHaveLength(2);
    const note = result.content[0];
    expect(note.type).toBe('paragraph');
    expect((note.content?.[0] as { text: string }).text).toBe(
      'Originally filed as ACME-180 — moved 2026-05-27 via jira move.',
    );
    expect((note.content?.[0] as { marks: Array<{ type: string }> }).marks).toEqual([
      { type: 'em' },
    ]);
    expect(result.content[1]).toEqual(original.content[0]);
  });

  it('handles null source description', () => {
    const result = prependSupersedesNote('ACME-180', null, fixedNow);
    expect(result.content).toHaveLength(1);
    expect((result.content[0].content?.[0] as { text: string }).text).toBe(
      'Originally filed as ACME-180 — moved 2026-05-27 via jira move.',
    );
  });

  it('handles undefined source description', () => {
    const result = prependSupersedesNote('ACME-180', undefined, fixedNow);
    expect(result.content).toHaveLength(1);
  });

  it('preserves non-paragraph nodes (codeBlock, panel, heading) unchanged', () => {
    const original: AdfDoc = {
      type: 'doc',
      version: 1,
      content: [
        {
          type: 'codeBlock',
          attrs: { language: 'bash' },
          content: [{ type: 'text', text: 'echo hello' }],
        },
        {
          type: 'panel',
          attrs: { panelType: 'info' },
          content: [
            {
              type: 'paragraph',
              content: [{ type: 'text', text: 'callout body' }],
            },
          ],
        },
        {
          type: 'heading',
          attrs: { level: 2 },
          content: [{ type: 'text', text: 'Section' }],
        },
      ],
    };
    const result = prependSupersedesNote('ACME-180', original, fixedNow);
    expect(result.content).toHaveLength(4);
    expect(result.content[1].type).toBe('codeBlock');
    expect(result.content[2].type).toBe('panel');
    expect(result.content[3].type).toBe('heading');
  });

  it('falls back to safe doc when source description has malformed content (non-array)', () => {
    const malformed = {
      type: 'doc',
      version: 1,
      content: 'string content from a legacy migration',
    } as unknown as AdfDoc;
    const result = prependSupersedesNote('ACME-180', malformed, fixedNow);
    expect(result.content).toHaveLength(1);
    expect((result.content[0].content?.[0] as { text: string }).text).toContain(
      'Originally filed as ACME-180',
    );
  });
});

describe('wrapMovedComment', () => {
  it('wraps comment body with author + date prefix', () => {
    const comment: JiraComment = {
      id: '1',
      author: { displayName: 'Yotam' },
      created: '2026-05-15T10:30:00.000Z',
      body: {
        type: 'doc',
        version: 1,
        content: [
          {
            type: 'paragraph',
            content: [{ type: 'text', text: 'Original comment text.' }],
          },
        ],
      },
    };
    const wrapped = wrapMovedComment(comment);
    expect(wrapped.type).toBe('doc');
    expect(wrapped.content).toHaveLength(2);
    expect((wrapped.content[0].content?.[0] as { text: string }).text).toBe(
      'Original by Yotam on 2026-05-15:',
    );
    expect(wrapped.content[1]).toEqual(comment.body.content[0]);
  });

  it('handles empty source comment body content', () => {
    const comment: JiraComment = {
      id: '1',
      author: { displayName: 'Yotam' },
      created: '2026-05-15T10:30:00.000Z',
      body: { type: 'doc', version: 1, content: [] },
    };
    const wrapped = wrapMovedComment(comment);
    expect(wrapped.content).toHaveLength(1);
    expect((wrapped.content[0].content?.[0] as { text: string }).text).toContain(
      'Original by Yotam',
    );
  });

  it('handles malformed comment body (content non-array)', () => {
    const comment = {
      id: '1',
      author: { displayName: 'Yotam' },
      created: '2026-05-15T10:30:00.000Z',
      body: { type: 'doc', version: 1, content: null },
    } as unknown as JiraComment;
    const wrapped = wrapMovedComment(comment);
    expect(wrapped.content).toHaveLength(1);
  });
});

describe('findTransitionByName', () => {
  const transitions: JiraTransition[] = [
    { id: '11', name: 'To Do' },
    { id: '21', name: 'In Progress' },
    { id: '31', name: 'Done' },
    { id: '41', name: "Won't Do" },
  ];

  it('matches by exact name', () => {
    expect(findTransitionByName(transitions, 'Done')).toEqual({ id: '31', name: 'Done' });
  });

  it('matches case-insensitively', () => {
    expect(findTransitionByName(transitions, 'done')).toEqual({ id: '31', name: 'Done' });
    expect(findTransitionByName(transitions, 'IN PROGRESS')).toEqual({
      id: '21',
      name: 'In Progress',
    });
  });

  it('returns undefined for missing name', () => {
    expect(findTransitionByName(transitions, 'Closed')).toBeUndefined();
  });

  it('returns undefined for undefined transitions (malformed response)', () => {
    expect(findTransitionByName(undefined, 'Done')).toBeUndefined();
  });

  it('returns undefined for null transitions', () => {
    expect(findTransitionByName(null, 'Done')).toBeUndefined();
  });

  it('returns undefined for empty array', () => {
    expect(findTransitionByName([], 'Done')).toBeUndefined();
  });
});

describe('jira move into a version, for operator work', () => {
  let root: string;
  const mockRequest = vi.mocked(request);
  const posted = () => mockRequest.mock.calls.some((c) => c[0] === 'POST' && c[1] === '/issue');
  const cli = async (register: (p: Command) => void, argv: string[]) => {
    const p = new Command();
    p.exitOverride();
    register(p);
    await p.parseAsync(['node', 'jira', ...argv]);
  };
  const move = (...a: string[]) => cli(registerMove, ['move', 'ACME-2', '--to-project', 'ACME', '--labels', 'operator-directed',
    '--sector', 'Ship loop', '--parent', 'ACME-9', '--proposed-version', 'v1.1.3', ...a]);

  beforeEach(async () => {
    root = mkdtempSync(join(tmpdir(), 'move-gate-'));
    vi.stubEnv('HIMMEL_RELEASE_STATE_DIR', join(root, 'state'));
    vi.stubEnv('HIMMEL_RELEASE_KEY_DIR', join(root, 'keys'));
    vi.stubEnv('HIMMEL_ADMISSIONS_LEDGER', join(root, 'adm.jsonl'));
    vi.stubEnv('HIMMEL_RELEASE_MANAGER', '');
    vi.stubEnv('CLAUDECODE', '');
    vi.stubEnv('HIMMEL_CONSOLE_LEG', '');
    vi.stubEnv('JIRA_BASE_URL', 'http://127.0.0.1:9');
    vi.stubEnv('JIRA_ALLOW_HOST', '127.0.0.1:9');
    vi.spyOn(console, 'log').mockImplementation(() => {});
    vi.spyOn(console, 'error').mockImplementation(() => {});
    vi.spyOn(process, 'exit').mockImplementation(((code: number) => { throw new Error(`exit ${code}`); }) as never);
    writeFileSync(join(root, 'verbatim.txt'), 'R1 = v1.1.3\n');
    await cli(registerRelease, ['release', 'operator', 'declare', 'R1', '--versions', 'v1.1.3', '--decision', '214', '--verbatim-file', join(root, 'verbatim.txt')]);
    mockRequest.mockReset();
    mockRequest.mockImplementation((async (method: string, path: string) => {
      if (method === 'GET' && path.startsWith('/project/') && path.endsWith('/versions')) return [{ name: 'v1.1.3', released: false }];
      if (method === 'GET' && path.startsWith('/project/')) return {};
      if (method === 'GET' && path.startsWith('/search/jql')) return { issues: [] };
      if (method === 'GET' && path.startsWith('/issue/ACME-2?fields=summary')) {
        return { fields: { summary: 'the console loses a worker', issuetype: { name: 'Task' }, description: markdownToAdf(PLAIN_BLOCK_TEMPLATE.replace(/<[^>\n]*>/g, 'filled')) } };
      }
      if (method === 'GET' && path.startsWith('/issue/ACME-2/comment')) return { comments: [] };
      if (method === 'GET' && path.includes('/transitions')) return { transitions: [{ id: '31', name: 'Done' }] };
      if (method === 'GET' && path.includes('fields=status')) return { fields: { status: { name: 'Done' } } };
      if (method === 'POST' && path === '/issue') return { key: 'ACME-78' };
      return {};
    }) as never);
  });
  afterEach(() => {
    vi.restoreAllMocks();
    vi.unstubAllEnvs();
    rmSync(root, { recursive: true, force: true });
  });

  const filedRow = () => JSON.parse(readFileSync(join(root, 'adm.jsonl'), 'utf8').trim().split('\n').at(-1) ?? '{}');
  const operatorDecisions = () => readFileSync(join(root, 'state', 'R1', 'operator.jsonl'), 'utf8').trim().split('\n')
    .map((l) => JSON.parse(l) as { kind: string; id: string; op?: string; to_v?: string }).filter((o) => o.kind === 'decision');

  it('an operator-directed move --proposed-version is filed into current by the rules with a filed row, and queues no INTAKE', async () => {
    await move();
    expect(posted()).toBe(true);
    expect(filedRow()).toMatchObject({ kind: 'filed', key: 'ACME-78', version: 'v1.1.3', ground: 'rules:operator-ask:label' });
    expect(operatorDecisions()).toEqual([]);
  });

  it('12509-M1: a move into a declared version files its arrival request; when filing throws the move still completes', async () => {
    const base = mockRequest.getMockImplementation()!;
    mockRequest.mockImplementation((async (method: string, path: string, body?: unknown) => (
      method === 'GET' && path.startsWith('/issue/ACME-2/comment')
        ? { comments: [{ id: '1', author: { displayName: 'Ann' }, created: '2026-11-01T00:00:00.000Z', body: { type: 'doc', version: 1, content: [] } }] }
        : (base as (...a: unknown[]) => unknown)(method, path, body)
    )) as never);
    const posts = (path: string) => mockRequest.mock.calls.filter((c) => c[0] === 'POST' && c[1] === path);
    const requestsFile = join(root, 'state', 'R1', 'requests.jsonl');
    const stderr = () => vi.mocked(console.error).mock.calls.map((c) => String(c[0])).join('\n');

    await move();
    expect(JSON.parse(readFileSync(requestsFile, 'utf8').trim().split('\n').at(-1)!)).toMatchObject({ from: 'arrive', key: 'ACME-78', to_v: 'v1.1.3', verb: 'INTAKE', state: 'open' });
    expect(stderr()).toMatch(/ARRIVAL-QUEUED ACME-78 v1\.1\.3 Q-R1-/);

    rmSync(requestsFile);
    vi.stubEnv('HIMMEL_RELEASE_MANAGER', '1');
    mockRequest.mockClear();
    vi.mocked(console.error).mockClear();
    await move();
    expect(posts('/issue/ACME-78/comment')).toHaveLength(1);
    expect(posts('/issue/ACME-2/comment')).toHaveLength(1);
    expect(posts('/issue/ACME-2/transitions')).toHaveLength(1);
    expect(stderr()).toMatch(/ARRIVAL-UNFILED ACME-78 v1\.1\.3: .*re-run: jira fix-version ACME-78 --add v1\.1\.3/);
    expect(vi.mocked(process.exit)).not.toHaveBeenCalled();
    expect(process.exitCode).toBeUndefined();
    expect(() => readFileSync(requestsFile, 'utf8')).toThrow(/ENOENT/);
  });

  const pageComments = (total: number, readable: number) => {
    const base = mockRequest.getMockImplementation()!;
    mockRequest.mockImplementation((async (method: string, path: string, body?: unknown) => {
      if (method !== 'GET' || !path.startsWith('/issue/ACME-2/comment')) return (base as (...a: unknown[]) => unknown)(method, path, body);
      const startAt = Number(new URL(path, 'http://x.invalid').searchParams.get('startAt') ?? 0);
      const comments = Array.from({ length: Math.max(0, Math.min(100, readable - startAt)) }, (_, i) => (
        { id: String(startAt + i + 1), author: { displayName: 'Ann' }, created: '2026-11-01T00:00:00.000Z', body: markdownToAdf(`comment ${startAt + i + 1}`) }));
      return { startAt, maxResults: 100, total, comments };
    }) as never);
  };

  it('13902 every comment of a source with more than one page is copied, in order', async () => {
    pageComments(150, 150);
    await move();
    const copied = mockRequest.mock.calls.filter((c) => c[0] === 'POST' && c[1] === '/issue/ACME-78/comment');
    expect(copied).toHaveLength(150);
    expect(JSON.stringify(copied[149]![2])).toContain('comment 150');
  });

  it('13902 comments that cannot all be read refuse the move before anything is written', async () => {
    pageComments(150, 100);
    await expect(move()).rejects.toThrow(/^exit /);
    expect(vi.mocked(console.error).mock.calls.map((c) => String(c[0])).join('\n')).toContain('read 100 of 150 comment(s)');
    expect(mockRequest.mock.calls.filter((c) => c[0] !== 'GET')).toEqual([]);
  });

  it('10944 R7 a move whose target the dispatcher reads no scope from still succeeds', async () => {
    const conf = join(root, 'conf');
    mkdirSync(conf, { recursive: true });
    writeFileSync(join(conf, 'himmel.conf'), 'JIRA_PROJECT_KEY=ACME\n');
    vi.stubEnv('HIMMEL_CONFIG_DIR', conf);
    const stub = makeNdStub({ lines: ['GATE ACME-0 no-scope: x'], exit: 1 });
    vi.stubEnv('JIRA_READINESS_CHECK', stub.path);
    await move();
    expect(posted()).toBe(true);
    expect(vi.mocked(console.error).mock.calls.map((c) => String(c[0])).join('\n')).not.toMatch(/refused/);
    expect(stub.calls().length).toBeGreaterThan(0);
  });

  it('an operator-directed move --proposed-version with --decision and --words still records them', async () => {
    mkdirSync(join(root, 'specs', 'decisions'), { recursive: true });
    writeFileSync(join(root, 'specs', 'decisions', 'verbatim-decision-9-op.txt'), 'Operator:\n\n"Approved one more round"\n');
    await move('--decision', '9', '--words', 'Approved one more round');
    expect(posted()).toBe(true);
    const [record] = operatorDecisions();
    expect(record).toMatchObject({ op: 'add', to_v: 'v1.1.3', id: expect.stringMatching(/^O-R1-\d{4}$/) });
    expect(filedRow()).toMatchObject({ kind: 'filed', key: 'ACME-78', version: 'v1.1.3', ruling: record!.id });
  });
});

describe('K9: jira move and the keep record on its source', () => {
  let root: string;
  let status: string;
  const RULING = 'ACME-2-2026-11-29-wontdo';
  const KEEP = 'O-R1-0009';
  const mockRequest = vi.mocked(request);
  const listed = [{ id: '31', name: 'Done' }, { id: '41', name: 'wont do' }, { id: '51', name: 'Reject', to: { name: "Won't Do" } }];
  const cliK9 = async (register: (p: Command) => void, argv: string[]) => {
    const p = new Command();
    p.exitOverride();
    register(p);
    await p.parseAsync(['node', 'jira', ...argv]);
  };
  const moveK9 = (...a: string[]) => cliK9(registerMove, ['move', 'ACME-2', '--to-project', 'ACME', '--labels', 'operator-directed',
    '--sector', 'Ship loop', '--parent', 'ACME-9', '--proposed-version', 'v1.1.3', ...a]);
  const writes = () => mockRequest.mock.calls.filter((c) => c[0] !== 'GET');
  const posts = (path: string) => mockRequest.mock.calls.filter((c) => c[0] === 'POST' && c[1] === path);
  const errors = () => vi.mocked(console.error).mock.calls.map((c) => String(c[0])).join('\n');
  const exits = () => vi.mocked(process.exit).mock.calls.map((c) => c[0]);

  const keepRow = () => appendChain(join(root, 'release', 'R1', 'operator.jsonl'), loadKey(join(root, 'keys', 'R1.key')),
    { id: KEEP, kind: 'decision', ts: '2026-11-29T20:00:00.000Z', decision: '435', keys: ['ACME-2'], op: 'keep', from_v: 'v1.1.4', to_v: 'v1.1.4' });

  beforeEach(async () => {
    root = mkdtempSync(join(tmpdir(), 'move-keep-'));
    status = 'To Do';
    vi.stubEnv('TICK_TRACKER_MIRROR_DIR', join(root, 'mirror'));
    vi.stubEnv('HOME', join(root, 'home'));
    vi.stubEnv('HIMMEL_RELEASE_STATE_DIR', join(root, 'release'));
    vi.stubEnv('HIMMEL_RELEASE_KEY_DIR', join(root, 'keys'));
    vi.stubEnv('HIMMEL_ADMISSIONS_LEDGER', join(root, 'adm.jsonl'));
    vi.stubEnv('HIMMEL_RELEASE_MANAGER', '');
    vi.stubEnv('CLAUDECODE', '');
    vi.stubEnv('HIMMEL_CONSOLE_LEG', '');
    vi.stubEnv('JIRA_BASE_URL', 'http://127.0.0.1:9');
    vi.stubEnv('JIRA_ALLOW_HOST', '127.0.0.1:9');
    vi.spyOn(console, 'log').mockImplementation(() => {});
    vi.spyOn(console, 'error').mockImplementation(() => {});
    vi.spyOn(process, 'exit').mockImplementation(((code: number) => { throw new Error(`exit ${code}`); }) as never);
    writeFileSync(join(root, 'verbatim.txt'), 'R1 = v1.1.3\n');
    await cliK9(registerRelease, ['release', 'operator', 'declare', 'R1', '--versions', 'v1.1.3', '--decision', '214', '--verbatim-file', join(root, 'verbatim.txt')]);
    const decisions = join(root, 'specs', 'decisions');
    mkdirSync(decisions, { recursive: true });
    writeFileSync(join(decisions, 'dispositions.jsonl'), JSON.stringify({ ref: RULING, line: 'dropped by the operator', path: `specs/decisions/verbatim-disposition-${RULING}.txt` }) + '\n');
    writeFileSync(join(decisions, `verbatim-disposition-${RULING}.txt`), `Disposition ${RULING}: operator, 2026-11-29, on ACME-2.\n\nVerbatim:\ndrop\n`);
    mockRequest.mockReset();
    vi.clearAllMocks();
    mockRequest.mockImplementation((async (method: string, path: string, body?: { transition?: { id: string } }) => {
      if (method === 'GET' && path.startsWith('/project/') && path.endsWith('/versions')) return [{ name: 'v1.1.3', released: false }];
      if (method === 'GET' && path.startsWith('/project/')) return {};
      if (method === 'GET' && path.startsWith('/search/jql')) return { issues: [] };
      if (method === 'GET' && path.startsWith('/issue/ACME-2?fields=summary')) {
        return { fields: { summary: 'the console loses a worker', issuetype: { name: 'Task' }, description: markdownToAdf(PLAIN_BLOCK_TEMPLATE.replace(/<[^>\n]*>/g, 'filled')) } };
      }
      if (method === 'GET' && path.startsWith('/issue/ACME-2/comment')) return { comments: [] };
      if (method === 'GET' && path.includes('/transitions')) return { transitions: listed };
      if (method === 'GET' && path.includes('fields=status')) {
        return { fields: { status: { name: status, statusCategory: { key: status === 'To Do' ? 'new' : 'done' } }, labels: [] } };
      }
      if (method === 'POST' && path === '/issue/ACME-2/transitions') {
        const t = listed.find((x) => x.id === body!.transition!.id)!;
        status = t.to?.name ?? t.name;
        return {};
      }
      if (method === 'POST' && path === '/issue') return { key: 'ACME-78' };
      return {};
    }) as never);
  });
  afterEach(() => {
    vi.restoreAllMocks();
    vi.unstubAllEnvs();
    rmSync(root, { recursive: true, force: true });
  });

  it.each([
    ['wont do', []],
    ['wont do', ['--dry-run']],
    ['Reject', []],
  ])('refuses a kept source before the create: --target-status %s %j', async (target, extra) => {
    keepRow();
    await expect(moveK9('--target-status', target, ...(extra as string[]))).rejects.toThrow(/^exit /);
    expect(exits()[0]).toBe(4);
    expect(errors()).toContain('jira move: ACME-2 carries an operator keep record, nothing was written:');
    expect(errors()).toContain(KEEP);
    expect(writes()).toEqual([]);
  });

  it('a ruling that resolves lets the move run', async () => {
    keepRow();
    await moveK9('--target-status', 'wont do', '--ruling', RULING);
    expect(posts('/issue')).toHaveLength(1);
    expect(posts('/issue/ACME-2/transitions')).toHaveLength(1);
    expect(vi.mocked(console.log).mock.calls.map((c) => String(c[0])).join('\n')).toContain(`ACME-2: keep record ${KEEP} cleared by operator disposition ${RULING}`);
  });

  it.each(['Done', 'Nowhere'])('--ruling with --target-status %s is a usage error before the create', async (target) => {
    keepRow();
    await expect(moveK9('--target-status', target, '--ruling', RULING)).rejects.toThrow(/^exit /);
    expect(exits()[0]).toBe(2);
    expect(errors()).toContain('--ruling and --dry-run apply only to a wont do, wont fix or Closed close');
    expect(writes()).toEqual([]);
  });

  it('--dry-run with the default Done keeps its own meaning on a kept source', async () => {
    keepRow();
    await moveK9('--dry-run');
    expect(writes()).toEqual([]);
    expect(exits()).toEqual([]);
    expect(errors()).not.toContain('keep record');
  });

  it('--ruling on a source already done is a usage error before the create', async () => {
    keepRow();
    status = 'Done';
    await expect(moveK9('--target-status', 'wont do', '--ruling', RULING)).rejects.toThrow(/^exit /);
    expect(exits()[0]).toBe(2);
    expect(errors()).toContain('--ruling applies only to an open ticket; ACME-2 is Done');
    expect(writes()).toEqual([]);
  });

  it('with no keep record the move runs as before', async () => {
    await moveK9('--target-status', 'wont do');
    expect(posts('/issue')).toHaveLength(1);
    expect(posts('/issue/ACME-2/transitions')).toHaveLength(1);
  });

  it('a Runs ticket without evidence moves and its source closes', async () => {
    const answer = mockRequest.getMockImplementation()!;
    mockRequest.mockImplementation((async (method: string, path: string, body?: never) =>
      path === '/issue/ACME-2?fields=description'
        ? { fields: { description: markdownToAdf('Runs: the audit') } }
        : answer(method as never, path, body)) as never);
    await moveK9();
    expect(posts('/issue/ACME-2/transitions')).toHaveLength(1);
    expect(exits()).toEqual([]);
  });

  describe('I15: an unfulfilled source close refuses before the create while a deferral points at the source', () => {
    const deferTicket = (dir: string) => {
      mkdirSync(dir, { recursive: true });
      writeFileSync(join(dir, 'ACME-51.md'), '---\nkey: "ACME-51"\nstatus: "In Progress"\n---\n\n## Comments\nPR #9 merged, partial. deferred -> ACME-2\n');
    };
    const logs = () => vi.mocked(console.log).mock.calls.map((c) => String(c[0])).join('\n');

    it.each([['wont do', '(wont do)'], ['Reject', "(Won't Do)"]])('M1: --target-status %s is refused with exit 4 and nothing is written', async (target, shown) => {
      deferTicket(join(root, 'mirror'));
      await expect(moveK9('--target-status', target)).rejects.toThrow(/^exit /);
      expect(exits()[0]).toBe(4);
      expect(errors()).toContain(`LOST-DEFERRAL ACME-51 -> ACME-2 ${shown}`);
      expect(errors()).toContain('--operator-waive');
      expect(writes()).toEqual([]);
    });

    it('M2: --dry-run shows the refusal and writes nothing', async () => {
      deferTicket(join(root, 'mirror'));
      await expect(moveK9('--target-status', 'wont do', '--dry-run')).rejects.toThrow(/^exit /);
      expect(exits()[0]).toBe(4);
      expect(errors()).toContain('LOST-DEFERRAL ACME-51 -> ACME-2 (wont do)');
      expect(writes()).toEqual([]);
    });

    it('M3: --operator-waive lets the move through and the guard does not run a second time', async () => {
      deferTicket(join(root, 'mirror'));
      await moveK9('--target-status', 'wont do', '--operator-waive', 'scope dropped; "quoted" $(not run)');
      expect(posts('/issue')).toHaveLength(1);
      expect(posts('/issue/ACME-2/transitions')).toHaveLength(1);
      expect(logs().split('LOST-DEFERRAL ACME-51 -> ACME-2 (wont do) waived: scope dropped; "quoted" $(not run)')).toHaveLength(2);
    });

    it('M3b: --operator-waive shows in --dry-run and still writes nothing', async () => {
      deferTicket(join(root, 'mirror'));
      await moveK9('--target-status', 'wont do', '--operator-waive', 'dropped', '--dry-run');
      expect(logs()).toContain('waived: dropped');
      expect(writes()).toEqual([]);
    });

    it('M4: a Done move is never guarded', async () => {
      deferTicket(join(root, 'mirror'));
      await moveK9();
      expect(posts('/issue')).toHaveLength(1);
      expect(logs()).not.toContain('LOST-DEFERRAL');
    });

    it('M5: --operator-waive on a Done move is a usage error before the create', async () => {
      await expect(moveK9('--operator-waive', 'dropped')).rejects.toThrow(/^exit /);
      expect(exits()[0]).toBe(2);
      expect(writes()).toEqual([]);
    });

    it('M6: an empty --operator-waive reason is a usage error before the create', async () => {
      deferTicket(join(root, 'mirror'));
      await expect(moveK9('--target-status', 'wont do', '--operator-waive', '')).rejects.toThrow(/^exit /);
      expect(exits()[0]).toBe(2);
      expect(writes()).toEqual([]);
    });

    it('M7: a wont do move with nothing pointing at the source runs as before', async () => {
      deferTicket(join(root, 'mirror-elsewhere'));
      await moveK9('--target-status', 'wont do');
      expect(posts('/issue/ACME-2/transitions')).toHaveLength(1);
      expect(logs()).not.toContain('LOST-DEFERRAL');
    });

    it('M8: an empty TICK_TRACKER_MIRROR_DIR reads the default mirror, not nothing', async () => {
      vi.stubEnv('TICK_TRACKER_MIRROR_DIR', '');
      deferTicket(join(root, 'home', '.himmel', 'state', 'jira-mirror', 'ACME'));
      await expect(moveK9('--target-status', 'wont do')).rejects.toThrow(/^exit /);
      expect(exits()[0]).toBe(4);
      expect(writes()).toEqual([]);
    });
  });
});

describe('jira move --backlog and the operator decision', () => {
  let root: string;
  let source: { priority: string; labels: string[] };
  const mockRequest = vi.mocked(request);
  const cli = async (register: (p: Command) => void, argv: string[]) => {
    const p = new Command();
    p.exitOverride();
    register(p);
    await p.parseAsync(['node', 'jira', ...argv]);
  };
  const file = (...a: string[]) => cli(registerMove, ['move', 'ACME-2', '--to-project', 'ACME', '--sector', 'Ship loop', '--parent', 'ACME-9', '--dry-run', ...a]);
  const move = (...a: string[]) => file('--backlog', '--proposed-version', 'backlog', '--why', 'waits for a later release', ...a);
  const writes = () => mockRequest.mock.calls.filter((c) => c[0] !== 'GET');
  const errors = () => vi.mocked(console.error).mock.calls.map((c) => String(c[0])).join('\n');
  const logs = () => vi.mocked(console.log).mock.calls.map((c) => String(c[0])).join('\n');

  beforeEach(async () => {
    root = mkdtempSync(join(tmpdir(), 'move-backlog-'));
    source = { priority: 'Medium', labels: [] };
    vi.stubEnv('TICK_TRACKER_MIRROR_DIR', join(root, 'mirror'));
    vi.stubEnv('HOME', join(root, 'home'));
    vi.stubEnv('HIMMEL_RELEASE_STATE_DIR', join(root, 'release'));
    vi.stubEnv('HIMMEL_RELEASE_KEY_DIR', join(root, 'keys'));
    vi.stubEnv('HIMMEL_ADMISSIONS_LEDGER', join(root, 'adm.jsonl'));
    vi.stubEnv('HIMMEL_RELEASE_MANAGER', '');
    vi.stubEnv('CLAUDECODE', '');
    vi.stubEnv('HIMMEL_CONSOLE_LEG', '');
    vi.stubEnv('JIRA_BASE_URL', 'http://127.0.0.1:9');
    vi.stubEnv('JIRA_ALLOW_HOST', '127.0.0.1:9');
    vi.spyOn(console, 'log').mockImplementation(() => {});
    vi.spyOn(console, 'error').mockImplementation(() => {});
    vi.spyOn(process, 'exit').mockImplementation(((code: number) => { throw new Error(`exit ${code}`); }) as never);
    writeFileSync(join(root, 'verbatim.txt'), 'R1 = v1.1.3\n');
    await cli(registerRelease, ['release', 'operator', 'declare', 'R1', '--versions', 'v1.1.3', '--decision', '214', '--verbatim-file', join(root, 'verbatim.txt')]);
    mkdirSync(join(root, 'specs', 'decisions'), { recursive: true });
    writeFileSync(join(root, 'specs', 'decisions', 'verbatim-decision-9-op.txt'), 'Operator:\n\n"leave it for later"\n');
    mockRequest.mockReset();
    mockRequest.mockImplementation((async (method: string, path: string) => {
      if (method === 'GET' && path.startsWith('/project/') && path.endsWith('/versions')) return [{ name: 'v1.1.3', released: false }];
      if (method === 'GET' && path.startsWith('/project/')) return {};
      if (method === 'GET' && path.startsWith('/search/jql')) return { issues: [] };
      if (method === 'GET' && path.startsWith('/issue/ACME-2?fields=summary')) {
        const asked = new Set(path.split('fields=')[1]!.split(','));
        return { fields: {
          summary: 'the console loses a worker', issuetype: { name: 'Bug' },
          description: markdownToAdf(PLAIN_BLOCK_TEMPLATE.replace(/<[^>\n]*>/g, 'filled').replace('## Proof\n', '## Proof\nRepro: unverified — stand-in ticket\n')),
          ...(asked.has('priority') && source.priority ? { priority: { name: source.priority } } : {}),
          ...(asked.has('labels') ? { labels: source.labels } : {}),
        } };
      }
      if (method === 'GET' && path.startsWith('/issue/ACME-2/comment')) return { comments: [] };
      if (method === 'GET' && path.includes('/transitions')) return { transitions: [{ id: '31', name: 'Done' }] };
      if (method === 'GET' && path.includes('fields=status')) return { fields: { status: { name: 'Done' } } };
      return {};
    }) as never);
  });
  afterEach(() => {
    vi.restoreAllMocks();
    vi.unstubAllEnvs();
    rmSync(root, { recursive: true, force: true });
  });

  it.each([
    ['a High Bug by the source priority', { priority: 'High', labels: [] as string[] }, [] as string[]],
    ['a High Bug moved with a lower target priority', { priority: 'High', labels: [] as string[] }, ['--priority', 'Low']],
    ['a security Bug with replacement labels', { priority: 'Medium', labels: ['security'] }, ['--labels', 'standalone']],
    ['a Highest Bug by the source priority', { priority: 'Highest', labels: [] as string[] }, [] as string[]],
    ['a security Bug by the source label', { priority: 'Medium', labels: ['security'] }, [] as string[]],
    ['a Medium Bug raised by --priority', { priority: 'Medium', labels: [] as string[] }, ['--priority', 'High']],
  ])('refuses %s with no decision, before any write', async (_name, src, extra) => {
    source = src;
    await expect(move(...extra)).rejects.toThrow(/^exit /);
    expect(vi.mocked(process.exit).mock.calls[0]?.[0]).toBe(1);
    expect(errors()).toMatch(/High or security Bug enters the backlog only by an operator decision: pass --decision/);
    expect(writes()).toEqual([]);
  });

  it.each([
    ['High', { priority: 'High', labels: [] as string[] }, [] as string[]],
    ['High Bug with a proposed version', { priority: 'High', labels: [] as string[] }, ['--proposed-version', 'v1.1.3']],
    ['security', { priority: 'Medium', labels: ['security'] }, [] as string[]],
    ['security added to the target', { priority: 'Medium', labels: [] as string[] }, ['--labels', 'security']],
  ])('refuses implicit backlog placement (%s) before any write', async (_name, src, extra) => {
    source = src;
    await expect(file(...extra)).rejects.toThrow(/^exit /);
    expect(vi.mocked(process.exit).mock.calls[0]?.[0]).toBe(1);
    expect(errors()).toContain('enters the backlog only by an operator decision');
    expect(writes()).toEqual([]);
  });

  it.each([
    ['High', ['--priority', 'High']],
    ['Medium', [] as string[]],
  ])('accepts ordinary filing of a %s Bug', async (priority, extra) => {
    source.priority = priority;
    await file(...extra);
    expect(logs()).toContain('(checks passed)');
  });

  it('refuses an incomplete source read before moving a Bug to backlog', async () => {
    source.priority = '';
    await expect(move()).rejects.toThrow(/^exit /);
    expect(errors()).toContain('source priority or labels');
    expect(writes()).toEqual([]);
  });

  it('moves a Medium Bug as before', async () => {
    await move();
    expect(logs()).toContain('(checks passed)');
  });

  it('moves a High Bug with --decision and --words', async () => {
    source.priority = 'High';
    await move('--decision', '9', '--words', 'leave it for later');
    expect(logs()).toContain('(checks passed)');
  });
});
