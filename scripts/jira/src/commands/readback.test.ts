// Write-then-read-back suite.
import { describe, it, expect, vi, beforeEach, afterEach } from 'vitest';
import { spawn } from 'node:child_process';
import { mkdirSync, mkdtempSync, readFileSync, rmSync } from 'node:fs';
import { createServer, type Server } from 'node:http';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { Command } from 'commander';

vi.mock('../client.js', async (importOriginal) => {
  const actual = await importOriginal<typeof import('../client.js')>();
  return { ...actual, request: vi.fn() };
});
vi.mock('../breadcrumb.js', () => ({ writeJiraBreadcrumb: vi.fn() }));

import { request } from '../client.js';
import { registerGet } from './get.js';
import { registerEdit } from './edit.js';
import { registerLink } from './link.js';
import { registerTransition } from './transition.js';
import { registerVersions } from './versions.js';

type Fields = Record<string, unknown>;
interface Named { name: string }
interface Recorded {
  issueLinkTypes: Array<{ name: string; inward: string; outward: string }>;
  versions: Named[];
  transitions: Array<{ id: string; name: string; to: Fields }>;
  priority: Named;
  status: Named;
  issuetype: Named;
  parent: { key: string };
}

const recorded = JSON.parse(
  readFileSync(new URL('./fixtures/jira-recorded.json', import.meta.url), 'utf8'),
) as Recorded;
const realLinks = JSON.parse(
  readFileSync(new URL('./fixtures/blocks-links-real-get.json', import.meta.url), 'utf8'),
) as Record<string, { fields: { issuelinks: unknown[] } }>;

const fixVersion = (name: string): Named => ({ ...(recorded.versions.find((v) => v.name === name) ?? { name }) });

class FakeJira {
  issues = new Map<string, Fields>();
  links: Array<{ id: string; type: string; inward: string; outward: string }> = [];
  dropped = new Set<string>();

  constructor() {
    for (const key of ['ACME-1', 'ACME-2']) {
      this.issues.set(key, {
        summary: `seed ${key}`,
        description: null,
        labels: ['seed'],
        priority: { ...recorded.priority },
        status: { ...recorded.status },
        issuetype: { ...recorded.issuetype },
        parent: { ...recorded.parent },
        fixVersions: key === 'ACME-1' ? [fixVersion('v1.1.3')] : [],
        versions: [],
      });
    }
  }

  read(key: string, field: string): unknown {
    return this.issues.get(key)?.[field];
  }

  private issuelinks(key: string): unknown[] {
    const type = (name: string) => recorded.issueLinkTypes.find((t) => t.name === name);
    return this.links.flatMap((l) => {
      if (l.inward === key) return [{ id: l.id, type: type(l.type), outwardIssue: { key: l.outward } }];
      if (l.outward === key) return [{ id: l.id, type: type(l.type), inwardIssue: { key: l.inward } }];
      return [];
    });
  }

  private put(key: string, body: { fields?: Fields; update?: Record<string, Array<Record<string, Named | string>>> }): void {
    const issue = this.issues.get(key);
    if (!issue) throw new Error(`404 ${key}`);
    for (const [name, value] of Object.entries(body.fields ?? {})) {
      if (this.dropped.has(name)) continue;
      if (name === 'priority') issue[name] = { ...recorded.priority, name: (value as Named).name };
      else if (name === 'fixVersions' || name === 'versions') {
        issue[name] = (value as Named[]).map((v) => fixVersion(v.name));
      } else issue[name] = value;
    }
    for (const [name, ops] of Object.entries(body.update ?? {})) {
      if (this.dropped.has(name)) continue;
      for (const op of ops) {
        if (name === 'labels') {
          const labels = new Set(issue['labels'] as string[]);
          if (typeof op['add'] === 'string') labels.add(op['add']);
          issue['labels'] = [...labels];
        } else {
          const cur = (issue[name] as Named[]).filter((v) => v.name !== (op['remove'] as Named | undefined)?.name);
          const add = op['add'] as Named | undefined;
          issue[name] = add && !cur.some((v) => v.name === add.name) ? [...cur, fixVersion(add.name)] : cur;
        }
      }
    }
  }

