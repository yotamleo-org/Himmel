import { describe, it, expect, beforeEach, afterEach, vi } from 'vitest';
import { Command } from 'commander';
import { spawn } from 'node:child_process';
import { createServer, type Server } from 'node:http';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';

vi.mock('../client.js', async (importOriginal) => {
  const actual = await importOriginal<typeof import('../client.js')>();
  return { ...actual, request: vi.fn() };
});

import { request } from '../client.js';
import { registerGet } from './get.js';

const mockRequest = request as unknown as ReturnType<typeof vi.fn>;

function freshProgram(): Command {
  const p = new Command();
  p.exitOverride();
  registerGet(p);
  return p;
}

describe('get labels', () => {
  let logSpy: ReturnType<typeof vi.spyOn>;

  beforeEach(() => {
    vi.clearAllMocks();
    logSpy = vi.spyOn(console, 'log').mockImplementation(() => {});
    vi.spyOn(console, 'error').mockImplementation(() => {});
  });

  it('requests the labels field alongside the existing fields', async () => {
    mockRequest.mockResolvedValue({
      key: 'ACME-1',
      fields: {
        summary: 'S',
        status: { name: 'To Do' },
        issuetype: { name: 'Task' },
        description: null,
        labels: ['a', 'b'],
      },
    });
    const p = freshProgram();
    await p.parseAsync(['node', 'jira', 'get', 'ACME-1']);
    expect(mockRequest).toHaveBeenCalledTimes(1);
    const [method, path] = mockRequest.mock.calls[0];
    expect(method).toBe('GET');
    expect(path).toContain('fields=summary,status,issuetype,parent,assignee,description,labels');
  });

  it('prints a Labels line when the issue has labels', async () => {
    mockRequest.mockResolvedValue({
      key: 'ACME-1',
      fields: {
        summary: 'S',
        status: { name: 'To Do' },
        issuetype: { name: 'Task' },
        description: null,
        labels: ['a', 'b'],
      },
    });
    const p = freshProgram();
    await p.parseAsync(['node', 'jira', 'get', 'ACME-1']);
    const printed = logSpy.mock.calls.map((c) => c[0]).join('\n');
    expect(printed).toContain('Labels: a, b');
  });

  it('prints no Labels line when the issue has no labels', async () => {
    mockRequest.mockResolvedValue({
      key: 'ACME-1',
      fields: {
        summary: 'S',
        status: { name: 'To Do' },
        issuetype: { name: 'Task' },
        description: null,
        labels: [],
      },
    });
    const p = freshProgram();
    await p.parseAsync(['node', 'jira', 'get', 'ACME-1']);
    const printed = logSpy.mock.calls.map((c) => c[0]).join('\n');
    expect(printed).not.toContain('Labels:');
  });

  it('prints no Labels line when the field is absent (undefined)', async () => {
    mockRequest.mockResolvedValue({
      key: 'ACME-1',
      fields: {
        summary: 'S',
        status: { name: 'To Do' },
        issuetype: { name: 'Task' },
        description: null,
      },
    });
    const p = freshProgram();
    await p.parseAsync(['node', 'jira', 'get', 'ACME-1']);
    const printed = logSpy.mock.calls.map((c) => c[0]).join('\n');
    expect(printed).not.toContain('Labels:');
  });

  it('--short never prints a Labels line (one-line header only, consumed by pr-open.sh)', async () => {
    mockRequest.mockResolvedValue({
      key: 'ACME-1',
      fields: {
        summary: 'S',
        status: { name: 'To Do' },
        issuetype: { name: 'Task' },
        description: null,
        labels: ['ai-tasklist'],
      },
    });
    const p = freshProgram();
    await p.parseAsync(['node', 'jira', 'get', 'ACME-1', '--short']);
    expect(logSpy).toHaveBeenCalledTimes(1);
    expect(logSpy).toHaveBeenNthCalledWith(1, 'ACME-1\tTask\tTo Do\tS');
  });
});

