import { test } from 'node:test';
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import crypto from 'node:crypto';
import fs, { mkdirSync, writeFileSync, readFileSync, readdirSync, statSync, unlinkSync, rmSync, chmodSync } from 'node:fs';
import { join, dirname, basename, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import zlib from 'node:zlib';
import { makeTmpDir } from '../lib/test-tmpdir.mjs';
import { install as installStatusData, statusDetail, sanitizedGitEnv, findPackOffset, readObject, readHeadBlob, applyDelta, readHeadOid } from './guardrail-block.mjs';

const SANDBOX_HOME = makeTmpDir('gblock-home-');
Object.assign(process.env, { HOME: SANDBOX_HOME, XDG_CONFIG_HOME: join(SANDBOX_HOME, '.config'), HIMMEL_CONFIG_DIR: join(SANDBOX_HOME, '.himmel'), CLAUDE_CONFIG_DIR: join(SANDBOX_HOME, '.claude'), CLAUDE_USER_SETTINGS: join(SANDBOX_HOME, '.claude', 'settings.json'), GIT_CONFIG_GLOBAL: join(SANDBOX_HOME, '.gitconfig') });

const HERE = dirname(fileURLToPath(import.meta.url));
const MODULE = join(HERE, 'guardrail-block.mjs');
const NODE = process.execPath;
function makeBashStub() {
  const dir = makeTmpDir('gblock-bash-stub-');
  const stub = join(dir, process.platform === 'win32' ? 'bash.exe' : 'bash');
  writeFileSync(stub, '#!/bin/sh\nexit 0\n');
  chmodSync(stub, 0o755);
  return stub;
}
const BASH = makeBashStub();
process.on('exit', () => { try { rmSync(dirname(BASH), { recursive: true, force: true }); } catch { } });

test('bash fixture uses an executable suffix only on Windows', () => {
  const base = basename(BASH);
  if (process.platform === 'win32') {
    assert.equal(base, 'bash.exe');
  } else {
    assert.equal(base, 'bash');
  }
  assert.equal(statSync(BASH).isFile(), true);
});
const GUARDS = [
  ['auto-approve-safe-bash.sh', 'Bash'],
  ['block-edit-on-main.sh', 'Edit|Write|MultiEdit|NotebookEdit'],
  ['block-read-secrets.sh', 'Bash|PowerShell|Read|Grep'],
];
const WRAPPER_LIBS = ['lib/harness-tool-translate.js', 'lib/harness-tool-map.json'];

function work() {
  const dir = makeTmpDir('gblock-');
  const repo = join(dir, 'himmel');
  mkdirSync(join(repo, 'scripts', 'hooks'), { recursive: true });
  return { dir, repo, settings: join(dir, 'settings.json') };
}

function writeJson(file, data) {
  writeFileSync(file, `${JSON.stringify(data, null, 2)}\n`);
}

function readJson(file) {
  return JSON.parse(readFileSync(file, 'utf8'));
}

function run(args, ctx, opts = {}) {
  return execFileSync(process.execPath, [MODULE, ...args], {
    env: { ...process.env, CLAUDE_USER_SETTINGS: ctx.settings, HIMMEL_REPO: ctx.repo, ...opts.env },
    encoding: 'utf8',
    stdio: ['ignore', 'pipe', 'pipe'],
  });
}

function runNoAnchorEnv(args, ctx) {
  const env = { ...process.env, CLAUDE_USER_SETTINGS: ctx.settings };
  delete env.HIMMEL_REPO;
  return execFileSync(process.execPath, [MODULE, ...args], { env, encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'] });
}

function runCode(args, ctx) {
  try {
    const stdout = run(args, ctx);
    return { code: 0, stdout, stderr: '' };
  } catch (e) {
    return { code: e.status, stdout: e.stdout?.toString() ?? '', stderr: e.stderr?.toString() ?? '' };
  }
}

function backups(ctx) {
  const name = 'settings.json.';
  return readdirSync(ctx.dir).filter((entry) => entry.startsWith(name) && entry.includes('.bak'));
}

function preToolUse(data) {
  return data.hooks?.PreToolUse ?? [];
}

function hooks(data) {
  return preToolUse(data).flatMap((group) => group.hooks ?? []);
}

function wrappedHooks(data) {
  return hooks(data).filter((hook) => hook.command?.includes('guardrail-skip-in-himmel.js'));
}

function foreignHooks(data) {
  return hooks(data).filter((hook) => !hook.command?.includes('guardrail-skip-in-himmel.js'));
}

function install(ctx, stamp = '1000') {
  return run(['install', '--node', NODE, '--bash', BASH, '--stamp', stamp], ctx);
}

function writeHookStubs(ctx, { wrapper = true, basenames = GUARDS.map(([basename]) => basename) } = {}) {
  const hooksDir = join(ctx.repo, 'scripts', 'hooks');
  if (wrapper) writeFileSync(join(hooksDir, 'guardrail-skip-in-himmel.js'), '// stub\n');
  for (const basename of basenames) {
    writeFileSync(join(hooksDir, basename), '# stub\n');
  }
}

function writeRealHookCopies(ctx) {
  const hooksDir = join(ctx.repo, 'scripts', 'hooks');
  writeFileSync(join(hooksDir, 'guardrail-skip-in-himmel.js'), readFileSync(join(HERE, 'guardrail-skip-in-himmel.js')));
  mkdirSync(join(hooksDir, 'lib'), { recursive: true });
  for (const rel of WRAPPER_LIBS) writeFileSync(join(hooksDir, rel), readFileSync(join(HERE, rel)));
  for (const [basename] of GUARDS) {
    writeFileSync(join(hooksDir, basename), readFileSync(join(HERE, basename)));
  }
}

function writeLooseObject(gitDir, type, body) {
  const header = Buffer.from(`${type} ${body.length}\0`);
  const raw = Buffer.concat([header, Buffer.from(body)]);
  const oid = crypto.createHash('sha1').update(raw).digest('hex');
  const objectDir = join(gitDir, 'objects', oid.slice(0, 2));
  mkdirSync(objectDir, { recursive: true });
  writeFileSync(join(objectDir, oid.slice(2)), zlib.deflateSync(raw));
  return oid;
}

function treeBody(entries) {
  return Buffer.concat(entries.flatMap(({ mode, name, oid }) => [
    Buffer.from(`${mode} ${name}\0`),
    Buffer.from(oid, 'hex'),
  ]));
}

function writeTreeObjects(gitDir, contentsByName) {
  const files = [];
  const dirs = new Map();
  for (const [name, body] of Object.entries(contentsByName)) {
    const slash = name.indexOf('/');
    if (slash < 0) {
      files.push({ mode: '100644', name, oid: writeLooseObject(gitDir, 'blob', body) });
      continue;
    }
    const head = name.slice(0, slash);
    if (!dirs.has(head)) dirs.set(head, {});
    dirs.get(head)[name.slice(slash + 1)] = body;
  }
  const subtrees = [...dirs].map(([name, sub]) => ({ mode: '040000', name, oid: writeTreeObjects(gitDir, sub) }));
  const sortKey = (entry) => Buffer.from(entry.mode === '040000' ? `${entry.name}/` : entry.name);
  const entries = [...files, ...subtrees].sort((a, b) => Buffer.compare(sortKey(a), sortKey(b)));
  return writeLooseObject(gitDir, 'tree', treeBody(entries));
}

function commitHookObjects(gitDir, contentsByName) {
  mkdirSync(join(gitDir, 'objects'), { recursive: true });
  const hooksTree = writeTreeObjects(gitDir, contentsByName);
  const scriptsTree = writeLooseObject(gitDir, 'tree', treeBody([{ mode: '040000', name: 'hooks', oid: hooksTree }]));
  const rootTree = writeLooseObject(gitDir, 'tree', treeBody([{ mode: '040000', name: 'scripts', oid: scriptsTree }]));
  const commit = Buffer.from(`tree ${rootTree}\n` +
    'author guardrail block test <guardrail-block-test@example.invalid> 0 +0000\n' +
    'committer guardrail block test <guardrail-block-test@example.invalid> 0 +0000\n' +
    '\nfixture\n');
  return writeLooseObject(gitDir, 'commit', commit);
}

function commitHookTree(repo, contentsByName) {
  const gitDir = join(repo, '.git');
  const commitOid = commitHookObjects(gitDir, contentsByName);
  writeFileSync(join(gitDir, 'HEAD'), `${commitOid}\n`);
}

function commitHookCopies(ctx) {
  const names = ['guardrail-skip-in-himmel.js', ...WRAPPER_LIBS, ...GUARDS.map(([basename]) => basename)];
  const contentsByName = Object.fromEntries(names.map((name) => [name, readFileSync(join(ctx.repo, 'scripts', 'hooks', name))]));
  commitHookTree(ctx.repo, contentsByName);
}

function commitHookTreeWorktree(repo, commonDir, contentsByName) {
  const gitDir = join(commonDir, '.git');
  const commitOid = commitHookObjects(gitDir, contentsByName);
  writeFileSync(join(gitDir, 'HEAD'), `${commitOid}\n`);
  const wtGitDir = join(gitDir, 'worktrees', 'wt');
  mkdirSync(wtGitDir, { recursive: true });
  writeFileSync(join(wtGitDir, 'HEAD'), `${commitOid}\n`);
  writeFileSync(join(wtGitDir, 'commondir'), '../..\n');
  writeFileSync(join(wtGitDir, 'gitdir'), `${join(repo, '.git')}\n`);
  writeFileSync(join(repo, '.git'), `gitdir: ${wtGitDir}\n`);
}
function ownedCommand({ ctx, basename, nodePath = NODE, bashPath = BASH }) {
  const wrapper = join(ctx.repo, 'scripts', 'hooks', 'guardrail-skip-in-himmel.js');
  const script = join(ctx.repo, 'scripts', 'hooks', basename);
  return `GUARDRAIL_BASH=${JSON.stringify(bashPath)} ${JSON.stringify(nodePath)} ${JSON.stringify(wrapper)} ${JSON.stringify(script)}`;
}

function assertThreeWrapped(data) {
  assert.equal(wrappedHooks(data).length, 3);
  for (const [basename, matcher] of GUARDS) {
    const group = preToolUse(data).find((candidate) => candidate.matcher === matcher && (candidate.hooks ?? []).some((hook) => hook.command?.includes(basename)));
    assert.ok(group, `missing matcher group for ${basename}`);
    const matches = wrappedHooks(data).filter((hook) => hook.command.includes(basename));
    assert.equal(matches.length, 1, `${basename} should appear exactly once`);
  }
}

function assertBakedPaths(data) {
  for (const hook of wrappedHooks(data)) {
    assert.ok(hook.command.includes(JSON.stringify(NODE)), 'node path baked into command');
    assert.ok(hook.command.includes(JSON.stringify(BASH)), 'bash path baked into command');
    assert.ok(hook.command.includes('guardrail-skip-in-himmel.js'), 'wrapper path baked into command');
  }
}

function realShapedFixture() {
  return {
    hooks: {
      PreToolUse: [
        { matcher: 'Bash', hooks: [{ type: 'command', command: 'bash scripts/hooks/rtk-hook-guard.sh' }] },
        { matcher: 'Bash', hooks: [{ type: 'command', command: 'node foreign-user-hook.js' }] },
        { matcher: 'Bash', hooks: [{ type: 'command', command: 'echo unrelated bash hook' }] },
      ],
      SessionEnd: [{ hooks: [{ type: 'command', command: 'echo end' }] }],
      SessionStart: [{ hooks: [{ type: 'command', command: 'echo start' }] }],
    },
  };
}

function staleFixture() {
  return {
    hooks: {
      PreToolUse: [
        {
          matcher: 'Bash',
          hooks: [
            { type: 'command', command: 'bash scripts/hooks/rtk-hook-guard.sh' },
            { type: 'command', command: 'GUARDRAIL_BASH="C:/old/bash.exe" "C:/Program Files/nodejs/node.exe" "C:/Users/example/.claude/hooks/guardrail-skip-in-himmel.js" "C:/Users/example/.claude/hooks/auto-approve-safe-bash.sh"' },
            { type: 'command', command: 'GUARDRAIL_BASH="C:/old/bash.exe" "C:/Program Files/nodejs/node.exe" "C:/Users/example/.claude/hooks/guardrail-skip-in-himmel.js" "C:/Users/example/.claude/hooks/auto-approve-safe-bash.sh"' },
          ],
        },
        {
          matcher: 'Edit|Write|MultiEdit|NotebookEdit',
          hooks: [{ type: 'command', command: 'GUARDRAIL_BASH="C:/old/bash.exe" "C:/Program Files/nodejs/node.exe" "C:/Users/example/.claude/hooks/guardrail-skip-in-himmel.js" "C:/Users/example/.claude/hooks/block-edit-on-main.sh"' }],
        },
        {
          matcher: 'Bash|PowerShell|Read|Grep',
          hooks: [{ type: 'command', command: 'GUARDRAIL_BASH="C:/old/bash.exe" "C:/Program Files/nodejs/node.exe" "C:/Users/example/.claude/hooks/guardrail-skip-in-himmel.js" "C:/Users/example/.claude/hooks/block-read-secrets.sh"' }],
        },
      ],
    },
  };
}

test('install into empty settings creates exactly three wrapped matcher entries', () => {
  const ctx = work();
  writeJson(ctx.settings, {});

  install(ctx);
  const data = readJson(ctx.settings);

  assertThreeWrapped(data);
  assertBakedPaths(data);
  assert.deepEqual(backups(ctx), ['settings.json.1000.bak']);
});

test('real-shaped fixture preserves foreign hooks and session hooks while adding three wrapped entries', () => {
  const ctx = work();
  writeJson(ctx.settings, realShapedFixture());

  install(ctx);
  const data = readJson(ctx.settings);

  assertThreeWrapped(data);
  assert.equal(foreignHooks(data).length, 3);
  assert.ok(foreignHooks(data).some((hook) => hook.command.includes('rtk-hook-guard.sh')));
  assert.ok(foreignHooks(data).some((hook) => hook.command.includes('foreign-user-hook')));
  assert.equal(data.hooks.SessionEnd.length, 1);
  assert.equal(data.hooks.SessionStart.length, 1);
});

test('stale wrapped paths are rewritten in place without duplicates and foreign hooks remain', () => {
  const ctx = work();
  writeJson(ctx.settings, staleFixture());

  install(ctx);
  const text = readFileSync(ctx.settings, 'utf8');
  const data = JSON.parse(text);

  assertThreeWrapped(data);
  assertBakedPaths(data);
  assert.equal(foreignHooks(data).length, 1);
  assert.ok(foreignHooks(data)[0].command.includes('rtk-hook-guard.sh'));
  assert.equal(text.includes('C:/Users/example/.claude/hooks'), false);
  assert.equal(text.includes('C:/old/bash.exe'), false);
  assert.equal(text.includes('C:/Program Files/nodejs/node.exe'), false);
});

test('idempotent install with already-correct paths writes nothing and creates no backup', () => {
  const ctx = work();
  writeJson(ctx.settings, {});
  install(ctx, 'first');
  for (const backup of backups(ctx)) {
    assert.ok(backup.includes('first'));
  }
  const before = readFileSync(ctx.settings, 'utf8');
  const mtimeBefore = statSync(ctx.settings).mtimeMs;

  const out = install(ctx, 'second');
  const after = readFileSync(ctx.settings, 'utf8');

  assert.match(out, /no changes/);
  assert.equal(after, before);
  assert.equal(statSync(ctx.settings).mtimeMs, mtimeBefore);
  assert.deepEqual(backups(ctx), ['settings.json.first.bak']);
  assertThreeWrapped(readJson(ctx.settings));
});

test('partial block with one wrapped hook is repaired to exactly three', () => {
  const ctx = work();
  writeJson(ctx.settings, {
    hooks: {
      PreToolUse: [
        { matcher: 'Bash', hooks: [{ type: 'command', command: 'GUARDRAIL_BASH="/old/bash" "/old/node" "/old/guardrail-skip-in-himmel.js" "/old/auto-approve-safe-bash.sh"' }] },
      ],
    },
  });

  install(ctx);
  assertThreeWrapped(readJson(ctx.settings));
});

test('remove deletes wrapper hooks only, preserving foreign hooks and non-empty groups', () => {
  const ctx = work();
  writeJson(ctx.settings, staleFixture());
  install(ctx, 'install');

  run(['remove', '--stamp', 'remove'], ctx);
  const data = readJson(ctx.settings);

  assert.equal(wrappedHooks(data).length, 0);
  assert.equal(foreignHooks(data).length, 1);
  assert.ok(foreignHooks(data)[0].command.includes('rtk-hook-guard.sh'));
  assert.equal(preToolUse(data).length, 1, 'empty matcher groups are garbage-collected');
});

test('malformed input aborts without changing the original or creating backups', () => {
  const ctx = work();
  writeFileSync(ctx.settings, '{not json');

  const result = runCode(['install', '--node', NODE, '--bash', BASH, '--stamp', 'bad'], ctx);

  assert.notEqual(result.code, 0);
  assert.equal(readFileSync(ctx.settings, 'utf8'), '{not json');
  assert.deepEqual(backups(ctx), []);
});

test('detect reports project when absent and global when wrapped entries are present', () => {
  const ctx = work();
  writeJson(ctx.settings, realShapedFixture());

  assert.equal(run(['detect'], ctx), 'project\n');
  install(ctx);
  assert.equal(run(['detect'], ctx), 'global\n');
});

test('global and project aliases install and remove for setup-hooks', () => {
  const ctx = work();
  writeJson(ctx.settings, {});

  run(['global', '--node', NODE, '--bash', BASH, '--stamp', 'global'], ctx);
  assert.equal(run(['detect'], ctx), 'global\n');
  run(['project', '--stamp', 'project'], ctx);
  assert.equal(run(['detect'], ctx), 'project\n');
});

test('status --json after a full install reports complete=true with all three hooks present and resolving', () => {
  const ctx = work();
  writeJson(ctx.settings, {});
  writeHookStubs(ctx);

  install(ctx);
  const out = JSON.parse(run(['status', '--json'], ctx));

  assert.equal(out.mode, 'global');
  assert.equal(out.complete, true);
  assert.equal(out.hooks.length, 3);
  GUARDS.forEach(([basename, matcher], i) => {
    const hook = out.hooks[i];
    assert.equal(hook.basename, basename, 'hooks[] stays in GUARDRAILS order');
    assert.equal(hook.matcher, matcher);
    assert.equal(hook.expectedMatcher, matcher);
    assert.equal(hook.matcherMatches, true);
    assert.equal(hook.present, true);
    assert.equal(hook.entryCount, 1);
    assert.deepEqual(hook.duplicates, []);
    assert.equal(hook.bashResolves, true);
    assert.equal(hook.nodeResolves, true);
    assert.equal(hook.wrapperResolves, true);
    assert.equal(hook.scriptResolves, true);
  });
});

test('status --json reports the ACTUAL configured matcher, not the expected one, and complete=false on a matcher mismatch', () => {
  const ctx = work();
  writeHookStubs(ctx);
  writeJson(ctx.settings, {
    hooks: {
      PreToolUse: [
        {
          matcher: 'Bash',
          hooks: GUARDS.map(([basename]) => ({ type: 'command', command: ownedCommand({ ctx, basename }) })),
        },
      ],
    },
  });

  const out = JSON.parse(run(['status', '--json'], ctx));

  assert.equal(out.mode, 'global');
  assert.equal(out.complete, false, 'a coverage-breaking matcher must never read complete');
  const byBasename = Object.fromEntries(out.hooks.map((hook) => [hook.basename, hook]));
  assert.equal(byBasename['auto-approve-safe-bash.sh'].matcher, 'Bash');
  assert.equal(byBasename['auto-approve-safe-bash.sh'].expectedMatcher, 'Bash');
  assert.equal(byBasename['auto-approve-safe-bash.sh'].matcherMatches, true);
  assert.equal(byBasename['block-edit-on-main.sh'].matcher, 'Bash');
  assert.equal(byBasename['block-edit-on-main.sh'].expectedMatcher, 'Edit|Write|MultiEdit|NotebookEdit');
  assert.equal(byBasename['block-edit-on-main.sh'].matcherMatches, false);
  assert.equal(byBasename['block-read-secrets.sh'].matcher, 'Bash');
  assert.equal(byBasename['block-read-secrets.sh'].expectedMatcher, 'Bash|PowerShell|Read|Grep');
  assert.equal(byBasename['block-read-secrets.sh'].matcherMatches, false);
  for (const hook of out.hooks) {
    assert.equal(hook.present, true);
    assert.equal(hook.bashResolves, true);
    assert.equal(hook.nodeResolves, true);
    assert.equal(hook.wrapperResolves, true);
    assert.equal(hook.scriptResolves, true);
  }
});

test('status --json with a dead baked bash path reports bashResolves=false on every hook and complete=false', () => {
  const ctx = work();
  writeJson(ctx.settings, {});
  writeHookStubs(ctx);
  const deadBash = join(ctx.dir, 'nonexistent-bash.exe');

  run(['install', '--node', NODE, '--bash', deadBash, '--stamp', 'deadbash'], ctx);
  const out = JSON.parse(run(['status', '--json'], ctx));

  assert.equal(out.mode, 'global');
  assert.equal(out.complete, false, 'a missing baked bash executable must never read complete (the wrapper fails closed on it)');
  for (const hook of out.hooks) {
    assert.equal(hook.present, true);
    assert.equal(hook.bashPath.replace(/\\\\/g, '\\'), deadBash);
    assert.equal(hook.bashResolves, false);
    assert.equal(hook.nodeResolves, true);
    assert.equal(hook.wrapperResolves, true);
    assert.equal(hook.scriptResolves, true);
  }
});

test('status --json with a DIRECTORY at the wrapper path reports wrapperResolves=false, not merely "exists" (complete=false)', () => {
  const ctx = work();
  writeJson(ctx.settings, {});
  writeHookStubs(ctx);
  install(ctx);
  unlinkSync(join(ctx.repo, 'scripts', 'hooks', 'guardrail-skip-in-himmel.js'));
  mkdirSync(join(ctx.repo, 'scripts', 'hooks', 'guardrail-skip-in-himmel.js'));

  const out = JSON.parse(run(['status', '--json'], ctx));

  assert.equal(out.complete, false, 'a directory must never be reported as a usable wrapper path');
  for (const hook of out.hooks) {
    assert.equal(hook.wrapperResolves, false);
    assert.equal(hook.nodeResolves, true);
    assert.equal(hook.scriptResolves, true);
  }
});

test('status --json with a DIRECTORY at the baked node path reports nodeResolves=false, not merely "exists" (complete=false)', () => {
  const ctx = work();
  writeHookStubs(ctx);
  const nodeDir = join(ctx.dir, 'node-is-actually-a-dir');
  mkdirSync(nodeDir);
  writeJson(ctx.settings, {
    hooks: {
      PreToolUse: [
        { matcher: 'Bash', hooks: [{ type: 'command', command: ownedCommand({ ctx, basename: 'auto-approve-safe-bash.sh', nodePath: nodeDir }) }] },
      ],
    },
  });

  const out = JSON.parse(run(['status', '--json'], ctx));
  const hook = out.hooks.find((h) => h.basename === 'auto-approve-safe-bash.sh');

  assert.equal(out.complete, false);
  assert.equal(hook.nodeResolves, false, 'a directory must never be reported as a runnable node path');
});

test('status --json with a non-executable (but readable) baked node path reports nodeResolves=false', { skip: process.platform === 'win32' ? "X_OK is a no-op on Windows (see guardrail-block.mjs's status --json contract comment) — not meaningfully testable here" : false }, () => {
  const ctx = work();
  writeHookStubs(ctx);
  const nonExecNode = join(ctx.dir, 'non-exec-node');
  writeFileSync(nonExecNode, '#!/bin/sh\n');
  chmodSync(nonExecNode, 0o644);
  writeJson(ctx.settings, {
    hooks: {
      PreToolUse: [
        { matcher: 'Bash', hooks: [{ type: 'command', command: ownedCommand({ ctx, basename: 'auto-approve-safe-bash.sh', nodePath: nonExecNode }) }] },
      ],
    },
  });

  const out = JSON.parse(run(['status', '--json'], ctx));
  const hook = out.hooks.find((h) => h.basename === 'auto-approve-safe-bash.sh');

  assert.equal(out.complete, false);
  assert.equal(hook.nodeResolves, false, 'a non-executable file must never be reported as a runnable node path');
});

test('status --json with a valid entry PLUS a dead-node duplicate for the same hook reports entryCount=2, the duplicate in `duplicates`, and complete=false', () => {
  const ctx = work();
  writeJson(ctx.settings, {});
  writeHookStubs(ctx);
  install(ctx);

  const data = readJson(ctx.settings);
  const deadNode = join(ctx.dir, 'nonexistent-node-duplicate');
  data.hooks.PreToolUse.push({
    matcher: 'Bash',
    hooks: [{ type: 'command', command: ownedCommand({ ctx, basename: 'auto-approve-safe-bash.sh', nodePath: deadNode }) }],
  });
  writeJson(ctx.settings, data);

  const out = JSON.parse(run(['status', '--json'], ctx));

  assert.equal(out.complete, false, 'a duplicate owned entry must block complete even though the FIRST-FOUND one is fully valid');
  const hook = out.hooks.find((h) => h.basename === 'auto-approve-safe-bash.sh');
  assert.equal(hook.present, true);
  assert.equal(hook.entryCount, 2);
  assert.equal(hook.nodeResolves, true);
  assert.equal(hook.duplicates.length, 1);
  assert.equal(hook.duplicates[0].nodeResolves, false, 'the dead duplicate is surfaced in duplicates[], not silently dropped');
  for (const other of ['block-edit-on-main.sh', 'block-read-secrets.sh']) {
    assert.equal(out.hooks.find((h) => h.basename === other).entryCount, 1);
  }
});

test('status --json: real script arg is a decoy (claude-stub.sh) with each guardrail basename ONLY in a trailing comment — none are counted as owned (present=false, entryCount=0), complete=false', () => {
  const ctx = work();
  writeHookStubs(ctx);
  const wrapper = join(ctx.repo, 'scripts', 'hooks', 'guardrail-skip-in-himmel.js');
  const decoyScript = join(ctx.repo, 'scripts', 'hooks', 'claude-stub.sh');
  writeFileSync(decoyScript, '#!/bin/sh\nexit 0\n');

  writeJson(ctx.settings, {
    hooks: {
      PreToolUse: GUARDS.map(([basename, matcher]) => ({
        matcher,
        hooks: [{
          type: 'command',
          command: `GUARDRAIL_BASH=${JSON.stringify(BASH)} ${JSON.stringify(NODE)} ${JSON.stringify(wrapper)} ${JSON.stringify(decoyScript)} # ${basename}`,
        }],
      })),
    },
  });

  const out = JSON.parse(run(['status', '--json'], ctx));

  assert.equal(out.mode, 'global');
  assert.equal(out.complete, false, 'a decoy command must never read complete, even with a real guardrail basename in a trailing comment');
  for (const hook of out.hooks) {
    assert.equal(hook.present, false, `${hook.basename} must NOT be counted as owned by a decoy that merely mentions it in a comment — chosen semantic: not owned at all, reads identically to "never wired"`);
    assert.equal(hook.entryCount, 0);
    assert.deepEqual(hook.duplicates, []);
    assert.equal(hook.matcher, null);
    assert.equal(hook.nodePath, null, 'a non-owned hook reports no path data at all, not the decoy\'s paths');
    assert.equal(hook.nonCanonicalCount, 0);
    assert.deepEqual(hook.nonCanonical, []);
  }
});

test('status --json: canonical entry PLUS a same-identity duplicate with a TRAILING EXTRA ARGUMENT — reports nonCanonicalCount=1, forces complete=false (round-3 blind spot reopened via a different shape)', () => {
  const ctx = work();
  writeJson(ctx.settings, {});
  writeHookStubs(ctx);
  install(ctx);

  const data = readJson(ctx.settings);
  const deadNode = join(ctx.dir, 'nonexistent-node-noncanonical');
  const wrapper = join(ctx.repo, 'scripts', 'hooks', 'guardrail-skip-in-himmel.js');
  const script = join(ctx.repo, 'scripts', 'hooks', 'auto-approve-safe-bash.sh');
  data.hooks.PreToolUse.push({
    matcher: 'Bash',
    hooks: [{
      type: 'command',
      command: `GUARDRAIL_BASH=${JSON.stringify(BASH)} ${JSON.stringify(deadNode)} ${JSON.stringify(wrapper)} ${JSON.stringify(script)} "extra-trailing-arg"`,
    }],
  });
  writeJson(ctx.settings, data);

  const out = JSON.parse(run(['status', '--json'], ctx));

  assert.equal(out.complete, false, 'a same-identity non-canonical duplicate must force complete=false, even though the canonical entry alone is fully valid');
  const hook = out.hooks.find((h) => h.basename === 'auto-approve-safe-bash.sh');
  assert.equal(hook.present, true);
  assert.equal(hook.entryCount, 1);
  assert.equal(hook.nodeResolves, true);
  assert.deepEqual(hook.duplicates, []);
  assert.equal(hook.nonCanonicalCount, 1);
  assert.equal(hook.nonCanonical.length, 1);
  assert.equal(hook.nonCanonical[0].matcher, 'Bash');
  assert.ok(hook.nonCanonical[0].command.includes('extra-trailing-arg'));
  for (const other of ['block-edit-on-main.sh', 'block-read-secrets.sh']) {
    const otherHook = out.hooks.find((h) => h.basename === other);
    assert.equal(otherHook.entryCount, 1);
    assert.equal(otherHook.nonCanonicalCount, 0);
  }
});

test('status --json with no owned hooks reports mode=project, complete=false, every hook absent', () => {
  const ctx = work();
  writeJson(ctx.settings, realShapedFixture());

  const out = JSON.parse(run(['status', '--json'], ctx));

  assert.equal(out.mode, 'project');
  assert.equal(out.complete, false);
  assert.equal(out.hooks.length, 3);
  for (const hook of out.hooks) {
    assert.equal(hook.present, false);
    assert.equal(hook.nodePath, null);
  }
});

test('status --json partial install (one of three hooks wired) reports complete=false with the missing hooks named', () => {
  const ctx = work();
  writeHookStubs(ctx);
  writeJson(ctx.settings, {
    hooks: {
      PreToolUse: [
        { matcher: 'Bash', hooks: [{ type: 'command', command: ownedCommand({ ctx, basename: 'auto-approve-safe-bash.sh' }) }] },
      ],
    },
  });

  const out = JSON.parse(run(['status', '--json'], ctx));

  assert.equal(out.mode, 'global');
  assert.equal(out.complete, false);
  const byBasename = Object.fromEntries(out.hooks.map((hook) => [hook.basename, hook]));
  assert.equal(byBasename['auto-approve-safe-bash.sh'].present, true);
  assert.equal(byBasename['auto-approve-safe-bash.sh'].nodeResolves, true);
  assert.equal(byBasename['auto-approve-safe-bash.sh'].wrapperResolves, true);
  assert.equal(byBasename['auto-approve-safe-bash.sh'].scriptResolves, true);
  assert.equal(byBasename['block-edit-on-main.sh'].present, false);
  assert.equal(byBasename['block-read-secrets.sh'].present, false);
});

test('status --json with a dead wrapper path reports wrapperResolves=false on every hook and complete=false', () => {
  const ctx = work();
  writeJson(ctx.settings, {});
  writeHookStubs(ctx);
  install(ctx);
  unlinkSync(join(ctx.repo, 'scripts', 'hooks', 'guardrail-skip-in-himmel.js'));

  const out = JSON.parse(run(['status', '--json'], ctx));

  assert.equal(out.mode, 'global');
  assert.equal(out.complete, false);
  for (const hook of out.hooks) {
    assert.equal(hook.present, true);
    assert.equal(hook.nodeResolves, true);
    assert.equal(hook.wrapperResolves, false);
    assert.equal(hook.scriptResolves, true);
  }
});

test('status --json with a dead script path on one hook reports that hook alone as unresolved', () => {
  const ctx = work();
  writeJson(ctx.settings, {});
  writeHookStubs(ctx);
  install(ctx);
  unlinkSync(join(ctx.repo, 'scripts', 'hooks', 'block-edit-on-main.sh'));

  const out = JSON.parse(run(['status', '--json'], ctx));

  assert.equal(out.complete, false);
  const byBasename = Object.fromEntries(out.hooks.map((hook) => [hook.basename, hook]));
  assert.equal(byBasename['block-edit-on-main.sh'].scriptResolves, false);
  assert.equal(byBasename['auto-approve-safe-bash.sh'].scriptResolves, true);
  assert.equal(byBasename['block-read-secrets.sh'].scriptResolves, true);
});

test('plain status output is unchanged by the --json addition (himmel-update.sh parses this line)', () => {
  const ctx = work();
  writeJson(ctx.settings, {});
  writeHookStubs(ctx);
  install(ctx);

  assert.equal(run(['status'], ctx), 'guardrail-mode=global node-resolves=yes\n');
});

test('status --json: with HIMMEL_REPO set, anchor.source is "HIMMEL_REPO" and anchor.repo is the resolved env value', () => {
  const ctx = work();
  writeJson(ctx.settings, {});

  const out = JSON.parse(run(['status', '--json'], ctx));

  assert.equal(out.anchor.source, 'HIMMEL_REPO');
  assert.equal(out.anchor.repo, resolve(ctx.repo));
});

test('status --json: with HIMMEL_REPO unset, anchor falls back to self-checkout — the running guardrail-block.mjs\'s own two-levels-up repo root', () => {
  const ctx = work();
  writeJson(ctx.settings, {});

  const out = JSON.parse(runNoAnchorEnv(['status', '--json'], ctx));

  assert.equal(out.anchor.source, 'self-checkout');
  assert.equal(out.anchor.repo, resolve(HERE, '..', '..'));
});

test('status --json: an install() run reports wrapperMatchesAnchor/scriptMatchesAnchor=true on every hook (the anchor it baked from is the anchor status reads back)', () => {
  const ctx = work();
  writeJson(ctx.settings, {});
  writeHookStubs(ctx);
  install(ctx);

  const out = JSON.parse(run(['status', '--json'], ctx));

  for (const hook of out.hooks) {
    assert.equal(hook.wrapperMatchesAnchor, true);
    assert.equal(hook.scriptMatchesAnchor, true);
    assert.equal(hook.anchorScriptPath, join(resolve(ctx.repo), 'scripts', 'hooks', hook.basename));
  }
});

test('status --json: same-basename wiring from a WRONG (non-anchor) checkout reports present=true but *MatchesAnchor=false, and forces complete=false (same-basename no-op)', () => {
  const ctx = work();
  writeJson(ctx.settings, {});
  writeHookStubs(ctx);
  install(ctx);

  const otherRepo = join(ctx.dir, 'other-checkout');
  mkdirSync(join(otherRepo, 'scripts', 'hooks'), { recursive: true });
  writeFileSync(join(otherRepo, 'scripts', 'hooks', 'guardrail-skip-in-himmel.js'), '// real content, not empty\n');
  writeFileSync(join(otherRepo, 'scripts', 'hooks', 'auto-approve-safe-bash.sh'), '# real content, not empty\n');

  const data = readJson(ctx.settings);
  for (const group of data.hooks.PreToolUse) {
    group.hooks = group.hooks.filter((hook) => !hook.command?.includes('auto-approve-safe-bash.sh'));
  }
  data.hooks.PreToolUse.push({
    matcher: 'Bash',
    hooks: [{ type: 'command', command: ownedCommand({ ctx: { repo: otherRepo }, basename: 'auto-approve-safe-bash.sh' }) }],
  });
  writeJson(ctx.settings, data);

  const out = JSON.parse(run(['status', '--json'], ctx));
  const hook = out.hooks.find((h) => h.basename === 'auto-approve-safe-bash.sh');

  assert.equal(hook.present, true, 'basename ownership is unchanged (codex-adv-5) — still counted as owned');
  assert.equal(hook.entryCount, 1);
  assert.equal(hook.wrapperResolves, true, 'the wrong-checkout wrapper is a real, non-empty, readable file');
  assert.equal(hook.scriptResolves, true, 'the wrong-checkout script is a real, non-empty, readable file');
  assert.equal(hook.wrapperMatchesAnchor, false, 'wrapper is NOT the anchor\'s own copy');
  assert.equal(hook.scriptMatchesAnchor, false, 'script is NOT the anchor\'s own copy');
  assert.equal(hook.anchorScriptPath, join(resolve(ctx.repo), 'scripts', 'hooks', 'auto-approve-safe-bash.sh'), 'anchorScriptPath names the TRUE anchor, not the wrong-checkout path');
  assert.equal(out.complete, false, 'a same-basename wrong-checkout script must never read complete');
  for (const other of ['block-edit-on-main.sh', 'block-read-secrets.sh']) {
    const otherHook = out.hooks.find((h) => h.basename === other);
    assert.equal(otherHook.wrapperMatchesAnchor, true);
    assert.equal(otherHook.scriptMatchesAnchor, true);
  }
});

test('status --json: a ZERO-BYTE script file at the CORRECT (anchor-matching) path reports scriptResolves=false, not present-with-a-no-op (truncation floor)', () => {
  const ctx = work();
  writeJson(ctx.settings, {});
  writeHookStubs(ctx);
  install(ctx);
  writeFileSync(join(ctx.repo, 'scripts', 'hooks', 'auto-approve-safe-bash.sh'), '');

  const out = JSON.parse(run(['status', '--json'], ctx));
  const hook = out.hooks.find((h) => h.basename === 'auto-approve-safe-bash.sh');

  assert.equal(hook.present, true);
  assert.equal(hook.scriptMatchesAnchor, true, 'the path IS the anchor\'s own copy — only the content is a no-op');
  assert.equal(hook.scriptResolves, false, 'a zero-byte file must never read as a resolving/usable script');
  assert.equal(out.complete, false);
});

test('status --json: a WHITESPACE-ONLY (near-empty) wrapper file at the correct path reports wrapperResolves=false (content-sanity floor is not just a size-zero check)', () => {
  const ctx = work();
  writeJson(ctx.settings, {});
  writeHookStubs(ctx);
  install(ctx);
  writeFileSync(join(ctx.repo, 'scripts', 'hooks', 'guardrail-skip-in-himmel.js'), '   \n\n\t\n');

  const out = JSON.parse(run(['status', '--json'], ctx));

  assert.equal(out.complete, false);
  for (const hook of out.hooks) {
    assert.equal(hook.wrapperMatchesAnchor, true, 'the shared wrapper path is still the anchor\'s own copy');
    assert.equal(hook.wrapperResolves, false, 'a whitespace-only file must never read as a resolving/usable wrapper');
  }
});

function withDeclaredRepo(repo, fn) {
  const old = process.env.HIMMEL_REPO;
  process.env.HIMMEL_REPO = repo;
  try {
    return fn();
  } finally {
    if (old === undefined) delete process.env.HIMMEL_REPO;
    else process.env.HIMMEL_REPO = old;
  }
}

function withPoisonedGitDir(gitDir, fn) {
  const old = process.env.GIT_DIR;
  process.env.GIT_DIR = gitDir;
  try {
    return fn();
  } finally {
    if (old === undefined) delete process.env.GIT_DIR;
    else process.env.GIT_DIR = old;
  }
}

function gitAvailable() {
  try {
    execFileSync('git', ['--version'], { stdio: ['ignore', 'pipe', 'ignore'], encoding: 'utf8' });
    return true;
  } catch (_e) {
    return false;
  }
}

function installedData(ctx) {
  return installStatusData({}, { nodePath: NODE, bashPath: BASH, himmelRepo: ctx.repo });
}

function withNoGitOnPath(fn) {
  const oldPath = process.env.PATH;
  const oldPathExt = process.env.PATHEXT;
  process.env.PATH = '';
  if (Object.prototype.hasOwnProperty.call(process.env, 'PATHEXT')) delete process.env.PATHEXT;
  try {
    return fn();
  } finally {
    process.env.PATH = oldPath;
    if (oldPathExt !== undefined) process.env.PATHEXT = oldPathExt;
  }
}

function gitCmd(repo, args) {
  return execFileSync('git', ['-c', 'user.name=guardrail-block-test', '-c', 'user.email=guardrail-block-test@example.invalid', ...args], {
    cwd: repo,
    encoding: 'utf8',
    stdio: ['ignore', 'pipe', 'pipe'],
  });
}

function buildPackedRepo(repo) {
  gitCmd(repo, ['init', '-q']);
  gitCmd(repo, ['add', 'scripts/hooks']);
  gitCmd(repo, ['commit', '-q', '-m', 'fixture']);
  gitCmd(repo, ['repack', '-q', '-a', '-d']);
  gitCmd(repo, ['prune-packed']);
}

function sha256GitAvailable() {
  if (!gitAvailable()) return false;
  const dir = makeTmpDir('gblock-sha256-probe-');
  try {
    execFileSync('git', ['init', '-q', '--object-format=sha256'], { cwd: dir, stdio: ['ignore', 'pipe', 'pipe'], encoding: 'utf8' });
    return true;
  } catch (_e) {
    return false;
  } finally {
    try { rmSync(dir, { recursive: true, force: true }); } catch { }
  }
}

function buildSha256Repo(repo, { repack = false } = {}) {
  gitCmd(repo, ['init', '-q', '--object-format=sha256']);
  gitCmd(repo, ['add', 'scripts/hooks']);
  gitCmd(repo, ['commit', '-q', '-m', 'fixture']);
  if (repack) {
    gitCmd(repo, ['repack', '-q', '-a', '-d']);
    gitCmd(repo, ['prune-packed']);
  }
}

test('status --json: module checkout and declared HIMMEL_REPO divergence is surfaced while preserving declared-anchor verdicts', () => {
  const ctx = work();
  writeHookStubs(ctx);
  const data = installedData(ctx);

  const out = withDeclaredRepo(ctx.repo, () => statusDetail(data));

  assert.equal(out.anchor.source, 'HIMMEL_REPO');
  assert.equal(out.anchor.repo, resolve(ctx.repo));
  assert.equal(out.auditAnchor.source, 'self-checkout');
  assert.equal(out.auditAnchor.repo, resolve(HERE, '..', '..'));
  assert.equal(out.anchorMatchesAudit, false, 'declared HIMMEL_REPO and executing module checkout must be compared independently');
  for (const hook of out.hooks) {
    assert.equal(hook.wrapperMatchesAnchor, true, 'v1 declared-anchor verdict is preserved');
    assert.equal(hook.scriptMatchesAnchor, true, 'v1 declared-anchor verdict is preserved');
    assert.equal(hook.wrapperMatchesAuditAnchor, false, 'audit anchor sees the stale declared checkout');
    assert.equal(hook.scriptMatchesAuditAnchor, false, 'audit anchor sees the stale declared checkout');
    assert.equal(hook.wrapperIntegrity.verdict, 'degraded');
    assert.equal(hook.wrapperIntegrity.reason, 'reference-unavailable');
  }
});

test('statusDetail accepts an explicit repoRoot audit anchor', () => {
  const ctx = work();
  writeHookStubs(ctx);
  const data = {
    hooks: {
      PreToolUse: GUARDS.map(([basename, matcher]) => ({
        matcher,
        hooks: [{ type: 'command', command: ownedCommand({ ctx, basename }) }],
      })),
    },
  };

  const out = withDeclaredRepo(ctx.repo, () => statusDetail(data, { repoRoot: ctx.repo }));

  assert.equal(out.auditAnchor.source, 'ctx.repoRoot');
  assert.equal(out.auditAnchor.repo, resolve(ctx.repo));
  assert.equal(out.anchorMatchesAudit, true);
  for (const hook of out.hooks) {
    assert.equal(hook.wrapperMatchesAuditAnchor, true);
    assert.equal(hook.scriptMatchesAuditAnchor, true);
  }
});

test('status --json: genuine checked-in wrapper and scripts report healthy content integrity', () => {
  const ctx = work();
  writeRealHookCopies(ctx);
  commitHookCopies(ctx);
  const data = installedData(ctx);

  const out = withDeclaredRepo(ctx.repo, () => statusDetail(data, { repoRoot: ctx.repo }));

  assert.equal(out.contentIntegrityComplete, true);
  for (const hook of out.hooks) {
    assert.equal(hook.wrapperIntegrity.verdict, 'healthy');
    assert.equal(hook.wrapperIntegrity.reason, 'matches-git-object');
    assert.equal(hook.scriptIntegrity.verdict, 'healthy');
    assert.equal(hook.scriptIntegrity.reason, 'matches-git-object');
  }
});

test('status --json: comment-only file at the correct anchor path reports degraded content integrity', () => {
  const ctx = work();
  writeRealHookCopies(ctx);
  commitHookCopies(ctx);
  const data = installedData(ctx);
  writeFileSync(join(ctx.repo, 'scripts', 'hooks', 'auto-approve-safe-bash.sh'), '# comment only\n');

  const out = withDeclaredRepo(ctx.repo, () => statusDetail(data, { repoRoot: ctx.repo }));
  const hook = out.hooks.find((h) => h.basename === 'auto-approve-safe-bash.sh');

  assert.equal(hook.scriptMatchesAnchor, true);
  assert.equal(hook.scriptResolves, true, 'v1 non-whitespace floor still reads as resolving');
  assert.equal(hook.scriptIntegrity.verdict, 'degraded');
  assert.equal(hook.scriptIntegrity.reason, 'content-mismatch');
  assert.equal(out.contentIntegrityComplete, false);
});

test('status --json: syntactically-valid no-op wrapper at the correct anchor path reports degraded content integrity', () => {
  const ctx = work();
  writeRealHookCopies(ctx);
  commitHookCopies(ctx);
  const data = installedData(ctx);
  writeFileSync(join(ctx.repo, 'scripts', 'hooks', 'guardrail-skip-in-himmel.js'), '#!/usr/bin/env node\nprocess.exit(0);\n');

  const out = withDeclaredRepo(ctx.repo, () => statusDetail(data, { repoRoot: ctx.repo }));

  assert.equal(out.contentIntegrityComplete, false);
  for (const hook of out.hooks) {
    assert.equal(hook.wrapperMatchesAnchor, true);
    assert.equal(hook.wrapperResolves, true, 'v1 non-whitespace floor still reads as resolving');
    assert.equal(hook.wrapperIntegrity.verdict, 'degraded');
    assert.equal(hook.wrapperIntegrity.reason, 'content-mismatch');
  }
});


const MAP_REL = 'scripts/hooks/lib/harness-tool-map.json';

function libFixture() {
  const ctx = work();
  writeRealHookCopies(ctx);
  commitHookCopies(ctx);
  return ctx;
}

function dropMapEntry(ctx) {
  const file = join(ctx.repo, MAP_REL);
  const table = JSON.parse(readFileSync(file, 'utf8'));
  delete table.tools.run_terminal_command;
  writeFileSync(file, `${JSON.stringify(table, null, 2)}\n`);
}

const libStatus = (ctx, data = installedData(ctx)) => withDeclaredRepo(ctx.repo, () => statusDetail(data, { repoRoot: ctx.repo }));
const libEntry = (hook, rel) => (hook.wrapperLibIntegrity ?? []).find((e) => e.relativePath === rel);

test('wrapper libs: fixture — the committed lib copies are readable from HEAD as nested tree entries', () => {
  const ctx = libFixture();
  assert.equal(readHeadBlob(ctx.repo, MAP_REL).ok, true);
  assert.equal(readHeadBlob(ctx.repo, 'scripts/hooks/lib/harness-tool-translate.js').ok, true);
});

test('wrapper libs: G1 — committed lib copies attest healthy beside every wired wrapper', () => {
  const out = libStatus(libFixture());
  for (const hook of out.hooks) {
    assert.deepEqual((hook.wrapperLibIntegrity ?? []).map((e) => e.relativePath), WRAPPER_LIBS.map((rel) => `scripts/hooks/${rel}`));
    for (const lib of hook.wrapperLibIntegrity) {
      assert.equal(lib.verdict, 'healthy', lib.relativePath);
      assert.equal(lib.reason, 'matches-git-object', lib.relativePath);
    }
  }
  assert.equal(out.contentIntegrityComplete, true);
});

test('wrapper libs: G2 — an uncommitted table edit degrades the lib and the attestation', () => {
  const ctx = libFixture();
  dropMapEntry(ctx);
  const out = libStatus(ctx);
  for (const hook of out.hooks) {
    const lib = libEntry(hook, MAP_REL);
    assert.ok(lib, `${hook.basename} reports ${MAP_REL}`);
    assert.equal(lib.verdict, 'degraded');
    assert.equal(lib.reason, 'content-mismatch');
  }
  assert.equal(out.contentIntegrityComplete, false);
  assert.equal(out.attestationComplete, false);
});

test('wrapper libs: G2c — the same edit committed reads healthy (the HEAD limit)', () => {
  const ctx = libFixture();
  dropMapEntry(ctx);
  commitHookCopies(ctx);
  const out = libStatus(ctx);
  for (const hook of out.hooks) assert.equal(libEntry(hook, MAP_REL)?.verdict, 'healthy');
  assert.equal(out.contentIntegrityComplete, true);
});

test('wrapper libs: G3 — a deleted lib file reads degraded/unreadable', () => {
  const ctx = libFixture();
  rmSync(join(ctx.repo, MAP_REL));
  const out = libStatus(ctx);
  for (const hook of out.hooks) {
    const lib = libEntry(hook, MAP_REL);
    assert.ok(lib, `${hook.basename} reports ${MAP_REL}`);
    assert.equal(lib.verdict, 'degraded');
    assert.equal(lib.reason, 'unreadable');
  }
  assert.equal(out.contentIntegrityComplete, false);
});

test('wrapper libs: G5 — a translator linked to an identical copy elsewhere reads degraded', () => {
  const ctx = libFixture();
  const other = join(ctx.repo, 'scripts', 'other');
  mkdirSync(other, { recursive: true });
  const xlate = join(ctx.repo, 'scripts', 'hooks', 'lib', 'harness-tool-translate.js');
  writeFileSync(join(other, 'harness-tool-translate.js'), readFileSync(xlate));
  rmSync(xlate);
  fs.symlinkSync(join(other, 'harness-tool-translate.js'), xlate);
  const out = libStatus(ctx);
  for (const hook of out.hooks) {
    const lib = libEntry(hook, 'scripts/hooks/lib/harness-tool-translate.js');
    assert.equal(lib?.verdict, 'degraded');
    assert.equal(lib?.reason, 'resolves-elsewhere');
  }
  assert.equal(out.contentIntegrityComplete, false);
});

test('wrapper libs: G6 — a symlinked wrapper is attested by the libs beside its real path', () => {
  const ctx = libFixture();
  const realHooks = join(ctx.dir, 'real-hooks');
  mkdirSync(join(realHooks, 'lib'), { recursive: true });
  const wrapper = join(ctx.repo, 'scripts', 'hooks', 'guardrail-skip-in-himmel.js');
  writeFileSync(join(realHooks, 'guardrail-skip-in-himmel.js'), readFileSync(wrapper));
  writeFileSync(join(realHooks, 'lib', 'harness-tool-translate.js'), readFileSync(join(ctx.repo, 'scripts', 'hooks', 'lib', 'harness-tool-translate.js')));
  const table = JSON.parse(readFileSync(join(ctx.repo, MAP_REL), 'utf8'));
  delete table.tools.run_terminal_command;
  writeFileSync(join(realHooks, 'lib', 'harness-tool-map.json'), `${JSON.stringify(table, null, 2)}\n`);
  rmSync(wrapper);
  fs.symlinkSync(join(realHooks, 'guardrail-skip-in-himmel.js'), wrapper);
  const out = libStatus(ctx);
  for (const hook of out.hooks) {
    assert.equal(libEntry(hook, MAP_REL)?.verdict, 'degraded');
    assert.equal(libEntry(hook, MAP_REL)?.reason, 'content-mismatch');
  }
  assert.equal(out.contentIntegrityComplete, false);
});

test('wrapper libs: G4 — a guard that is not wired reports two missing-path lib elements', () => {
  const ctx = libFixture();
  const data = installedData(ctx);
  const [unwired] = GUARDS[0];
  data.hooks.PreToolUse = preToolUse(data)
    .map((group) => ({ ...group, hooks: (group.hooks ?? []).filter((hook) => !hook.command?.includes(unwired)) }))
    .filter((group) => group.hooks.length > 0);
  const hook = libStatus(ctx, data).hooks.find((h) => h.basename === unwired);
  assert.equal(hook.present, false);
  assert.deepEqual(hook.wrapperLibIntegrity, WRAPPER_LIBS.map((rel) => ({
    relativePath: `scripts/hooks/${rel}`,
    verdict: 'degraded',
    reason: 'missing-path',
    sha256: null,
    reference: `git:HEAD:scripts/hooks/${rel}`,
    referenceSha256: null,
  })));
});

test('status --json: content integrity ignores a poisoned GIT_DIR pointing at a different repo (CR round 2, finding 2)', {
  skip: gitAvailable() ? false : 'poisoned GIT_DIR only redirects when the git spawn actually runs; git is not on PATH (the manual loose-object fallback is GIT_DIR-independent and would mask the bug)',
}, () => {
  const ctx = work();
  writeRealHookCopies(ctx);
  commitHookCopies(ctx);

  const decoy = join(ctx.dir, 'decoy');
  const realWrapper = readFileSync(join(ctx.repo, 'scripts', 'hooks', 'guardrail-skip-in-himmel.js'));
  const decoyContents = {
    'guardrail-skip-in-himmel.js': Buffer.concat([realWrapper, Buffer.from('\n// DECOY TAMPER MARKER\n')]),
  };
  for (const [basename] of GUARDS) {
    decoyContents[basename] = readFileSync(join(ctx.repo, 'scripts', 'hooks', basename));
  }
  commitHookTree(decoy, decoyContents);

  const data = installedData(ctx);
  const out = withPoisonedGitDir(join(decoy, '.git'), () => withDeclaredRepo(ctx.repo, () => statusDetail(data, { repoRoot: ctx.repo })));

  assert.equal(out.contentIntegrityComplete, true, 'a poisoned GIT_DIR must not redirect the integrity reference away from -C ctx.repo');
  for (const hook of out.hooks) {
    assert.equal(hook.wrapperIntegrity.verdict, 'healthy');
    assert.equal(hook.wrapperIntegrity.reason, 'matches-git-object');
  }
});

test('sanitizedGitEnv removes GIT_* overrides in every spelling and preserves GIT_TERMINAL_PROMPT in any spelling', () => {
  const orig = process.env;
  process.env = {
    PATH: '/usr/bin',
    GIT_DIR: '/poison/upper',
    git_dir: '/poison/lower',
    Git_Dir: '/poison/mixed',
    GIT_OBJECT_DIRECTORY: '/poison/obj',
    GIT_TERMINAL_PROMPT: '0',
    git_terminal_prompt: '1',
    KEEP: 'untouched',
  };
  let sanitized;
  try {
    sanitized = sanitizedGitEnv();
  } finally {
    process.env = orig;
  }

  assert.equal(sanitized.GIT_DIR, undefined);
  assert.equal(sanitized.git_dir, undefined, 'lowercase git_dir must be stripped (case-insensitive prefix)');
  assert.equal(sanitized.Git_Dir, undefined, 'mixed-case Git_Dir must be stripped (case-insensitive prefix)');
  assert.equal(sanitized.GIT_OBJECT_DIRECTORY, undefined);
  assert.equal(sanitized.GIT_TERMINAL_PROMPT, '0');
  assert.equal(sanitized.git_terminal_prompt, '1', 'a case-variant git_terminal_prompt survives as the exception');
  assert.equal(sanitized.KEEP, 'untouched');
  assert.equal(sanitized.PATH, '/usr/bin');
});

test('status --json: a linked-worktree fixture resolves refs/objects from the common dir when git is forced off', () => {
  const ctx = work();
  writeRealHookCopies(ctx);
  const names = ['guardrail-skip-in-himmel.js', ...WRAPPER_LIBS, ...GUARDS.map(([basename]) => basename)];
  const contentsByName = Object.fromEntries(names.map((name) => [name, readFileSync(join(ctx.repo, 'scripts', 'hooks', name))]));
  const commonDir = join(ctx.dir, 'common-checkout');
  commitHookTreeWorktree(ctx.repo, commonDir, contentsByName);

  const data = installedData(ctx);
  const out = withNoGitOnPath(() => withDeclaredRepo(ctx.repo, () => statusDetail(data, { repoRoot: ctx.repo })));

  assert.equal(out.contentIntegrityComplete, true, 'a linked worktree must resolve refs/objects from the common dir via commondir, not the per-worktree gitdir');
  for (const hook of out.hooks) {
    assert.equal(hook.wrapperIntegrity.verdict, 'healthy');
    assert.equal(hook.wrapperIntegrity.reason, 'matches-git-object');
    assert.equal(hook.scriptIntegrity.verdict, 'healthy');
    assert.equal(hook.scriptIntegrity.reason, 'matches-git-object');
  }
});

test('status --json: a packed-object fixture (no loose objects) resolves via the pack reader when git is forced off', {
  skip: gitAvailable() ? false : 'building the packed fixture needs git (init/commit/repack)',
}, () => {
  const ctx = work();
  writeRealHookCopies(ctx);
  buildPackedRepo(ctx.repo);
  const looseDirs = readdirSync(join(ctx.repo, '.git', 'objects')).filter((e) => e !== 'pack' && e !== 'info');
  assert.equal(looseDirs.length, 0, 'fixture must have no loose object dirs (repack -ad + prune-packed)');

  const data = installedData(ctx);
  const out = withNoGitOnPath(() => withDeclaredRepo(ctx.repo, () => statusDetail(data, { repoRoot: ctx.repo })));

  assert.equal(out.contentIntegrityComplete, true, 'packed blobs must resolve through the pack reader (incl. deltas) when git is unavailable');
  for (const hook of out.hooks) {
    assert.equal(hook.wrapperIntegrity.verdict, 'healthy');
    assert.equal(hook.wrapperIntegrity.reason, 'matches-git-object');
    assert.equal(hook.scriptIntegrity.verdict, 'healthy');
    assert.equal(hook.scriptIntegrity.reason, 'matches-git-object');
  }
});

const IDX_MAGIC = Buffer.from([0xff, 0x74, 0x4f, 0x63]);

function buildIdx(entries, { total = entries.length, fanout = {}, truncateAt } = {}) {
  const parts = [IDX_MAGIC];
  const ver = Buffer.alloc(4); ver.writeUInt32BE(2, 0); parts.push(ver);
  const fan = Buffer.alloc(256 * 4);
  for (let i = 0; i < 256; i++) fan.writeUInt32BE(fanout[i] !== undefined ? fanout[i] : total, i * 4);
  parts.push(fan);
  for (const e of entries) parts.push(Buffer.from(e.oid, 'hex'));
  for (const e of entries) parts.push(Buffer.alloc(4));
  for (const e of entries) { const o = Buffer.alloc(4); o.writeUInt32BE(e.off, 0); parts.push(o); }
  let buf = Buffer.concat(parts);
  if (truncateAt !== undefined) buf = buf.subarray(0, truncateAt);
  return buf;
}

test('findPackOffset: a truncated idx (tables shorter than the advertised total) returns null without throwing', () => {
  const idx = buildIdx([], { total: 5, truncateAt: 1032 });
  assert.equal(idx.length, 1032);
  assert.equal(findPackOffset(idx, '0123456789abcdef0123456789abcdef01234567'), null);
});

test('findPackOffset: an absurd fanout total (0xffffffff) returns null without throwing', () => {
  const idx = buildIdx([], { total: 0xffffffff, truncateAt: 1032 });
  assert.equal(findPackOffset(idx, '0123456789abcdef0123456789abcdef01234567'), null);
});

test('findPackOffset: a non-monotonic fanout window (hi > total) returns null without throwing', () => {
  const oid00 = '003456789abcdef0123456789abcdef012345678';
  const idx = buildIdx([{ oid: oid00, off: 12 }], { total: 1, fanout: { 0: 2 } });
  assert.equal(findPackOffset(idx, oid00), null);
});

function buildCycleRepo() {
  const dir = makeTmpDir('gblock-cycle-');
  const commonDir = join(dir, 'git');
  const packDir = join(commonDir, 'objects', 'pack');
  mkdirSync(packDir, { recursive: true });

  const oid = '0123456789abcdef0123456789abcdef01234567';
  const oidBytes = Buffer.from(oid, 'hex');

  const delta = zlib.deflateSync(Buffer.from([0x01, 0x01, 0x01, 0x41]));
  const entry = Buffer.concat([Buffer.from([0x71]), oidBytes, delta]);
  const header = Buffer.alloc(12);
  header.write('PACK', 0, 'ascii');
  header.writeUInt32BE(2, 4);
  header.writeUInt32BE(1, 8);
  const pack = Buffer.concat([header, entry]);

  const idx = buildIdx([{ oid, off: 12 }], { total: 1, fanout: { 0: 0 } });

  writeFileSync(join(packDir, 'pack-cycle.idx'), idx);
  writeFileSync(join(packDir, 'pack-cycle.pack'), pack);
  return { dir, commonDir, oid };
}

test('readObject: a REF_DELTA self-cycle degrades after a single pack read, not one per delta level', () => {
  const { dir, commonDir, oid } = buildCycleRepo();
  process.on('exit', () => { try { rmSync(dir, { recursive: true, force: true }); } catch { } });

  const realReadFileSync = fs.readFileSync;
  let packReads = 0;
  fs.readFileSync = function readFileSyncSpy(p, ...args) {
    if (typeof p === 'string' && p.endsWith('.pack')) packReads += 1;
    return realReadFileSync.call(this, p, ...args);
  };
  let result;
  try {
    result = readObject(commonDir, oid);
  } finally {
    fs.readFileSync = realReadFileSync;
  }

  assert.equal(result, null, 'a REF_DELTA self-cycle must degrade to reference-unavailable');
  assert.equal(packReads, 1, 'the pack must be read once for the whole lookup, not re-read per delta level (pre-fix: ~MAX_DELTA_DEPTH reads)');
});

test('applyDelta: a copy offset whose 4th byte is >= 0x80 is computed UNSIGNED', () => {
  const base = Buffer.alloc(256);
  for (let i = 0; i < 256; i += 1) base[i] = i;
  const delta = Buffer.from([0x80, 0x02, 0x01, 0x8F, 0xFF, 0xFF, 0xFF, 0xFF]);
  assert.equal(applyDelta(base, delta), null);
});

test('applyDelta: a valid small copy still resolves (unsigned assembly does not break normal offsets)', () => {
  const base = Buffer.from([0x41, 0x42, 0x43, 0x44]);
  const delta = Buffer.from([0x04, 0x02, 0x90, 0x02]);
  assert.deepEqual(applyDelta(base, delta), Buffer.from([0x41, 0x42]));
});

test('applyDelta: a truncated header varint degrades instead of a silent empty result', () => {
  const base = Buffer.alloc(0);
  assert.equal(applyDelta(base, Buffer.from([0x80])), null);
  assert.equal(applyDelta(base, Buffer.from([0x00, 0x80])), null);
});

test('applyDelta: a truncated copy command degrades instead of a silent short result', () => {
  const base = Buffer.from([0xAA, 0xBB]);
  const delta = Buffer.from([0x02, 0x02, 0x88]);
  assert.equal(applyDelta(base, delta), null);
});

test('applyDelta: an insert payload running past the delta end degrades instead of a silent short result', () => {
  const base = Buffer.alloc(0);
  const delta = Buffer.from([0x00, 0x02, 0x03, 0x41, 0x42]);
  assert.equal(applyDelta(base, delta), null);
});

test('applyDelta: a copy range past the base end degrades instead of a clamped false-healthy result', () => {
  const base = Buffer.from([0x41, 0x42, 0x43]);
  const delta = Buffer.from([0x03, 0x01, 0x91, 0x02, 0x02]);
  assert.equal(applyDelta(base, delta), null);
});

test('applyDelta: a copy that starts in range but ends past the base end degrades', () => {
  const base = Buffer.from([0x41, 0x42, 0x43, 0x44, 0x45, 0x46, 0x47, 0x48]);
  const delta = Buffer.from([0x08, 0x08, 0x91, 0x04, 0x08]);
  assert.equal(applyDelta(base, delta), null);
});

test('applyDelta: a declared base size that does not match the actual base degrades', () => {
  const base = Buffer.from([0x41, 0x42, 0x43]);
  const delta = Buffer.from([0x02, 0x01, 0x01, 0x41]);
  assert.equal(applyDelta(base, delta), null);
});

test('applyDelta: a copy whose range exactly reaches the base end still applies', () => {
  const base = Buffer.from([0x41, 0x42, 0x43, 0x44]);
  const delta = Buffer.from([0x04, 0x02, 0x91, 0x02, 0x02]);
  assert.deepEqual(applyDelta(base, delta), Buffer.from([0x43, 0x44]));
});

test('applyDelta: a base-size varint that overflows 32 bits degrades instead of wrapping past the declared-size check', () => {
  const base = Buffer.from([0x41]);
  const delta = Buffer.from([0x81, 0x80, 0x80, 0x80, 0x10]);
  assert.equal(applyDelta(base, delta), null);
});

test('applyDelta: a target-size varint that overflows 32 bits degrades instead of wrapping to a matching length', () => {
  const base = Buffer.from([0x41]);
  const delta = Buffer.from([0x01, 0x81, 0x80, 0x80, 0x80, 0x10, 0x01, 0x41]);
  assert.equal(applyDelta(base, delta), null);
});

function gitObjectId(type, body) {
  return crypto.createHash('sha1').update(`${type} ${body.length}\0`, 'utf8').update(body).digest('hex');
}

function buildTwoBlobPack(swapOffsets) {
  const dir = makeTmpDir('gblock-oid-');
  const commonDir = join(dir, 'git');
  const packDir = join(commonDir, 'objects', 'pack');
  mkdirSync(packDir, { recursive: true });

  const bodyA = Buffer.from('AAA');
  const bodyB = Buffer.from('BBBBB');
  const oidA = gitObjectId('blob', bodyA);
  const oidB = gitObjectId('blob', bodyB);

  const header = Buffer.alloc(12);
  header.write('PACK', 0, 'ascii');
  header.writeUInt32BE(2, 4);
  header.writeUInt32BE(2, 8);
  const entryA = Buffer.concat([Buffer.from([0x33]), zlib.deflateSync(bodyA)]);
  const entryB = Buffer.concat([Buffer.from([0x35]), zlib.deflateSync(bodyB)]);
  const offA = 12;
  const offB = offA + entryA.length;
  const packBody = Buffer.concat([header, entryA, entryB]);
  const trailer = crypto.createHash('sha1').update(packBody).digest();
  const pack = Buffer.concat([packBody, trailer]);

  const entries = [
    { oid: oidA, off: swapOffsets ? offB : offA },
    { oid: oidB, off: swapOffsets ? offA : offB },
  ].sort((a, b) => Buffer.compare(Buffer.from(a.oid, 'hex'), Buffer.from(b.oid, 'hex')));
  const fanout = {};
  for (let i = 0; i < 256; i += 1) {
    fanout[i] = entries.filter((e) => Buffer.from(e.oid, 'hex')[0] <= i).length;
  }
  const idx = buildIdx(entries, { total: 2, fanout });

  writeFileSync(join(packDir, 'pack-oid.idx'), idx);
  writeFileSync(join(packDir, 'pack-oid.pack'), pack);
  return { dir, commonDir, oidA, oidB };
}

test('readObject: an idx that maps an oid to a DIFFERENT valid object degrades on OID mismatch', () => {
  const { dir, commonDir, oidA, oidB } = buildTwoBlobPack(true);
  process.on('exit', () => { try { rmSync(dir, { recursive: true, force: true }); } catch { } });

  assert.equal(readObject(commonDir, oidA), null, 'oidA mapped at blobB must degrade on OID mismatch');
  assert.equal(readObject(commonDir, oidB), null, 'oidB mapped at blobA must degrade on OID mismatch');
});

test('readObject: a correct pack/idx pair still resolves (no false-degrade from the OID recompute)', () => {
  const { dir, commonDir, oidA, oidB } = buildTwoBlobPack(false);
  process.on('exit', () => { try { rmSync(dir, { recursive: true, force: true }); } catch { } });

  assert.deepEqual(readObject(commonDir, oidA), { type: 'blob', body: Buffer.from('AAA') });
  assert.deepEqual(readObject(commonDir, oidB), { type: 'blob', body: Buffer.from('BBBBB') });
});

const HEAD_SHA1 = '0123456789abcdef0123456789abcdef01234567';
const HEAD_SHA256 = '0123456789abcdef'.repeat(4);

function buildHeadFixture({ head, looseRef, packedRef } = {}) {
  const dir = makeTmpDir('gblock-head-');
  const gitDir = join(dir, 'git');
  mkdirSync(gitDir, { recursive: true });
  writeFileSync(join(gitDir, 'HEAD'), head);
  if (looseRef) {
    const [refName, oid] = looseRef;
    const refPath = join(gitDir, ...refName.split('/'));
    mkdirSync(dirname(refPath), { recursive: true });
    writeFileSync(refPath, `${oid}\n`);
  }
  if (packedRef) {
    writeFileSync(join(gitDir, 'packed-refs'), `${packedRef[1]} ${packedRef[0]}\n`);
  }
  return { dir, gitDir };
}

function dropOnExit(dir) {
  process.on('exit', () => { try { rmSync(dir, { recursive: true, force: true }); } catch { } });
}

test('readHeadOid: accepts a 64-hex sha256 detached HEAD and still rejects non-hex', () => {
  const sha256 = buildHeadFixture({ head: `${HEAD_SHA256}\n` });
  dropOnExit(sha256.dir);
  assert.equal(readHeadOid(sha256.gitDir, sha256.gitDir), HEAD_SHA256, '64-hex sha256 detached HEAD must resolve');

  const sha1 = buildHeadFixture({ head: `${HEAD_SHA1}\n` });
  dropOnExit(sha1.dir);
  assert.equal(readHeadOid(sha1.gitDir, sha1.gitDir), HEAD_SHA1, '40-hex sha1 detached HEAD still resolves (control)');

  const junk = buildHeadFixture({ head: 'not-an-oid\n' });
  dropOnExit(junk.dir);
  assert.equal(readHeadOid(junk.gitDir, junk.gitDir), null, 'non-hex HEAD is rejected');
});

test('readHeadOid: follows ref: to a 64-hex sha256 loose ref and to packed-refs', () => {
  const loose = buildHeadFixture({ head: 'ref: refs/heads/main\n', looseRef: ['refs/heads/main', HEAD_SHA256] });
  dropOnExit(loose.dir);
  assert.equal(readHeadOid(loose.gitDir, loose.gitDir), HEAD_SHA256, 'loose ref carrying a sha256 oid resolves');

  const packed = buildHeadFixture({ head: 'ref: refs/heads/main\n', packedRef: ['refs/heads/main', HEAD_SHA256] });
  dropOnExit(packed.dir);
  assert.equal(readHeadOid(packed.gitDir, packed.gitDir), HEAD_SHA256, 'packed-ref carrying a sha256 oid resolves');
});

test('status --json: a sha256 loose-object fixture VERIFIES via the manual fallback when git is forced off', {
  skip: sha256GitAvailable() ? false : 'building the sha256 fixture needs a sha256-capable git (git init --object-format=sha256)',
}, () => {
  const ctx = work();
  writeRealHookCopies(ctx);
  buildSha256Repo(ctx.repo);
  assert.equal(gitCmd(ctx.repo, ['rev-parse', 'HEAD']).trim().length, 64);

  const data = installedData(ctx);
  const out = withNoGitOnPath(() => withDeclaredRepo(ctx.repo, () => statusDetail(data, { repoRoot: ctx.repo })));

  assert.equal(out.contentIntegrityComplete, true, 'the manual fallback must VERIFY (not degrade) a sha256 repo via loose objects when git is unavailable');
  for (const hook of out.hooks) {
    assert.equal(hook.wrapperIntegrity.verdict, 'healthy');
    assert.equal(hook.wrapperIntegrity.reason, 'matches-git-object');
    assert.equal(hook.scriptIntegrity.verdict, 'healthy');
    assert.equal(hook.scriptIntegrity.reason, 'matches-git-object');
  }
});

test('status --json: a sha256 PACKED fixture (no loose objects) VERIFIES via the pack reader when git is forced off', {
  skip: sha256GitAvailable() ? false : 'building the sha256 fixture needs a sha256-capable git (git init --object-format=sha256)',
}, () => {
  const ctx = work();
  writeRealHookCopies(ctx);
  buildSha256Repo(ctx.repo, { repack: true });
  assert.equal(gitCmd(ctx.repo, ['rev-parse', 'HEAD']).trim().length, 64);
  const looseDirs = readdirSync(join(ctx.repo, '.git', 'objects')).filter((e) => e !== 'pack' && e !== 'info');
  assert.equal(looseDirs.length, 0, 'fixture must have no loose object dirs (repack -ad + prune-packed)');

  const data = installedData(ctx);
  const out = withNoGitOnPath(() => withDeclaredRepo(ctx.repo, () => statusDetail(data, { repoRoot: ctx.repo })));

  assert.equal(out.contentIntegrityComplete, true, 'packed sha256 blobs must resolve through the pack reader (32-byte idx entries) when git is unavailable');
  for (const hook of out.hooks) {
    assert.equal(hook.wrapperIntegrity.verdict, 'healthy');
    assert.equal(hook.wrapperIntegrity.reason, 'matches-git-object');
    assert.equal(hook.scriptIntegrity.verdict, 'healthy');
    assert.equal(hook.scriptIntegrity.reason, 'matches-git-object');
  }
});

function buildSha256RefDeltaRepo(repo) {
  gitCmd(repo, ['init', '-q', '--object-format=sha256']);
  const base = 'line\n'.repeat(200);
  writeFileSync(join(repo, 'base.txt'), base);
  writeFileSync(join(repo, 'derived.txt'), `${base}extra tail line\n`);
  writeFileSync(join(repo, 'third.txt'), `${base}another tail line\n`);
  gitCmd(repo, ['add', '.']);
  gitCmd(repo, ['commit', '-q', '-m', 'fixture']);
  gitCmd(repo, ['-c', 'repack.useDeltaBaseOffset=false', 'repack', '-q', '-a', '-d']);
  gitCmd(repo, ['prune-packed']);
}

function gitSha256Oid(type, body) {
  return crypto.createHash('sha256').update(`${type} ${body.length}\0`, 'utf8').update(body).digest('hex');
}

function refDeltaTargetOids(repo) {
  const packDir = join(repo, '.git', 'objects', 'pack');
  const idxName = readdirSync(packDir).find((f) => f.endsWith('.idx'));
  const idxPath = join(packDir, idxName);
  const pack = readFileSync(`${idxPath.slice(0, -4)}.pack`);
  const out = gitCmd(repo, ['verify-pack', '-v', idxPath]);
  const oids = [];
  for (const line of out.split('\n')) {
    const c = line.trim().split(/\s+/);
    if (c.length >= 5 && /^[0-9a-f]{64}$/.test(c[0]) && ((pack[Number(c[4])] >> 4) & 7) === 7) {
      oids.push(c[0]);
    }
  }
  return oids;
}

test('readObject: a sha256 REF_DELTA target resolves via the 32-byte base oid when git is forced off', {
  skip: sha256GitAvailable() ? false : 'building the sha256 fixture needs a sha256-capable git (git init --object-format=sha256)',
}, () => {
  const ctx = work();
  buildSha256RefDeltaRepo(ctx.repo);
  assert.equal(gitCmd(ctx.repo, ['rev-parse', 'HEAD']).trim().length, 64, 'sanity: this is a sha256 repo (64-hex commit oid)');

  const refDeltas = refDeltaTargetOids(ctx.repo);
  assert.ok(refDeltas.length > 0, 'fixture must emit ≥1 REF_DELTA (repack.useDeltaBaseOffset=false) for this test to exercise the sha256 base-oid read');

  const base = 'line\n'.repeat(200);
  const blobsByOid = {
    [gitSha256Oid('blob', base)]: base,
    [gitSha256Oid('blob', `${base}extra tail line\n`)]: `${base}extra tail line\n`,
    [gitSha256Oid('blob', `${base}another tail line\n`)]: `${base}another tail line\n`,
  };

  withNoGitOnPath(() => {
    for (const oid of refDeltas) {
      const resolved = readObject(join(ctx.repo, '.git'), oid);
      assert.ok(resolved, `sha256 REF_DELTA target ${oid.slice(0, 12)}… must resolve via its 32-byte base oid, not degrade`);
      const expectedBody = blobsByOid[oid];
      if (expectedBody !== undefined) {
        assert.equal(resolved.type, 'blob');
        assert.deepEqual(resolved.body, Buffer.from(expectedBody));
      }
    }
  });
});

function hashOid(type, body, algo) {
  return crypto.createHash(algo).update(`${type} ${body.length}\0`, 'utf8').update(body).digest('hex');
}

function writeLoose(commonDir, type, body, algo) {
  const oid = hashOid(type, body, algo);
  const store = Buffer.concat([Buffer.from(`${type} ${body.length}\0`, 'utf8'), body]);
  const objectPath = join(commonDir, 'objects', oid.slice(0, 2), oid.slice(2));
  mkdirSync(dirname(objectPath), { recursive: true });
  writeFileSync(objectPath, zlib.deflateSync(store));
  return oid;
}

function commitBody(treeOid) {
  return Buffer.from(
    `tree ${treeOid}\nauthor g <g@example.invalid> 0 +0000\ncommitter g <g@example.invalid> 0 +0000\n\nfixture\n`,
  );
}

function buildMixedFormatRepo({ commitAlgo }) {
  const dir = makeTmpDir('gblock-mixed-');
  const gitDir = join(dir, '.git');
  const commonDir = gitDir;
  mkdirSync(join(commonDir, 'objects'), { recursive: true });
  const treeAlgo = commitAlgo === 'sha1' ? 'sha256' : 'sha1';
  const blobBody = Buffer.from('foreign-format blob body\n');
  const blobOid = writeLoose(commonDir, 'blob', blobBody, treeAlgo);
  const treeBody = Buffer.concat([Buffer.from('100644 hello.txt\0', 'utf8'), Buffer.from(blobOid, 'hex')]);
  const treeOid = writeLoose(commonDir, 'tree', treeBody, treeAlgo);
  const commitOid = writeLoose(commonDir, 'commit', commitBody(treeOid), commitAlgo);
  writeFileSync(join(gitDir, 'HEAD'), `${commitOid}\n`);
  return { dir, gitDir, commonDir, commitOid, treeOid, blobOid, commitAlgo, treeAlgo };
}

test('readObject: rejects an oid whose byte width disagrees with the pinned repo width', () => {
  const dir = makeTmpDir('gblock-pin-');
  dropOnExit(dir);
  const commonDir = join(dir, '.git');
  mkdirSync(join(commonDir, 'objects'), { recursive: true });
  const body = Buffer.from('AAA');
  const oid = writeLoose(commonDir, 'blob', body, 'sha1');
  assert.deepEqual(readObject(commonDir, oid), { type: 'blob', body }, 'no pin: a sha1 blob still resolves (legacy callers)');
  assert.deepEqual(readObject(commonDir, oid, 0, undefined, 20), { type: 'blob', body }, 'a sha1 pin matches a sha1 (40-hex) oid');
  assert.equal(readObject(commonDir, oid, 0, undefined, 32), null, 'a sha256 pin must reject a sha1 (40-hex) oid');
  const oid256 = writeLoose(commonDir, 'blob', body, 'sha256');
  assert.deepEqual(readObject(commonDir, oid256, 0, undefined, 32), { type: 'blob', body }, 'a sha256 pin matches a sha256 (64-hex) oid');
  assert.equal(readObject(commonDir, oid256, 0, undefined, 20), null, 'a sha1 pin must reject a sha256 (64-hex) oid');
});

test('readHeadBlob: a sha1 commit naming a 64-hex (sha256) tree degrades as reference-unavailable', () => {
  const fix = buildMixedFormatRepo({ commitAlgo: 'sha1' });
  dropOnExit(fix.dir);
  assert.ok(readObject(fix.commonDir, fix.treeOid), 'the 64-hex sha256 tree must be independently readable (present + valid)');
  assert.ok(readObject(fix.commonDir, fix.blobOid), 'the 64-hex sha256 blob must be independently readable (present + valid)');
  assert.equal(fix.commitOid.length, 40, 'sanity: the commit oid is sha1 (40-hex), so the pin is width 20');

  const out = withNoGitOnPath(() => readHeadBlob(fix.dir, 'hello.txt'));
  assert.equal(out.ok, false);
  assert.equal(out.reason, 'reference-unavailable', 'a sha1 commit naming a sha256 tree must degrade — git forbids the mixed format');
});

test('readHeadBlob: a sha256 commit naming a 40-hex (sha1) tree degrades — mirror case', () => {
  const fix = buildMixedFormatRepo({ commitAlgo: 'sha256' });
  dropOnExit(fix.dir);
  assert.ok(readObject(fix.commonDir, fix.treeOid), 'the foreign sha1 tree must be independently readable (present + valid)');
  assert.ok(readObject(fix.commonDir, fix.blobOid), 'the foreign sha1 blob must be independently readable (present + valid)');
  assert.equal(fix.commitOid.length, 64, 'sanity: the commit oid is sha256 (64-hex), so the pin is width 32');

  const out = withNoGitOnPath(() => readHeadBlob(fix.dir, 'hello.txt'));
  assert.equal(out.ok, false);
  assert.equal(out.reason, 'reference-unavailable', 'a sha256 commit naming a sha1 tree must degrade — mirror mixed-format case');
});

test('readHeadBlob: a consistent single-format (sha1) repo still resolves — no false degrade from the pin', () => {
  const dir = makeTmpDir('gblock-single-');
  dropOnExit(dir);
  const gitDir = join(dir, '.git');
  const commonDir = gitDir;
  mkdirSync(join(commonDir, 'objects'), { recursive: true });
  const blobBody = Buffer.from('hello body\n');
  const blobOid = writeLoose(commonDir, 'blob', blobBody, 'sha1');
  const treeBody = Buffer.concat([Buffer.from('100644 hello.txt\0', 'utf8'), Buffer.from(blobOid, 'hex')]);
  const treeOid = writeLoose(commonDir, 'tree', treeBody, 'sha1');
  const commitOid = writeLoose(commonDir, 'commit', commitBody(treeOid), 'sha1');
  writeFileSync(join(gitDir, 'HEAD'), `${commitOid}\n`);

  const out = withNoGitOnPath(() => readHeadBlob(dir, 'hello.txt'));
  assert.equal(out.ok, true, 'a consistent sha1 repo must resolve — the pin rejects only mixed formats');
  assert.deepEqual(out.body, blobBody);
});

function buildConfigMismatchRepo({ algo, configFormat }) {
  const dir = makeTmpDir('gblock-cfg-');
  const gitDir = join(dir, '.git');
  const commonDir = gitDir;
  mkdirSync(join(commonDir, 'objects'), { recursive: true });
  const blobBody = Buffer.from('hello body\n');
  const blobOid = writeLoose(commonDir, 'blob', blobBody, algo);
  const treeBody = Buffer.concat([Buffer.from('100644 hello.txt\0', 'utf8'), Buffer.from(blobOid, 'hex')]);
  const treeOid = writeLoose(commonDir, 'tree', treeBody, algo);
  const commitOid = writeLoose(commonDir, 'commit', commitBody(treeOid), algo);
  writeFileSync(join(gitDir, 'HEAD'), `${commitOid}\n`);
  writeFileSync(join(gitDir, 'config'), configFormat === null
    ? '[core]\n\trepositoryformatversion = 0\n'
    : `[core]\n\trepositoryformatversion = 1\n[extensions]\n\tobjectFormat = ${configFormat}\n`);
  return { dir, gitDir, commonDir, commitOid, treeOid, blobOid, algo };
}

test('readHeadBlob: a self-consistent sha256 chain in a DEFAULT (sha1) repo degrades — config width rejects the 64-hex HEAD', () => {
  const fix = buildConfigMismatchRepo({ algo: 'sha256', configFormat: null });
  dropOnExit(fix.dir);
  assert.equal(fix.commitOid.length, 64, 'sanity: the chain is sha256 (64-hex HEAD)');
  assert.ok(readObject(fix.commonDir, fix.commitOid), 'the sha256 commit must be independently readable (present + valid)');
  assert.ok(readObject(fix.commonDir, fix.treeOid), 'the sha256 tree must be independently readable (present + valid)');
  assert.ok(readObject(fix.commonDir, fix.blobOid), 'the sha256 blob must be independently readable (present + valid)');

  const out = withNoGitOnPath(() => readHeadBlob(fix.dir, 'hello.txt'));
  assert.equal(out.ok, false);
  assert.equal(out.reason, 'reference-unavailable', 'a 64-hex HEAD in a default (sha1) repo must degrade — config width 20 ≠ HEAD width 32');
});

test('readHeadBlob: a self-consistent sha1 chain in a CONFIGURED sha256 repo degrades — mirror case', () => {
  const fix = buildConfigMismatchRepo({ algo: 'sha1', configFormat: 'sha256' });
  dropOnExit(fix.dir);
  assert.equal(fix.commitOid.length, 40, 'sanity: the chain is sha1 (40-hex HEAD)');
  assert.ok(readObject(fix.commonDir, fix.commitOid), 'the sha1 commit must be independently readable (present + valid)');
  assert.ok(readObject(fix.commonDir, fix.treeOid), 'the sha1 tree must be independently readable (present + valid)');
  assert.ok(readObject(fix.commonDir, fix.blobOid), 'the sha1 blob must be independently readable (present + valid)');

  const out = withNoGitOnPath(() => readHeadBlob(fix.dir, 'hello.txt'));
  assert.equal(out.ok, false);
  assert.equal(out.reason, 'reference-unavailable', 'a 40-hex HEAD in a sha256-configured repo must degrade — config width 32 ≠ HEAD width 20');
});

function gitRevParseHeadExit(repo) {
  try {
    execFileSync('git', ['-C', repo, 'rev-parse', '--verify', 'HEAD'], { stdio: ['ignore', 'pipe', 'pipe'], encoding: 'utf8' });
    return 0;
  } catch (e) {
    return e.status ?? 1;
  }
}

function buildRepoFormatRepo({ algo, config }) {
  const dir = makeTmpDir('gblock-repofmt-');
  const gitDir = join(dir, '.git');
  const commonDir = gitDir;
  mkdirSync(join(commonDir, 'objects'), { recursive: true });
  const blobBody = Buffer.from('hello body\n');
  const blobOid = writeLoose(commonDir, 'blob', blobBody, algo);
  const treeBody = Buffer.concat([Buffer.from('100644 hello.txt\0', 'utf8'), Buffer.from(blobOid, 'hex')]);
  const treeOid = writeLoose(commonDir, 'tree', treeBody, algo);
  const commitOid = writeLoose(commonDir, 'commit', commitBody(treeOid), algo);
  writeFileSync(join(gitDir, 'HEAD'), `${commitOid}\n`);
  writeFileSync(join(gitDir, 'config'), config);
  return { dir, gitDir, commonDir, commitOid, treeOid, blobOid, algo };
}

test('readHeadBlob: objectFormat=sha256 with repositoryformatversion 0 degrades — git refuses the v1-only extension', () => {
  const cfg = '[core]\n\trepositoryformatversion = 0\n[extensions]\n\tobjectFormat = sha256\n';
  const fix = buildRepoFormatRepo({ algo: 'sha256', config: cfg });
  dropOnExit(fix.dir);
  assert.ok(readObject(fix.commonDir, fix.commitOid), 'the sha256 commit is independently readable — degrade is config-driven, not a bad object');
  if (gitAvailable()) assert.notEqual(gitRevParseHeadExit(fix.dir), 0, 'real git must refuse v0 + objectFormat (v1-only extension)');

  const out = withNoGitOnPath(() => readHeadBlob(fix.dir, 'hello.txt'));
  assert.equal(out.ok, false);
  assert.equal(out.reason, 'reference-unavailable', 'objectFormat=sha256 at repositoryformatversion 0 must degrade — git refuses the malformed config');
});

test('readHeadBlob: repositoryformatversion 1 with an unknown extension degrades — git refuses it outright', () => {
  const cfg = '[core]\n\trepositoryformatversion = 1\n[extensions]\n\tobjectFormat = sha1\n\tfrobnicate = yes\n';
  const fix = buildRepoFormatRepo({ algo: 'sha1', config: cfg });
  dropOnExit(fix.dir);
  assert.ok(readObject(fix.commonDir, fix.commitOid), 'the sha1 commit is independently readable — degrade is config-driven, not a bad object');
  if (gitAvailable()) assert.notEqual(gitRevParseHeadExit(fix.dir), 0, 'real git must refuse an unknown extensions.* key');

  const out = withNoGitOnPath(() => readHeadBlob(fix.dir, 'hello.txt'));
  assert.equal(out.ok, false);
  assert.equal(out.reason, 'reference-unavailable', 'an unknown extension at repositoryformatversion 1 must degrade — git refuses the repo');
});

test('readHeadBlob: a valueless objectFormat degrades — git rejects the empty value', () => {
  const cfg = '[core]\n\trepositoryformatversion = 1\n[extensions]\n\tobjectFormat =\n';
  const fix = buildRepoFormatRepo({ algo: 'sha1', config: cfg });
  dropOnExit(fix.dir);
  if (gitAvailable()) assert.notEqual(gitRevParseHeadExit(fix.dir), 0, 'real git must refuse a valueless objectFormat');

  const out = withNoGitOnPath(() => readHeadBlob(fix.dir, 'hello.txt'));
  assert.equal(out.ok, false);
  assert.equal(out.reason, 'reference-unavailable', 'a valueless objectFormat must degrade — git rejects the empty value');
});

test('readHeadBlob: a configured sha256 repo (repositoryformatversion 1 + only known extensions) still resolves — no false degrade', () => {
  const cfg = '[core]\n\trepositoryformatversion = 1\n[extensions]\n\tobjectFormat = sha256\n';
  const fix = buildRepoFormatRepo({ algo: 'sha256', config: cfg });
  dropOnExit(fix.dir);
  assert.equal(fix.commitOid.length, 64, 'sanity: the chain is sha256 (64-hex HEAD)');

  const out = withNoGitOnPath(() => readHeadBlob(fix.dir, 'hello.txt'));
  assert.equal(out.ok, true, 'a configured sha256 repo with only known extensions must resolve — R5 degrades only configs git refuses');
  assert.deepEqual(out.body, Buffer.from('hello body\n'));
});

test('readHeadBlob: a BARE unknown extension degrades — git parses a valueless var as true, then refuses it', () => {
  const cfg = '[core]\n\trepositoryformatversion = 1\n[extensions]\n\tfrobnicate\n';
  const fix = buildRepoFormatRepo({ algo: 'sha1', config: cfg });
  dropOnExit(fix.dir);
  assert.ok(readObject(fix.commonDir, fix.commitOid), 'the sha1 commit is independently readable — degrade is config-driven, not a bad object');
  if (gitAvailable()) assert.notEqual(gitRevParseHeadExit(fix.dir), 0, 'real git must refuse a bare unknown extensions.* key');

  const out = withNoGitOnPath(() => readHeadBlob(fix.dir, 'hello.txt'));
  assert.equal(out.ok, false);
  assert.equal(out.reason, 'reference-unavailable', 'a bare unknown extension must degrade — git parses it as =true then refuses the unknown key');
});

test('readHeadBlob: refStorage=bogus degrades — git refuses an invalid refStorage value', () => {
  const cfg = '[core]\n\trepositoryformatversion = 1\n[extensions]\n\trefStorage = bogus\n';
  const fix = buildRepoFormatRepo({ algo: 'sha1', config: cfg });
  dropOnExit(fix.dir);
  assert.ok(readObject(fix.commonDir, fix.commitOid), 'the sha1 commit is independently readable — degrade is config-driven, not a bad object');
  if (gitAvailable()) assert.notEqual(gitRevParseHeadExit(fix.dir), 0, 'real git must refuse refStorage=bogus');

  const out = withNoGitOnPath(() => readHeadBlob(fix.dir, 'hello.txt'));
  assert.equal(out.ok, false);
  assert.equal(out.reason, 'reference-unavailable', 'refStorage=bogus must degrade — git refuses the invalid value');
});

test('readHeadBlob: a malformed [extensions] line degrades — git refuses a bad config line', () => {
  const cfg = '[core]\n\trepositoryformatversion = 1\n[extensions]\n\tbad key\n';
  const fix = buildRepoFormatRepo({ algo: 'sha1', config: cfg });
  dropOnExit(fix.dir);
  assert.ok(readObject(fix.commonDir, fix.commitOid), 'the sha1 commit is independently readable — degrade is config-driven, not a bad object');
  if (gitAvailable()) assert.notEqual(gitRevParseHeadExit(fix.dir), 0, 'real git must refuse a bad config line');

  const out = withNoGitOnPath(() => readHeadBlob(fix.dir, 'hello.txt'));
  assert.equal(out.ok, false);
  assert.equal(out.reason, 'reference-unavailable', 'a malformed [extensions] line must degrade — git refuses a bad config line');
});

test('readHeadBlob: a malformed line in a NON-relevant section degrades — git rejects the whole file', () => {
  const cfg = '[core]\n\trepositoryformatversion = 0\n[user]\n\tbad name line\n';
  const fix = buildRepoFormatRepo({ algo: 'sha1', config: cfg });
  dropOnExit(fix.dir);
  assert.ok(readObject(fix.commonDir, fix.commitOid), 'the sha1 commit is independently readable — degrade is config-driven, not a bad object');
  if (gitAvailable()) assert.notEqual(gitRevParseHeadExit(fix.dir), 0, 'real git must refuse a bad config line in any section');

  const out = withNoGitOnPath(() => readHeadBlob(fix.dir, 'hello.txt'));
  assert.equal(out.ok, false);
  assert.equal(out.reason, 'reference-unavailable', 'a malformed line outside [core]/[extensions] must degrade — git rejects the whole file');
});

test('readHeadBlob: a bare worktreeConfig + objectFormat=sha256 (v1) still resolves — a bare known boolean is =true, which git accepts', () => {
  const cfg = '[core]\n\trepositoryformatversion = 1\n[extensions]\n\tworktreeConfig\n\tobjectFormat = sha256\n';
  const fix = buildRepoFormatRepo({ algo: 'sha256', config: cfg });
  dropOnExit(fix.dir);
  assert.equal(fix.commitOid.length, 64, 'sanity: the chain is sha256 (64-hex HEAD)');

  const out = withNoGitOnPath(() => readHeadBlob(fix.dir, 'hello.txt'));
  assert.equal(out.ok, true, 'a bare worktreeConfig (parsed as =true) with objectFormat=sha256 must resolve — git accepts this healthy config');
  assert.deepEqual(out.body, Buffer.from('hello body\n'));
});

test('readHeadBlob: a non-bool worktreeConfig value degrades — git refuses it as a bad boolean', () => {
  const cfg = '[core]\n\trepositoryformatversion = 1\n[extensions]\n\tworktreeConfig = notabool\n\tobjectFormat = sha1\n';
  const fix = buildRepoFormatRepo({ algo: 'sha1', config: cfg });
  dropOnExit(fix.dir);
  assert.ok(readObject(fix.commonDir, fix.commitOid), 'the sha1 commit is independently readable — degrade is config-driven, not a bad object');
  if (gitAvailable()) assert.notEqual(gitRevParseHeadExit(fix.dir), 0, 'real git must refuse worktreeConfig=notabool');

  const out = withNoGitOnPath(() => readHeadBlob(fix.dir, 'hello.txt'));
  assert.equal(out.ok, false);
  assert.equal(out.reason, 'reference-unavailable', 'worktreeConfig=notabool must degrade — git refuses a non-bool boolean value');
});

test('readHeadBlob: refStorage=Files (wrong case) degrades — git matches the value case-sensitively', () => {
  const cfg = '[core]\n\trepositoryformatversion = 1\n[extensions]\n\trefStorage = Files\n';
  const fix = buildRepoFormatRepo({ algo: 'sha1', config: cfg });
  dropOnExit(fix.dir);
  assert.ok(readObject(fix.commonDir, fix.commitOid), 'the sha1 commit is independently readable — degrade is config-driven, not a bad object');
  if (gitAvailable()) assert.notEqual(gitRevParseHeadExit(fix.dir), 0, 'real git must refuse refStorage=Files (case-sensitive)');

  const out = withNoGitOnPath(() => readHeadBlob(fix.dir, 'hello.txt'));
  assert.equal(out.ok, false);
  assert.equal(out.reason, 'reference-unavailable', 'refStorage=Files must degrade — git matches the refStorage value case-sensitively');
});

test('readHeadBlob: a header with an unquoted second word [bad section] degrades — git rejects the bad header', () => {
  const cfg = '[bad section]\n[core]\n\trepositoryformatversion = 0\n';
  const fix = buildRepoFormatRepo({ algo: 'sha1', config: cfg });
  dropOnExit(fix.dir);
  assert.ok(readObject(fix.commonDir, fix.commitOid), 'the sha1 commit is independently readable — degrade is config-driven, not a bad object');
  if (gitAvailable()) assert.notEqual(gitRevParseHeadExit(fix.dir), 0, 'real git must refuse a header with an unquoted second word');

  const out = withNoGitOnPath(() => readHeadBlob(fix.dir, 'hello.txt'));
  assert.equal(out.ok, false);
  assert.equal(out.reason, 'reference-unavailable', 'an unquoted-space header must degrade — git rejects the bad header');
});

test('readHeadBlob: a valid subsection [core "sub"] is scoped out — the file still resolves', () => {
  const cfg = '[core "sub"]\n\tfoo = bar\n[core]\n\trepositoryformatversion = 0\n';
  const fix = buildRepoFormatRepo({ algo: 'sha1', config: cfg });
  dropOnExit(fix.dir);

  const out = withNoGitOnPath(() => readHeadBlob(fix.dir, 'hello.txt'));
  assert.equal(out.ok, true, 'a valid subsection header must not over-degrade — the file still resolves');
  assert.deepEqual(out.body, Buffer.from('hello body\n'));
});

test('readHeadBlob: a subsection header with an escaped quote [a "b\\"c"] is accepted — file still resolves', () => {
  const cfg = '[a "b\\"c"]\n\tfoo = bar\n[core]\n\trepositoryformatversion = 0\n';
  const fix = buildRepoFormatRepo({ algo: 'sha1', config: cfg });
  dropOnExit(fix.dir);

  const out = withNoGitOnPath(() => readHeadBlob(fix.dir, 'hello.txt'));
  assert.equal(out.ok, true, 'an escaped-quote subsection header must be accepted — git accepts it');
  assert.deepEqual(out.body, Buffer.from('hello body\n'));
});

test('readHeadBlob: a key starting with a digit (9key) under [core] degrades — git rejects the variable name', () => {
  const cfg = '[core]\n\trepositoryformatversion = 0\n\t9key = 1\n';
  const fix = buildRepoFormatRepo({ algo: 'sha1', config: cfg });
  dropOnExit(fix.dir);
  assert.ok(readObject(fix.commonDir, fix.commitOid), 'the sha1 commit is independently readable — degrade is config-driven, not a bad object');
  if (gitAvailable()) assert.notEqual(gitRevParseHeadExit(fix.dir), 0, 'real git must refuse a variable name starting with a digit');

  const out = withNoGitOnPath(() => readHeadBlob(fix.dir, 'hello.txt'));
  assert.equal(out.ok, false);
  assert.equal(out.reason, 'reference-unavailable', 'a digit-leading key must degrade — git rejects the variable name');
});

test('readHeadBlob: keys git rejects (.key, key.sub) under a subsectioned scope degrade — git rejects the variable name', () => {
  for (const badKey of ['.key = 1', 'key.sub = 1']) {
    const cfg = `[remote "origin"]\n\t${badKey}\n[core]\n\trepositoryformatversion = 0\n`;
    const fix = buildRepoFormatRepo({ algo: 'sha1', config: cfg });
    dropOnExit(fix.dir);
    assert.ok(readObject(fix.commonDir, fix.commitOid), 'the sha1 commit is independently readable — degrade is config-driven, not a bad object');
    if (gitAvailable()) assert.notEqual(gitRevParseHeadExit(fix.dir), 0, `real git must refuse variable name: ${badKey}`);

    const out = withNoGitOnPath(() => readHeadBlob(fix.dir, 'hello.txt'));
    assert.equal(out.ok, false, `${badKey} must degrade`);
    assert.equal(out.reason, 'reference-unavailable', `${badKey} must degrade — git rejects the variable name`);
  }
});

test('readHeadBlob: a valueless repositoryformatversion under [core] degrades — git rejects a valueless int key', () => {
  const cfg = '[core]\n\trepositoryformatversion\n';
  const fix = buildRepoFormatRepo({ algo: 'sha1', config: cfg });
  dropOnExit(fix.dir);
  assert.ok(readObject(fix.commonDir, fix.commitOid), 'the sha1 commit is independently readable — degrade is config-driven, not a bad object');
  if (gitAvailable()) assert.notEqual(gitRevParseHeadExit(fix.dir), 0, 'real git must refuse a valueless repositoryformatversion');

  const out = withNoGitOnPath(() => readHeadBlob(fix.dir, 'hello.txt'));
  assert.equal(out.ok, false);
  assert.equal(out.reason, 'reference-unavailable', 'a valueless repositoryformatversion must degrade — git rejects the valueless int key');
});

test('readHeadBlob: an unclosed quote in an extension value (objectFormat = "sha256) degrades', () => {
  const cfg = '[core]\n\trepositoryformatversion = 1\n[extensions]\n\tobjectFormat = "sha256\n';
  const fix = buildRepoFormatRepo({ algo: 'sha1', config: cfg });
  dropOnExit(fix.dir);
  assert.ok(readObject(fix.commonDir, fix.commitOid), 'the sha1 commit is independently readable — degrade is config-driven, not a bad object');
  if (gitAvailable()) assert.notEqual(gitRevParseHeadExit(fix.dir), 0, 'real git must refuse an unclosed quote in a value');

  const out = withNoGitOnPath(() => readHeadBlob(fix.dir, 'hello.txt'));
  assert.equal(out.ok, false);
  assert.equal(out.reason, 'reference-unavailable', 'an unclosed quote in a value must degrade — git rejects the bad config line');
});

test('readHeadBlob: trailing garbage after a closing quote (key = "a" x) degrades', () => {
  const cfg = '[core]\n\trepositoryformatversion = 0\n\tsomekey = "a" x\n';
  const fix = buildRepoFormatRepo({ algo: 'sha1', config: cfg });
  dropOnExit(fix.dir);
  assert.ok(readObject(fix.commonDir, fix.commitOid), 'the sha1 commit is independently readable — degrade is config-driven, not a bad object');
  if (gitAvailable()) assert.notEqual(gitRevParseHeadExit(fix.dir), 0, 'real git must refuse trailing garbage after a quoted value');

  const out = withNoGitOnPath(() => readHeadBlob(fix.dir, 'hello.txt'));
  assert.equal(out.ok, false);
  assert.equal(out.reason, 'reference-unavailable', 'trailing garbage after a quoted value must degrade — git rejects the bad config line');
});

test('readHeadBlob: a line-continuation backslash in an out-of-scope value (url = val\) degrades by construction', () => {
  const cfg = '[remote "origin"]\n\turl = val\\\n[core]\n\trepositoryformatversion = 0\n';
  const fix = buildRepoFormatRepo({ algo: 'sha1', config: cfg });
  dropOnExit(fix.dir);
  assert.ok(readObject(fix.commonDir, fix.commitOid), 'the sha1 commit is independently readable — degrade is config-driven, not a bad object');

  const out = withNoGitOnPath(() => readHeadBlob(fix.dir, 'hello.txt'));
  assert.equal(out.ok, false);
  assert.equal(out.reason, 'reference-unavailable', 'a backslash in a value must degrade by construction (fail-closed) — line continuations are outside the whitelist');
});

test('readHeadBlob: a clean quoted value (somekey = "quoted") resolves — the whitelist does not over-degrade', () => {
  const cfg = '[core]\n\trepositoryformatversion = 0\n\tsomekey = "quoted"\n';
  const fix = buildRepoFormatRepo({ algo: 'sha1', config: cfg });
  dropOnExit(fix.dir);

  const out = withNoGitOnPath(() => readHeadBlob(fix.dir, 'hello.txt'));
  assert.equal(out.ok, true, 'a clean quoted value must not over-degrade — the file still resolves');
  assert.deepEqual(out.body, Buffer.from('hello body\n'));
});

test('readHeadBlob: a plain default-shape config resolves unchanged at sha1/20', () => {
  const cfg = '[core]\n\trepositoryformatversion = 0\n\tfilemode = false\n\tbare = false\n\tlogallrefupdates = true\n';
  const fix = buildRepoFormatRepo({ algo: 'sha1', config: cfg });
  dropOnExit(fix.dir);
  assert.equal(fix.commitOid.length, 40, 'sanity: the chain is sha1 (40-hex HEAD)');

  const out = withNoGitOnPath(() => readHeadBlob(fix.dir, 'hello.txt'));
  assert.equal(out.ok, true, 'a plain default-shape config must resolve — R9 does not over-degrade a healthy config');
  assert.deepEqual(out.body, Buffer.from('hello body\n'));
});

test('readHeadBlob: a subsection [extensions "x"] with a key degrades — git reads its keys as extensions.x.* and refuses them', () => {
  const cfg = '[core]\n\trepositoryformatversion = 1\n[extensions "x"]\n\tfoo = 1\n';
  const fix = buildRepoFormatRepo({ algo: 'sha1', config: cfg });
  dropOnExit(fix.dir);
  assert.ok(readObject(fix.commonDir, fix.commitOid), 'the sha1 commit is independently readable — degrade is config-driven, not a bad object');

  const out = withNoGitOnPath(() => readHeadBlob(fix.dir, 'hello.txt'));
  assert.equal(out.ok, false);
  assert.equal(out.reason, 'reference-unavailable', 'a subsectioned [extensions "x"] must degrade — git refuses its keys as unknown extensions');
});

test('readHeadBlob: a subsection [EXTENSIONS "x"] (case variant) degrades — git section names are case-insensitive', () => {
  const cfg = '[core]\n\trepositoryformatversion = 1\n[EXTENSIONS "x"]\n\tfoo = 1\n';
  const fix = buildRepoFormatRepo({ algo: 'sha1', config: cfg });
  dropOnExit(fix.dir);
  assert.ok(readObject(fix.commonDir, fix.commitOid), 'the sha1 commit is independently readable — degrade is config-driven, not a bad object');

  const out = withNoGitOnPath(() => readHeadBlob(fix.dir, 'hello.txt'));
  assert.equal(out.ok, false);
  assert.equal(out.reason, 'reference-unavailable', 'a case-variant [EXTENSIONS "x"] must degrade — git matches section names case-insensitively');
});

test('readHeadBlob: a subsection [remote "origin"] with a key still resolves — only the extensions section degrades', () => {
  const cfg = '[remote "origin"]\n\turl = https://example.com/repo.git\n[core]\n\trepositoryformatversion = 0\n';
  const fix = buildRepoFormatRepo({ algo: 'sha1', config: cfg });
  dropOnExit(fix.dir);

  const out = withNoGitOnPath(() => readHeadBlob(fix.dir, 'hello.txt'));
  assert.equal(out.ok, true, 'a non-extensions subsection must not over-degrade — the file still resolves');
  assert.deepEqual(out.body, Buffer.from('hello body\n'));
});

test('readHeadBlob: a dotted [extensions.x] header with a key degrades — git reads its keys as extensions.x.* and refuses them', () => {
  const cfg = '[core]\n\trepositoryformatversion = 1\n[extensions.x]\n\tfoo = 1\n';
  const fix = buildRepoFormatRepo({ algo: 'sha1', config: cfg });
  dropOnExit(fix.dir);
  assert.ok(readObject(fix.commonDir, fix.commitOid), 'the sha1 commit is independently readable — degrade is config-driven, not a bad object');

  const out = withNoGitOnPath(() => readHeadBlob(fix.dir, 'hello.txt'));
  assert.equal(out.ok, false);
  assert.equal(out.reason, 'reference-unavailable', 'a dotted [extensions.x] header must degrade — git refuses its keys as unknown extensions');
});

test('readHeadBlob: a dotted [EXTENSIONS.X] header (case variant) degrades — git section names are case-insensitive', () => {
  const cfg = '[core]\n\trepositoryformatversion = 1\n[EXTENSIONS.X]\n\tfoo = 1\n';
  const fix = buildRepoFormatRepo({ algo: 'sha1', config: cfg });
  dropOnExit(fix.dir);
  assert.ok(readObject(fix.commonDir, fix.commitOid), 'the sha1 commit is independently readable — degrade is config-driven, not a bad object');

  const out = withNoGitOnPath(() => readHeadBlob(fix.dir, 'hello.txt'));
  assert.equal(out.ok, false);
  assert.equal(out.reason, 'reference-unavailable', 'a case-variant [EXTENSIONS.X] header must degrade — git matches section names case-insensitively');
});

test('readHeadBlob: a dotted [branch.master] header with a key still resolves — only the extensions section degrades', () => {
  const cfg = '[branch.master]\n\tremote = origin\n[core]\n\trepositoryformatversion = 0\n';
  const fix = buildRepoFormatRepo({ algo: 'sha1', config: cfg });
  dropOnExit(fix.dir);

  const out = withNoGitOnPath(() => readHeadBlob(fix.dir, 'hello.txt'));
  assert.equal(out.ok, true, 'a non-extensions dotted header must not over-degrade — the file still resolves');
  assert.deepEqual(out.body, Buffer.from('hello body\n'));
});
