#!/usr/bin/env bash
# selector: tree-scan
# Missing inventory rows, stale pins and absent licence metadata must fail closed.
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd) || exit 1
. "$HERE/../lib/fixture-tempdir.sh" || exit 1
TMP=$(fixture_mktemp_dir) || exit 1
trap 'rm -rf "$TMP"' EXIT
node --input-type=module - "$HERE/generate-credits.mjs" "$TMP" "$HERE/../.." <<'NODE'
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
const [script, tmp, repo] = process.argv.slice(2);
let passed = 0;
let failed = 0;
let root;
const manifestPath = 'marketplace/.claude-plugin/marketplace.json';
const registryPath = 'scripts/guardrails/himmel-adapters.json';
const metadataPath = 'scripts/docs/licence-records.md';
const pagePath = 'docs/credits.md';
const put = (file, text) => {
  fs.mkdirSync(path.dirname(path.join(root, file)), { recursive: true });
  fs.writeFileSync(path.join(root, file), text);
};
const read = file => fs.readFileSync(path.join(root, file), 'utf8');
const json = (file, value) => put(file, JSON.stringify(value));
const plugin = { name: 'alpha', source: { source: 'url', url: 'https://github.com/example/alpha.git', ref: 'v1.0.0' }, author: { name: 'Alpha author' }, license: 'MIT' };
const fork = { nwo: 'fixture-org/fork', upstream: 'example/original', himmel_branch: 'main', pin_site: null, role: 'dormant', merge_allowed: false };
const passages = rows => '\n<!-- credits-passages:start -->\n| What | Source | Author | Licence | How used | Where |\n|---|---|---|---|---|---|\n' + rows + '\n<!-- credits-passages:end -->\n';
const metadata = (rows, passageRows = '') => put(metadataPath, '# Licences\n\n<!-- credits-metadata:start -->\n| Item | Source | Author | Licence | Pin |\n|---|---|---|---|---|\n' + rows + '\n<!-- credits-metadata:end -->\n' + passages(passageRows));
const forkMetadata = '| fork:fixture-org/fork | — | Original author | Apache-2.0 | — |';
function fixture() {
  root = fs.mkdtempSync(path.join(tmp, 'case-'));
  fs.mkdirSync(path.join(root, 'docs'));
  json(manifestPath, { plugins: [plugin] });
  json(registryPath, [fork]);
  metadata(forkMetadata);
}
function run(...args) {
  return spawnSync(process.execPath, [script, '--root', root, ...args], { encoding: 'utf8' });
}
function green(result) {
  assert.equal(result.status, 0, result.stderr || result.stdout);
}
function red(result, reason) {
  assert.equal(result.status, 1, result.stderr || result.stdout);
  assert.match(result.stderr, reason);
}
function test(name, fn) {
  fixture();
  try { fn(); passed++; console.log('PASS ' + name); }
  catch (error) { failed++; console.error('FAIL ' + name + ': ' + error.message); }
}

test('generation writes source, author, licence and pin for every plugin and fork', () => {
  green(run());
  assert.match(read(pagePath), /\| alpha \| https:\/\/github.com\/example\/alpha \| Alpha author \| MIT \| v1\.0\.0 \|/);
  assert.match(read(pagePath), /\| fixture-org\/fork \| https:\/\/github.com\/example\/original \| Original author \| Apache-2\.0 \|/);
  assert.match(read(pagePath), /dormant/);
  green(run('--check'));
});

test('a missing plugin row fails the check; adding that row turns it green', () => {
  green(run());
  const complete = read(pagePath);
  const missing = complete.split('\n').filter(line => !line.startsWith('| alpha |')).join('\n');
  put(pagePath, missing);
  red(run('--check'), /stale|missing/i);
  assert.equal(read(pagePath), missing, 'check mode must not rewrite the page');
  put(pagePath, complete);
  green(run('--check'));
});

test('a missing fork row fails even for a dormant fork', () => {
  green(run());
  put(pagePath, read(pagePath).split('\n').filter(line => !line.startsWith('| fixture-org/fork |')).join('\n'));
  red(run('--check'), /stale|missing/i);
});

test('adding a shipped plugin makes the existing page stale', () => {
  green(run());
  json(manifestPath, { plugins: [plugin, { ...plugin, name: 'beta' }] });
  red(run('--check'), /stale/i);
  green(run());
  assert.match(read(pagePath), /\| beta \|/);
  green(run('--check'));
});