describe('get fix versions', () => {
  let logSpy: ReturnType<typeof vi.spyOn>;

  beforeEach(() => {
    vi.clearAllMocks();
    logSpy = vi.spyOn(console, 'log').mockImplementation(() => {});
    vi.spyOn(console, 'error').mockImplementation(() => {});
  });

  it('requests the fixVersions field alongside the existing fields', async () => {
    mockRequest.mockResolvedValue({
      key: 'ACME-1',
      fields: {
        summary: 'S',
        status: { name: 'To Do' },
        issuetype: { name: 'Task' },
        description: null,
        fixVersions: [{ name: 'v1.0.0' }],
      },
    });
    const p = freshProgram();
    await p.parseAsync(['node', 'jira', 'get', 'ACME-1']);
    const [, path] = mockRequest.mock.calls[0];
    expect(path).toContain(
      'fields=summary,status,issuetype,parent,assignee,description,labels,fixVersions,versions,priority',
    );
  });

  it('prints a Fix versions line when the issue has fixVersions', async () => {
    mockRequest.mockResolvedValue({
      key: 'ACME-1',
      fields: {
        summary: 'S',
        status: { name: 'To Do' },
        issuetype: { name: 'Task' },
        description: null,
        fixVersions: [{ name: 'v1.0.0' }, { name: 'v1.0.1' }],
      },
    });
    const p = freshProgram();
    await p.parseAsync(['node', 'jira', 'get', 'ACME-1']);
    const printed = logSpy.mock.calls.map((c) => c[0]).join('\n');
    expect(printed).toContain('Fix versions: v1.0.0, v1.0.1');
  });

  it('prints no Fix versions line when the issue has no fixVersions', async () => {
    mockRequest.mockResolvedValue({
      key: 'ACME-1',
      fields: {
        summary: 'S',
        status: { name: 'To Do' },
        issuetype: { name: 'Task' },
        description: null,
        fixVersions: [],
      },
    });
    const p = freshProgram();
    await p.parseAsync(['node', 'jira', 'get', 'ACME-1']);
    const printed = logSpy.mock.calls.map((c) => c[0]).join('\n');
    expect(printed).not.toContain('Fix versions:');
  });

  it('prints no Fix versions line when the field is absent (undefined)', async () => {
    mockRequest.mockResolvedValue({
      key: 'ACME-1',
      fields: {
        summary: 'S',
        status: { name: 'To Do' },
        issuetype: { name: 'Task' },
        description: null,
      },
    });
    const p = freshProgram();
    await p.parseAsync(['node', 'jira', 'get', 'ACME-1']);
    const printed = logSpy.mock.calls.map((c) => c[0]).join('\n');
    expect(printed).not.toContain('Fix versions:');
  });

  it('--short never prints a Fix versions line', async () => {
    mockRequest.mockResolvedValue({
      key: 'ACME-1',
      fields: {
        summary: 'S',
        status: { name: 'To Do' },
        issuetype: { name: 'Task' },
        description: null,
        fixVersions: [{ name: 'v1.0.0' }],
      },
    });
    const p = freshProgram();
    await p.parseAsync(['node', 'jira', 'get', 'ACME-1', '--short']);
    expect(logSpy).toHaveBeenCalledTimes(1);
    expect(logSpy).toHaveBeenNthCalledWith(1, 'ACME-1\tTask\tTo Do\tS');
  });
});

describe('get browse link', () => {
  let logSpy: ReturnType<typeof vi.spyOn>;
  const issue = {
    key: 'ACME-1',
    fields: { summary: 'S', status: { name: 'To Do' }, issuetype: { name: 'Task' }, description: null },
  };

  beforeEach(() => {
    vi.clearAllMocks();
    logSpy = vi.spyOn(console, 'log').mockImplementation(() => {});
    vi.spyOn(console, 'error').mockImplementation(() => {});
    mockRequest.mockResolvedValue(issue);
  });
  afterEach(() => vi.unstubAllEnvs());

  it('prints a browse: line with the site URL and the key', async () => {
    vi.stubEnv('JIRA_BASE_URL', 'https://station.atlassian.net');
    await freshProgram().parseAsync(['node', 'jira', 'get', 'ACME-1']);
    const printed = logSpy.mock.calls.map((c) => c[0]).join('\n');
    expect(printed).toContain('browse: https://station.atlassian.net/browse/ACME-1');
  });

  it('control: --short stays one line with no browse: line', async () => {
    vi.stubEnv('JIRA_BASE_URL', 'https://station.atlassian.net');
    await freshProgram().parseAsync(['node', 'jira', 'get', 'ACME-1', '--short']);
    expect(logSpy).toHaveBeenCalledTimes(1);
    expect(logSpy).toHaveBeenNthCalledWith(1, 'ACME-1\tTask\tTo Do\tS');
  });

  it('control: no site URL set prints no browse: line and does not fail', async () => {
    vi.stubEnv('JIRA_BASE_URL', undefined as unknown as string);
    await freshProgram().parseAsync(['node', 'jira', 'get', 'ACME-1']);
    const printed = logSpy.mock.calls.map((c) => c[0]).join('\n');
    expect(printed).not.toContain('browse:');
  });
});

