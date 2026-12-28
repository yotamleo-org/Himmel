#!/usr/bin/env bash
# Promise: without this suite the replay corpus could copy a secret, land in a repository, print a real command or miss a loosened guard.
# shellcheck disable=SC2016
set -u

HERE="$(cd "$(dirname "$0")" && pwd)"
TOOL="$HERE/guard-replay.mjs"
command -v node >/dev/null 2>&1 || { echo "SKIP test-guard-replay: node not on PATH"; exit 0; }
TMP="$(. "$HERE/../lib/himmel-tmp.sh" && himmel_tmp_mkdir guard-replay-test)" || { echo "test-guard-replay: no scratch dir" >&2; exit 1; }
trap 'rm -rf "$TMP"' EXIT
PASS=0; FAIL=0
pass() { PASS=$((PASS + 1)); echo "PASS $1"; }
fail() { FAIL=$((FAIL + 1)); echo "FAIL $1"; }
check() { if eval "$2"; then pass "$1"; else fail "$1"; fi; }

unset HIMMEL_REPO CLAUDE_CONFIG_DIR RUN_HOOK_CHAIN_RUN_LOG RUN_HOOK_CHAIN_SKIP_LOG
export HOME="$TMP/home" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
REPO="$TMP/repo"; OUT="$TMP/corpus"; CLAUDE="$TMP/claude"
mkdir -p "$HOME" "$REPO/scripts/hooks" "$CLAUDE/projects/p"
cd "$REPO" || exit 1
git init -q -b main . && git config user.name made-up && git config user.email made-up@invalid
printf '%s\n' '#!/usr/bin/env bash' 'if grep -q forbidden-word; then echo refused >&2; exit 2; fi' 'exit 0' >scripts/hooks/word-guard.sh
git add -A && git commit -qm seed

FAKE_KEY="sk-ant-$(printf 'a%.0s' 1 2 3 4 5 6 7 8 9 0 1 2 3 4 5 6 7 8 9 0 1 2 3 4)"
FLAG_PAIR="someone:madeup$(printf pass)"
FLAG_PAIR="$FLAG_PAIR" FAKE_KEY="$FAKE_KEY" REPO="$REPO" CLAUDE="$CLAUDE" LOG="$TMP/hook-runs.jsonl" node -e '
const fs = require("node:fs");
const { REPO, CLAUDE, LOG, FAKE_KEY, FLAG_PAIR } = process.env;
const calls = [
  ["t1", "deny", "echo forbidden-word " + REPO + "/a", REPO],
  ["t2", "deny", "echo forbidden-word\necho " + FAKE_KEY, REPO],
  ["t3", "deny", "curl -u " + FLAG_PAIR + " https://example.invalid", REPO],
  ["t4", "allow", "ls made-up-dir", REPO + "/.claude/worktrees/gone"],
  ["t5", "allow", "echo " + FAKE_KEY, REPO],
  ["t6", "deny", null, REPO],
];
const row = (id, outcome) => JSON.stringify({ ts: "2026-12-20T10:00:00.000Z", v: 1, origin: "production", event: "PreToolUse", session: "s1", callId: id, tool: "Bash",
  members: [{ member: "word-guard.sh", occurrence: 1, outcome }] });
fs.writeFileSync(LOG, calls.map(([id, o]) => row(id, o)).join("\n") + "\n");
fs.writeFileSync(CLAUDE + "/projects/p/s1.jsonl", calls.filter((c) => c[2] !== null).map(([id, , command, cwd]) =>
  JSON.stringify({ type: "assistant", cwd, message: { content: [{ type: "tool_use", id, name: "Bash", input: { command } }] } })).join("\n") + "\n");
'
build() { node "$TOOL" build --repo "$REPO" --claude-dir "$CLAUDE" --log "$TMP/hook-runs.jsonl" --now 2026-12-21T00:00:00Z "$@"; }

