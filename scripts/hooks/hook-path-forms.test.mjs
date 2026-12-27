import { test } from 'node:test';
import assert from 'node:assert/strict';
import { existsSync, readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const HERE = dirname(fileURLToPath(import.meta.url));
const REPO = join(HERE, '..', '..');
const PLUGIN = 'plugin/';
const PLUGIN_HOOKS = join(REPO, 'marketplace', 'plugins', 'himmel-ops', 'hooks');

export const BASELINE_MAX = 15;

export function baselineRows(text) {
  return text.split('\n').map((l) => l.trim()).filter((l) => l && !l.startsWith('#'));
}

const reaches = (matcher, tool) => (/^[A-Za-z0-9_\-, |]+$/.test(matcher)
  ? matcher.split(/[|,]/).map((name) => name.trim()).includes(tool) : new RegExp(matcher).test(tool));

export function fileWriteChainHooks(settings) {
  const ids = new Set();
  for (const entry of settings?.hooks?.PreToolUse ?? []) {
    const matcher = String(entry.matcher ?? '');
    if (!['', '*'].includes(matcher) && !['Edit', 'Write'].some((tool) => reaches(matcher, tool))) continue;
    for (const h of entry.hooks ?? []) {
      for (const m of String(h.command ?? '').matchAll(/(scripts|\$\{CLAUDE_PLUGIN_ROOT\})\/hooks\/([A-Za-z0-9._-]+\.sh)/g)) {
        ids.add(m[1] === 'scripts' ? m[2] : `${PLUGIN}${m[2]}`);
      }
    }
  }
  return [...ids];
}

export const readsFilePath = (source) => /tool_input\.file_path|\.file_path\b|\bfile_path\b/.test(source);

export const sourcesHelper = (suite) =>
  /^\s*(\.|source)\s+\S*lib\/testlib-path-forms\.sh/m.test(suite) && /(^[ \t]*|\$\([ \t]*|<\([ \t]*|\bif[ \t]+)path_forms[ \t]+\S/m.test(suite);

export function pathFormsFindings({ chainHooks, readsPath, usesHelper, baseline }) {
  const guards = chainHooks.filter(readsPath);
  const inBaseline = new Set(baseline);
  const unpaired = guards.filter((h) => !usesHelper(h) && !inBaseline.has(h));
  const stale = baseline.filter((h) => !guards.includes(h) || usesHelper(h));
  return { unpaired, stale };
}

export const suiteFor = (id) => (id.startsWith(PLUGIN)
  ? `marketplace/plugins/himmel-ops/hooks/test-${id.slice(PLUGIN.length).replace(/\.sh$/, '')}.sh`
  : `scripts/hooks/test-${id.replace(/\.sh$/, '')}.sh`);

export const unpairedMessage = (hooks) =>
  hooks.map((h) => `${h}: source scripts/hooks/lib/testlib-path-forms.sh in ${suiteFor(h)} and assert the same verdict for every spelling`).join('\n');

const read = (p) => readFileSync(p, 'utf8');

const hookPath = (id) => (id.startsWith(PLUGIN) ? join(PLUGIN_HOOKS, id.slice(PLUGIN.length)) : join(HERE, id));

function realFindings() {
  const surfaces = [join(REPO, '.claude', 'settings.json'), join(PLUGIN_HOOKS, 'hooks.json')];
  return pathFormsFindings({
    chainHooks: [...new Set(surfaces.flatMap((p) => fileWriteChainHooks(JSON.parse(read(p)))))],
    readsPath: (h) => existsSync(hookPath(h)) && readsFilePath(read(hookPath(h))),
    usesHelper: (h) => existsSync(join(REPO, suiteFor(h))) && sourcesHelper(read(join(REPO, suiteFor(h)))),
    baseline: baselineRows(read(join(HERE, 'path-forms-baseline.txt'))),
  });
}

test('every file-write hook that reads file_path has a suite that sources lib/testlib-path-forms.sh or a baseline row', () => {
  const { unpaired } = realFindings();
  assert.deepEqual(unpaired, [], `\n${unpairedMessage(unpaired)}`);
});

test('the path-forms baseline lists only real gaps (it may only shrink)', () => {
  const { stale } = realFindings();
  assert.deepEqual(stale, [], `delete these rows from path-forms-baseline.txt: ${stale.join(', ')}`);
});

test('the path-forms baseline has not grown', () => {
  const rows = baselineRows(read(join(HERE, 'path-forms-baseline.txt')));
  assert.equal(rows.length, BASELINE_MAX, rows.length > BASELINE_MAX
    ? `path-forms-baseline.txt has ${rows.length} rows, more than ${BASELINE_MAX}: the baseline only shrinks, so use the helper in the new hook's suite instead of adding a row`
    : `the baseline shrank: lower BASELINE_MAX to ${rows.length}`);
});

const settingsWith = (matcher, ...cmds) => ({
  hooks: { PreToolUse: [{ matcher, hooks: cmds.map((c) => ({ command: `bash "$CLAUDE_PROJECT_DIR/scripts/hooks/${c}"` })) }] },
});

test('PreToolUse matchers naming Edit or Write, or matching every tool, are file-write chains', () => {
  assert.deepEqual(fileWriteChainHooks(settingsWith('Edit|Write|MultiEdit', 'a.sh', 'b.sh')), ['a.sh', 'b.sh']);
  assert.deepEqual(fileWriteChainHooks(settingsWith('Edit, Write', 'a.sh')), ['a.sh']);
  assert.deepEqual(fileWriteChainHooks(settingsWith('Bash', 'a.sh')), []);
  assert.deepEqual(fileWriteChainHooks(settingsWith('NotebookEdit', 'a.sh')), []);
  assert.deepEqual(fileWriteChainHooks(settingsWith('(Edit|Write)', 'a.sh')), ['a.sh']);
  assert.deepEqual(fileWriteChainHooks(settingsWith('*', 'a.sh')), ['a.sh']);
  assert.deepEqual(fileWriteChainHooks(settingsWith('^(|B|Ba|Bas|[^B].*|B[^a].*|Ba[^s].*|Bas[^h].*|Bash.+)$', 'a.sh')), ['a.sh']);
  assert.deepEqual(fileWriteChainHooks(settingsWith('.*Bash.+|.+Bash.*|mcp__.*', 'a.sh')), []);
  assert.deepEqual(fileWriteChainHooks({ hooks: { PreToolUse: [{ hooks: [{ command: 'bash "$CLAUDE_PROJECT_DIR/scripts/hooks/a.sh"' }] }] } }), ['a.sh']);
  assert.deepEqual(
    fileWriteChainHooks({ hooks: { PreToolUse: [{ matcher: 'Bash|Edit', hooks: [{ command: 'sh "${CLAUDE_PLUGIN_ROOT}/hooks/run-node.sh" "${CLAUDE_PLUGIN_ROOT}/hooks/g.sh"' }] }] } }),
    ['plugin/run-node.sh', 'plugin/g.sh'],
  );
});

test('a hook with a conforming suite passes', () => {
  const f = pathFormsFindings({ chainHooks: ['g.sh'], readsPath: () => true, usesHelper: () => true, baseline: [] });
  assert.deepEqual(f, { unpaired: [], stale: [] });
});

test('a hook with no helper use fails and is named with the fix', () => {
  const f = pathFormsFindings({ chainHooks: ['g.sh', 'bash-only.sh'], readsPath: (h) => h === 'g.sh', usesHelper: () => false, baseline: [] });
  assert.deepEqual(f.unpaired, ['g.sh']);
  assert.equal(unpairedMessage(f.unpaired), 'g.sh: source scripts/hooks/lib/testlib-path-forms.sh in scripts/hooks/test-g.sh and assert the same verdict for every spelling');
  assert.equal(unpairedMessage(['plugin/g.sh']), 'plugin/g.sh: source scripts/hooks/lib/testlib-path-forms.sh in marketplace/plugins/himmel-ops/hooks/test-g.sh and assert the same verdict for every spelling');
});

test('a baselined hook passes, and a stale baseline row fails', () => {
  const none = () => false;
  assert.deepEqual(pathFormsFindings({ chainHooks: ['g.sh'], readsPath: () => true, usesHelper: none, baseline: ['g.sh'] }), { unpaired: [], stale: [] });
  assert.deepEqual(pathFormsFindings({ chainHooks: ['g.sh'], readsPath: () => true, usesHelper: () => true, baseline: ['g.sh'] }).stale, ['g.sh']);
  assert.deepEqual(pathFormsFindings({ chainHooks: [], readsPath: () => true, usesHelper: none, baseline: ['gone.sh'] }).stale, ['gone.sh']);
  assert.deepEqual(pathFormsFindings({ chainHooks: ['g.sh'], readsPath: () => false, usesHelper: none, baseline: ['g.sh'] }).stale, ['g.sh']);
});

test('only a suite that sources lib/testlib-path-forms.sh and calls path_forms counts as using the helper', () => {
  assert.equal(sourcesHelper('. "$HERE/lib/testlib-path-forms.sh"\npath_forms "$p" "$tmp"\n'), true);
  assert.equal(sourcesHelper('source "$HERE/lib/testlib-path-forms.sh"\nwhile read -r s; do :; done < <(path_forms "$p")\n'), true);
  assert.equal(sourcesHelper('. "$HERE/lib/testlib-path-forms.sh"\n'), false);
  assert.equal(sourcesHelper('. "$HERE/lib/testlib-path-forms.sh"\n# path_forms "$p" later\n'), false);
  assert.equal(sourcesHelper('# lib/testlib-path-forms.sh would help here\npath_forms "$p"\n'), false);
  assert.equal(sourcesHelper('. "$HERE/lib/testlib-path-forms.sh"\nforms=$(path_forms "$p" "$tmp")\n'), true);
  assert.equal(sourcesHelper('. "$HERE/lib/testlib-path-forms.sh"\necho "every path_forms spelling"\n'), false);
  assert.equal(sourcesHelper('echo hi\n'), false);
  assert.equal(sourcesHelper('. "$HERE/lib/testlib-path-forms.sh"\nforms=$( path_forms "$p" "$tmp")\n'), true);
  assert.equal(sourcesHelper('. "$HERE/lib/testlib-path-forms.sh"\nwhile read -r s; do :; done < <( path_forms "$p")\n'), true);
});