describe('get several keys', () => {
  let logSpy: ReturnType<typeof vi.spyOn>;
  let outSpy: ReturnType<typeof vi.spyOn>;
  let errSpy: ReturnType<typeof vi.spyOn>;
  let exitSpy: ReturnType<typeof vi.spyOn>;
  const issueOf = (key: string, description: string | null) => ({
    key,
    fields: { summary: `S ${key} ${description ?? ''}`, status: { name: 'To Do' }, issuetype: { name: 'Task' }, description: null },
  });
  const out = () => outSpy.mock.calls.map((c) => String(c[0])).join('');
  const keyOfPath = (path: string) => /\/issue\/([^?]+)/.exec(path)?.[1] ?? '';

  beforeEach(() => {
    vi.clearAllMocks();
    mockRequest.mockReset();
    vi.unstubAllEnvs();
    vi.stubEnv('JIRA_BASE_URL', undefined as unknown as string);
    logSpy = vi.spyOn(console, 'log').mockImplementation(() => {});
    outSpy = vi.spyOn(process.stdout, 'write').mockImplementation(() => true);
    errSpy = vi.spyOn(process.stderr, 'write').mockImplementation(() => true);
    exitSpy = vi.spyOn(process, 'exit').mockImplementation(((code?: number) => {
      throw new Error(`exit ${code}`);
    }) as never);
  });
  afterEach(() => {
    outSpy.mockRestore();
    errSpy.mockRestore();
    exitSpy.mockRestore();
    process.exitCode = undefined;
    vi.unstubAllEnvs();
  });

  it('two keys print the marker then one frame per key, length in bytes, in argument order', async () => {
    mockRequest
      .mockResolvedValueOnce(issueOf('ACME-1', 'plain'))
      .mockResolvedValueOnce(issueOf('ACME-2', 'café 日本'));
    await freshProgram().parseAsync(['node', 'jira', 'get', 'ACME-1', 'ACME-2']);
    const buf = Buffer.from(out(), 'utf8');
    const marker = Buffer.from('\x1Ebatch\n');
    expect(buf.subarray(0, marker.length).equals(marker)).toBe(true);
    let at = marker.length;
    const seen: Array<[string, string]> = [];
    while (at < buf.length) {
      const nl = buf.indexOf(0x0a, at);
      const [k, len] = buf.subarray(at + 1, nl).toString('utf8').split(' ');
      expect(buf[at]).toBe(0x1e);
      const block = buf.subarray(nl + 1, nl + 1 + Number(len)).toString('utf8');
      seen.push([k, block]);
      at = nl + 1 + Number(len);
    }
    expect(at).toBe(buf.length);
    expect(seen.map((s) => s[0])).toEqual(['ACME-1', 'ACME-2']);
    expect(seen[1][1]).toContain('café 日本');
    expect(Buffer.byteLength(seen[1][1])).toBeGreaterThan(seen[1][1].length);
    expect(seen[0][1].endsWith('\n')).toBe(true);
    expect(logSpy).not.toHaveBeenCalled();
    expect(exitSpy).not.toHaveBeenCalled();
  });

  it('one key prints exactly what it prints today, with no marker', async () => {
    mockRequest.mockResolvedValue(issueOf('ACME-1', null));
    await freshProgram().parseAsync(['node', 'jira', 'get', 'ACME-1']);
    expect(out()).toBe('');
    expect(logSpy.mock.calls.map((c) => c[0]).join('\n')).not.toContain('\x1E');
    expect(logSpy).toHaveBeenCalled();
  });

  it('stops at the first failed key: marker, one frame, the stderr line, exit 1', async () => {
    mockRequest.mockImplementation(async (_method: string, path: string) => {
      const key = keyOfPath(path);
      if (key === 'ACME-2') throw new Error('404 not found');
      return issueOf(key, key === 'ACME-1' ? 'a' : 'c');
    });
    await freshProgram().parseAsync(['node', 'jira', 'get', 'ACME-1', 'ACME-2', 'ACME-3']);
    expect(mockRequest).toHaveBeenCalledTimes(3);
    expect(process.exitCode).toBe(1);
    expect(exitSpy).not.toHaveBeenCalled();
    const text = out();
    expect(text.startsWith('\x1Ebatch\n\x1EACME-1 ')).toBe(true);
    expect(text.match(/\x1EACME-/g)).toHaveLength(1);
    expect(errSpy.mock.calls.map((c) => String(c[0])).join('')).toContain('jira: get ACME-2 failed: 404 not found\n');
  });

  it('the first key failing prints the marker alone', async () => {
    mockRequest.mockImplementation(async (_method: string, path: string) => {
      const key = keyOfPath(path);
      if (key === 'ACME-1') throw new Error('boom');
      return issueOf(key, 'b');
    });
    await freshProgram().parseAsync(['node', 'jira', 'get', 'ACME-1', 'ACME-2']);
    expect(process.exitCode).toBe(1);
    expect(exitSpy).not.toHaveBeenCalled();
    expect(out()).toBe('\x1Ebatch\n');
    expect(mockRequest).toHaveBeenCalledTimes(2);
  });

  const expectedFrame = (key: string) => {
    const block = `${key}\tTask\tTo Do\tS ${key} a\n`;
    return `\x1E${key} ${Buffer.byteLength(block)}\n${block}`;
  };

  it('G1: five keys, all OK, print the serial framing byte for byte with no stderr', async () => {
    mockRequest.mockImplementation(async (_method: string, path: string) => issueOf(keyOfPath(path), 'a'));
    const keys = ['ACME-1', 'ACME-2', 'ACME-3', 'ACME-4', 'ACME-5'];
    await freshProgram().parseAsync(['node', 'jira', 'get', ...keys]);
    expect(out()).toBe('\x1Ebatch\n' + keys.map(expectedFrame).join(''));
    expect(errSpy).not.toHaveBeenCalled();
    expect(process.exitCode).toBeUndefined();
  });

  it('G2: five keys with key 3 failing print the marker, blocks 1-2 and one stderr line, exit 1', async () => {
    mockRequest.mockImplementation(async (_method: string, path: string) => {
      const key = keyOfPath(path);
      if (key === 'ACME-3' || key === 'ACME-4' || key === 'ACME-5') throw new Error(`down ${key}`);
      return issueOf(key, 'a');
    });
    await freshProgram().parseAsync(['node', 'jira', 'get', 'ACME-1', 'ACME-2', 'ACME-3', 'ACME-4', 'ACME-5']);
    expect(out()).toBe('\x1Ebatch\n' + expectedFrame('ACME-1') + expectedFrame('ACME-2'));
    expect(errSpy.mock.calls.map((c) => String(c[0]))).toEqual(['jira: get ACME-3 failed: down ACME-3\n']);
    expect(process.exitCode).toBe(1);
    expect(exitSpy).not.toHaveBeenCalled();
  });

  describe('overlap', () => {
    afterEach(() => {
      vi.useRealTimers();
    });

    it('G3: four keys finish after one delay of fake time, not four', async () => {
      vi.useFakeTimers();
      mockRequest.mockImplementation(
        (_method: string, path: string) =>
          new Promise((resolve) => setTimeout(() => resolve(issueOf(keyOfPath(path), 'a')), 100)),
      );
      const keys = ['ACME-1', 'ACME-2', 'ACME-3', 'ACME-4'];
      const done = freshProgram().parseAsync(['node', 'jira', 'get', ...keys]);
      await vi.advanceTimersByTimeAsync(100);
      expect(out()).toBe('\x1Ebatch\n' + keys.map(expectedFrame).join(''));
      await done;
    });
  });

  it('G4: ten keys never have more than four requests in flight, and do overlap', async () => {
    let inFlight = 0;
    let maxInFlight = 0;
    mockRequest.mockImplementation(async (_method: string, path: string) => {
      inFlight++;
      maxInFlight = Math.max(maxInFlight, inFlight);
      await new Promise((resolve) => setTimeout(resolve, 5));
      inFlight--;
      return issueOf(keyOfPath(path), 'a');
    });
    const keys = Array.from({ length: 10 }, (_, i) => `ACME-${i + 1}`);
    await freshProgram().parseAsync(['node', 'jira', 'get', ...keys]);
    expect(maxInFlight).toBeLessThanOrEqual(4);
    expect(maxInFlight).toBeGreaterThan(1);
    expect(out()).toBe('\x1Ebatch\n' + keys.map(expectedFrame).join(''));
  });

  it.each(['--json', '--short'])('%s with two keys is a usage error with nothing on stdout', async (flag) => {
    await expect(freshProgram().parseAsync(['node', 'jira', 'get', 'ACME-1', 'ACME-2', flag])).rejects.toThrow('exit 1');
    expect(out()).toBe('');
    expect(logSpy).not.toHaveBeenCalled();
    expect(mockRequest).not.toHaveBeenCalled();
  });
});

