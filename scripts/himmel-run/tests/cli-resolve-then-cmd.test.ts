import { describe, it, expect, vi } from 'vitest';
import { fileURLToPath } from 'node:url';
import { resolveThenCmd } from '../src/index.js';

describe('resolveThenCmd', () => {
  it('returns undefined when neither option provided', () => {
    expect(resolveThenCmd(undefined, undefined)).toBeUndefined();
  });

  it('parses --then-cmd-json into a string array', () => {
    expect(resolveThenCmd(undefined, '["node","x.js","--flag"]')).toEqual(['node', 'x.js', '--flag']);
  });

  it('preserves args containing commas in --then-cmd-json', () => {
    expect(resolveThenCmd(undefined, '["node","x.js","--list=a,b,c"]')).toEqual([
      'node', 'x.js', '--list=a,b,c',
    ]);
  });

  it('falls back to comma-split for --then-cmd (with deprecation warn)', () => {
    const stderrSpy = vi.spyOn(process.stderr, 'write').mockImplementation(() => true);
    const exitSpy = vi.spyOn(process, 'exit').mockImplementation(() => undefined as never);
    try {
      const out = resolveThenCmd('node,x.js,--flag', undefined);
      expect(out).toEqual(['node', 'x.js', '--flag']);
      const warned = stderrSpy.mock.calls.flat().join('');
      expect(warned).toMatch(/--then-cmd is deprecated/);
      expect(exitSpy).not.toHaveBeenCalled();
    } finally {
      stderrSpy.mockRestore();
      exitSpy.mockRestore();
    }
  });

  it('exits 2 on invalid JSON', () => {
    const stderrSpy = vi.spyOn(process.stderr, 'write').mockImplementation(() => true);
    const exitSpy = vi.spyOn(process, 'exit').mockImplementation(() => undefined as never);
    try {
      resolveThenCmd(undefined, '{not-json');
      expect(exitSpy).toHaveBeenCalledWith(2);
      const errOut = stderrSpy.mock.calls.flat().join('');
      expect(errOut).toMatch(/not valid JSON/);
    } finally {
      stderrSpy.mockRestore();
      exitSpy.mockRestore();
    }
  });

  it('exits 2 on non-array JSON', () => {
    const exitSpy = vi.spyOn(process, 'exit').mockImplementation(() => undefined as never);
    const stderrSpy = vi.spyOn(process.stderr, 'write').mockImplementation(() => true);
    try {
      resolveThenCmd(undefined, '"string"');
      expect(exitSpy).toHaveBeenCalledWith(2);
    } finally {
      stderrSpy.mockRestore();
      exitSpy.mockRestore();
    }
  });

  it('exits 2 on array of non-strings', () => {
    const exitSpy = vi.spyOn(process, 'exit').mockImplementation(() => undefined as never);
    const stderrSpy = vi.spyOn(process.stderr, 'write').mockImplementation(() => true);
    try {
      resolveThenCmd(undefined, '[1,2,3]');
      expect(exitSpy).toHaveBeenCalledWith(2);
    } finally {
      stderrSpy.mockRestore();
      exitSpy.mockRestore();
    }
  });

  it('exits 2 on empty array', () => {
    const exitSpy = vi.spyOn(process, 'exit').mockImplementation(() => undefined as never);
    const stderrSpy = vi.spyOn(process.stderr, 'write').mockImplementation(() => true);
    try {
      resolveThenCmd(undefined, '[]');
      expect(exitSpy).toHaveBeenCalledWith(2);
    } finally {
      stderrSpy.mockRestore();
      exitSpy.mockRestore();
    }
  });

  it('prefers --then-cmd-json when both are given', () => {
    const out = resolveThenCmd('legacy,format', '["json","format"]');
    expect(out).toEqual(['json', 'format']);
  });
});

async function cli(...args: string[]) {
  vi.resetModules();
  const run = vi.fn(async () => ({ exitCode: 0, summary: 'ok', runId: 'r' }));
  const inspect = vi.fn(async () => 'replay');
  vi.doMock('../src/run.js', () => ({ run }));
  vi.doMock('../src/inspect.js', () => ({ inspect }));
  const entry = fileURLToPath(new URL('../src/index.ts', import.meta.url));
  const argv = process.argv;
  process.argv = ['node', entry, ...args];
  const exitSpy = vi.spyOn(process, 'exit').mockImplementation(() => undefined as never);
  const stdoutSpy = vi.spyOn(process.stdout, 'write').mockImplementation(() => true);
  const errSpy = vi.spyOn(process.stderr, 'write').mockImplementation(() => true);
  try {
    await import('../src/index.js');
    return { run, inspect, exits: exitSpy.mock.calls.map((c) => c[0]) };
  } finally {
    process.argv = argv;
    exitSpy.mockRestore();
    stdoutSpy.mockRestore();
    errSpy.mockRestore();
    vi.doUnmock('../src/run.js');
    vi.doUnmock('../src/inspect.js');
  }
}

describe('the command line', () => {
  it('--no-cache reaches the run as noCache', async () => {
    const { run, exits } = await cli('tag', '--no-cache', '--', 'true');
    expect(run).toHaveBeenCalledWith(expect.objectContaining({ noCache: true }));
    expect(exits).not.toContain(1);
  });

  it('keeps a -- that belongs to the wrapped command', async () => {
    const { run } = await cli('tag', '--', 'git', 'diff', '--', 'x');
    expect(run).toHaveBeenCalledWith(expect.objectContaining({ cmd: ['git', 'diff', '--', 'x'] }));
  });

  it('accepts a literal separator as an attached regex', async () => {
    const { run } = await cli('tag', '--redact-regex=--', '--', 'true');
    expect(run).toHaveBeenCalledWith(expect.objectContaining({ redactRegex: ['--'], cmd: ['true'] }));
  });

  it('accepts a regex operand that looks like a wrapper option', async () => {
    const { run } = await cli('tag', '--summary-regex', '--redact-regex', '--', 'true');
    expect(run).toHaveBeenCalledWith(expect.objectContaining({ summaryRegex: '--redact-regex', cmd: ['true'] }));
  });

  it('replays a run without a wrapped command', async () => {
    const { run, inspect, exits } = await cli('tag', '--inspect', 'r');
    expect(inspect).toHaveBeenCalledWith('tag', 'r');
    expect(run).not.toHaveBeenCalled();
    expect(exits).toEqual([0]);
  });

  it.each([
    ['a missing regex before a plain command', ['tag', '--redact-regex', '--', 'true']],
    ['a missing retry list before a plain command', ['tag', '--retry-on', '--', 'true']],
    ['a missing inspection id before a plain command', ['tag', '--inspect', '--', 'true']],
    ['an option value that is --', ['tag', '--redact-regex', '--', '--', 'true']],
    ['a stray argument before such a value', ['tag', 'echo', '--redact-regex', '--', '--', 'true']],
    ['a stray argument before inspection', ['tag', 'typo', '--inspect', 'r']],
    ['a stray argument before --', ['tag', 'typo', '--', 'true']],
  ])('refuses %s', async (_name, args) => {
    const { run, inspect, exits } = await cli(...args);
    expect(exits).toEqual([2]);
    expect(run).not.toHaveBeenCalled();
    expect(inspect).not.toHaveBeenCalled();
  });
});