  request = async (method: string, path: string, body?: unknown): Promise<unknown> => {
    const issuePath = /^\/issue\/([A-Z]+-\d+)(\/transitions|\?fields=(.*))?$/.exec(path);
    if (method === 'GET' && path === '/issueLinkType') return { issueLinkTypes: recorded.issueLinkTypes };
    if (method === 'GET' && /^\/issue\/[A-Z]+-\d+\/comment\?/.test(path)) return { comments: [], total: 0 };
    if (method === 'GET' && /^\/project\/[A-Z]+\/versions$/.test(path)) return recorded.versions;
    if (issuePath) {
      const [, key, sub, fields] = issuePath;
      const issue = this.issues.get(key);
      if (!issue) throw new Error(`404 ${key}`);
      if (method === 'GET' && sub === '/transitions') return { transitions: recorded.transitions };
      if (method === 'POST' && sub === '/transitions') {
        const t = recorded.transitions.find((x) => x.id === (body as { transition: { id: string } }).transition.id);
        if (!t) throw new Error('400 unknown transition');
        if (!this.dropped.has('status')) issue['status'] = t.to;
        return {};
      }
      if (method === 'GET' && fields !== undefined) {
        const got: Fields = {};
        for (const f of fields.split(',')) {
          if (f === 'issuelinks') got[f] = this.issuelinks(key);
          else if (f in issue) got[f] = issue[f];
        }
        return { key, fields: got };
      }
      if (method === 'PUT' && sub === undefined) {
        this.put(key, body as Parameters<FakeJira['put']>[1]);
        return {};
      }
    }
    if (method === 'POST' && path === '/issueLink') {
      const b = body as { type: Named; inwardIssue: { key: string }; outwardIssue: { key: string } };
      if (!this.dropped.has('issuelinks')) {
        this.links.push({ id: String(19700 + this.links.length), type: b.type.name, inward: b.inwardIssue.key, outward: b.outwardIssue.key });
      }
      return {};
    }
    throw new Error(`fake jira: unmodelled ${method} ${path}`);
  };
}

const mockRequest = request as unknown as ReturnType<typeof vi.fn>;
let jira: FakeJira;
let out: string[];

async function run(...args: string[]): Promise<string> {
  const before = out.length;
  const p = new Command();
  p.exitOverride();
  for (const register of [registerGet, registerEdit, registerLink, registerTransition, registerVersions]) register(p);
  await p.parseAsync(['node', 'jira', ...args]);
  return out.slice(before).join('\n');
}

beforeEach(() => {
  vi.clearAllMocks();
  out = [];
  vi.spyOn(console, 'log').mockImplementation((...a: unknown[]) => void out.push(a.join(' ')));
  vi.spyOn(console, 'error').mockImplementation(() => {});
  jira = new FakeJira();
  mockRequest.mockImplementation(jira.request);
});

const names = (v: unknown): string[] => (v as Named[]).map((x) => x.name);

describe('the stub agrees with the recorded Jira link pair', () => {
  it('replays the real GET entries for both keys of both links', async () => {
    for (const key of ['ACME-6494', 'ACME-5556', 'ACME-6572']) jira.issues.set(key, {});
    await run('link', 'ACME-6494', '--blocked-by', 'ACME-5556');
    await run('link', 'ACME-6494', '--blocks', 'ACME-6572');
    const shape = (e: unknown) => JSON.parse(JSON.stringify(e, (k, v) => (k === 'id' ? undefined : v)));
    for (const key of ['ACME-6494', 'ACME-5556', 'ACME-6572']) {
      const got = ((await jira.request('GET', `/issue/${key}?fields=issuelinks`)) as {
        fields: { issuelinks: unknown[] };
      }).fields.issuelinks;
      expect(got.map(shape)).toEqual(realLinks[key].fields.issuelinks.map(shape));
    }
  });
});