test('missing licence metadata fails before overwriting a good page', () => {
  green(run());
  const original = read(pagePath);
  json(manifestPath, { plugins: [{ ...plugin, license: undefined }] });
  red(run(), /alpha.*licen[cs]e/i);
  assert.equal(read(pagePath), original);
});

test('a new fork requires a licence attribution, then regenerates successfully', () => {
  green(run());
  json(registryPath, [fork, { ...fork, nwo: 'fixture-org/new-fork' }]);
  red(run('--check'), /new-fork.*licen[cs]e/i);
  metadata(forkMetadata + '\n| fork:fixture-org/new-fork | — | New author | MIT | — |');
  green(run());
  assert.match(read(pagePath), /\| fixture-org\/new-fork \|/);
});

test('a first-party row (upstream null) is not a third-party credit', () => {
  json(registryPath, [fork, { ...fork, nwo: 'fixture-org/own', upstream: null, role: 'first-party', merge_allowed: true }]);
  green(run());
  assert.doesNotMatch(read(pagePath), /fixture-org\/own/);
  green(run('--check'));
});

test('local plugins and standalone skill families use audited attribution metadata', () => {
  json(manifestPath, { plugins: [{ name: 'local', source: './plugins/local', author: { name: 'Maintainer' } }] });
  metadata(forkMetadata + '\n| plugin:local | https://github.com/example/local | — | MIT | in-tree |\n| skill:solo | https://github.com/example/solo | Solo author | BSD-2-Clause | abc123 |');
  green(run());
  assert.match(read(pagePath), /\| local \| https:\/\/github.com\/example\/local \| Maintainer \| MIT \| in-tree \|/);
  assert.match(read(pagePath), /\| solo \| https:\/\/github.com\/example\/solo \| Solo author \| BSD-2-Clause \| abc123 \|/);
});

test('git-subdir source pins come from the manifest, not attribution overrides', () => {
  json(manifestPath, { plugins: [{ ...plugin, source: { source: 'git-subdir', url: 'https://github.com/example/alpha.git', path: 'plugin', sha: 'abc123' } }] });
  metadata(forkMetadata + '\n| plugin:alpha | https://github.com/wrong/source | — | — | obsolete |');
  green(run());
  assert.match(read(pagePath), /https:\/\/github.com\/example\/alpha.*abc123/);
  assert.doesNotMatch(read(pagePath), /wrong\/source|obsolete/);
});

test('changing a manifest pin invalidates the generated page', () => {
  green(run());
  json(manifestPath, { plugins: [{ ...plugin, source: { ...plugin.source, ref: 'v2.0.0' } }] });
  red(run('--check'), /stale/i);
  green(run());
  assert.match(read(pagePath), /v2\.0\.0/);
});

test('duplicate attribution keys are rejected instead of silently shadowed', () => {
  metadata(forkMetadata + '\n' + forkMetadata);
  red(run(), /duplicate/i);
});

test('unknown attribution keys cannot leave removed plugins on the page', () => {
  metadata(forkMetadata + '\n| plugin:removed | https://github.com/example/removed | Removed | MIT | old |');
  red(run(), /removed|unused/i);
});

test('an uncredited standalone skill directory fails even before the page becomes stale', () => {
  green(run());
  const original = read(pagePath);
  put('.claude/skills/new-vendored/SKILL.md', '# New vendored skill\n');
  red(run('--check'), /missing credits metadata.*skill:new-vendored/i);
  assert.equal(read(pagePath), original);
  metadata(forkMetadata + '\n| skill:new-vendored | https://github.com/example/new-vendored | New author | MIT | abc123 |');
  green(run());
  assert.match(read(pagePath), /\| new-vendored \|/);
  green(run('--check'));
});

test('grouped standalone families cover each directory, but non-skill directories are ignored', () => {
  put('.claude/skills/one/SKILL.md', '# One\n');
  put('.claude/skills/two/SKILL.md', '# Two\n');
  put('.claude/skills/notes/README.md', '# Notes\n');
  metadata(forkMetadata + '\n| skill:one + two | https://github.com/example/group | Group author | MIT | abc123 |');
  green(run());
  green(run('--check'));
});

test('explicit unknown licence is reported, never silently converted to MIT', () => {
  metadata('| fork:fixture-org/fork | — | Original author | Unknown (not declared upstream) | — |');
  green(run());
  assert.match(read(pagePath), /Unknown \(not declared upstream\)/);
});