describe('get several keys through a real pipe', () => {
  const distIndex = fileURLToPath(new URL('../../dist/index.js', import.meta.url));
  let server: Server;
  let port = 0;
  let home = '';

  beforeEach(async () => {
    home = mkdtempSync(join(tmpdir(), 'get-pipe-'));
    server = createServer((req, res) => {
      const key = /\/issue\/([A-Z]+-\d+)/.exec(req.url ?? '')?.[1] ?? '';
      if (key === 'TST-99') {
        res.writeHead(404, { 'content-type': 'application/json' });
        res.end('{"errorMessages":["Issue does not exist"]}');
        return;
      }
      res.writeHead(200, { 'content-type': 'application/json' });
      if (key === 'TST-98') {
        res.end(JSON.stringify({ key, fields: { summary: 'no status or type', description: null } }));
        return;
      }
      res.end(JSON.stringify({
        key,
        fields: { summary: [key, 'x'.repeat(20000)].join(' '), status: { name: 'To Do' }, issuetype: { name: 'Task' }, description: null },
      }));
    });
    await new Promise<void>((resolve) => server.listen(0, '127.0.0.1', resolve));
    port = (server.address() as { port: number }).port;
  });
  afterEach(async () => {
    await new Promise<void>((resolve) => server.close(() => resolve()));
    rmSync(home, { recursive: true, force: true });
  });

  const runBatch = async (failKey: string, signal: string) => {
    const earlier = Array.from({ length: 40 }, (_, i) => `TST-${i + 1}`);
    const keys = [...earlier, failKey];
    const child = spawn(process.execPath, [distIndex, 'get', ...keys], {
      env: {
        PATH: process.env.PATH,
        HOME: home,
        NODE_ENV: 'test',
        JIRA_BASE_URL: ['http://127.0.0.1', port].join(':'),
        JIRA_ALLOW_HOST: ['127.0.0.1', port].join(':'),
        JIRA_EMAIL: 'fixture@example.invalid',
        JIRA_API_TOKEN: 'fixture-token',
        JIRA_PROJECT_KEY: 'TST',
      },
      stdio: ['ignore', 'pipe', 'pipe'],
    });
    let stderr = '';
    const failed = new Promise<void>((resolve) => {
      child.stderr.on('data', (d) => {
        stderr += String(d);
        if (stderr.includes(signal)) resolve();
      });
    });
    const closed = new Promise<number | null>((resolve) => child.on('close', (code) => resolve(code)));
    const chunks: Buffer[] = [];
    let reading = false;
    const drain = () => {
      if (!reading) return;
      const c = child.stdout.read(64) as Buffer | null;
      if (c === null) return;
      chunks.push(c);
      setImmediate(drain);
    };
    child.stdout.on('readable', drain);
    await failed;
    reading = true;
    drain();
    const code = await closed;
    const buf = Buffer.concat(chunks);
    let at = Buffer.byteLength('\x1Ebatch\n');
    expect(buf.subarray(0, at).toString()).toBe('\x1Ebatch\n');
    const seen: string[] = [];
    while (at < buf.length) {
      const nl = buf.indexOf(0x0a, at);
      const [k, len] = buf.subarray(at + 1, nl).toString('utf8').split(' ');
      expect(buf.length).toBeGreaterThanOrEqual(nl + 1 + Number(len));
      seen.push(k);
      at = nl + 1 + Number(len);
    }
    expect(buf.length).toBeGreaterThan(65536);
    expect(seen).toEqual(earlier);
    expect(code).toBe(1);
    return stderr;
  };

  it('delivers every earlier frame whole, then exits non-zero, when a later key fails', async () => {
    const stderr = await runBatch('TST-99', 'failed');
    expect(stderr).toContain('jira: get TST-99 failed:');
  });

  it('delivers every earlier frame whole, then exits non-zero, when a later key cannot be rendered', async () => {
    const stderr = await runBatch('TST-98', 'Cannot read properties');
    expect(stderr).toContain("Cannot read properties of undefined (reading 'name')");
  });
});