SAID="$(build --out "$OUT" 2>&1)"; RC=$?
check "build exits 0" '[ "$RC" -eq 0 ]'
check "a row with a key or a flag password is not copied" 'grep -rqE "sk-ant-|madeuppass" "$OUT"; [ $? -eq 1 ]'
check "the left-out rows are counted" 'grep -q "refused calls 4: without transcript 1, left out for secrets 2" <<<"$SAID" && grep -q "allowed sample 1: left out for secrets 1" <<<"$SAID"'
check "the refused call is in its guard file with the checkout as a token" '[ "$(wc -l <"$OUT/word-guard.sh.jsonl")" -eq 1 ] && grep -q "forbidden-word @PRIMARY@/a" "$OUT/word-guard.sh.jsonl"'
check "a call from a removed worktree replays in a worktree" 'grep -q "\"cwd\":\"worktree\"" "$OUT/allowed.jsonl"'
check "the build prints no command" '! grep -qE "forbidden-word |made-up-dir|example.invalid" <<<"$SAID"'
check "only the owner reads the corpus" '[ -z "$(find "$OUT" -perm /077)" ]'

if command -v gitleaks >/dev/null 2>&1; then
    ODD="q7Zk2Xv9Lm4Pd8Rt1Wc6Hn3Bs5Jf0Gy"
    printf '%s\n' "{\"ts\":\"2026-12-20T10:00:00.000Z\",\"v\":1,\"origin\":\"production\",\"event\":\"PreToolUse\",\"session\":\"s2\",\"callId\":\"g1\",\"members\":[{\"member\":\"word-guard.sh\",\"outcome\":\"deny\"}]}" >"$TMP/leak-runs.jsonl"
    printf '%s\n' "{\"cwd\":\"$REPO\",\"message\":{\"content\":[{\"type\":\"tool_use\",\"id\":\"g1\",\"name\":\"Bash\",\"input\":{\"command\":\"oldtoken='$ODD'\"}}]}}" >"$CLAUDE/projects/p/s2.jsonl"
    SAID="$(node "$TOOL" build --repo "$REPO" --claude-dir "$CLAUDE" --log "$TMP/leak-runs.jsonl" --now 2026-12-21T00:00:00Z --out "$TMP/leak" 2>&1)"; RC=$?
    check "a value only gitleaks knows is not copied" '[ "$RC" -eq 0 ] && grep -q "left out for secrets 1" <<<"$SAID" && ! grep -rq "$ODD" "$TMP/leak"'
else
    echo "SKIP gitleaks row: gitleaks not on PATH"
fi

REPO="$REPO" CLAUDE="$CLAUDE" LOG="$TMP/shape-runs.jsonl" node -e '
const fs = require("node:fs");
const { REPO, CLAUDE, LOG } = process.env;
const W = "forbidden-word";
const bash = [
  "echo " + W + "\necho two",
  "cat <<EOF\n" + W + "\nEOF",
  "echo " + W + " | wc -l",
  "cd sub && echo " + W + "; true",
  "echo " + W + " > out.txt",
  "echo " + W + " $HOME $(pwd)",
  "for f in a b; do echo " + W + "; done",
  "ls \"" + W + "\" *.md",
  "LANG=C echo " + W,
  "python3 -c 1 " + W,
  "git status " + W,
  "echo " + W + " " + "x ".repeat(1100),
];
const calls = bash.map((command) => ["Bash", { command }, REPO]);
calls.push(["Bash", { command: "echo " + W + " " + REPO + "/.claude/worktrees/gone/a " + REPO + "/b" }, REPO + "/.claude/worktrees/gone"]);
calls.push(["Write", { file_path: REPO + "/made-up.txt", content: W + "\n" }, REPO]);
calls.push(["Edit", { file_path: REPO + "/made-up.txt", old_string: "a", new_string: W }, REPO]);
calls.push(["Read", { file_path: REPO + "/" + W }, REPO]);
calls.push(["Bash", { command: "cat ./" + W }, REPO + "/scripts/hooks"]);
fs.writeFileSync(LOG, calls.map((c, i) => JSON.stringify({ ts: "2026-12-20T10:00:00.000Z", v: 1, origin: "production", event: "PreToolUse", session: "s3", callId: "s" + i,
  members: [{ member: "word-guard.sh", outcome: "deny" }] })).join("\n") + "\n");