describe('edit: every field the CLI sends is there when read back', () => {
  const rows: Array<[string, string[], () => void]> = [
    ['priority', ['--priority', 'Highest'], () => expect(jira.read('ACME-1', 'priority')).toMatchObject({ name: 'Highest' })],
    ['title', ['--title', 'renamed'], () => expect(jira.read('ACME-1', 'summary')).toBe('renamed')],
    ['labels', ['--labels', 'a,b'], () => expect((jira.read('ACME-1', 'labels') as string[]).sort()).toEqual(['a', 'b'])],
    ['add-labels', ['--add-labels', 'extra'], () => expect((jira.read('ACME-1', 'labels') as string[]).sort()).toEqual(['extra', 'seed'])],
    ['fix-version', ['--fix-version', 'v1.0.41'], () => expect(names(jira.read('ACME-1', 'fixVersions'))).toEqual(['v1.0.41'])],
    ['add-fix-version', ['--add-fix-version', 'v1.0.41'], () => expect(names(jira.read('ACME-1', 'fixVersions')).sort()).toEqual(['v1.0.41', 'v1.1.3'])],
    ['affects-version', ['--affects-version', 'v1.1.3'], () => expect(names(jira.read('ACME-1', 'versions'))).toEqual(['v1.1.3'])],
    ['parent', ['--parent', 'ACME-77'], () => expect(jira.read('ACME-1', 'parent')).toMatchObject({ key: 'ACME-77' })],
  ];

  it.each(rows)('--%s lands', async (_name, args, assertState) => {
    await run('edit', 'ACME-1', ...args);
    assertState();
  });

  it.each([
    ['priority', ['--priority', 'Highest']],
    ['summary', ['--title', 'renamed']],
    ['labels', ['--labels', 'a,b']],
    ['fixVersions', ['--fix-version', 'v1.0.41']],
    ['versions', ['--affects-version', 'v1.1.3']],
    ['parent', ['--parent', 'ACME-77']],
  ])('a dropped %s makes edit fail instead of printing "edited"', async (field, args) => {
    jira.dropped.add(field);
    await expect(run('edit', 'ACME-1', ...args)).rejects.toThrow(/was not changed/);
    expect(out).not.toContain('ACME-1 edited');
  });

  it('get shows the new priority, the way the operator reads it', async () => {
    await run('edit', 'ACME-1', '--priority', 'Highest');
    expect(await run('get', 'ACME-1')).toContain('Priority: Highest');
  });

  it('get shows the new description, labels and fix version', async () => {
    await run('edit', 'ACME-1', '--desc', 'marker body', '--labels', 'a', '--add-fix-version', 'v1.0.41');
    const shown = await run('get', 'ACME-1');
    expect(shown).toContain('marker body');
    expect(shown).toContain('Labels: a');
    expect(shown).toContain('Fix versions: v1.1.3, v1.0.41');
  });
});

