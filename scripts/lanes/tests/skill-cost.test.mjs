// scripts/lanes/tests/skill-cost.test.mjs
// hermetic coverage for the UNCAPPED skill-listing
// measurement, especially Windows junctions (the common user-skill shape).
import { after, test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import { syncBuiltinESMExports } from 'node:module';
import {
  chmodSync,
  existsSync,
  mkdirSync,
  readdirSync,
  readFileSync,
  rmSync,
  statSync,
  symlinkSync,
  writeFileSync,
} from 'node:fs';
import { makeTmpDir } from '../../lib/test-tmpdir.mjs';
import { execFileSync, spawnSync } from 'node:child_process';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import {
  lintDescriptions,
  lintPositionalArgs,
  makeEntry,
  readSkillFrontmatter,
  scanSkillCosts,
  summarizeSkillCosts,
} from '../skill-cost.mjs';
import * as skillCost from '../skill-cost.mjs';

const ROOT = makeTmpDir('skill-cost-');
const CWD = join(ROOT, 'repo');
const CONFIG_DIR = join(ROOT, 'config');
const LONG_DESCRIPTION = 'x'.repeat(1600);

function write(path, content) {
  mkdirSync(dirname(path), { recursive: true });
  writeFileSync(path, content);
}

function skill(frontmatter, body = '# Fixture\n') {
  return `---\n${frontmatter}\n---\n${body}`;
}

write(join(CONFIG_DIR, 'skills', 'plain', 'SKILL.md'), skill([
  'name: plain-user',
  'description: Plain user skill',
  'when_to_use: Use for fixtures',
].join('\n')));
write(join(CONFIG_DIR, 'skills', 'not-a-skill', 'README.md'), '# No SKILL.md\n');

write(join(CONFIG_DIR, 'commands', 'user-command.md'), skill([
  'description: User command description',
  'when_to_use: Run the user command fixture',
].join('\n')));

write(join(CWD, '.claude', 'skills', 'long', 'SKILL.md'), skill([
  'name: long-project',
  `description: ${LONG_DESCRIPTION}`,
  'when_to_use: now',
].join('\n')));
write(join(CWD, '.claude', 'skills', 'missing-skill-md', 'README.md'), '# Ignored\n');

write(join(CWD, '.claude', 'commands', 'flat-command.md'), skill([
  'description: Flat command description',
  'when_to_use: Run the fixture command',
].join('\n')));
write(join(CWD, '.claude', 'commands', 'nested', 'ignored.md'), skill('description: Nested commands are not entries'));
write(join(CWD, '.claude', 'commands', 'not-markdown.txt'), 'ignored\n');

write(join(CONFIG_DIR, 'plugins', 'cache', 'market', 'plugin', '1.0.0', 'skills', 'folded', 'SKILL.md'), skill([
  'name: folded-plugin',
  'description: >',
  '  first wrapped line',
  '  second wrapped line',
  'when_to_use: >-',
  '  when folding',
  '  matters',
].join('\n')));
write(join(CONFIG_DIR, 'plugins', 'temp_git_checkout', 'skills', 'ignored-plugin', 'SKILL.md'), skill([
  'name: ignored-plugin',
  'description: Temporary checkout must not count',
].join('\n')));

const linkedTarget = join(ROOT, 'linked-target');
write(join(linkedTarget, 'SKILL.md'), skill([
  'name: linked-user',
  'description: Junction-backed user skill',
  'when_to_use: Prove links are resolved',
].join('\n')));
mkdirSync(join(CONFIG_DIR, 'skills'), { recursive: true });
let junctionError;
try {
  symlinkSync(linkedTarget, join(CONFIG_DIR, 'skills', 'linked'), 'junction');
} catch (error) {
  junctionError = error;
}

after(() => rmSync(ROOT, { recursive: true, force: true }));

const scan = () => scanSkillCosts({ cwd: CWD, configDir: CONFIG_DIR }).entries;

test('frontmatter reader joins folded and continued routing scalars', () => {
  const fields = readSkillFrontmatter(skill([
    'name: wrapped',
    'description: first physical line',
    '  second physical line',
    'when_to_use: >',
    '  use when',
    '  wrapping matters',
  ].join('\n')));
  assert.deepEqual(fields, {
    name: 'wrapped',
    description: 'first physical line second physical line',
    whenToUse: 'use when wrapping matters',
    disableModelInvocation: false,
  });
});

test('scan applies each root\'s entry rules to the fixture tree only', () => {
  const entries = scan();
  const names = entries.map((entry) => entry.name);
  const expected = ['flat-command', 'folded-plugin', 'long-project', 'plain-user', 'user-command'];
  if (!junctionError) expected.push('linked-user');
  assert.deepEqual([...names].sort(), expected.sort());

  assert.ok(!names.includes('not-a-skill'));
  assert.ok(!names.includes('missing-skill-md'));
  assert.ok(!names.includes('ignored'));
  assert.ok(!names.includes('ignored-plugin'));

  assert.equal(entries.find((entry) => entry.name === 'flat-command').scope, 'project-commands');
  assert.equal(entries.find((entry) => entry.name === 'user-command').scope, 'user-commands');
  assert.equal(entries.find((entry) => entry.name === 'folded-plugin').description, 'first wrapped line second wrapped line');
  assert.ok(entries.every((entry) => entry.bodyBytes > 0));
});

test('listing arithmetic reports uncapped chars and caps the routing-text diagnostics at 1536', () => {
  const entry = scan().find((candidate) => candidate.name === 'long-project');
  assert.equal(entry.truncated, true);
  assert.equal(entry.countedRoutingChars, 1536);
  assert.equal(entry.routingChars, LONG_DESCRIPTION.length + ' '.length + 'now'.length);
  assert.equal(entry.chars, 'long-project'.length + 2 + entry.routingChars);
});

test('summary reports per-scope and uncapped totals from fixture entries', () => {
  const entries = scan();
  const summary = summarizeSkillCosts(entries);
  assert.equal(summary.measurement, 'uncapped');
  assert.match(summary.caveat, /UNCAPPED/);
  assert.equal(summary.total.entries, 5 + (junctionError ? 0 : 1));
  assert.equal(summary.total.chars, entries.reduce((sum, entry) => sum + entry.chars, 0));
  assert.equal(summary.total.estimatedTokens, summary.total.chars / 3.54);
  assert.equal(summary.total.truncated, 1);
  assert.equal(summary.scopes.find((scope) => scope.scope === 'project-commands').entries, 1);
  assert.equal(summary.scopes.find((scope) => scope.scope === 'user-commands').entries, 1);
  assert.equal(summary.scopes.find((scope) => scope.scope === 'plugin-skills').entries, 1);
});

test('a junction-backed user skill is counted and marked symlinked', (t) => {
  if (junctionError) {
    t.skip(`junction creation unavailable; symlink assertions skipped explicitly: ${junctionError.message}`);
    return;
  }
  const linked = scan().find((entry) => entry.name === 'linked-user');
  assert.ok(linked, 'the symlinked skill directory must survive directory validation');
  assert.equal(linked.scope, 'user-skills');
  assert.equal(linked.symlinked, true);
  assert.equal(summarizeSkillCosts(scan()).total.symlinked, 1);
});

test('an entry that throws EACCES/EPERM is skipped, not fatal to the scan, and is surfaced as skipped', (t) => {
  const permRoot = makeTmpDir('skill-cost-perm-');
  let unreadablePath;
  t.after(() => {
    if (unreadablePath) {
      try {
        chmodSync(unreadablePath, 0o600);
      } catch {
      }
    }
    rmSync(permRoot, { recursive: true, force: true });
  });
  const permCwd = join(permRoot, 'repo');
  const permConfigDir = join(permRoot, 'config');
  write(join(permCwd, '.claude', 'skills', 'readable', 'SKILL.md'), skill([
    'name: readable-neighbor',
    'description: Must still be scanned',
    'when_to_use: Proves the scan survives a sibling failure',
  ].join('\n')));
  unreadablePath = join(permCwd, '.claude', 'skills', 'unreadable', 'SKILL.md');
  write(unreadablePath, skill([
    'name: unreadable-entry',
    'description: Must never be readable',
    'when_to_use: Simulates an EACCES/EPERM filesystem entry',
  ].join('\n')));
  chmodSync(unreadablePath, 0o000);

  let deniedCode;
  try {
    readFileSync(unreadablePath, 'utf8');
  } catch (error) {
    deniedCode = error.code;
  }

  if (deniedCode !== 'EACCES' && deniedCode !== 'EPERM') {
    t.skip(`chmod 000 did not deny read access for the current process on this platform (code: ${deniedCode ?? 'read succeeded'}); cannot exercise EACCES/EPERM hermetically`);
    return;
  }
  const { entries, skipped } = scanSkillCosts({ cwd: permCwd, configDir: permConfigDir });
  assert.ok(entries.some((entry) => entry.name === 'readable-neighbor'), 'the sibling entry must still be scanned');
  assert.ok(!entries.some((entry) => entry.name === 'unreadable-entry'), 'the unreadable entry must be omitted, not thrown');
  assert.equal(skipped.length, 1);
  assert.equal(skipped[0].code, deniedCode);
  assert.equal(skipped[0].scope, 'project-skills');
  const summary = summarizeSkillCosts(entries, skipped);
  assert.equal(summary.total.skipped, 1);
  assert.equal(summary.scopes.find((scope) => scope.scope === 'project-skills').skipped, 1);
});

test('a denied containing directory fails the stat itself, and is skipped and surfaced too', (t) => {
  const permRoot = makeTmpDir('skill-cost-perm-dir-');
  let unreadableDir;
  t.after(() => {
    if (unreadableDir) {
      try {
        chmodSync(unreadableDir, 0o700);
      } catch {
      }
    }
    rmSync(permRoot, { recursive: true, force: true });
  });
  const permCwd = join(permRoot, 'repo');
  const permConfigDir = join(permRoot, 'config');
  write(join(permCwd, '.claude', 'skills', 'readable', 'SKILL.md'), skill([
    'name: readable-neighbor-2',
    'description: Must still be scanned',
    'when_to_use: Proves the scan survives a sibling stat failure',
  ].join('\n')));
  unreadableDir = join(permCwd, '.claude', 'skills', 'unreadable-dir');
  const unreadableSkillMd = join(unreadableDir, 'SKILL.md');
  write(unreadableSkillMd, skill([
    'name: unreadable-dir-entry',
    'description: Must never be statable',
    'when_to_use: Simulates a denied containing directory',
  ].join('\n')));
  chmodSync(unreadableDir, 0o000);

  let deniedCode;
  try {
    statSync(unreadableSkillMd);
  } catch (error) {
    deniedCode = error.code;
  }

  if (deniedCode !== 'EACCES' && deniedCode !== 'EPERM') {
    t.skip(`chmod 000 on the containing directory did not deny stat for the current process on this platform (code: ${deniedCode ?? 'stat succeeded'}); cannot exercise the statThroughLink EACCES/EPERM path hermetically`);
    return;
  }
  const { entries, skipped } = scanSkillCosts({ cwd: permCwd, configDir: permConfigDir });
  assert.ok(entries.some((entry) => entry.name === 'readable-neighbor-2'), 'the sibling entry must still be scanned');
  assert.ok(!entries.some((entry) => entry.name === 'unreadable-dir-entry'), 'the entry behind the denied directory must be omitted, not thrown');
  assert.equal(skipped.length, 1);
  assert.equal(skipped[0].code, deniedCode);
  assert.equal(skipped[0].scope, 'project-skills');
  const summary = summarizeSkillCosts(entries, skipped);
  assert.equal(summary.total.skipped, 1);
  assert.equal(summary.scopes.find((scope) => scope.scope === 'project-skills').skipped, 1);
});

test('a self-referential (cyclic) symlink throws ELOOP and is skipped and surfaced too', (t) => {
  const permRoot = makeTmpDir('skill-cost-perm-eloop-');
  t.after(() => rmSync(permRoot, { recursive: true, force: true }));
  const permCwd = join(permRoot, 'repo');
  const permConfigDir = join(permRoot, 'config');
  write(join(permCwd, '.claude', 'skills', 'readable', 'SKILL.md'), skill([
    'name: readable-eloop-neighbor',
    'description: Must still be scanned',
    'when_to_use: Proves the scan survives a cyclic symlink sibling',
  ].join('\n')));
  const loopPath = join(permCwd, '.claude', 'skills', 'loop');
  mkdirSync(join(permCwd, '.claude', 'skills'), { recursive: true });
  let loopError;
  try {
    symlinkSync(loopPath, loopPath, 'junction');
  } catch (error) {
    loopError = error;
  }
  if (loopError) {
    t.skip(`self-referential junction creation unavailable; ELOOP assertions skipped explicitly: ${loopError.message}`);
    return;
  }

  let deniedCode;
  try {
    statSync(loopPath);
  } catch (error) {
    deniedCode = error.code;
  }
  if (deniedCode !== 'ELOOP') {
    t.skip(`self-referential junction did not raise ELOOP on this platform (code: ${deniedCode ?? 'stat succeeded'}); cannot exercise the ELOOP path hermetically`);
    return;
  }
  const { entries, skipped } = scanSkillCosts({ cwd: permCwd, configDir: permConfigDir });
  assert.ok(entries.some((entry) => entry.name === 'readable-eloop-neighbor'), 'the sibling entry must still be scanned');
  assert.ok(!entries.some((entry) => entry.name === 'loop'), 'the cyclic entry must be omitted, not thrown');
  assert.equal(skipped.length, 1);
  assert.equal(skipped[0].code, 'ELOOP');
  assert.equal(skipped[0].scope, 'project-skills');
  const summary = summarizeSkillCosts(entries, skipped);
  assert.equal(summary.total.skipped, 1);
  assert.equal(summary.scopes.find((scope) => scope.scope === 'project-skills').skipped, 1);
});

test('makeEntry surfaces ENOENT unconditionally, unlike directoryEntries/statThroughLink', (t) => {
  const permRoot = makeTmpDir('skill-cost-perm-vanish-');
  t.after(() => rmSync(permRoot, { recursive: true, force: true }));
  const skillMd = join(permRoot, 'vanishing', 'SKILL.md');
  write(skillMd, skill([
    'name: vanishing-entry',
    'description: Exists at enumeration time, gone by read time',
  ].join('\n')));
  rmSync(skillMd);

  const skipped = [];
  const result = makeEntry('project-skills', skillMd, 'vanishing', false, skipped);
  assert.equal(result, null, 'makeEntry must return null, not throw, on a post-discovery ENOENT');
  assert.equal(skipped.length, 1);
  assert.equal(skipped[0].code, 'ENOENT');
  assert.equal(skipped[0].scope, 'project-skills');

  const summary = summarizeSkillCosts([], skipped);
  assert.equal(summary.total.skipped, 1);
  assert.equal(summary.scopes.find((scope) => scope.scope === 'project-skills').skipped, 1);
});

test('two scans of the same tree are deeply deterministic', () => {
  const entries = scan();
  assert.deepEqual(entries, scan());

  const expectedOrder = [
    'plugin-skills:folded-plugin',
    'project-commands:flat-command',
    'project-skills:long-project',
    'user-commands:user-command',
  ];
  if (!junctionError) expectedOrder.push('user-skills:linked-user');
  expectedOrder.push('user-skills:plain-user');
  assert.deepEqual(entries.map((entry) => `${entry.scope}:${entry.name}`), expectedOrder);
});

test('--max-desc refuses an over-cap description and names the file and length', () => {
  const cli = join(dirname(fileURLToPath(import.meta.url)), '..', 'skill-cost.mjs');
  const overCap = join(CWD, '.claude', 'skills', 'long', 'SKILL.md');
  const untaggedCommand = join(CWD, '.claude', 'commands', 'flat-command.md');
  const withinCap = join(CWD, 'lint', 'commands', 'tagged-command.md');
  write(withinCap, skill(`description: ${'Flat command description. '.repeat(5)}Use when the fixture command runs.`));
  const run = (args) => spawnSync(process.execPath, [cli, ...args], { encoding: 'utf8' });

  const clean = run(['--max-desc', '120', withinCap]);
  assert.equal(clean.status, 0, clean.stderr);
  assert.equal(clean.stderr, '');

  const refused = run(['--max-desc', '120', withinCap, untaggedCommand, overCap]);
  assert.equal(refused.status, 1);
  assert.match(refused.stderr, /SKILL\.md: description is 1600 chars \(cap 250\)/);
  assert.match(refused.stderr, /flat-command\.md: no when clause/, 'a model-invoked command needs the tag too');
  assert.ok(!refused.stderr.includes('tagged-command'), 'a passing file must not be reported');

  assert.equal(run(['--max-desc', '120']).status, 2, 'lint mode needs at least one path');
  assert.equal(run(['--max-desc', '0', withinCap]).status, 2, 'the cap must be a positive integer');
  assert.equal(run(['--max-desc', '120', '--json', withinCap]).status, 2, 'lint mode is not a measurement mode');
  assert.equal(run([withinCap]).status, 2, 'a bare path without --max-desc stays an error');
});

test('vendoredRoot does not search above the repo root (CR finding, PR #777)', () => {
  const cli = join(dirname(fileURLToPath(import.meta.url)), '..', 'skill-cost.mjs');
  const stray = join(CWD, 'stray', 'SKILL.md');
  write(stray, skill([
    'name: stray',
    `description: ${LONG_DESCRIPTION}`,
    'when_to_use: now',
  ].join('\n')));
  write(join(ROOT, 'VENDORED.md'), '# fixture: an ancestor OUTSIDE the repo root\n');

  const run = (args) => spawnSync(process.execPath, [cli, ...args], { encoding: 'utf8', cwd: CWD });
  const result = run(['--max-desc', '120', stray]);
  assert.equal(result.status, 1, 'a VENDORED.md above the repo root must not exempt an over-cap file');
  assert.match(result.stderr, /stray\/SKILL\.md: description is 1600 chars \(cap 250\)/);

  rmSync(join(ROOT, 'VENDORED.md'));
  rmSync(join(CWD, 'stray'), { recursive: true });
});

test('a `local=` entry in VENDORED.md is NOT exempted by its own marker (CR round 1, PR #777)', () => {
  const cli = join(dirname(fileURLToPath(import.meta.url)), '..', 'skill-cost.mjs');
  const tree = join(CWD, 'vendored-tree');
  const upstream = join(tree, 'skills', 'copied', 'SKILL.md');
  const mine = join(tree, 'skills', 'mine', 'SKILL.md');
  const frontmatter = (name) => skill([`name: ${name}`, `description: ${LONG_DESCRIPTION}`, 'when_to_use: now'].join('\n'));
  write(upstream, frontmatter('copied'));
  write(mine, frontmatter('mine'));
  write(join(tree, 'VENDORED.md'), 'vendored_from=someone/upstream@1.0.0 path=skills/copied\n\nlocal=skills/mine\n');

  const run = (args) => spawnSync(process.execPath, [cli, ...args], { encoding: 'utf8', cwd: CWD });

  const exempt = run(['--max-desc', '120', upstream]);
  assert.equal(exempt.status, 0, 'a genuinely vendored file must still be exempt');
  assert.match(exempt.stderr, /skipping .*copied\/SKILL\.md: vendored per/);

  const caught = run(['--max-desc', '120', mine]);
  assert.equal(caught.status, 1, 'a local= file must be linted, not laundered by the tree marker');
  assert.match(caught.stderr, /mine\/SKILL\.md: description is 1600 chars \(cap 250\)/);

  rmSync(tree, { recursive: true });
});

test('lintPositionalArgs refuses a bare $<digit> in ANY command\'s fenced code, argument-hint or not', (t) => {
  const dir = makeTmpDir('skill-cost-posargs-');
  t.after(() => rmSync(dir, { recursive: true, force: true }));

  const withArgHint = join(dir, 'with-arg-hint.md');
  write(withArgHint, [
    '---',
    'argument-hint: <thing>',
    'description: fixture',
    '---',
    '',
    '```bash',
    "lane=\$(awk -F' [|] ' '{print \$3; exit}' \"\$marker\")",
    '```',
  ].join('\n'));

  const fixedArgHint = join(dir, 'fixed-arg-hint.md');
  write(fixedArgHint, [
    '---',
    'argument-hint: <thing>',
    'description: fixture',
    '---',
    '',
    '```bash',
    "lane=\$(awk -F' [|] ' '{print \$(3); exit}' \"\$marker\")",
    '```',
  ].join('\n'));

  const proseOnly = join(dir, 'prose-only.md');
  write(proseOnly, [
    '---',
    'argument-hint: <thing>',
    'description: fixture',
    '---',
    '',
    'Talking about $3 in prose, outside any fence, is fine.',
  ].join('\n'));

  const noArgHint = join(dir, 'no-arg-hint.md');
  write(noArgHint, [
    '---',
    'description: takes no arguments',
    '---',
    '',
    '```bash',
    'echo $1',
    '```',
  ].join('\n'));

  const tildeFence = join(dir, 'tilde-fence.md');
  write(tildeFence, [
    '---',
    'description: uses a tilde fence',
    '---',
    '',
    '~~~bash',
    'echo $2',
    '~~~',
  ].join('\n'));

  const nestedFence = join(dir, 'nested-fence.md');
  write(nestedFence, [
    '---',
    'description: nested fence lengths',
    '---',
    '',
    '````markdown',
    '```bash',
    'echo hi',
    '```',
    'echo $4',
    '````',
  ].join('\n'));

  const escapedDigit = join(dir, 'escaped-digit.md');
  write(escapedDigit, [
    '---',
    'description: backslash-escaped positional ref',
    '---',
    '',
    '```bash',
    "awk '{print \\$5}'",
    '```',
  ].join('\n'));

  const trailingContentFence = join(dir, 'trailing-content-fence.md');
  write(trailingContentFence, [
    '---',
    'description: fence-looking line with trailing content is not a close',
    '---',
    '',
    '```bash',
    '```output',
    'echo $6',
    '```',
  ].join('\n'));

  const overIndentedClose = join(dir, 'over-indented-close.md');
  write(overIndentedClose, [
    '---',
    'description: an over-indented fence-looking line does not close',
    '---',
    '',
    '```bash',
    '    ```',
    'echo $8',
    '```',
  ].join('\n'));

  const deepIndentPair = join(dir, 'deep-indent-pair.md');
  write(deepIndentPair, [
    '---',
    'description: deeply indented open+close fence pair',
    '---',
    '',
    '1. Step one',
    '   - nested bullet',
    '     ```bash',
    '     echo $9',
    '     ```',
  ].join('\n'));

  const offenders = lintPositionalArgs([
    withArgHint, fixedArgHint, proseOnly, noArgHint, tildeFence, nestedFence,
    escapedDigit, trailingContentFence, overIndentedClose, deepIndentPair,
  ]);
  assert.deepEqual(offenders.map((o) => o.file), [
    withArgHint, noArgHint, tildeFence, nestedFence, escapedDigit,
    trailingContentFence, overIndentedClose, deepIndentPair,
  ]);
  assert.equal(offenders[0].line, 7);
  assert.equal(offenders[0].token, '$3');
  assert.equal(offenders[1].token, '$1');
  assert.equal(offenders[2].token, '$2');
  assert.equal(offenders[3].line, 9);
  assert.equal(offenders[3].token, '$4');
  assert.equal(offenders[4].token, '$5');
  assert.equal(offenders[5].line, 7);
  assert.equal(offenders[5].token, '$6');
  assert.equal(offenders[6].line, 7);
  assert.equal(offenders[6].token, '$8');
  assert.equal(offenders[7].line, 8);
  assert.equal(offenders[7].token, '$9');

  const cli = join(dirname(fileURLToPath(import.meta.url)), '..', 'skill-cost.mjs');
  const run = (args) => spawnSync(process.execPath, [cli, ...args], { encoding: 'utf8' });

  const refused = run(['--check-positional-args', withArgHint]);
  assert.equal(refused.status, 1);
  assert.match(refused.stderr, /bare \$3 inside a fenced block collides with Skill-tool arg substitution/);

  const clean = run(['--check-positional-args', fixedArgHint, proseOnly]);
  assert.equal(clean.status, 0, clean.stderr);
  assert.equal(clean.stderr, '');

  assert.equal(run(['--check-positional-args']).status, 2, 'lint mode needs at least one path');
  assert.equal(run(['--check-positional-args', '--json', fixedArgHint]).status, 2, 'lint mode is not a measurement mode');
  assert.equal(run(['--check-positional-args', '--max-desc', '120', fixedArgHint]).status, 2, 'cannot combine with --max-desc');
});

test('CLI table, estimate, and JSON modes label the measurement uncapped', () => {
  const cli = join(dirname(fileURLToPath(import.meta.url)), '..', 'skill-cost.mjs');
  const run = (mode = []) => spawnSync(process.execPath, [cli, '--all-cached', ...mode, '--cwd', CWD, '--config-dir', CONFIG_DIR], { encoding: 'utf8' });

  const table = run();
  assert.equal(table.status, 0, table.stderr);
  assert.match(table.stdout, /UNCAPPED skill listing cost/);
  assert.match(table.stdout, /est\. tokens \(chars\/3\.54\)/);
  assert.match(table.stdout, /TOTAL/);

  const estimate = run(['--estimate']);
  assert.equal(estimate.status, 0, estimate.stderr);
  assert.match(estimate.stdout, /^UNCAPPED total: \d+ chars/);
  assert.match(estimate.stdout, /post-cap figure/);

  const json = run(['--json']);
  assert.equal(json.status, 0, json.stderr);
  const parsed = JSON.parse(json.stdout);
  assert.equal(parsed.summary.measurement, 'uncapped');
  assert.equal(parsed.entries.length, 5 + (junctionError ? 0 : 1));
});

test('CLI exits 3 (not 0, not 2) when a path is skipped, in all three modes', (t) => {
  const permRoot = makeTmpDir('skill-cost-perm-cli-');
  t.after(() => rmSync(permRoot, { recursive: true, force: true }));
  const permCwd = join(permRoot, 'repo');
  const permConfigDir = join(permRoot, 'config');
  write(join(permCwd, '.claude', 'skills', 'readable', 'SKILL.md'), skill([
    'name: readable-cli-neighbor',
    'description: Must still be scanned',
    'when_to_use: Proves the CLI still prints full output on a partial scan',
  ].join('\n')));
  const loopPath = join(permCwd, '.claude', 'skills', 'loop');
  mkdirSync(join(permCwd, '.claude', 'skills'), { recursive: true });
  let loopError;
  try {
    symlinkSync(loopPath, loopPath, 'junction');
  } catch (error) {
    loopError = error;
  }
  if (loopError) {
    t.skip(`self-referential junction creation unavailable; exit-3 assertions skipped explicitly: ${loopError.message}`);
    return;
  }
  let deniedCode;
  try {
    statSync(loopPath);
  } catch (error) {
    deniedCode = error.code;
  }
  if (deniedCode !== 'ELOOP') {
    t.skip(`self-referential junction did not raise ELOOP on this platform (code: ${deniedCode ?? 'stat succeeded'}); cannot exercise the exit-3 path hermetically`);
    return;
  }

  const cli = join(dirname(fileURLToPath(import.meta.url)), '..', 'skill-cost.mjs');
  const run = (mode = []) => spawnSync(process.execPath, [cli, '--all-cached', ...mode, '--cwd', permCwd, '--config-dir', permConfigDir], { encoding: 'utf8' });

  const table = run();
  assert.equal(table.status, 3, table.stderr);
  assert.match(table.stdout, /INCOMPLETE: 1 path\(s\) skipped/);

  const estimate = run(['--estimate']);
  assert.equal(estimate.status, 3, estimate.stderr);
  assert.match(estimate.stdout, /^UNCAPPED total: \d+ chars/);
  assert.match(estimate.stderr, /WARNING - 1 path\(s\) skipped/);
  assert.ok(estimate.stderr.includes(loopPath), 'the stderr warning must name the skipped path, not just a count');

  const json = run(['--json']);
  assert.equal(json.status, 3, json.stderr);
  const parsed = JSON.parse(json.stdout);
  assert.equal(parsed.skipped.length, 1);
  assert.equal(parsed.skipped[0].code, 'ELOOP');
  assert.equal(parsed.summary.total.skipped, 1);
});

test('plugin walk tells apart two directories whose inodes collapse to one Number', (t) => {
  const root = makeTmpDir('skill-cost-ino-');
  t.after(() => rmSync(root, { recursive: true, force: true }));
  const configDir = join(root, 'config');
  for (const plugin of ['a', 'b']) {
    write(join(configDir, 'plugins', plugin, 'skills', `${plugin}-skill`, 'SKILL.md'), skill(`name: ${plugin}-skill\ndescription: ${plugin}`));
  }
  const inodes = new Map([
    [join(configDir, 'plugins', 'a'), 2n ** 53n],
    [join(configDir, 'plugins', 'b'), 2n ** 53n + 1n],
  ]);
  const realStat = fs.statSync;
  fs.statSync = (path, options) => {
    const ino = inodes.get(path);
    const stat = realStat(path, options);
    if (ino === undefined) return stat;
    const dev = options?.bigint ? 1n : 1;
    return Object.assign(Object.create(Object.getPrototypeOf(stat)), stat, { dev, ino: options?.bigint ? ino : Number(ino) });
  };
  syncBuiltinESMExports();
  t.after(() => {
    fs.statSync = realStat;
    syncBuiltinESMExports();
  });
  const names = scanSkillCosts({ cwd: join(root, 'repo'), configDir }).entries.map((entry) => entry.name).sort();
  assert.deepEqual(names, ['a-skill', 'b-skill']);
});

test('plugin walk still visits a directory reached twice once (control)', (t) => {
  const root = makeTmpDir('skill-cost-ino-same-');
  t.after(() => rmSync(root, { recursive: true, force: true }));
  const configDir = join(root, 'config');
  write(join(configDir, 'plugins', 'a', 'skills', 'a-skill', 'SKILL.md'), skill('name: a-skill\ndescription: a'));
  try {
    symlinkSync(join(configDir, 'plugins', 'a'), join(configDir, 'plugins', 'alias'), 'dir');
  } catch (error) {
    t.skip(`cannot create a symlink: ${error.code}`);
    return;
  }
  const names = scanSkillCosts({ cwd: join(root, 'repo'), configDir }).entries.map((entry) => entry.name);
  assert.deepEqual(names, ['a-skill']);
});

test('S1: a disable-model-invocation entry counts in chars and not in listedChars', (t) => {
  const root = makeTmpDir('skill-cost-listed-');
  t.after(() => rmSync(root, { recursive: true, force: true }));
  const cwd = join(root, 'repo');
  const configDir = join(root, 'config');
  write(join(cwd, '.claude', 'commands', 'manual-bare.md'), skill('description: Manual bare\ndisable-model-invocation: true'));
  write(join(cwd, '.claude', 'commands', 'manual-quoted.md'), skill('description: Manual quoted\ndisable-model-invocation: "true"'));
  write(join(cwd, '.claude', 'commands', 'manual-single.md'), skill("description: Manual single\ndisable-model-invocation: 'true'"));
  write(join(cwd, '.claude', 'commands', 'listed.md'), skill('description: Listed command'));
  const { entries } = scanSkillCosts({ cwd, configDir });
  const byName = Object.fromEntries(entries.map((entry) => [entry.name, entry]));
  assert.equal(byName['manual-bare'].modelInvocable, false);
  assert.equal(byName['manual-quoted'].modelInvocable, false);
  assert.equal(byName['manual-single'].modelInvocable, false);
  const scope = summarizeSkillCosts(entries).scopes.find((s) => s.scope === 'project-commands');
  assert.equal(scope.entries, 4);
  assert.equal(scope.chars, entries.reduce((sum, entry) => sum + entry.chars, 0));
  assert.equal(scope.listedEntries, 1);
  assert.equal(scope.listedChars, byName.listed.chars);
});

test('S2: an entry without the field counts in both, in the scope, the total and the CLI', (t) => {
  const root = makeTmpDir('skill-cost-listed2-');
  t.after(() => rmSync(root, { recursive: true, force: true }));
  const cwd = join(root, 'repo');
  const configDir = join(root, 'config');
  write(join(cwd, '.claude', 'commands', 'listed.md'), skill('description: Listed command'));
  write(join(cwd, '.claude', 'commands', 'off.md'), skill('description: Off\ndisable-model-invocation: false'));
  write(join(cwd, '.claude', 'commands', 'manual.md'), skill('description: Manual\ndisable-model-invocation: true'));
  const { entries } = scanSkillCosts({ cwd, configDir });
  const byName = Object.fromEntries(entries.map((entry) => [entry.name, entry]));
  assert.equal(byName.listed.modelInvocable, true);
  assert.equal(byName.off.modelInvocable, true);
  const summary = summarizeSkillCosts(entries);
  assert.equal(summary.total.listedEntries, 2);
  assert.equal(summary.total.listedChars, byName.listed.chars + byName.off.chars);
  assert.equal(summary.total.chars, summary.total.listedChars + byName.manual.chars);

  const cli = join(dirname(fileURLToPath(import.meta.url)), '..', 'skill-cost.mjs');
  const run = (mode = []) => spawnSync(process.execPath, [cli, '--all-cached', ...mode, '--cwd', cwd, '--config-dir', configDir], { encoding: 'utf8' });
  const table = run();
  assert.equal(table.status, 0, table.stderr);
  assert.match(table.stdout, /listed chars/);
  const estimate = run(['--estimate']);
  assert.equal(estimate.status, 0, estimate.stderr);
  assert.match(estimate.stdout, new RegExp(`listed: ${summary.total.listedChars} chars`));
});

function whenFixture(t) {
  const repo = join(makeTmpDir('skill-cost-when-'), 'repo');
  t.after(() => rmSync(dirname(repo), { recursive: true, force: true }));
  const cli = join(dirname(fileURLToPath(import.meta.url)), '..', 'skill-cost.mjs');
  const add = (rel, frontmatter) => {
    write(join(repo, rel), skill(frontmatter));
    return join(repo, rel);
  };
  const lint = (...files) => spawnSync(process.execPath, [cli, '--max-desc', '120', ...files], { encoding: 'utf8', cwd: repo });
  return { repo, add, lint };
}

const TAGGED_LONG = 'Fixture skill that renders a fixture for the suite. Use when a row needs a tagged model-invoked description that is longer than the old flat cap of 120.';

test('W1: a model-invoked skill with no when clause fails', (t) => {
  const { add, lint } = whenFixture(t);
  const result = lint(add('skills/plain/SKILL.md', 'name: plain\ndescription: Fixture skill that renders a fixture.'));
  assert.equal(result.status, 1);
  assert.match(result.stderr, /plain\/SKILL\.md: no when clause: add a sentence starting "Use when", "Use for" or "Use to"/);
});

test('W2: the same skill with a "Use when" sentence of 121-250 characters passes', (t) => {
  const { add, lint } = whenFixture(t);
  assert.ok(TAGGED_LONG.length > 120 && TAGGED_LONG.length <= 250, `fixture is ${TAGGED_LONG.length} chars`);
  const result = lint(add('skills/tagged/SKILL.md', `name: tagged\ndescription: ${TAGGED_LONG}`));
  assert.equal(result.status, 0, result.stderr);
});

test('W3 control: a manual-only skill with no tag at 120 characters passes', (t) => {
  const { add, lint } = whenFixture(t);
  const result = lint(add('skills/manual/SKILL.md', `name: manual\ndescription: ${'m'.repeat(120)}\ndisable-model-invocation: true`));
  assert.equal(result.status, 0, result.stderr);
});

test('W4 control: a manual-only skill at 121 characters fails', (t) => {
  const { add, lint } = whenFixture(t);
  const result = lint(add('skills/manual/SKILL.md', `name: manual\ndescription: ${'m'.repeat(121)}\ndisable-model-invocation: true`));
  assert.equal(result.status, 1);
  assert.match(result.stderr, /manual\/SKILL\.md: description is 121 chars \(cap 120\)/);
});

test('W5 control: a tagged model-invoked skill at 251 characters fails', (t) => {
  const { add, lint } = whenFixture(t);
  const head = 'Use when a fixture needs it. ';
  const description = head + 'x'.repeat(251 - head.length);
  const result = lint(add('skills/long/SKILL.md', `name: long\ndescription: ${description}`));
  assert.equal(result.status, 1);
  assert.match(result.stderr, /long\/SKILL\.md: description is 251 chars \(cap 250\)/);
});

test('W6 control: a vendored skill with no tag passes', (t) => {
  const { repo, add, lint } = whenFixture(t);
  write(join(repo, 'vendor', 'VENDORED.md'), 'vendored_from=someone/upstream@1.0.0 path=skills/up\n');
  const result = lint(add('vendor/skills/up/SKILL.md', 'name: up\ndescription: Upstream text with no tag.'));
  assert.equal(result.status, 0, result.stderr);
});

test('W7: a local= skill under a VENDORED.md with no tag fails', (t) => {
  const { repo, add, lint } = whenFixture(t);
  write(join(repo, 'vendor', 'VENDORED.md'), 'vendored_from=someone/upstream@1.0.0 path=skills/up\n\nlocal=skills/mine\n');
  const result = lint(add('vendor/skills/mine/SKILL.md', 'name: mine\ndescription: Our own text with no tag.'));
  assert.equal(result.status, 1);
  assert.match(result.stderr, /mine\/SKILL\.md: no when clause/);
});

test('W8: "Use when." alone is not a when clause', (t) => {
  const { add, lint } = whenFixture(t);
  const result = lint(add('skills/bare/SKILL.md', 'name: bare\ndescription: Fixture skill. Use when.'));
  assert.equal(result.status, 1);
  assert.match(result.stderr, /bare\/SKILL\.md: no when clause/);
});

test('W9: "Use for X. Not Y." is not a when clause', (t) => {
  const { add, lint } = whenFixture(t);
  const result = lint(add('skills/short/SKILL.md', 'name: short\ndescription: Use for X. Not Y.'));
  assert.equal(result.status, 1);
  assert.match(result.stderr, /short\/SKILL\.md: no when clause/);
});

test('W10 control: an untagged .agents/skills mirror at 120 characters passes', (t) => {
  const { add, lint } = whenFixture(t);
  const result = lint(add('.agents/skills/mirror/SKILL.md', `name: mirror\ndescription: ${'a'.repeat(120)}`));
  assert.equal(result.status, 0, result.stderr);
});

test('tree: no skill in the hook roots or plugins/himmel-{gh,jira}/skills fails the description rule', () => {
  const repo = join(dirname(fileURLToPath(import.meta.url)), '..', '..', '..');
  const md = (dir) => (existsSync(dir) ? readdirSync(dir).filter((f) => f.endsWith('.md')).map((f) => join(dir, f)) : []);
  const skills = (dir) => (existsSync(dir) ? readdirSync(dir).map((s) => join(dir, s, 'SKILL.md')).filter((f) => existsSync(f)) : []);
  const plugins = readdirSync(join(repo, 'marketplace', 'plugins')).map((p) => join(repo, 'marketplace', 'plugins', p));
  const files = [
    ...md(join(repo, '.claude', 'commands')),
    ...skills(join(repo, '.claude', 'skills')),
    ...skills(join(repo, '.agents', 'skills')),
    ...plugins.flatMap((p) => [...md(join(p, 'commands')), ...skills(join(p, 'skills'))]),
    ...['himmel-gh', 'himmel-jira'].flatMap((p) => skills(join(repo, 'plugins', p, 'skills'))),
  ];
  const offenders = lintDescriptions(files, { manualMax: 120, modelMax: 250 });
  assert.deepEqual(offenders.map((o) => o.file.slice(repo.length + 1)), []);
});

const DEFAULT_SCAN_BASELINE = { entries: 6, chars: 1930 };

function installedFixture(t) {
  const root = makeTmpDir('skill-cost-installed-');
  t.after(() => rmSync(root, { recursive: true, force: true }));
  const cwd = join(root, 'repo');
  const configDir = join(root, 'config');
  const cache = (name, version) => join(configDir, 'plugins', 'cache', 'mk', name, version);
  const install = (name, version) => ({ scope: 'user', installPath: cache(name, version), version });
  write(join(configDir, 'plugins', 'installed_plugins.json'), JSON.stringify({
    version: 2,
    plugins: {
      'on@mk': [install('on', '2.0.0')],
      'off@mk': [install('off', '1.0.0')],
    },
  }));
  write(join(configDir, 'settings.json'), JSON.stringify({ enabledPlugins: { 'on@mk': true, 'off@mk': false } }));
  write(join(cache('on', '2.0.0'), 'skills', 'on-skill', 'SKILL.md'), skill('name: on-skill\ndescription: enabled skill'));
  write(join(cache('on', '1.0.0'), 'skills', 'stale-skill', 'SKILL.md'), skill('name: stale-skill\ndescription: stale version'));
  write(join(cache('on', 'temp_git_abc'), 'skills', 'temp-skill', 'SKILL.md'), skill('name: temp-skill\ndescription: temp checkout'));
  write(join(cache('off', '1.0.0'), 'skills', 'off-skill', 'SKILL.md'), skill('name: off-skill\ndescription: disabled install'));
  return { root, cwd, configDir, cache };
}

test('default-scan-unchanged: no options keeps the whole-cache walk', () => {
  const { entries } = scanSkillCosts({ cwd: CWD, configDir: CONFIG_DIR });
  assert.equal(entries.length, DEFAULT_SCAN_BASELINE.entries - (junctionError ? 1 : 0));
  if (!junctionError) assert.equal(entries.reduce((sum, entry) => sum + entry.chars, 0), DEFAULT_SCAN_BASELINE.chars);
});

test('enabled-only-scan: installed lists only the enabled installs', (t) => {
  const { cwd, configDir } = installedFixture(t);
  const names = (options) => scanSkillCosts({ cwd, configDir, ...options }).entries.map((entry) => entry.name).sort();
  assert.deepEqual(names({ installed: true }), ['on-skill']);
  assert.deepEqual(names({}), ['off-skill', 'on-skill', 'stale-skill']);
});

test('plugin-commands-listed: model-invocable plugin commands are listed, manual ones only counted', (t) => {
  const { cwd, configDir, cache } = installedFixture(t);
  write(join(cache('on', '2.0.0'), 'commands', 'chief.md'), skill('description: Start a chief'));
  write(join(cache('on', '2.0.0'), 'commands', 'manual.md'), skill('description: Manual only\ndisable-model-invocation: true'));
  const { entries } = scanSkillCosts({ cwd, configDir, installed: true });
  const commands = entries.filter((entry) => entry.scope === 'plugin-commands');
  assert.deepEqual(commands.map((entry) => entry.name).sort(), ['chief', 'manual']);
  const scope = summarizeSkillCosts(entries).scopes.find((s) => s.scope === 'plugin-commands');
  assert.equal(scope.entries, 2);
  assert.equal(scope.listedEntries, 1);
  assert.equal(scope.listedChars, commands.find((entry) => entry.name === 'chief').chars);
  assert.equal(scope.chars, commands.reduce((sum, entry) => sum + entry.chars, 0));
});

test('root-skill-listed: a plugin with a root SKILL.md gives one entry', (t) => {
  const { cwd, configDir, cache } = installedFixture(t);
  write(join(cache('on', '2.0.0'), 'SKILL.md'), skill('name: root-skill\ndescription: lives at the plugin root'));
  const { entries } = scanSkillCosts({ cwd, configDir, installed: true });
  assert.equal(entries.filter((entry) => entry.name === 'root-skill').length, 1);
  assert.equal(entries.length, 2);
});

test('divisor-3.54: the estimate divides chars by 3.54 and says so', () => {
  const summary = summarizeSkillCosts(scan());
  assert.equal(summary.total.estimatedTokens, summary.total.chars / 3.54);
  const cli = join(dirname(fileURLToPath(import.meta.url)), '..', 'skill-cost.mjs');
  const estimate = spawnSync(process.execPath, [cli, '--all-cached', '--estimate', '--cwd', CWD, '--config-dir', CONFIG_DIR], { encoding: 'utf8' });
  assert.equal(estimate.status, 0, estimate.stderr);
  assert.match(estimate.stdout, /chars\/3\.54/);
});

function repoListingFixture(t) {
  const root = makeTmpDir('skill-cost-repo-');
  t.after(() => rmSync(root, { recursive: true, force: true }));
  const repo = join(root, 'repo');
  mkdirSync(repo, { recursive: true });
  execFileSync('git', ['init', '-q', repo]);
  write(join(repo, '.claude', 'commands', 'cmd.md'), skill('description: A project command\nwhen_to_use: Use for fixtures'));
  write(join(repo, '.claude', 'commands', 'manual.md'), skill('description: Hidden\ndisable-model-invocation: true'));
  write(join(repo, '.claude', 'skills', 'sk', 'SKILL.md'), skill('name: sk\ndescription: A project skill'));
  write(join(repo, '.claude', 'settings.json'), JSON.stringify({
    enabledPlugins: { 'loc@himmel': true, 'readme@himmel': true, 'hooks@himmel': true, 'up@himmel': true, 'off@himmel': false },
  }));
  write(join(repo, 'marketplace', '.claude-plugin', 'marketplace.json'), JSON.stringify({
    name: 'himmel',
    plugins: [
      { name: 'loc', source: './plugins/loc' },
      { name: 'readme', source: './plugins/readme' },
      { name: 'hooks', source: './plugins/hooks' },
      { name: 'up', source: { source: 'github', repo: 'o/r' } },
      { name: 'off', source: './plugins/off' },
    ],
  }));
  write(join(repo, 'marketplace', 'plugins', 'loc', 'skills', 'k', 'SKILL.md'), skill('name: k\ndescription: plugin skill'));
  write(join(repo, 'marketplace', 'plugins', 'loc', 'commands', 'c.md'), skill('description: plugin command'));
  write(join(repo, 'marketplace', 'plugins', 'loc', 'commands', 'm.md'), skill('description: manual\ndisable-model-invocation: true'));
  write(join(repo, 'marketplace', 'plugins', 'readme', 'README.md'), '# readme only\n');
  write(join(repo, 'marketplace', 'plugins', 'hooks', 'hooks', 'hooks.json'), '{}\n');
  write(join(repo, 'marketplace', 'plugins', 'off', 'skills', 'o', 'SKILL.md'), skill('name: o\ndescription: disabled plugin'));
  execFileSync('git', ['-C', repo, 'add', '-A']);
  return { root, repo };
}

test('repo-listing-no-home: scanRepoListing never reads ~/.claude', (t) => {
  const { root, repo } = repoListingFixture(t);
  const home = join(root, 'home');
  write(join(home, '.claude', 'skills', 'stray', 'SKILL.md'), skill('name: stray\ndescription: must not count'));
  write(join(home, '.claude', 'commands', 'stray-cmd.md'), skill('description: must not count'));
  const before = process.env.HOME;
  process.env.HOME = home;
  let listing;
  try {
    listing = skillCost.scanRepoListing(repo);
  } finally {
    process.env.HOME = before;
  }
  const project = 'cmd'.length + 2 + 'A project command Use for fixtures'.length + 'sk'.length + 2 + 'A project skill '.length;
  const plugins = 'loc:k'.length + 2 + 'plugin skill '.length + 'loc:c'.length + 2 + 'plugin command '.length;
  assert.equal(listing.project.chars, project);
  assert.equal(listing.plugins.chars, plugins);
  assert.ok(listing.unmeasured.includes('unmeasured: up@himmel (upstream source)'));
});

test('unmeasured-local-plugins: a local plugin with no tracked listing entry is named', (t) => {
  const { repo } = repoListingFixture(t);
  const { unmeasured } = skillCost.scanRepoListing(repo);
  assert.ok(unmeasured.includes('unmeasured: readme@himmel (no tracked listing entry)'));
  assert.ok(unmeasured.includes('unmeasured: hooks@himmel (no tracked listing entry)'));
  assert.equal(unmeasured.filter((line) => line.includes('no tracked listing entry')).length, 2);
});

test('repo-listing-untracked-ignored: an untracked SKILL.md is not counted', (t) => {
  const { repo } = repoListingFixture(t);
  const before = skillCost.scanRepoListing(repo);
  write(join(repo, '.claude', 'skills', 'loose', 'SKILL.md'), skill('name: loose\ndescription: untracked'));
  write(join(repo, 'marketplace', 'plugins', 'loc', 'skills', 'loose', 'SKILL.md'), skill('name: loose\ndescription: untracked'));
  assert.deepEqual(skillCost.scanRepoListing(repo), before);
});

test('project-settings-override: a project setting disables a plugin the user settings enabled', (t) => {
  const { cwd, configDir } = installedFixture(t);
  write(join(cwd, '.claude', 'settings.json'), JSON.stringify({ enabledPlugins: { 'on@mk': false } }));
  assert.deepEqual(scanSkillCosts({ cwd, configDir, installed: true }).entries, []);
});

test('repo-listing-malformed-json: a malformed manifest or settings file stops the scan', (t) => {
  const { repo } = repoListingFixture(t);
  for (const file of [join('marketplace', '.claude-plugin', 'marketplace.json'), join('.claude', 'settings.json')]) {
    const path = join(repo, file);
    const good = readFileSync(path, 'utf8');
    write(path, '{');
    assert.throws(() => skillCost.scanRepoListing(repo), SyntaxError, file);
    write(path, good);
  }
});