fs.writeFileSync(CLAUDE + "/projects/p/s3.jsonl", calls.map(([name, input, cwd], i) =>
  JSON.stringify({ cwd, message: { content: [{ type: "tool_use", id: "s" + i, name, input }] } })).join("\n") + "\n");
'
SHAPED="$TMP/shaped"
node "$TOOL" build --repo "$REPO" --claude-dir "$CLAUDE" --log "$TMP/shape-runs.jsonl" --now 2026-12-21T00:00:00Z --out "$SHAPED" >/dev/null 2>&1; RC=$?
check "a row of every shape is copied" '[ "$RC" -eq 0 ] && [ "$(wc -l <"$SHAPED/word-guard.sh.jsonl")" -eq 17 ]'
check "a call from a subdirectory keeps it" 'grep -q "\"subdir\":\"scripts/hooks\"" "$SHAPED/word-guard.sh.jsonl"'
SAID="$(node "$TOOL" shapes --repo "$REPO" --out "$SHAPED" 2>&1)"; RC=$?
MISSING=""
for shape in multi-line heredoc pipe chain redirect variable substitution loop cd-first glob quoted env-prefix inline-code git over-2000-chars names-primary names-worktree tool:Write tool:Edit tool:Read cwd:worktree cwd:subdirectory; do
    grep -qE "^  $shape"$'\t' <<<"$SAID" || MISSING="$MISSING $shape"
done
check "the shape counts name every class" '[ "$RC" -eq 0 ] && [ -z "$MISSING" ]'
check "the shape counts print no command and no path" '! grep -qE "forbidden-word|made-up|/" <<<"$SAID"'

SAID="$(node "$TOOL" weekly --repo "$REPO" --log "$TMP/shape-runs.jsonl" --now 2026-12-21T00:00:00Z 2>&1)"; RC=$?
check "the weekly table counts a guard against its ceiling and owner" '[ "$RC" -eq 0 ] && grep -qF "word-guard.sh"$'\''\t17\t17\t1000.0\t5\tchief\tOVER'\'' <<<"$SAID" && grep -q "1 guards are over their ceiling" <<<"$SAID"'
printf '%s\t%s\t%s\n' guard owner refusals_per_1000_runs '*' chief 5 word-guard.sh someone 1000 >"$TMP/ceilings.tsv"
SAID="$(node "$TOOL" weekly --repo "$REPO" --log "$TMP/shape-runs.jsonl" --now 2026-12-21T00:00:00Z --ceilings "$TMP/ceilings.tsv" 2>&1)"; RC=$?
check "a guard with its own ceiling is not warned about under it" '[ "$RC" -eq 0 ] && grep -q "someone" <<<"$SAID" && ! grep -q "OVER\|warning" <<<"$SAID"'

CADENCE="$HERE/guard-refusals-cadence.sh"
printf '%s\n' '#!/usr/bin/env bash' 'f="${0%/*}/tab"' 'case "$1" in -l) cat "$f" 2>/dev/null ;; *) cat "${1/#-/\/dev\/stdin}" >"$f" ;; esac' >"$TMP/crontab"
chmod +x "$TMP/crontab"
echo "0 1 * * * other-job" >"$TMP/tab"
export GUARDREF_CRONTAB="$TMP/crontab"
SAID="$(bash "$CADENCE" arm --dry-run 2>&1)"; RC=$?
check "a dry arm installs nothing" '[ "$RC" -eq 0 ] && grep -q "weekly --repo" <<<"$SAID" && ! grep -q GuardRefusals "$TMP/tab"'
SAID="$(bash "$CADENCE" arm 2>&1 && bash "$CADENCE" arm 2>&1 && bash "$CADENCE" status 2>&1)"; RC=$?
check "arming twice leaves one entry and the other job" '[ "$RC" -eq 0 ] && grep -q "^ARMED" <<<"$SAID" && [ "$(grep -c GuardRefusals "$TMP/tab")" -eq 1 ] && grep -q other-job "$TMP/tab"'
bash "$CADENCE" disarm >/dev/null 2>&1; RC=$?
check "disarm removes only its entry" '[ "$RC" -eq 0 ] && ! grep -q GuardRefusals "$TMP/tab" && grep -q other-job "$TMP/tab"'
unset GUARDREF_CRONTAB

