#!/usr/bin/env bash
# Every hook list Codex loads from this repository stays free of three kinds of
# entry; a list that is missing or cannot be read fails the suite.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)" || exit 1
command -v node >/dev/null 2>&1 || { echo "FAIL - node is missing"; exit 1; }

pass=0; fail=0
ok()  { pass=$((pass+1)); printf '  ok   %s\n' "$1"; }
bad() { fail=$((fail+1)); printf '  FAIL %s\n' "$1"; }

. "$ROOT/scripts/lib/prim.sh" || exit 1
T="$(tmpdir)" || exit 1
trap 'rm -rf "$T"' EXIT

cat > "$T/lists.js" <<'JS'
const fs = require('fs'), path = require('path');
const root = process.argv[2];
const PLUGIN_SET = 'scripts/codex/himmel-plugin-set.conf';
const ADAPTER = '.codex/codex-hook-adapter.sh';
const PLUGINS_WITHOUT_LIST = new Set(['handover', 'luna-correlate']);
const TOML = ['.codex/config.toml', 'scripts/codex/codex-requirements.toml'];
const TOML_HOOK_LIST = /^[ \t]*(\[+[ \t]*hooks\b|hooks[ \t]*=[ \t]*[{[]|hooks\.)/m;

const problems = [];
const text = (rel) => {
  try { return fs.readFileSync(path.join(root, rel), 'utf8'); }
  catch { problems.push(`UNREADABLE ${rel}: missing or not readable`); return null; }
};

const plugins = new Set(['himmel-ops', 'himmel-guard']);
const set = text(PLUGIN_SET);
if (set !== null)
  for (const key of ['default', 'all-extra']) {
    const row = new RegExp(`^${key}:[ \\t]*(\\S.*)$`, 'm').exec(set);
    if (row) row[1].trim().split(/\s+/).forEach((p) => plugins.add(p));
    else problems.push(`UNREADABLE ${PLUGIN_SET}: no ${key} row`);
  }

const lists = ['.codex/hooks.json'];
for (const p of plugins) {
  const dir = `marketplace/plugins/${p}`;
  const list = `${dir}/hooks/hooks.json`;
  if (!PLUGINS_WITHOUT_LIST.has(p) || fs.existsSync(path.join(root, list))) lists.push(list);
  const manifest = text(`${dir}/.claude-plugin/plugin.json`);
  if (manifest === null) continue;
  try {
    if ('hooks' in JSON.parse(manifest)) problems.push(`UNREADABLE ${dir}: its plugin.json names hooks of its own, which this suite does not read`);
  } catch { problems.push(`UNREADABLE ${dir}: its plugin.json is not JSON`); }
}
for (const rel of TOML)
  if (fs.existsSync(path.join(root, rel)) && TOML_HOOK_LIST.test(text(rel) ?? ''))
    problems.push(`UNREADABLE ${rel}: it holds a hook list, which this suite does not read`);

const entries = [];
for (const list of lists) {
  const raw = text(list);
  if (raw === null) continue;
  try {
    const events = JSON.parse(raw).hooks;
    if (typeof events !== 'object' || events === null || Array.isArray(events)) throw new Error('no hooks object');
    for (const [event, blocks] of Object.entries(events)) {
      if (/^permission_?request$/i.test(event))
        problems.push(`PERMISSION-ENTRY ${list}: an entry for ${event} waits for the recorded run with a real Codex`);
      for (const block of blocks)
        for (const hook of block.hooks) entries.push({ list, words: String(hook.command ?? '').split(/[\s'"]+/) });
    }
  } catch (e) { problems.push(`UNREADABLE ${list}: ${e.message}`); }
}

const adapter = text(ADAPTER);
const row = adapter === null ? null : /^[ \t]*((?:\*:[\w.-]+\.sh\|?)+)\)[ \t]*;;/m.exec(adapter);
const alone = row ? row[1].split('|').map((s) => s.slice(2)) : [];
if (adapter !== null && !row) problems.push(`UNREADABLE ${ADAPTER}: the checks that run alone are not found`);
for (const { list, words } of entries)
  for (const chain of words.map((w) => w.split('+').map((s) => s.split('/').pop()))) {
    const name = chain.length > 1 && chain.find((s) => alone.includes(s));
    if (name) problems.push(`NOT-ALONE ${list}: ${name} has to be the only check of its entry`);
  }

for (const { list, words } of entries)
  if (words.includes('--permission-request') && words.includes('--lifecycle'))
    problems.push(`BOTH-FLAGS ${list}: --permission-request and --lifecycle exclude each other in one entry`);

if (problems.length) { console.log(problems.join('\n')); process.exit(1); }
console.log(`${lists.length} lists, ${entries.length} entries, alone: ${alone.join(' ')}`);
JS

cat > "$T/copy.js" <<'JS'
const fs = require('fs'), path = require('path');
const [root, copy, edit] = process.argv.slice(2);
const take = (rel) => {
  if (!fs.existsSync(path.join(root, rel))) return;
  fs.mkdirSync(path.dirname(path.join(copy, rel)), { recursive: true });
  fs.copyFileSync(path.join(root, rel), path.join(copy, rel));
};
['.codex/hooks.json', '.codex/codex-hook-adapter.sh', '.codex/config.toml', 'scripts/codex/himmel-plugin-set.conf', 'scripts/codex/codex-requirements.toml'].forEach(take);
for (const p of fs.readdirSync(path.join(root, 'marketplace/plugins')))
  ['hooks/hooks.json', '.claude-plugin/plugin.json'].forEach((f) => take(`marketplace/plugins/${p}/${f}`));
const at = (rel) => path.join(copy, rel);
const list = (p) => (p === 'project' ? '.codex/hooks.json' : `marketplace/plugins/${p}/hooks/hooks.json`);
const change = (rel, fn) => {
  const doc = JSON.parse(fs.readFileSync(at(rel), 'utf8'));
  fn(doc);
  fs.writeFileSync(at(rel), JSON.stringify(doc));
};
const add = (p, event, command) =>
  change(list(p), (doc) => { (doc.hooks[event] ??= []).push({ hooks: [{ type: 'command', command }] }); });
new Function('fs', 'at', 'list', 'change', 'add', edit)(fs, at, list, change, add);
JS

echo "== hook lists Codex loads =="

if out="$(node "$T/lists.js" "$ROOT")"; then ok "today's lists: $out"
else bad "today's lists: $out"; fi

only_problem_in_copy() {
  local kind="$1" label="$2" edit="$3" out rc
  rm -rf "$T/copy"
  node "$T/copy.js" "$ROOT" "$T/copy" "$edit" || { bad "$label: the copy could not be made"; return; }
  out="$(node "$T/lists.js" "$T/copy")"; rc=$?
  case "$kind:$rc:$out" in
    *$'\n'*) bad "$label (rc=$rc, more than one problem: $out)" ;;
    none:0:*|"$kind:1:$kind "*) ok "$label" ;;
    *) bad "$label (rc=$rc, $out)" ;;
  esac
}

only_problem_in_copy none "an unchanged copy passes" ''
for p in project himmel-ops himmel-guard obsidian-triage lean-skills; do
  only_problem_in_copy PERMISSION-ENTRY "a permission request in the list of $p is refused" "add('$p', 'PermissionRequest', 'true')"
  only_problem_in_copy UNREADABLE "a missing list of $p is refused" "fs.rmSync(at(list('$p')))"
done
only_problem_in_copy UNREADABLE "a list that is not JSON is refused" "fs.writeFileSync(at(list('himmel-ops')), '{')"
only_problem_in_copy UNREADABLE "a list without a hooks object is refused" "fs.writeFileSync(at(list('himmel-ops')), '{}')"
only_problem_in_copy UNREADABLE "a missing plugin set is refused" "fs.rmSync(at('scripts/codex/himmel-plugin-set.conf'))"
only_problem_in_copy UNREADABLE "a hook list named in a plugin's manifest is refused" "change('marketplace/plugins/himmel-ops/.claude-plugin/plugin.json', (doc) => { doc.hooks = './more.json'; })"
only_problem_in_copy UNREADABLE "a hook list in the project's config.toml is refused" "fs.writeFileSync(at('.codex/config.toml'), '[[hooks.PermissionRequest]]')"

for name in auto-arm-on-cap.sh guard-worker-context-handoff.sh; do
  only_problem_in_copy none "$name alone in an entry passes" "add('project', 'PreToolUse', 'run-hook.sh --sandbox $name')"
  only_problem_in_copy NOT-ALONE "$name before another check is refused" "add('project', 'PreToolUse', 'run-hook.sh --sandbox $name+block-read-secrets.sh')"
  only_problem_in_copy NOT-ALONE "$name after another check is refused" "add('himmel-ops', 'PreToolUse', 'run-hook.sh --sandbox block-read-secrets.sh+$name')"
done

only_problem_in_copy none "--permission-request without --lifecycle passes" "add('project', 'PreToolUse', 'run-hook.sh --permission-request a.sh')"
only_problem_in_copy BOTH-FLAGS "--permission-request with --lifecycle is refused" "add('project', 'PreToolUse', 'run-hook.sh --lifecycle --sandbox --permission-request a.sh')"

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
