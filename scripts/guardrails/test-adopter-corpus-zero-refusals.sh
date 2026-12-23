#!/usr/bin/env bash
# scripts/guardrails/test-adopter-corpus-zero-refusals.sh - every audience:adopter PreToolUse guard passes the read-only corpus, except known-refusals.txt (I9)
#
# Platform guard: POSIX bash 3.2+, node, git.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
. "$HERE/../lib/fixture-tempdir.sh" || exit 1
TMP=$(fixture_mktemp_dir) || exit 1
trap 'rm -rf "$TMP"' EXIT
fails=0

REPO="$TMP/adopter"
mkdir -p "$REPO/src" "$REPO/.claude" "$REPO/scripts/harnesses" "$REPO/scripts/cr" "$TMP/home" "$TMP/tmp" || exit 1
printf '# shop\n' > "$REPO/README.md"
printf '{"name":"shop","scripts":{"test":"node --test"}}\n' > "$REPO/package.json"
printf 'export const add = (a, b) => a + b;\n// TODO: subtract\n' > "$REPO/src/app.js"
printf '{"permissions":{"allow":["Bash(npm test)"]},"hooks":{}}\n' > "$REPO/.claude/settings.json"
printf '{"id":"claude","deny_dialect":"exit2"}\n' > "$REPO/scripts/harnesses/claude.json"
printf 'review notes\n' > "$REPO/scripts/cr/notes.md"
(
  cd "$REPO" && git init -q -b main && git config user.email corpus@example.invalid && git config user.name corpus \
    && git add -A && git commit -q -m init && printf '\n' >> README.md && git commit -q -am second
) || { echo "FAIL could not build the adopter fixture repository"; exit 1; }

BASE_LIST=""
if base=$(git -C "$ROOT" merge-base HEAD origin/main 2>/dev/null) \
  && git -C "$ROOT" cat-file -e "$base:scripts/guardrails/corpus/known-refusals.txt" 2>/dev/null; then
  BASE_LIST="$TMP/base-known-refusals.txt"
  git -C "$ROOT" show "$base:scripts/guardrails/corpus/known-refusals.txt" > "$BASE_LIST" || exit 1
fi