test('missing output is a failing check, not an empty pass', () => {
  red(run('--check'), /missing|stale/i);
});

test('a passage row renders with how it was used', () => {
  put('skill.md', 'x');
  metadata(forkMetadata, '| A rule | https://example.com/a | Author | MIT | inspired by | skill.md |');
  green(run());
  assert.match(read(pagePath), /\| A rule \| https:\/\/example.com\/a \| Author \| MIT \| inspired by \| skill.md \|/);
});

test('a passage must say vendored or inspired by', () => {
  put('skill.md', 'x');
  metadata(forkMetadata, '| A rule | https://example.com/a | Author | MIT | copied | skill.md |');
  red(run(), /vendored or inspired by/);
});

test('a passage source must be HTTPS', () => {
  put('skill.md', 'x');
  metadata(forkMetadata, '| A rule | none | Author | MIT | inspired by | skill.md |');
  red(run(), /source must be an HTTPS URL/);
});

test('a passage source with no host is refused', () => {
  put('skill.md', 'x');
  metadata(forkMetadata, '| A rule | https:// | Author | MIT | inspired by | skill.md |');
  red(run(), /source must be an HTTPS URL/);
});

test('a line in the passages block that is not a table row is refused', () => {
  put('skill.md', 'x');
  metadata(forkMetadata, 'x | A rule | https://example.com/a | Author | MIT | inspired by | skill.md |');
  red(run(), /malformed credits passage/);
});

test('a passage source of https:foo is refused', () => {
  put('skill.md', 'x');
  metadata(forkMetadata, '| A rule | https:foo | Author | MIT | inspired by | skill.md |');
  red(run(), /source must be an HTTPS URL/);
});

test('a passage with an empty author is refused', () => {
  put('skill.md', 'x');
  metadata(forkMetadata, '| A rule | https://example.com/a |  | MIT | inspired by | skill.md |');
  red(run(), /missing author/);
});

test('a passage row accepts vendored as how it was used', () => {
  put('skill.md', 'x');
  metadata(forkMetadata, '| A rule | https://example.com/a | Author | MIT | vendored | skill.md |');
  green(run());
  assert.match(read(pagePath), /\| A rule \| https:\/\/example.com\/a \| Author \| MIT \| vendored \| skill.md \|/);
});

test('a plugin source that is not HTTPS is refused', () => {
  json(manifestPath, { plugins: [{ name: 'local', source: './plugins/local', author: { name: 'Maintainer' } }] });
  metadata(forkMetadata + '\n| plugin:local | http://example.com/local | — | MIT | in-tree |');
  red(run(), /source must be an HTTPS URL/);
});

test('a passage must point at a file that exists', () => {
  metadata(forkMetadata, '| A rule | https://example.com/a | Author | MIT | inspired by | gone.md |');
  red(run(), /does not exist/);
});

test('a passage must point at a file, not a directory', () => {
  put('dir/skill.md', 'x');
  metadata(forkMetadata, '| A rule | https://example.com/a | Author | MIT | inspired by | dir |');
  red(run(), /does not exist/);
});

test('a passage row with a missing cell is refused', () => {
  put('skill.md', 'x');
  metadata(forkMetadata, '| A rule | https://example.com/a | MIT | inspired by | skill.md |');
  red(run(), /malformed credits passage/);
});

test('a licence page with no passages block is refused', () => {
  put(metadataPath, '# Licences\n\n<!-- credits-metadata:start -->\n| Item | Source | Author | Licence | Pin |\n|---|---|---|---|---|\n' + forkMetadata + '\n<!-- credits-metadata:end -->\n');
  red(run(), /missing credits passages/);
});

test('a git-ignored standalone skill directory is skipped, while a non-ignored one still fails', () => {
  green(run());
  const init = spawnSync('git', ['init', '-q'], { cwd: root, encoding: 'utf8' });
  assert.equal(init.status, 0, init.stderr);
  put('.gitignore', '.claude/skills/graphify/\n');
  put('.claude/skills/graphify/SKILL.md', '# Local graphify skill\n');
  green(run('--check'));
  put('.claude/skills/uncredited/SKILL.md', '# Uncredited skill\n');
  red(run('--check'), /missing credits metadata.*skill:uncredited/i);
});

test('the checked-in credits page matches the real shipped inventories', () => {
  root = repo;
  green(run('--check'));
});
console.log(`test-generate-credits: ${passed} passed, ${failed} failed`);
process.exitCode = failed ? 1 : 0;
NODE
