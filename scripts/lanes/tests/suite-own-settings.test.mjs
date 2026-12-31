// Check direct calls and simple path variables. Wrappers, computed paths, named
// env objects, nested expressions and control flow need separate coverage.
// Also unseen: a script run directly or via exec or /usr/bin/env, a quoted env
// value with a space, joined or long env flags, and a variable behind flags.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = fileURLToPath(new URL('../../../', import.meta.url));
const reader = /(?:^|[/'"`\s])(?:(?:resolve|route|effort-route|fanout-plan)\.mjs|critics-config\.sh|critic-(?:first-pass|panel)\.sh)\b/;
const list = /\bconfig[\s"',]+list[\s"',]+lanes\b/;
const helper = /^(?:(?:source|\.)\s+.*(?:_hermetic-home|testlib-go|adopt-test-fixture|test_review_panel_lib)\.sh|import\s+['"].*hermetic-config\.mjs['"])/;
const shell = /(?:^|[({])\s*((?:(?:if|then|!|env|-i|-u \w+|\w+=\S+)\s+)*)(?:node|bun|bash|sh|source|\.|\S+\/node["']?|"[$](?:node_bin|NODE_BIN)")\s+(.+)/;
const js = /\b(?:spawn|execFile)(?:Sync)?\s*\(|\b(?:require|import)\s*\(|(?<!-)\b(?:import|from)\s+['"]/;

// Even 'config list lanes' can run the router while filling defaults.
// HIMMEL_LUNA_CONFIG_PATH does not redirect policy-home.cjs.
function settings(text, defaults) {
  const home = text.match(/\bHOME(?:=|:\s*)['"]?([^\s,;'"]*)/)?.[1];
  const policy = text.match(/\bHIMMEL_POLICY_FOLLOWS_HOME(?:=|:\s*)['"`]?([^\s,;'"`]*)/)?.[1];
  const inherited = home === undefined || /^(?:\$\{?HOME\}?|process\.env\.HOME)(?:\/|$)/.test(home);
  return {
    home: inherited ? defaults.home && !/-u\s+HOME\b/.test(text) : !!home && !home.startsWith('~'),
    policy: policy === undefined ? defaults.policy && !/-u\s+HIMMEL_POLICY_FOLLOWS_HOME\b/.test(text) : policy === '1',
  };
}

function missingSettings(source) {
  if (!reader.test(source) && !list.test(source) && !/\bcritics_config_(resolve|slot)\b/.test(source)) return false;
  const paths = new Set();
  let defaults = {};
  const code = source.replace(/^\s*(?:#|\/\/).*$/gm, '').replace(/\\\r?\n/g, ' ')
    .replace(/\b(?:spawn|execFile)(?:Sync)?\s*\([^;]*/g, call => call.replace(/[\n|&]/g, ' '));
  // Keep the fixture path intact in . "$(cd ... && pwd)/helper.sh".
  for (const part of code.split(/[;\n]|&&(?!\s*pwd\))|\|/)) {
    const line = part.trim();
    if (helper.test(line)) defaults = { home: defaults.home || !line.includes('_hermetic-home.sh'), policy: true };
    if (line.startsWith('export ')) defaults = settings(line, defaults);
    if (/^unset\b.*\bHOME\b/.test(line)) defaults.home = false;
    if (/^unset\b.*\bHIMMEL_POLICY_FOLLOWS_HOME\b/.test(line)) defaults.policy = false;
    const variable = line.match(/^(?:(?:export|local|const|let|var)\s+)?(\w+)\s*=\s*(.+)/);
    if (variable && reader.test(variable[2]) && !js.test(variable[2]) && !variable[2].includes('$(')) paths.add(variable[1]);
    const call = line.match(shell);
    let env;
    if (js.test(line) && (reader.test(line) || list.test(line)
      || [...line.matchAll(/[(\[]\s*(\w+)\s*[,)\]]/g)].some(m => paths.has(m[1])))) {
      const literal = line.match(/\benv\s*:\s*\{(.*)\}/)?.[1];
      env = literal === undefined ? defaults : settings(literal, literal.includes('...') ? defaults : {});
    } else if ((call && (reader.test(call[2]) || paths.has(call[2].match(/^["']?\$\{?(\w+)/)?.[1])))
      || /\bcritics_config_(resolve|slot)\b/.test(line) || (list.test(line) && !line.startsWith('echo '))) {
      const prefix = call?.[1] ?? line;
      const clean = prefix.split(/\benv\s+-i\b/);
      env = settings(clean.at(-1), clean.length > 1 ? {} : defaults);
    } else continue;
    if (!env.home || !env.policy) return true;
  }
  return false;
}

test('each reader needs its own policy home or a shared fixture', () => {
  const pair = 'HOME="$tmp" HIMMEL_POLICY_FOLLOWS_HOME=1';
  const route = 'node scripts/lanes/route.mjs';
  const preload = 'node --import "file://$tmp/fault.mjs" scripts/lanes/resolve.mjs --json';
  for (const call of [route, preload, 'bun scripts/lanes/resolve.mjs', 'himmelctl config list lanes',
    '. "$LIB/critics-config.sh"', 'sh scripts/lib/critics-config.sh', 'bash "$CR/critic-panel.sh"',
    'R=scripts/lanes/route.mjs\nnode "$R"']) {
    assert.ok(missingSettings('export HIMMEL_LUNA_CONFIG_PATH="$tmp/own.json"\n' + call), call);
    assert.ok(missingSettings(pair + '\n' + call), call);
    assert.ok(missingSettings(pair + ' node other.js\n' + call), call);
    assert.ok(missingSettings('export HOME="$HOME" HIMMEL_POLICY_FOLLOWS_HOME=1\n' + call), call);
    assert.ok(!missingSettings('export ' + pair + '\n' + call), call);
    assert.ok(missingSettings('. "$HERE/_hermetic-home.sh"\n' + call), call);
    assert.ok(!missingSettings('. "$HERE/_hermetic-home.sh"\nexport HOME="$tmp"\n' + call), call);
  }
  assert.ok(!missingSettings(pair + ' ' + preload));
  assert.ok(!missingSettings('. "$(cd "$(dirname "$0")" && pwd)/test_review_panel_lib.sh"\ncritics_config_resolve'));
  assert.ok(!missingSettings('. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/adopt-test-fixture.sh"\n' + route));
  assert.ok(missingSettings(pair + ' node other.js && ' + route));
  assert.ok(missingSettings('export ' + pair + '\nout=$(env -i PATH="$PATH" ' + route + ')'));
  for (const key of ['HOME', 'HIMMEL_POLICY_FOLLOWS_HOME']) {
    assert.ok(missingSettings('export ' + pair + '\nenv -u ' + key + ' ' + route));
  }
  assert.ok(missingSettings(pair + ' ' + route + '; ' + route));
  assert.ok(missingSettings(route + '\nexport ' + pair));
  assert.ok(missingSettings('export ' + pair + '\nHOME="" ' + route));
  assert.ok(!missingSettings('env -i ' + pair + ' ' + route));
  for (const call of ["import '../route.mjs'", "require('../resolve.mjs')",
    "spawn('node', ['../route.mjs'])", "const r = '../resolve.mjs'; execFile('bun', [r])"]) {
    assert.ok(missingSettings(call), call);
    assert.ok(!missingSettings("import './lib/hermetic-config.mjs';\n" + call), call);
  }
  assert.ok(missingSettings("spawn('node', ['../route.mjs'], { env: { HOME: process.env.HOME, HIMMEL_POLICY_FOLLOWS_HOME: '1' } })"));
  assert.ok(!missingSettings("spawn('node', ['../route.mjs'], { env: { HOME: dir, HIMMEL_POLICY_FOLLOWS_HOME: '1' } })"));
  assert.ok(!missingSettings("spawn('node', ['../route.mjs'], { env: { HOME: `${dir}/home`, PATH: path || '', HIMMEL_POLICY_FOLLOWS_HOME: '1' } })"));
});

test('tracked suites and evidence drivers use their own settings', () => {
  const files = execFileSync('git', ['ls-files', '-z', '--', 'test-*.sh', '*/test-*.sh',
    '*.test.mjs', '*.test.cjs', '*.test.js', '*.test.ts', 'scripts/evidence/drivers/*.sh'], { cwd: root, encoding: 'utf8' });
  const bad = files.split('\0').filter(file => file && join(root, file) !== fileURLToPath(import.meta.url)
    && missingSettings(readFileSync(join(root, file), 'utf8')));
  assert.deepEqual(bad, [], 'Use a shared settings fixture or export HIMMEL_POLICY_FOLLOWS_HOME=1 with a scratch HOME\n' + bad.join('\n'));
});
