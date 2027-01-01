import { test } from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { customLineCommand, userSettings, writeConfig } from '../collector.mjs';
import { runCustomLineCommand as runInCollector } from '../custom-line-cmd.mjs';
import { customCommandLines } from '../src/extra-cmd.ts';

const entry = fileURLToPath(new URL('../dist/index.js', import.meta.url));

// Both halves: the collector runs the command, logic turns its output into lines.
const runCustomLineCommand = async (...args) => {
  const output = await runInCollector(...args);
  return output === null ? null : customCommandLines(output);
};

function nodeCommand(script) {
  return `node -e ${JSON.stringify(script)}`;
}

test('runCustomLineCommand pipes stdin JSON to the command', async () => {
  const stdinJson = '{"session_id":"abc123","cwd":"C:/tmp"}';
  const cmd = nodeCommand(
    'let data=""; process.stdin.on("data", chunk => data += chunk); process.stdin.on("end", () => process.stdout.write(data));',
  );

  const result = await runCustomLineCommand(cmd, stdinJson);

  assert.ok(result);
  assert.ok(result.join('\n').includes(stdinJson));
});

test('runCustomLineCommand runs in the session cwd', async () => {
  const cwd = fs.realpathSync(os.tmpdir());
  const cmd = nodeCommand('process.stdout.write(process.cwd());');

  const result = await runCustomLineCommand(cmd, '{}', { cwd });

  assert.ok(result);
  assert.equal(fs.realpathSync(result[0]).toLowerCase(), cwd.toLowerCase());
});

test('runCustomLineCommand returns null on timeout without hanging', async () => {
  const cmd = nodeCommand('setTimeout(() => {}, 10000);');
  const start = Date.now();

  const result = await runCustomLineCommand(cmd, '{}', { timeout: 300 });
  const elapsed = Date.now() - start;

  assert.equal(result, null);
  assert.ok(elapsed < 2000, `Expected timeout around 300ms, but took ${elapsed}ms`);
});

test('runCustomLineCommand returns multiline stdout as separate lines', async () => {
  // Build the newline via String.fromCharCode(10) so no backslash survives the
  // JSON.stringify + cmd.exe round-trip on Windows (a literal "\\n" gets mangled
  // to a backslash-n pair there — see the Windows shell-quoting note above).
  const cmd = nodeCommand('process.stdout.write(["a", "b", "c"].join(String.fromCharCode(10)));');

  const result = await runCustomLineCommand(cmd, '{}');

  assert.deepEqual(result, ['a', 'b', 'c']);
});

test('runCustomLineCommand preserves multi-byte UTF-8 output', async () => {
  // Guards the stdout.setEncoding('utf8') decode: raw-Buffer chunk
  // accumulation would garble multi-byte characters. Build the string from
  // code points so no non-ASCII bytes travel through the shell command line.
  const script =
    'process.stdout.write(String.fromCodePoint(99,97,102,233,127881));'; // "café" + 🎉
  const result = await runCustomLineCommand(nodeCommand(script), '{}');

  assert.deepEqual(result, ['café\u{1F389}']);
});

test('customCommandLines keeps 10 lines of 200 characters and drops escape sequences', () => {
  const lines = customCommandLines(`${Array(12).fill(`\x1b[31m${'a'.repeat(300)}`).join('\r\n')}\n`);
  assert.equal(lines.length, 10);
  assert.ok(lines.every((line) => line === 'a'.repeat(200)));
  assert.deepEqual(customCommandLines(null), []);
});

test('customLineCommand needs both a command and the opt-in', () => {
  const allowed = { CLAUDE_HUD_ALLOW_EXTRA_CMD: '1' };
  assert.equal(customLineCommand(() => 'echo hi', {}), null);
  assert.equal(customLineCommand(() => 'echo hi', allowed), 'echo hi');
  for (const value of ['', undefined, 7]) assert.equal(customLineCommand(() => value, allowed), null);
});

test('a display section that is no object in claude-hud.json hides config.json\'s command, as it does for the renderer', () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'hud-settings-'));
  const paths = { configPath: path.join(dir, 'config.json'), overridePath: path.join(dir, 'claude-hud.json') };
  const read = (override) => {
    fs.writeFileSync(paths.overridePath, JSON.stringify(override));
    return userSettings(paths)('display', 'customLineCommand');
  };
  try {
    fs.writeFileSync(paths.configPath, JSON.stringify({ display: { customLineCommand: 'echo base' } }));
    for (const display of [null, false, 'off', []]) assert.equal(read({ display }), undefined, JSON.stringify(display));
    assert.equal(read({}), 'echo base');
    assert.equal(read({ display: { showTools: true } }), 'echo base');
    assert.equal(read({ display: { customLineCommand: 'echo own' } }), 'echo own');
  } finally {
    fs.rmSync(dir, { recursive: true, force: true, maxRetries: 5 });
  }
});

// A fake home whose config names the command.
function withCommand(command, fn) {
  const home = fs.mkdtempSync(path.join(os.tmpdir(), 'hud-custom-lines-'));
  const hudDir = path.join(home, '.claude', 'plugins', 'claude-hud');
  const configPath = path.join(hudDir, 'config.json');
  fs.mkdirSync(hudDir, { recursive: true });
  fs.writeFileSync(configPath, JSON.stringify({ display: { customLineCommand: command } }));
  const run = (args, env = {}) => spawnSync(process.execPath, [entry, ...args], {
    input: JSON.stringify({ model: { display_name: 'Opus' }, cwd: home, session_name: 'from-stdin' }),
    encoding: 'utf8',
    env: { PATH: process.env.PATH, SystemRoot: process.env.SystemRoot, HOME: home, USERPROFILE: home, CLAUDE_CONFIG_DIR: path.join(home, '.claude'), LANG: 'C', ...env },
  });
  try {
    fn({ run, hudDir, configPath });
  } finally {
    fs.rmSync(home, { recursive: true, force: true, maxRetries: 5 });
  }
}

const printsSessionName = nodeCommand(
  'let data=""; process.stdin.on("data", chunk => data += chunk); process.stdin.on("end", () => console.log("one"+String.fromCharCode(10)+JSON.parse(data).session_name));',
);

test('the HUD prints the command\'s lines last, and only after the opt-in', () => withCommand(printsSessionName, ({ run }) => {
  const shown = run([], { CLAUDE_HUD_ALLOW_EXTRA_CMD: '1' });
  assert.equal(shown.status, 0, shown.stderr);
  assert.deepEqual(shown.stdout.trimEnd().split('\n').slice(-2).map((line) => line.replace(/\x1b\[[0-9;]*m/g, '')), ['one', 'from-stdin']);
  assert.match(shown.stdout, /\[Opus\]/);
  assert.doesNotMatch(run([]).stdout, /from-stdin/);
}));

test('only the user\'s own edit sets the command', () => withCommand('echo mine', ({ run, hudDir, configPath }) => {
  const refused = run(['set', 'display.customLineCommand=echo other']);
  assert.equal(refused.status, 1);
  assert.match(refused.stdout, /only the user sets it/);
  writeConfig({ hudDir, configPath, undoPath: path.join(hudDir, 'undo.json') }, { display: { customLineCommand: 'echo other' } });
  assert.equal(JSON.parse(fs.readFileSync(configPath, 'utf8')).display.customLineCommand, 'echo mine');
}));