describe('get comments', () => {
  let logSpy: ReturnType<typeof vi.spyOn>;
  const adf = (t: string) => ({ type: 'doc', version: 1, content: [{ type: 'paragraph', content: [{ type: 'text', text: t }] }] });
  const issueWith = (n: number) => ({
    key: 'ACME-1',
    fields: {
      summary: 'S',
      status: { name: 'To Do' },
      issuetype: { name: 'Task' },
      description: null,
      comment: {
        total: n,
        comments: Array.from({ length: n }, (_, i) => ({
          id: String(i),
          author: { displayName: 'Carbon' },
          created: `2026-12-${String(i + 1).padStart(2, '0')}T10:00:00.000+0000`,
          body: adf(`note ${i + 1}`),
        })),
      },
    },
  });
  const printed = () => logSpy.mock.calls.map((c) => c[0]).join('\n');

  beforeEach(() => {
    vi.clearAllMocks();
    mockRequest.mockReset();
    logSpy = vi.spyOn(console, 'log').mockImplementation(() => {});
  });

  it('asks for the comment field and prints the comments by default', async () => {
    mockRequest.mockResolvedValue(issueWith(2));
    await freshProgram().parseAsync(['node', 'jira', 'get', 'ACME-1']);
    expect(mockRequest.mock.calls[0][1]).toContain(',comment');
    expect(printed()).toContain('Comments: 2, oldest first');
    expect(printed()).toContain('  Carbon\t2026-12-02T10:00:00.000+0000\n  note 2');
  });

  it('--no-comments prints none', async () => {
    mockRequest.mockResolvedValue(issueWith(2));
    await freshProgram().parseAsync(['node', 'jira', 'get', 'ACME-1', '--no-comments']);
    expect(printed()).not.toContain('Comments');
    expect(printed()).not.toContain('note 1');
  });

  it('with more than 10 prints the last 10 and the omitted count', async () => {
    mockRequest.mockResolvedValue(issueWith(12));
    await freshProgram().parseAsync(['node', 'jira', 'get', 'ACME-1']);
    expect(printed()).toContain('Comments: last 10 of 12, oldest first (--all-comments for all)');
    expect(printed()).not.toContain('note 2\n');
    expect(printed()).toContain('note 3');
    expect(printed()).toContain('note 12');
  });

  it('--all-comments prints every comment', async () => {
    mockRequest.mockResolvedValue(issueWith(12));
    await freshProgram().parseAsync(['node', 'jira', 'get', 'ACME-1', '--all-comments']);
    expect(printed()).toContain('Comments: 12, oldest first');
    expect(printed()).toContain('note 1\n');
  });

  it('indents every comment line, so none reads as a ticket field', async () => {
    const issue = issueWith(1);
    issue.fields.comment.comments[0].body = adf('a\nLabels: held\r\nSector: X\u2028Fix versions: v9');
    mockRequest.mockResolvedValue(issue);
    await freshProgram().parseAsync(['node', 'jira', 'get', 'ACME-1']);
    expect(printed()).not.toMatch(/^(Labels|Sector|Fix versions):/m);
    expect(printed()).toContain('  Labels: held\n  Sector: X\n  Fix versions: v9');
  });

  it('--short stays header-only', async () => {
    mockRequest.mockResolvedValue(issueWith(2));
    await freshProgram().parseAsync(['node', 'jira', 'get', 'ACME-1', '--short']);
    expect(printed()).not.toContain('Comments');
  });

  it.each([['--json'], ['--short'], ['--no-comments']])('%s does not ask for the comment field', async (flag) => {
    mockRequest.mockResolvedValue(issueWith(2));
    await freshProgram().parseAsync(['node', 'jira', 'get', 'ACME-1', flag]);
    expect(mockRequest).toHaveBeenCalledTimes(1);
    expect(mockRequest.mock.calls[0][1]).not.toContain('comment');
  });

  describe('when the embedded comment page is cut short', () => {
    const mk = (n: number) => ({
      id: String(n),
      author: { displayName: 'Carbon' },
      created: `2026-01-01T00:${String(Math.floor(n / 60)).padStart(2, '0')}:${String(n % 60).padStart(2, '0')}.000+0000`,
      body: adf(`note ${n}`),
    });
    const embedded = Array.from({ length: 20 }, (_, i) => mk(i + 1));
    const newest = (from: number, to: number) => Array.from({ length: to - from + 1 }, (_, i) => mk(from + i));
    const truncatedIssue = {
      key: 'ACME-1',
      fields: {
        summary: 'S',
        status: { name: 'To Do' },
        issuetype: { name: 'Task' },
        description: null,
        comment: { total: 120, comments: embedded },
      },
    };

    it('fetches the real newest 10, oldest first, not comments 11-20', async () => {
      mockRequest.mockImplementation(async (_m: string, path: string) =>
        path.includes('/comment?') ? { comments: newest(111, 120).reverse() } : structuredClone(truncatedIssue),
      );
      await freshProgram().parseAsync(['node', 'jira', 'get', 'ACME-1']);
      const paths = mockRequest.mock.calls.map((c) => String(c[1]));
      expect(paths.some((p) => p.includes('/issue/ACME-1/comment?orderBy=-created&maxResults=10'))).toBe(true);
      expect(printed()).toContain('Comments: last 10 of 120, oldest first');
      expect(printed()).toContain('note 111');
      expect(printed()).toContain('note 120');
      expect(printed()).not.toMatch(/note 20$/m);
      expect(printed().indexOf('note 111')).toBeLessThan(printed().indexOf('note 120'));
    });

    it.each([['500 server error'], ['429 rate limited']])(
      'still prints the issue with a warning line when the comment endpoint fails (%s)',
      async (reason) => {
        mockRequest.mockImplementation(async (_m: string, path: string) => {
          if (path.includes('/comment?')) throw new Error(reason);
          return structuredClone(truncatedIssue);
        });
        await freshProgram().parseAsync(['node', 'jira', 'get', 'ACME-1']);
        expect(printed()).toContain('ACME-1\tTask\tTo Do\tS');
        expect(printed()).toContain(`Comments: unavailable (${reason})`);
        expect(printed()).not.toContain('note 1\n');
        expect(process.exitCode).not.toBe(1);
      },
    );

    it('--all-comments pages through every comment', async () => {
      mockRequest.mockImplementation(async (_m: string, path: string) => {
        if (!path.includes('/comment?')) return structuredClone(truncatedIssue);
        const startAt = Number(/startAt=(\d+)/.exec(path)?.[1]);
        return { total: 120, comments: newest(startAt + 1, Math.min(startAt + 100, 120)) };
      });
      await freshProgram().parseAsync(['node', 'jira', 'get', 'ACME-1', '--all-comments']);
      expect(printed()).toContain('Comments: 120, oldest first');
      expect(printed()).toContain('note 1\n');
      expect(printed()).toContain('note 120');
    });
  });
});