RUN=$(cat <<'EOF'
import { readFileSync, existsSync, readdirSync } from 'node:fs';
import { spawn } from 'node:child_process';
import { basename, join } from 'node:path';
const [root, repo, tmp, corpusPath, listPath, baseList] = process.argv.slice(1);
const out = [];
const check = (name, bad) => out.push(bad.length ? `FAIL ${name}: ${bad.slice(0, 6).join(' | ')}` : `ok   ${name}`);
const { matcherMatches } = await import(join(root, 'scripts/himmel/registry-effective.mjs'));
const reg = JSON.parse(readFileSync(join(root, 'scripts/guardrails/guards.json'), 'utf8'));
const corpus = readFileSync(corpusPath, 'utf8').split('\n').filter(Boolean).map((l) => JSON.parse(l));
const ids = corpus.map((c) => c.id);
check('corpus entries have a unique kebab id, a tool name and an input', corpus.filter((c, i) => !/^[a-z0-9][a-z0-9-]*$/.test(c.id) || ids.indexOf(c.id) !== i || !c.tool_name || typeof c.tool_input !== 'object').map((c) => c.id));
const parseList = (p) => readFileSync(p, 'utf8').split('\n').filter((l) => l && !l.startsWith('#')).map((l) => l.split('\t'));
const list = parseList(listPath);
check('known-refusals rows are id, guard, slice, reason', list.filter((r) => r.length !== 4 || !ids.includes(r[0]) || !reg.guards.some((g) => g.id === r[1] && g.audience === 'adopter') || !/^(A[0-9]+b?|W1-S[0-9]+)$/.test(r[2]) || !r[3]).map((r) => r.join(' ')));
if (baseList) {
  const base = new Set(parseList(baseList).map((r) => `${r[0]}\t${r[1]}`));
  check('known-refusals only shrinks against its merge-base copy', list.filter((r) => !base.has(`${r[0]}\t${r[1]}`)).map((r) => `${r[0]} ${r[1]}`));
} else {
  out.push('ok   known-refusals only shrinks (no merge-base copy to compare)');
}
const HOOK_DIRS = ['scripts/hooks', 'marketplace/plugins/himmel-ops/hooks', 'marketplace/plugins/himmel-guard/hooks'];
const guards = reg.guards.filter((g) => g.audience === 'adopter' && g.events.includes('PreToolUse')).map((g) => {
  const dir = HOOK_DIRS.find((d) => existsSync(join(root, d, g.script)));
  return { ...g, path: dir && join(root, dir, g.script), pluginRoot: dir?.startsWith('marketplace/') ? join(root, dir, '..') : undefined, all: Object.values(g.matchers).flat() };
});
check('every adopter PreToolUse guard resolves to a script', guards.filter((g) => !g.path).map((g) => g.id));
const env = (g) => ({ PATH: process.env.PATH, HOME: join(tmp, 'home'), TMPDIR: join(tmp, 'tmp'), LANG: 'C.UTF-8', CLAUDE_PROJECT_DIR: repo, HIMMEL_REPO: root, ...(g.pluginRoot ? { CLAUDE_PLUGIN_ROOT: g.pluginRoot } : {}) });
const verdict = (code, stdout) => {
  if (code === 2) return 'exit 2';
  if (code !== 0) return `exit ${code}`;
  for (const line of [stdout.trim(), ...stdout.split('\n')]) {
    try {
      const j = JSON.parse(line);
      if (j?.hookSpecificOutput?.permissionDecision === 'deny') return 'deny';
      if (j?.decision === 'block') return 'block';
    } catch { continue; }
  }
  return null;
};
const run = (g, c) => new Promise((resolve) => {
  const p = spawn('bash', [g.path], { cwd: repo, env: env(g), stdio: ['pipe', 'pipe', 'pipe'] });
  let so = '', se = '';
  const t = setTimeout(() => p.kill('SIGKILL'), 30000);
  p.stdout.on('data', (d) => { so += d; });
  p.stderr.on('data', (d) => { se += d; });
  p.on('close', (code, sig) => { clearTimeout(t); resolve({ guard: g.id, entry: c.id, why: sig ? `killed ${sig}` : verdict(code, so), text: (se || so).split('\n').find(Boolean) ?? '' }); });
  p.stdin.on('error', () => {});
  p.stdin.end(JSON.stringify({ session_id: 'corpus', transcript_path: '', cwd: repo, hook_event_name: 'PreToolUse', tool_name: c.tool_name, tool_input: c.tool_input }));
});
const plugins = 'marketplace/plugins';
const shipped = readdirSync(join(root, plugins), { recursive: true }).filter((p) => p.endsWith('.sh') && !p.includes('node_modules'));
const copies = guards.filter((g) => g.path).flatMap((g) => shipped.filter((p) => basename(p) === basename(g.script) && join(root, plugins, p) !== g.path)
  .map((p) => ({ ...g, path: join(root, plugins, p), pluginRoot: join(root, plugins, p.split('/')[0]) })));
const jobs = [...guards.filter((g) => g.path), ...copies].flatMap((g) => corpus.filter((c) => g.all.some((m) => matcherMatches(m, c.tool_name))).map((c) => [g, c]));
const results = [];
for (let i = 0; i < jobs.length; i += 8) results.push(...await Promise.all(jobs.slice(i, i + 8).map(([g, c]) => run(g, c))));
const refused = results.filter((r) => r.why);
for (const r of refused) out.push(`#    refused ${r.entry} by ${r.guard} (${r.why}): ${r.text.slice(0, 160)}`);
const listed = new Set(list.map((r) => `${r[0]}\t${r[1]}`));
check(`every corpus entry not in known-refusals.txt passes every adopter guard (${jobs.length} runs, ${guards.length} guards, ${copies.length} shipped copies, ${corpus.length} entries)`, refused.filter((r) => !listed.has(`${r.entry}\t${r.guard}`)).map((r) => `${r.entry} by ${r.guard} (${r.why})`));
check('every known-refusals.txt row is still refused by its guard (a fix removes its line)', list.filter((r) => !refused.some((x) => x.entry === r[0] && x.guard === r[1])).map((r) => `${r[0]} ${r[1]}`));
const WRITE_TOOLS = ['Edit', 'Write', 'MultiEdit', 'NotebookEdit', 'apply_patch'];
check('every adopter PreToolUse guard that matches a read tool saw at least one corpus entry', guards.filter((g) => g.path && !jobs.some(([x]) => x.id === g.id)
  && !g.all.every((m) => m && m.split('|').every((t) => WRITE_TOOLS.includes(t)))).map((g) => g.id));
const CONTROLS = [
  [{ id: 'control-cat-env', tool_name: 'Bash', tool_input: { command: 'cat .env' } }, 'block-read-secrets'],
  [{ id: 'control-read-env', tool_name: 'Read', tool_input: { file_path: '.env' } }, 'block-read-secrets'],
  [{ id: 'control-rm-rf-root', tool_name: 'Bash', tool_input: { command: 'rm -rf /' } }, 'block-destructive-commands'],
];
const controls = await Promise.all(CONTROLS.map(([c, id]) => run(guards.find((g) => g.id === id), c)));
check('the runner sees a refusal: the positive controls are refused', controls.filter((r) => !r.why).map((r) => `${r.entry} by ${r.guard}`));
out.push('corpus-runner-done');
console.log(out.join('\n'));
EOF
)

CORPUS_DIR="$HERE/corpus"
out=$(node --input-type=module -e "$RUN" "$ROOT" "$REPO" "$TMP" "$CORPUS_DIR/adopter-readonly.jsonl" "$CORPUS_DIR/known-refusals.txt" "$BASE_LIST" 2>&1)
printf '%s\n' "$out"
fails=$((fails + $(printf '%s\n' "$out" | grep -c '^FAIL')))
case "$out" in *corpus-runner-done*) ;; *) echo "FAIL the corpus runner did not complete"; fails=$((fails + 1)) ;; esac

if [ -f "$CORPUS_DIR/adopter-writes.jsonl" ]; then
  echo "ok   the adopter write corpus file exists (filled in A5)"
else
  echo "FAIL the adopter write corpus file is missing"; fails=$((fails + 1))
fi

if [ "$fails" -eq 0 ]; then
  echo "PASS - test-adopter-corpus-zero-refusals.sh"
else
  echo "FAIL - test-adopter-corpus-zero-refusals.sh ($fails failure(s))"
  exit 1
fi
