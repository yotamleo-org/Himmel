import { describe, it, expect } from 'vitest';
import { execFileSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const distIndex = fileURLToPath(new URL('../dist/index.js', import.meta.url));

const HOOK_CRITICAL_VERBS = [
  'get',
  'create',
  'list',
  'edit',
  'comment',
  'transition',
  'projects',
  'link',
];

function listCommands(env: NodeJS.ProcessEnv): string[] {
  const out = execFileSync('node', [distIndex, '--list-commands'], {
    encoding: 'utf8',
    env,
  });
  return out
    .split('\n')
    .map((l) => l.trim())
    .filter((l) => l.length > 0);
}

describe('--list-commands introspection contract', () => {
  it('exits 0 and emits one bare verb token per line', () => {
    const verbs = listCommands(process.env);
    expect(verbs.length).toBeGreaterThan(0);
    for (const v of verbs) {
      expect(v).toMatch(/^[a-z][a-z-]*$/);
    }
  });

  it('emits every verb the block-mcp hook keys on', () => {
    const verbs = listCommands(process.env);
    for (const verb of HOOK_CRITICAL_VERBS) {
      expect(verbs).toContain(verb);
    }
  });

  it('emits the issue-link read and delete verbs', () => {
    expect(listCommands(process.env)).toEqual(
      expect.arrayContaining(['links', 'unlink']),
    );
  });

  it('does not emit a `help` command (would widen the blocked-set)', () => {
    expect(listCommands(process.env)).not.toContain('help');
  });

  it('hands a subcommand its own --version flag instead of printing the CLI version', () => {
    const env = { ...process.env, JIRA_PROJECT_KEY: 'HIM' };
    delete env.HIMMEL_CONSOLE;
    let out = '';
    try {
      execFileSync('node', [distIndex, 'version-defer', 'HIM-1', '--version', 'v9', '--reason', 'x'], { encoding: 'utf8', env, stdio: 'pipe' });
    } catch (e) {
      out = String((e as { stderr?: string }).stderr ?? '');
    }
    expect(out).toContain('needs the chief marker');
  });

  it('works without JIRA_PROJECT_KEY (no network / env dependency)', () => {
    const env = { ...process.env };
    delete env.JIRA_PROJECT_KEY;
    const verbs = listCommands(env);
    expect(verbs).toContain('get');
  });
});