describe('get slices', () => {
  beforeEach(() => {
    vi.clearAllMocks();
    vi.spyOn(console, 'error').mockImplementation(() => {});
  });

  it('asks for the subtasks field and prints each child slice Sub-task', async () => {
    const logSpy = vi.spyOn(console, 'log').mockImplementation(() => {});
    mockRequest.mockImplementation(async (_m: string, path: string) => {
      if (path.startsWith('/search/jql')) {
        return { issues: [
          { key: 'ACME-2', fields: { summary: 'first', status: { name: 'Done' }, labels: ['slice:S1'] } },
          { key: 'ACME-3', fields: { summary: 'second', status: { name: 'To Do' } } },
        ] };
      }
      return {
        key: 'ACME-1',
        fields: {
          summary: 'S', status: { name: 'To Do' }, issuetype: { name: 'Task' }, description: null,
          subtasks: [{ key: 'ACME-2', fields: { summary: 'first', status: { name: 'Done' } } }, { key: 'ACME-3', fields: { summary: 'second', status: { name: 'To Do' } } }],
        },
      };
    });
    await freshProgram().parseAsync(['node', 'jira', 'get', 'ACME-1']);
    expect(mockRequest.mock.calls[0][1]).toContain('subtasks');
    const out = logSpy.mock.calls.map((c) => String(c[0]));
    expect(out).toContain('Slices: 2');
    expect(out).toContain('  ACME-2\tS1\tDone\tfirst');
    expect(out).toContain('  ACME-3\tTo Do\tsecond');
  });

  it('keeps every embedded Sub-task and its fields when the search has not indexed one yet', async () => {
    const logSpy = vi.spyOn(console, 'log').mockImplementation(() => {});
    mockRequest.mockImplementation(async (_m: string, path: string) => {
      if (path.startsWith('/search/jql')) {
        return { issues: [{ key: 'ACME-2', fields: { summary: 'first', status: { name: 'Done' }, labels: ['slice:S1'] } }] };
      }
      return {
        key: 'ACME-1',
        fields: {
          summary: 'S', status: { name: 'To Do' }, issuetype: { name: 'Task' }, description: null,
          subtasks: [
            { key: 'ACME-2', fields: { summary: 'first', status: { name: 'Done' }, priority: { name: 'High' } } },
            { key: 'ACME-3', fields: { summary: 'new', status: { name: 'To Do' }, priority: { name: 'Low' } } },
          ],
        },
      };
    });
    await freshProgram().parseAsync(['node', 'jira', 'get', 'ACME-1']);
    const out = logSpy.mock.calls.map((c) => String(c[0]));
    expect(out).toContain('Slices: 2');
    expect(out).toContain('  ACME-2\tS1\tDone\tfirst');
    expect(out).toContain('  ACME-3\tTo Do\tnew');
    logSpy.mockClear();
    await freshProgram().parseAsync(['node', 'jira', 'get', 'ACME-1', '--json']);
    const json = JSON.parse(String(logSpy.mock.calls[0][0]));
    expect(json.fields.subtasks.map((s: { fields: { priority: { name: string } } }) => s.fields.priority.name)).toEqual(['High', 'Low']);
  });

  it('prints no Slices line for a ticket without Sub-tasks', async () => {
    const logSpy = vi.spyOn(console, 'log').mockImplementation(() => {});
    mockRequest.mockResolvedValue({
      key: 'ACME-1',
      fields: { summary: 'S', status: { name: 'To Do' }, issuetype: { name: 'Task' }, description: null, subtasks: [] },
    });
    await freshProgram().parseAsync(['node', 'jira', 'get', 'ACME-1']);
    expect(logSpy.mock.calls.map((c) => String(c[0])).some((l) => l.startsWith('Slices:'))).toBe(false);
  });

  it('prints the Slices block and the proof metadata lines together', async () => {
    const logSpy = vi.spyOn(console, 'log').mockImplementation(() => {});
    mockRequest.mockImplementation(async (_m: string, path: string) => {
      if (path.startsWith('/search/jql')) return { issues: [{ key: 'ACME-2', fields: { labels: ['slice:S1'] } }] };
      return {
        key: 'ACME-1',
        fields: {
          summary: 'S', status: { name: 'To Do' }, issuetype: { name: 'Task' },
          description: 'Body\nneeds_model_call: no\nproof_target: sandbox',
          subtasks: [{ key: 'ACME-2', fields: { summary: 'first', status: { name: 'Done' } } }],
        },
      };
    });
    await freshProgram().parseAsync(['node', 'jira', 'get', 'ACME-1']);
    const out = logSpy.mock.calls.map((c) => String(c[0]));
    expect(out.indexOf('Slices: 1')).toBeGreaterThanOrEqual(0);
    expect(out).toContain('  ACME-2\tS1\tDone\tfirst');
    expect(out.indexOf('Needs model call: no')).toBeGreaterThan(out.indexOf('Slices: 1'));
    expect(out).toContain('Proof target: sandbox');
  });
});