describe('link: the printed line and both ends read back the same direction', () => {
  const reads = async (a: string, b: string, relation: string): Promise<void> => {
    expect(await run('links', a)).toContain(`${a} ${relation} ${b}`);
  };

  const stored = async (blocker: string, blocked: string): Promise<void> => {
    const raw = async (key: string) =>
      ((await jira.request('GET', `/issue/${key}?fields=issuelinks`)) as { fields: { issuelinks: unknown[] } }).fields.issuelinks;
    expect(await raw(blocker)).toMatchObject([{ outwardIssue: { key: blocked } }]);
    expect(await raw(blocked)).toMatchObject([{ inwardIssue: { key: blocker } }]);
  };

  it('--blocks: A blocks B, B is blocked by A', async () => {
    const printed = await run('link', 'ACME-1', '--blocks', 'ACME-2');
    await stored('ACME-1', 'ACME-2');
    await reads('ACME-1', 'ACME-2', 'blocks');
    await reads('ACME-2', 'ACME-1', 'is blocked by');
    expect(printed).toBe('Linked: ACME-1 blocks ACME-2');
  });

  it('--blocked-by: A is blocked by B, B blocks A', async () => {
    const printed = await run('link', 'ACME-1', '--blocked-by', 'ACME-2', '--backlog');
    await stored('ACME-2', 'ACME-1');
    await reads('ACME-1', 'ACME-2', 'is blocked by');
    await reads('ACME-2', 'ACME-1', 'blocks');
    expect(printed).toBe('Linked: ACME-2 blocks ACME-1');
  });

  it('bare Relates: printed in the words links shows', async () => {
    const printed = await run('link', 'ACME-1', 'ACME-2', '--type', 'Relates');
    await reads('ACME-1', 'ACME-2', 'relates to');
    await reads('ACME-2', 'ACME-1', 'relates to');
    expect(printed).toBe('Linked: ACME-1 relates to ACME-2');
  });
});

describe('transition: the status read back is the one asked for', () => {
  it('In Progress lands', async () => {
    await run('transition', 'ACME-1', 'In Review');
    expect(jira.read('ACME-1', 'status')).toMatchObject({ name: 'In Review' });
    expect(await run('get', 'ACME-1', '--short')).toContain('In Review');
  });

  it('Done on a versionless issue lands the status and the stamped fix version', async () => {
    await run('transition', 'ACME-2', 'Done');
    expect(jira.read('ACME-2', 'status')).toMatchObject({ name: 'Done' });
    expect(names(jira.read('ACME-2', 'fixVersions'))).toEqual(['v1.1.3']);
  });
});

describe('fix-version and affects-version verbs land', () => {
  it('fix-version --add / --remove', async () => {
    await run('fix-version', 'ACME-1', '--add', 'v1.0.41');
    expect(names(jira.read('ACME-1', 'fixVersions')).sort()).toEqual(['v1.0.41', 'v1.1.3']);
    await run('fix-version', 'ACME-1', '--remove', 'v1.1.3');
    expect(names(jira.read('ACME-1', 'fixVersions'))).toEqual(['v1.0.41']);
  });

  it('affects-version --add / --remove', async () => {
    await run('affects-version', 'ACME-1', '--add', 'v1.1.3');
    expect(names(jira.read('ACME-1', 'versions'))).toEqual(['v1.1.3']);
    await run('affects-version', 'ACME-1', '--remove', 'v1.1.3');
    expect(names(jira.read('ACME-1', 'versions'))).toEqual([]);
  });
});

describe('writes fail loud when Jira drops them', () => {
  it('transition', async () => {
    jira.dropped.add('status');
    await expect(run('transition', 'ACME-1', 'In Review')).rejects.toThrow(/was not changed/);
    expect(out.join('\n')).not.toContain('→');
  });

  it('fix-version verb', async () => {
    jira.dropped.add('fixVersions');
    await expect(run('fix-version', 'ACME-1', '--add', 'v1.0.41')).rejects.toThrow(/was not changed/);
  });

  it('affects-version verb', async () => {
    jira.dropped.add('versions');
    await expect(run('affects-version', 'ACME-1', '--add', 'v1.1.3')).rejects.toThrow(/was not changed/);
  });

  it('link', async () => {
    jira.dropped.add('issuelinks');
    await expect(run('link', 'ACME-1', '--blocks', 'ACME-2')).rejects.toThrow(/was not changed/);
    expect(out.join('\n')).not.toContain('Linked');
  });
});

