// Check whole files, since a function may be defined before the fixture is set up.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = fileURLToPath(new URL('../../../', import.meta.url));
const lane = /(?:^|[/'"\s])(?:resolve|route|effort-route|fanout-plan)\.mjs\b/;
const assignment = /^\s*(?:(?:export|readonly|local|declare)\s+)?\w+=\S*(?:\.mjs|\.sh)\b/;
const command = /(?:^|[;&|({])\s*(?:(?:if|then|!|env|run|time|-i|timeout \S+|\w+=\S+)\s+)*(?:node|bash|\S+\/node["']?)\s/;

function callsReader(line) {
  if (/\bconfig[\s"',]+list[\s"',]+lanes\b/.test(line)) return !/^\s*echo\b/.test(line);
  if (/\bcritics_config_(?:resolve|slot)\b|(?:^|[\s(;])(?:source|\.)\s+\S*critics-config\.sh/.test(line)) return true;
  if (!lane.test(line) && !/(?:^|[/'"\s])critic-(?:first-pass|panel)\.sh\b/.test(line)) return false;
  return assignment.test(line) || command.test(line) || /\bCRITIC_FIRST_PASS=/.test(line)
    || /\b(?:import|from)\s*['"(]|\b(?:spawnSync|execFileSync|URL|script|resolve)\(|(?:lanes|\.\.)['"],\s*['"]/.test(line);
}

function missingSettings(source) {
  const lines = source.split(/\r?\n/).filter(line => !/^\s*(?:#|\/\/)/.test(line));
  if (!lines.some(callsReader)) return false;
  const code = lines.join('\n');
  if (/(?:import\s+['"].*hermetic-config\.mjs|(?:source|\.)\s+.*testlib-go\.sh)/.test(code)) return false;
  if (/(?<![\w{$])HIMMEL_LUNA_CONFIG_PATH(?:=|[ \t]+=[ \t]*|:[ \t]*)['"]?[^\s;'"]/.test(code)) return false;
  const follows = /(?<![\w{$])HIMMEL_POLICY_FOLLOWS_HOME(?:=|[ \t]+=[ \t]*|:[ \t]*)['"]?1\b/.test(code);
  const home = /(?<![\w{$])HOME(?:=|[ \t]+=[ \t]*|:[ \t]*)['"]?(?!\$\{?HOME\}?['"]?(?:\s|;|$))[^\s;'"]/.test(code);
  return !(follows && home);
}

test('reader calls require a settings path or an isolated policy home', () => {
  for (const call of ['node scripts/lanes/resolve.mjs', 'himmelctl config list lanes', '. "$LIB/critics-config.sh"',
    'out=$(env -i PATH="$PATH" bash "$CR/critic-panel.sh")', "import '../route.mjs'"]) {
    assert.ok(missingSettings('HOME="$tmp"\n' + call), call);
    assert.ok(missingSettings('export HIMMEL_POLICY_FOLLOWS_HOME=1 HOME="$HOME"\n' + call), call);
    assert.ok(missingSettings('# HIMMEL_LUNA_CONFIG_PATH=/x\nHIMMEL_LUNA_CONFIG_PATH=""\n' + call), call);
    assert.ok(!missingSettings('export HOME="$tmp" HIMMEL_POLICY_FOLLOWS_HOME=1\n' + call), call);
    assert.ok(!missingSettings('export HIMMEL_LUNA_CONFIG_PATH="$tmp/settings.json"\n' + call), call);
  }
});

test('tracked suites and evidence drivers use their own settings', () => {
  const files = execFileSync('git', ['ls-files', '-z', '--', 'test-*.sh', '*/test-*.sh',
    '*.test.mjs', '*.test.cjs', '*.test.js', '*.test.ts', 'scripts/evidence/drivers/*.sh'], { cwd: root, encoding: 'utf8' });
  const bad = files.split('\0').filter(file => file && join(root, file) !== fileURLToPath(import.meta.url)
    && missingSettings(readFileSync(join(root, file), 'utf8')));
  assert.deepEqual(bad, [], 'Set HIMMEL_LUNA_CONFIG_PATH or use HIMMEL_POLICY_FOLLOWS_HOME=1 with a scratch HOME\n' + bad.join('\n'));
});