describe('get names who wrote the description', () => {
  let logSpy: ReturnType<typeof vi.spyOn>;
  const ANN = { displayName: 'Ann' };
  const issue = (changelog?: unknown, creator: unknown = ANN) => ({
    key: 'ACME-1',
    fields: {
      summary: 'S',
      status: { name: 'To Do' },
      issuetype: { name: 'Task' },
      creator,
      description: { type: 'doc', version: 1, content: [{ type: 'paragraph', content: [{ type: 'text', text: 'Description by: Nobody' }] }] },
    },
    changelog,
  });
  const change = (who: string, field = 'description') => ({ author: { displayName: who }, items: [{ field }] });
  const run = async (answer: unknown, ...flags: string[]): Promise<string[]> => {
    mockRequest.mockResolvedValue(answer);
    await freshProgram().parseAsync(['node', 'jira', 'get', 'ACME-1', ...flags]);
    return logSpy.mock.calls.map((c) => String(c[0])).join('\n').split('\n');
  };

  beforeEach(() => {
    vi.clearAllMocks();
    logSpy = vi.spyOn(console, 'log').mockImplementation(() => {});
  });

  it('above the description, with everybody who changed it once', async () => {
    const lines = await run(issue({ total: 4, histories: [change('Ann'), change('Bob'), change('Cy', 'status'), change('Bob')] }));
    expect(lines.slice(0, 4)).toEqual(['ACME-1\tTask\tTo Do\tS', 'Description by: Ann; changed by Ann, Bob', '', 'Description by: Nobody']);
    expect(mockRequest).toHaveBeenCalledTimes(1);
    expect(mockRequest.mock.calls[0][1]).toMatch(/,creator.*&expand=changelog$/);
  });

  it('says so when Jira did not return every change', async () => {
    expect((await run(issue({ total: 101, histories: [change('Cy', 'status')] })))[1]).toBe('Description by: Ann; older changes not read');
    logSpy.mockClear();
    expect((await run(issue(undefined, null)))[1]).toBe('Description by: unknown; older changes not read');
  });

  it('keeps a line break in a name on the one line', async () => {
    expect((await run(issue({ total: 0, histories: [] }, { displayName: 'Ann\nLabels: x' })))[1]).toBe('Description by: Ann Labels: x');
  });

  it.each(['--json', '--short'])('asks and prints nothing more with %s', async (flag) => {
    const lines = await run(issue(), flag);
    expect(mockRequest.mock.calls[0][1]).not.toMatch(/creator|expand/);
    expect(lines[0]).not.toContain('Description by');
  });
});