describe('version write whose read-back fails reports applied and not verified', () => {
  const distIndex = fileURLToPath(new URL('../../dist/index.js', import.meta.url));
  let server: Server;
  let port = 0;
  let root = '';
  let failReadBack = false;
  let readBackBody: string | undefined;
  let failPut = false;
  let puts = 0;
  let heldVersions: Named[] = [];

  beforeEach(async () => {
    root = mkdtempSync(join(tmpdir(), 'readback-cli-'));
    mkdirSync(join(root, 'release'), { recursive: true });
    failReadBack = false;
    readBackBody = undefined;
    failPut = false;
    puts = 0;
    heldVersions = [fixVersion('v1.1.3')];
    server = createServer((req, res) => {
      let raw = '';
      req.on('data', (chunk) => { raw += String(chunk); });
      req.on('end', () => {
        const path = (req.url ?? '').replace(/^\/rest\/api\/3/, '');
        if (req.method === 'GET' && path === '/project/ACME/versions') {
          res.writeHead(200, { 'content-type': 'application/json' });
          res.end(JSON.stringify(recorded.versions));
          return;
        }
        if (req.method === 'GET' && path === '/issue/ACME-1?fields=status,labels,fixVersions') {
          res.writeHead(200, { 'content-type': 'application/json' });
          res.end(JSON.stringify({ fields: { status: recorded.status, labels: [], fixVersions: heldVersions } }));
          return;
        }
        if (req.method === 'PUT' && path === '/issue/ACME-1') {
          puts += 1;
          if (failPut) {
            res.writeHead(503, { 'content-type': 'text/plain', 'retry-after': '0' });
            res.end('Service Unavailable');
            return;
          }
          const body = JSON.parse(raw || '{}') as { fields?: { fixVersions?: Named[] }; update?: { fixVersions?: Array<{ add?: Named }> } };
          if (body.fields?.fixVersions) heldVersions = body.fields.fixVersions.map((v) => fixVersion(v.name));
          for (const op of body.update?.fixVersions ?? []) {
            if (op.add && !heldVersions.some((v) => v.name === op.add!.name)) heldVersions.push(fixVersion(op.add.name));
          }
          res.writeHead(204);
          res.end();
          return;
        }
        if (req.method === 'GET' && path === '/issue/ACME-1?fields=fixVersions') {
          if (failReadBack) {
            res.writeHead(503, { 'content-type': 'text/plain', 'retry-after': '0' });
            res.end('Service Unavailable');
            return;
          }
          res.writeHead(200, { 'content-type': 'application/json' });
          res.end(readBackBody ?? JSON.stringify({ key: 'ACME-1', fields: { fixVersions: heldVersions } }));
          return;
        }
        res.writeHead(404, { 'content-type': 'text/plain' });
        res.end(`unmodelled ${req.method} ${path}`);
      });
    });
    await new Promise<void>((resolve) => server.listen(0, '127.0.0.1', resolve));
    port = (server.address() as { port: number }).port;
  });

  afterEach(async () => {
    await new Promise<void>((resolve) => server.close(() => resolve()));
    rmSync(root, { recursive: true, force: true });
  });

  const runCli = (args: string[]): Promise<{ code: number | null; stdout: string; stderr: string }> =>
    new Promise((resolve, reject) => {
      const child = spawn(process.execPath, [distIndex, ...args], {
        env: {
          PATH: process.env.PATH,
          HOME: root,
          HIMMEL_CONFIG_DIR: join(root, 'conf'),
          HIMMEL_RELEASE_STATE_DIR: join(root, 'release'),
          HIMMEL_ADMISSIONS_LEDGER: join(root, 'admissions.jsonl'),
          HANDOVER_DIR: join(root, 'handover'),
          HIMMEL_SECRETS_KEYRING: 'off',
          JIRA_TEST_NO_INSTALL_ENV: '1',
          NODE_ENV: 'test',
          JIRA_BASE_URL: `http://127.0.0.1:${port}`,
          JIRA_ALLOW_HOST: `127.0.0.1:${port}`,
          JIRA_EMAIL: 'fixture@example.invalid',
          JIRA_API_TOKEN: 'fixture-token',
          JIRA_PROJECT_KEY: 'ACME',
        },
        stdio: ['ignore', 'pipe', 'pipe'],
      });
      let stdout = '';
      let stderr = '';
      child.stdout.on('data', (d) => { stdout += String(d); });
      child.stderr.on('data', (d) => { stderr += String(d); });
      child.on('error', reject);
      child.on('close', (code) => resolve({ code, stdout, stderr }));
    });

  it.each([
    ['fix-version --add', ['fix-version', 'ACME-1', '--add', 'v1.0.41']],
    ['edit --fix-version', ['edit', 'ACME-1', '--fix-version', 'v1.0.41']],
  ])('%s: read-back 503 after PUT reports applied and not verified, exits 1', async (_label, args) => {
    failReadBack = true;
    const res = await runCli(args);
    expect(puts).toBe(1);
    expect(res.code).toBe(1);
    expect(res.stdout).toBe('');
    expect(res.stderr.trim()).toBe(
      'PUT applied for ACME-1 (v1.0.41) but the read-back failed: HTTP 503: Service Unavailable; check with get before retrying',
    );
  });

  it.each([
    ['fix-version --add', ['fix-version', 'ACME-1', '--add', 'v1.0.41']],
    ['edit --fix-version', ['edit', 'ACME-1', '--fix-version', 'v1.0.41']],
  ])('%s: PUT 503 itself does not claim PUT applied', async (_label, args) => {
    failPut = true;
    const res = await runCli(args);
    expect(puts).toBe(1);
    expect(res.code).toBe(1);
    expect(res.stderr).not.toContain('PUT applied');
    expect(res.stderr).toContain('HTTP 503');
  });

  it.each([
    ['fix-version --add (missing fixVersions)', ['fix-version', 'ACME-1', '--add', 'v1.0.41'], JSON.stringify({ key: 'ACME-1', fields: {} })],
    ['edit --fix-version (missing fixVersions)', ['edit', 'ACME-1', '--fix-version', 'v1.0.41'], JSON.stringify({ key: 'ACME-1', fields: {} })],
    ['fix-version --add (null body)', ['fix-version', 'ACME-1', '--add', 'v1.0.41'], 'null'],
    ['edit --fix-version (null body)', ['edit', 'ACME-1', '--fix-version', 'v1.0.41'], 'null'],
  ])('%s: read-back 200 without fixVersions list reports applied and not verified, exits 1', async (_label, args, body) => {
    readBackBody = body;
    const res = await runCli(args);
    expect(puts).toBe(1);
    expect(res.code).toBe(1);
    expect(res.stdout).toBe('');
    expect(res.stderr.trim()).toBe(
      'PUT applied for ACME-1 (v1.0.41) but the read-back failed: read-back returned no fixVersions list; check with get before retrying',
    );
  });

  it('fix-version --add: healthy read-back output is unchanged byte for byte', async () => {
    const res = await runCli(['fix-version', 'ACME-1', '--add', 'v1.0.41']);
    expect(res.code).toBe(0);
    expect(res.stdout).toBe('ACME-1 fixVersion +v1.0.41\n');
    expect(res.stderr).toBe('ARRIVAL-LEFT-OUT ACME-1 v1.0.41: no release is declared\n');
  });

  it('edit --fix-version: healthy read-back output is unchanged byte for byte', async () => {
    const res = await runCli(['edit', 'ACME-1', '--fix-version', 'v1.0.41']);
    expect(res.code).toBe(0);
    expect(res.stdout).toBe(`ACME-1 edited\nbrowse: http://127.0.0.1:${port}/browse/ACME-1\n`);
    expect(res.stderr).toBe('ARRIVAL-LEFT-OUT ACME-1 v1.0.41: no release is declared\n');
  });
});
