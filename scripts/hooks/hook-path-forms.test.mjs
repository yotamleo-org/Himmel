// Every hook wired into a file-write chain (a .claude/settings.json PreToolUse matcher naming
// Edit or Write) whose source reads tool_input.file_path has a paired suite test-<name>.sh that
// sources lib/testlib-path-forms.sh, unless path-forms-baseline.txt lists it. The baseline may only
// shrink: a row whose suite now uses the helper, or whose hook is gone or no longer in a
// file-write chain, is an error. Why: a path guard written from the prose rules walked past a
// symlinked parent, ".." segments and a doubled slash in 6 of 9 trials; only a spelling-by-spelling
// assertion catches that. Run by check-hook-lib-suites.sh (pre-commit hook-lib-node-suites, and CI).
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { existsSync, readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const HERE = dirname(fileURLToPath(import.meta.url));

export const BASELINE_MAX = 11;

export function baselineRows(text) {
  return text.split('\n').map((l) => l.trim()).filter((l) => l && !l.startsWith('#'));
}

export function fileWriteChainHooks(settings) {
  const names = new Set();
  for (const entry of settings?.hooks?.PreToolUse ?? []) {
    if (!/\b(Edit|Write)\b/.test(String(entry.matcher ?? ''))) continue;
    for (const h of entry.hooks ?? []) {
      for (const m of String(h.command ?? '').matchAll(/scripts\/hooks\/([A-Za-z0-9._-]+\.sh)/g)) names.add(m[1]);
    }
  }
  return [...names];
}

export const readsFilePath = (source) => /tool_input\.file_path|\.file_path\b|\bfile_path\b/.test(source);

export const sourcesHelper = (suite) =>
  /^\s*(\.|source)\s+\S*lib\/testlib-path-forms\.sh/m.test(suite) && /(^[ \t]*|\$\(|<\(|\bif[ \t]+)path_forms[ \t]+\S/m.test(suite);

export function pathFormsFindings({ chainHooks, readsPath, usesHelper, baseline }) {
  const guards = chainHooks.filter(readsPath);
  const inBaseline = new Set(baseline);
  const unpaired = guards.filter((h) => !usesHelper(h) && !inBaseline.has(h));
  const stale = baseline.filter((h) => !guards.includes(h) || usesHelper(h));
  return { unpaired, stale };
}

export const unpairedMessage = (hooks) =>
  hooks.map((h) => `${h}: source scripts/hooks/lib/testlib-path-forms.sh in test-${h.replace(/\.sh$/, '')}.sh and assert the same verdict for every spelling`).join('\n');

const read = (p) => readFileSync(p, 'utf8');

function realFindings() {
  const settings = JSON.parse(read(join(HERE, '..', '..', '.claude', 'settings.json')));
  return pathFormsFindings({
    chainHooks: fileWriteChainHooks(settings),
    readsPath: (h) => existsSync(join(HERE, h)) && readsFilePath(read(join(HERE, h))),
    usesHelper: (h) => {
      const suite = join(HERE, `test-${h.replace(/\.sh$/, '')}.sh`);
      return existsSync(suite) && sourcesHelper(read(suite));
    },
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
  assert.ok(rows.length <= BASELINE_MAX, `path-forms-baseline.txt has ${rows.length} rows, more than ${BASELINE_MAX}: the baseline only shrinks, so use the helper in the new hook's suite instead of adding a row`);
  assert.equal(rows.length, BASELINE_MAX, `the baseline shrank: lower BASELINE_MAX to ${rows.length}`);
});

const settingsWith = (matcher, ...cmds) => ({
  hooks: { PreToolUse: [{ matcher, hooks: cmds.map((c) => ({ command: `bash "$CLAUDE_PROJECT_DIR/scripts/hooks/${c}"` })) }] },
});

test('only PreToolUse matchers naming Edit or Write are file-write chains', () => {
  assert.deepEqual(fileWriteChainHooks(settingsWith('Edit|Write|MultiEdit', 'a.sh', 'b.sh')), ['a.sh', 'b.sh']);
  assert.deepEqual(fileWriteChainHooks(settingsWith('Bash', 'a.sh')), []);
  assert.deepEqual(fileWriteChainHooks(settingsWith('NotebookEdit', 'a.sh')), []);
  assert.deepEqual(fileWriteChainHooks(settingsWith('(Edit|Write)', 'a.sh')), ['a.sh']);
});

test('a hook with a conforming suite passes', () => {
  const f = pathFormsFindings({ chainHooks: ['g.sh'], readsPath: () => true, usesHelper: () => true, baseline: [] });
  assert.deepEqual(f, { unpaired: [], stale: [] });
});

test('a hook with no helper use fails and is named with the fix', () => {
  const f = pathFormsFindings({ chainHooks: ['g.sh', 'bash-only.sh'], readsPath: (h) => h === 'g.sh', usesHelper: () => false, baseline: [] });
  assert.deepEqual(f.unpaired, ['g.sh']);
  assert.equal(unpairedMessage(f.unpaired), 'g.sh: source scripts/hooks/lib/testlib-path-forms.sh in test-g.sh and assert the same verdict for every spelling');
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
});