build --out "$REPO/corpus" >/dev/null 2>&1; RC=$?
check "a corpus inside a checkout is refused" '[ "$RC" -eq 2 ] && [ ! -e "$REPO/corpus" ]'
ln -s "$REPO" "$TMP/link"
build --out "$TMP/link/corpus" >/dev/null 2>&1; RC=$?
check "a link into a checkout is refused" '[ "$RC" -eq 2 ] && [ ! -e "$REPO/corpus" ]'

mkdir -p "$TMP/other" && git -C "$TMP/other" init -q
build --out "$TMP/other/corpus" >/dev/null 2>&1; RC=$?
check "a corpus inside another checkout is refused" '[ "$RC" -eq 2 ] && [ ! -e "$TMP/other/corpus" ]'
echo untouched >"$TMP/victim"
ln -sf "$TMP/victim" "$OUT/allowed.jsonl"
build --out "$OUT" >/dev/null 2>&1; RC=$?
check "a link among the corpus files is replaced, not followed" '[ "$RC" -eq 0 ] && [ "$(cat "$TMP/victim")" = untouched ] && [ ! -L "$OUT/allowed.jsonl" ]'
mkdir "$TMP/bin"
printf '%s\n' '#!/bin/sh' 'cat >/dev/null' 'echo "[]"' 'exit 7' >"$TMP/bin/gitleaks"
chmod +x "$TMP/bin/gitleaks"
PATH="$TMP/bin:$PATH" build --out "$TMP/empty-report" >/dev/null 2>&1; RC=$?
check "a scanner that reports a find but names none stops the build" '[ "$RC" -eq 2 ] && [ ! -e "$TMP/empty-report" ]'

SAID="$(node "$TOOL" run --repo "$REPO" --out "$OUT" --base main 2>&1)"; RC=$?
check "no changed guard replays nothing" '[ "$RC" -eq 0 ] && grep -q "no guard changed" <<<"$SAID"'

git switch -qc loosen
printf '%s\n' '#!/usr/bin/env bash' 'exit 0' >scripts/hooks/word-guard.sh
git commit -qam loosen
if command -v bwrap >/dev/null 2>&1 || command -v sandbox-exec >/dev/null 2>&1; then
    SAID="$(node "$TOOL" run --repo "$REPO" --out "$OUT" --base main 2>&1)"; RC=$?
    check "a loosened guard is reported" '[ "$RC" -eq 1 ] && grep -q "REGRESSION idx=0 family=refused" <<<"$SAID"'
    check "the replay prints no command" '! grep -qE "forbidden-word |made-up-dir" <<<"$SAID"'
    check "the lot files are removed" '[ -z "$(find "$OUT" -name "lots*")" ]'
    mkdir "$OUT/lots" && echo keep >"$OUT/lots/mine"
    node "$TOOL" run --repo "$REPO" --out "$OUT" --base main >/dev/null 2>&1
    check "a folder that was there before survives a replay" '[ -f "$OUT/lots/mine" ]'
    SAID="$(node "$TOOL" run --repo "$REPO" --out "$SHAPED" --base main 2>&1)"; RC=$?
    check "every shape is replayed and reported as loosened" '[ "$RC" -eq 1 ] && [ "$(grep -c "REGRESSION idx=" <<<"$SAID")" -eq 17 ]'
else
    echo "SKIP replay rows: no sandbox on this host"
fi

[ "$FAIL" -eq 0 ] || printf 'last run exit %s:\n%s\n' "$RC" "$SAID"
echo "test-guard-replay: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
