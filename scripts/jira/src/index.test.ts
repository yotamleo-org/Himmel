import { describe, it, expect } from 'vitest';
import { execFile, execFileSync, spawnSync } from 'node:child_process';
import { promisify } from 'node:util';
import { existsSync, mkdtempSync, readFileSync, realpathSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { Command } from 'commander';
import { registerGet } from './commands/get.js';
import { registerCreate } from './commands/create.js';
import { registerList } from './commands/list.js';
import { registerTransition } from './commands/transition.js';
import { registerTransitions } from './commands/transitions.js';
import { registerComment } from './commands/comment.js';
import { registerComments } from './commands/comments.js';
import { registerAttach } from './commands/attach.js';
import { registerEdit } from './commands/edit.js';
import { registerEditBatch } from './commands/edit-batch.js';
import { registerSector } from './commands/sector-setup.js';
import { registerMove } from './commands/move.js';
import { registerProjects } from './commands/projects.js';
import { registerProjectCreate } from './commands/project-create.js';
import { registerLink } from './commands/link.js';
import { registerAssign } from './commands/assign.js';
import { registerAttachments } from './commands/attachments.js';
import { registerWorklog } from './commands/worklog.js';
import { registerWatchers } from './commands/watchers.js';
import { registerSprint } from './commands/sprint.js';
import { registerVersions } from './commands/versions.js';
import { registerVersionFreeze } from './commands/version-freeze.js';
import { registerMirror } from './commands/mirror.js';
import { registerRoadmap } from './commands/roadmap.js';
import { registerRank } from './commands/rank.js';
import { registerResolution } from './commands/resolution.js';
import { registerRelease } from './commands/release.js';
import { registerHistory } from './commands/history.js';
import { registerLiveTest } from './commands/live-test.js';
import { registerConfig } from './commands/config.js';
import { registerSlice } from './commands/slice.js';

const distIndex = fileURLToPath(new URL('../dist/index.js', import.meta.url));
const distDirUrl = `${pathToFileURL(realpathSync(fileURLToPath(new URL('../dist', import.meta.url)))).href}/`;

function buildEagerProgram(): Command {
  const program = new Command();
  program
    .name('jira')
    .version('1.0.0')
    .enablePositionalOptions()
    .description('Jira CLI for himmel project');

  registerGet(program);
  registerCreate(program);
  registerList(program);
  registerTransition(program);
  registerTransitions(program);
  registerComment(program);
  registerComments(program);
  registerAttach(program);
  registerEdit(program);
  registerEditBatch(program);
  registerSector(program);
  registerMove(program);
  registerProjects(program);
  registerProjectCreate(program);
  registerLink(program);
  registerAssign(program);
  registerAttachments(program);
  registerWorklog(program);
  registerWatchers(program);
  registerSprint(program);
  registerVersions(program);
  registerVersionFreeze(program);
  registerMirror(program);
  registerRoadmap(program);
  registerRank(program);
  registerResolution(program);
  registerRelease(program);
  registerHistory(program);
  registerLiveTest(program);
  registerConfig(program);
  registerSlice(program);

  program
    .command('mcp')
    .description('Run an MCP server (stdio) exposing the jira verbs as MCP tools')
    .action(async () => {});

  return program;
}

const execFileAsync = promisify(execFile);

async function traceRunAsync(args: string[]): Promise<{ status: number; stdout: string; stderr: string; distModules: string[] }> {
  const dir = mkdtempSync(join(tmpdir(), 'jira-lazy-'));
  const outFile = join(dir, 'loaded.json');
  const preload = [
    'import { registerHooks } from "node:module";',
    'import { writeFileSync } from "node:fs";',
    'const urls = [];',
    'registerHooks({ load(url, ctx, next) { urls.push(url); return next(url, ctx); } });',
    `process.on("exit", () => writeFileSync(${JSON.stringify(outFile)}, JSON.stringify(urls)));`,
  ].join('\n');
  const importUrl = `data:text/javascript,${encodeURIComponent(preload)}`;
  try {
    let status = 0;
    let stdout = '';
    let stderr = '';
    try {
      const res = await execFileAsync(process.execPath, ['--import', importUrl, distIndex, ...args], {
        encoding: 'utf8',
        env: process.env,
      });
      stdout = res.stdout;
      stderr = res.stderr;
    } catch (e) {
      const err = e as { code?: number; stdout?: string; stderr?: string };
      status = typeof err.code === 'number' ? err.code : 1;
      stdout = err.stdout ?? '';
      stderr = err.stderr ?? '';
    }
    const allUrls = existsSync(outFile) ? (JSON.parse(readFileSync(outFile, 'utf8')) as string[]) : [];
    const distModules = allUrls
      .filter((u) => u.startsWith(distDirUrl))
      .map((u) => u.slice(distDirUrl.length));
    return { status, stdout, stderr, distModules };
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}

function traceRun(args: string[]): { status: number; stdout: string; stderr: string; distModules: string[]; allUrls: string[] } {
  const dir = mkdtempSync(join(tmpdir(), 'jira-lazy-'));
  const outFile = join(dir, 'loaded.json');
  const preload = [
    'import { registerHooks } from "node:module";',
    'import { writeFileSync } from "node:fs";',
    'const urls = [];',
    'registerHooks({ load(url, ctx, next) { urls.push(url); return next(url, ctx); } });',
    `process.on("exit", () => writeFileSync(${JSON.stringify(outFile)}, JSON.stringify(urls)));`,
  ].join('\n');
  const importUrl = `data:text/javascript,${encodeURIComponent(preload)}`;
  try {
    const res = spawnSync(process.execPath, ['--import', importUrl, distIndex, ...args], {
      encoding: 'utf8',
      env: process.env,
    });
    const allUrls = existsSync(outFile) ? (JSON.parse(readFileSync(outFile, 'utf8')) as string[]) : [];
    const distModules = allUrls
      .filter((u) => u.startsWith(distDirUrl))
      .map((u) => u.slice(distDirUrl.length));
    return {
      status: res.status ?? 1,
      stdout: res.stdout ?? '',
      stderr: res.stderr ?? '',
      distModules,
      allUrls,
    };
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}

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

const HELP_DIST_MODULES = ['index.js', 'commands/versions.js'];

describe('lazy command loading', () => {
  it('--help loads no heavy command modules and matches eager help output byte for byte', () => {
    const r = traceRun(['--help']);
    expect(r.status).toBe(0);
    expect(r.distModules).toEqual(HELP_DIST_MODULES);
    expect(r.stdout).toBe(buildEagerProgram().helpInformation());
  });

  it('--version and -V load only index.js from dist and skip commander', () => {
    for (const flag of ['--version', '-V']) {
      const r = traceRun([flag]);
      expect(r.status).toBe(0);
      expect(r.stdout).toBe('1.0.0\n');
      expect(r.distModules).toEqual(['index.js']);
      expect(r.allUrls.some((u) => u.includes('/commander/'))).toBe(false);
    }
  });

  it('--list-commands skips commander and matches eager registration order', () => {
    const r = traceRun(['--list-commands']);
    expect(r.status).toBe(0);
    expect(r.distModules).toEqual(HELP_DIST_MODULES);
    expect(r.allUrls.some((u) => u.includes('/commander/'))).toBe(false);
    const expected = buildEagerProgram().commands.map((c) => c.name());
    expect(r.stdout.trim().split('\n')).toEqual(expected);
  });

  it('a single command without network loads only its own module graph', () => {
    const live = traceRun(['live-test', '--json']);
    expect(live.status).toBe(0);
    expect(JSON.parse(live.stdout)).toHaveProperty('context');
    expect(live.distModules).toContain('commands/live-test.js');
    expect(live.distModules).not.toContain('client.js');
    expect(live.distModules).not.toContain('commands/versions.js');
    expect(live.distModules).not.toContain('commands/get.js');
    expect(live.distModules).not.toContain('commands/create.js');
    expect(live.distModules).not.toContain('commands/release.js');
    expect(live.distModules).not.toContain('commands/mirror.js');
    expect(live.distModules).not.toContain('mcp.js');

    const sector = traceRun(['sector', 'areas', 'list']);
    expect(sector.status).toBe(0);
    expect(sector.stdout).toContain('Areas');
    expect(sector.distModules).toContain('commands/sector-setup.js');
    expect(sector.distModules).not.toContain('client.js');
    expect(sector.distModules).not.toContain('commands/versions.js');
    expect(sector.distModules).not.toContain('commands/get.js');
    expect(sector.distModules).not.toContain('commands/create.js');
    expect(sector.distModules).not.toContain('commands/release.js');
  });

  it('subcommand --help and `help <cmd>` load only the requested command module', () => {
    const eagerGet = buildEagerProgram().commands.find((c) => c.name() === 'get')!;
    const expectedHelp = eagerGet.helpInformation();

    for (const argv of [['get', '--help'], ['help', 'get'], ['--', 'help', 'get']]) {
      const r = traceRun(argv);
      expect(r.status).toBe(0);
      expect(r.stdout).toBe(expectedHelp);
      expect(r.distModules).toContain('commands/get.js');
      expect(r.distModules).not.toContain('commands/versions.js');
      expect(r.distModules).not.toContain('commands/create.js');
      expect(r.distModules).not.toContain('commands/release.js');
      expect(r.distModules).not.toContain('commands/mirror.js');
    }
  });

  it('mcp --help loads only index.js from dist', () => {
    const r = traceRun(['mcp', '--help']);
    expect(r.status).toBe(0);
    expect(r.stdout).toContain('Run an MCP server (stdio)');
    expect(r.distModules).toEqual(['index.js']);
  });

  it('preserves commander behavior for missing args, unknown commands, suggestions, and unknown flags', () => {
    const eagerHelp = buildEagerProgram().helpInformation();

    const noArgs = traceRun([]);
    expect(noArgs.status).toBe(1);
    expect(noArgs.stderr).toBe(eagerHelp);
    expect(noArgs.distModules).toEqual(HELP_DIST_MODULES);

    const helpCmd = traceRun(['help']);
    expect(helpCmd.status).toBe(0);
    expect(helpCmd.stdout).toBe(eagerHelp);
    expect(helpCmd.distModules).toEqual(HELP_DIST_MODULES);

    const typo = traceRun(['ge']);
    expect(typo.status).toBe(1);
    expect(typo.stderr).toContain("error: unknown command 'ge'");
    expect(typo.stderr).toContain('(Did you mean get?)');
    expect(typo.distModules).toEqual(HELP_DIST_MODULES);

    const badFlag = traceRun(['--unknown']);
    expect(badFlag.status).toBe(1);
    expect(badFlag.stderr).toContain("error: unknown option '--unknown'");
    expect(badFlag.distModules).toEqual(HELP_DIST_MODULES);

    const badHelp = traceRun(['help', 'nonexistent']);
    expect(badHelp.status).toBe(1);
    expect(badHelp.stderr).toBe(eagerHelp);
    expect(badHelp.distModules).toEqual(HELP_DIST_MODULES);

    const subTypo = traceRun(['release', 'stat']);
    expect(subTypo.status).toBe(1);
    expect(subTypo.stderr).toContain("error: unknown command 'stat'");
    expect(subTypo.stderr).toContain('(Did you mean state?)');
  });

  it('dispatches every registered top-level command to its exact help without loading unrelated commands', async () => {
    const eager = buildEagerProgram();
    const cmds = eager.commands;
    for (let i = 0; i < cmds.length; i += 6) {
      const batch = cmds.slice(i, i + 6);
      const results = await Promise.all(batch.map((cmd) => traceRunAsync([cmd.name(), '--help'])));
      batch.forEach((cmd, idx) => {
        const r = results[idx]!;
        expect(r.status, `${cmd.name()} --help exit`).toBe(0);
        expect(r.stdout, `${cmd.name()} --help output`).toBe(cmd.helpInformation());
        const unrelated = cmd.name() === 'assign' ? 'commands/live-test.js' : 'commands/assign.js';
        expect(r.distModules, `${cmd.name()} --help loaded ${unrelated}`).not.toContain(unrelated);
      });
    }
  }, 30_000);
});
