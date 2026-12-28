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
mkdir -p scripts/lib
echo banned-term >scripts/lib/word
printf '%s\n' '#!/usr/bin/env bash' 'if grep -qF "$(cat "${0%/*}/../lib/word")"; then exit 2; fi' 'exit 0' >scripts/hooks/list-guard.sh
printf '%s\n' '#!/usr/bin/env bash' 'if [ "${PWD##*/}" = hooks ]; then exit 2; fi' 'exit 0' >scripts/hooks/dir-guard.sh
git add -A && git commit -qm seed

FAKE_KEY="sk-ant-$(printf 'a%.0s' 1 2 3 4 5 6 7 8 9 0 1 2 3 4 5 6 7 8 9 0 1 2 3 4)"
FLAG_PAIR="someone:madeup$(printf pass)"
FLAG_PAIR="$FLAG_PAIR" FAKE_KEY="$FAKE_KEY" SPACED_PAIR="some user:madeup$(printf pass)" REPO="$REPO" CLAUDE="$CLAUDE" LOG="$TMP/hook-runs.jsonl" node -e '
const fs = require("node:fs");
const { REPO, CLAUDE, LOG, FAKE_KEY, FLAG_PAIR, SPACED_PAIR } = process.env;
const calls = [
  ["t1", "deny", "echo forbidden-word " + REPO + "/a", REPO],
  ["t2", "deny", "echo forbidden-word\necho " + FAKE_KEY, REPO],
  ["t3", "deny", "curl -u " + FLAG_PAIR + " https://example.invalid", REPO],
  ["t4", "allow", "ls made-up-dir", REPO + "/.claude/worktrees/gone"],
  ["t5", "allow", "echo " + FAKE_KEY, REPO],
  ["t6", "deny", null, REPO],
  ["t7", "deny", "echo plain-call", REPO + "/" + FAKE_KEY],
  ["t8", "allow", "ls elsewhere-dir", REPO + "-elsewhere"],
  ["t9", "deny", "curl -u \"" + SPACED_PAIR + "\" https://example.invalid", REPO],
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
check "the left-out rows are counted" 'grep -q "refused calls 6: without transcript 1, left out for secrets 4" <<<"$SAID" && grep -q "allowed sample 2: left out for secrets 1" <<<"$SAID"'
check "the refused call is in its guard file with the checkout as a token" '[ "$(wc -l <"$OUT/word-guard.sh.jsonl")" -eq 1 ] && grep -q "forbidden-word @PRIMARY@/a" "$OUT/word-guard.sh.jsonl"'
check "a call from a removed worktree replays in a worktree" 'grep -q "\"cwd\":\"worktree\"" "$OUT/allowed.jsonl"'
check "a call from outside the checkouts is counted" 'grep -q "replayed from the primary root): 1$" <<<"$SAID"'
check "the build prints no command" '! grep -qE "forbidden-word |made-up-dir|example.invalid" <<<"$SAID"'
check "only the owner reads the corpus" '[ -z "$(find "$OUT" \( -perm -g+r -o -perm -g+w -o -perm -g+x -o -perm -o+r -o -perm -o+w -o -perm -o+x \))" ]'

if command -v gitleaks >/dev/null 2>&1; then
    ODD="$(printf 'q%sZ' 7k2Xv9 Lm4Pd8 Rt1Wc6 Hn3Bs5 Jf0Gy)"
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

row_at() { printf '{"ts":"%s","origin":"production","event":"PreToolUse","session":"w","callId":"w","members":[{"member":"word-guard.sh","outcome":"%s"}]}\n' "$1" "$2"; }
{ row_at 2026-12-14T01:00:00.000Z deny; row_at 2026-12-13T23:00:00.000Z deny; row_at 2026-12-20T00:00:00.000Z allow | sed 's/word-guard/quiet-guard/'; } >"$TMP/window-runs.jsonl"
SAID="$(node "$TOOL" weekly --repo "$REPO" --log "$TMP/window-runs.jsonl" --now 2026-12-21T00:00:00Z 2>&1)"; RC=$?
check "a row 167 hours old counts and one 169 hours old does not" '[ "$RC" -eq 0 ] && grep -qF "word-guard.sh"$'\''\t1\t1\t'\'' <<<"$SAID"'
check "a guard with no refusal is listed" 'grep -qF "quiet-guard.sh"$'\''\t0\t1\t0.0\t'\'' <<<"$SAID"'
printf '%s\t%s\t%s\n' guard owner refusals_per_1000_runs '*' chief '' >"$TMP/empty-ceiling.tsv"
node "$TOOL" weekly --repo "$REPO" --log "$TMP/window-runs.jsonl" --ceilings "$TMP/empty-ceiling.tsv" >/dev/null 2>&1; RC=$?
check "an empty ceiling is refused" '[ "$RC" -eq 2 ]'

CADENCE="$HERE/guard-refusals-cadence.sh"
printf '%s\n' '#!/usr/bin/env bash' 'f="${0%/*}/tab"' 'case "$1" in -l) cat "$f" 2>/dev/null ;; *) cat "${1/#-/\/dev\/stdin}" >"$f" ;; esac' >"$TMP/crontab"
chmod +x "$TMP/crontab"
echo "0 1 * * * other-job" >"$TMP/tab"
export GUARDREF_CRONTAB="$TMP/crontab"
SAID="$(bash "$CADENCE" arm --dry-run 2>&1)"; RC=$?
check "a dry arm installs nothing" '[ "$RC" -eq 0 ] && grep -q "weekly --repo" <<<"$SAID" && ! grep -q GuardRefusals "$TMP/tab"'
HOME="$TMP/do\$llar" bash "$CADENCE" arm --dry-run >/dev/null 2>&1; RC=$?
check "a path the shell of cron would expand is refused" '[ "$RC" -eq 1 ]'
SAID="$(RUN_HOOK_CHAIN_RUN_LOG="$TMP/other-runs.jsonl" bash "$CADENCE" arm --dry-run 2>&1)"; RC=$?
check "the run log override goes into the entry" '[ "$RC" -eq 0 ] && grep -qF "RUN_HOOK_CHAIN_RUN_LOG=\"$TMP/other-runs.jsonl\"" <<<"$SAID"'
mkdir -p "$TMP/noask/eval" "$TMP/noask/lib" && cp "$CADENCE" "$TMP/noask/eval/" && cp "$HERE/../lib/crontab-locked-rmw.sh" "$HERE/../lib/prim.sh" "$TMP/noask/lib/"
echo "0 8 * * 1 made-up # HIMMEL-GuardRefusals" >>"$TMP/tab"
bash "$TMP/noask/eval/guard-refusals-cadence.sh" disarm >/dev/null 2>&1; RC=$?
check "without test-run-guard the crontab is left alone" '[ "$RC" -eq 2 ] && grep -q GuardRefusals "$TMP/tab"'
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
mkdir -p "$TMP/broken/.git"
build --out "$TMP/broken/corpus" >/dev/null 2>&1; RC=$?
check "a folder under a .git that git does not accept is refused" '[ "$RC" -eq 2 ] && [ ! -e "$TMP/broken/corpus" ]'
mkdir "$TMP/shared" && echo untouched >"$TMP/shared/allowed.jsonl"
SAID="$(build --out "$TMP/shared" 2>&1)"; RC=$?
check "an --out folder that already exists stops the build untouched" '[ "$RC" -eq 2 ] && grep -q "already exists" <<<"$SAID" && [ "$(cat "$TMP/shared/allowed.jsonl")" = untouched ] && [ "$(find "$TMP/shared" -type f | wc -l)" -eq 1 ]'
mkdir -p "$TMP/fresh" && ln -s "$TMP" "$TMP/fresh/way-out"
SAID="$(python3 -I -B -c 'import importlib.machinery as m, importlib.util as u, sys
loader = m.SourceFileLoader("gcd", sys.argv[1]); mod = u.module_from_spec(u.spec_from_loader("gcd", loader)); loader.exec_module(mod)
print(mod._stays_inside(sys.argv[2], "way-out/x"), mod._stays_inside(sys.argv[2], "deep/er"))' "$HERE/guard-corpus/diff" "$TMP/fresh" 2>&1)"; RC=$?
check "a replay path that leaves its fresh folder through a link is not replayable" '[ "$SAID" = "False True" ]'
mkdir "$TMP/bin"
printf '%s\n' '#!/bin/sh' 'cat >/dev/null' 'echo "[]"' 'exit 7' >"$TMP/bin/gitleaks"
chmod +x "$TMP/bin/gitleaks"
PATH="$TMP/bin:$PATH" build --out "$TMP/empty-report" >/dev/null 2>&1; RC=$?
check "a scanner that reports a find but names none stops the build" '[ "$RC" -eq 2 ] && [ ! -e "$TMP/empty-report" ]'

SAID="$(node "$TOOL" run --repo "$REPO" --out "$OUT" --base main 2>&1)"; RC=$?
check "no changed guard replays nothing" '[ "$RC" -eq 0 ] && grep -q "no guard changed" <<<"$SAID"'

one_row() {
    printf '{"ts":"2026-12-20T10:00:00.000Z","origin":"production","event":"PreToolUse","session":"%s","callId":"%s","members":[{"member":"%s","outcome":"deny"}]}\n' "$1" "$1" "$2" >"$TMP/$1-runs.jsonl"
    printf '{"cwd":"%s","message":{"content":[{"type":"tool_use","id":"%s","name":"Bash","input":{"command":"%s"}}]}}\n' "$3" "$1" "$4" >"$CLAUDE/projects/p/$1.jsonl"
    node "$TOOL" build --repo "$REPO" --claude-dir "$CLAUDE" --log "$TMP/$1-runs.jsonl" --now 2026-12-21T00:00:00Z --out "$TMP/$1" >/dev/null 2>&1
}
one_row listed list-guard.sh "$REPO" "echo banned-term"
one_row dirred dir-guard.sh "$REPO/scripts/hooks" "echo made-up"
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
    SAID="$(node "$TOOL" run --repo "$REPO" --out "$OUT" --base main --guard list-guard.sh 2>&1)"; RC=$?
    check "a guard without refused rows is inconclusive" '[ "$RC" -eq 3 ] && grep -q "list-guard.sh: no refused rows" <<<"$SAID"'
    git switch -q main && git switch -qc shared-lib
    echo other-term >scripts/lib/word
    git commit -qam shared-lib
    SAID="$(node "$TOOL" run --repo "$REPO" --out "$TMP/listed" --base main 2>&1)"; RC=$?
    check "a loosened shared library replays every guard in the corpus" '[ "$RC" -eq 1 ] && grep -q "REGRESSION idx=0 family=refused" <<<"$SAID"'
    git switch -q main && git switch -qc subdir
    printf '%s\n' '#!/usr/bin/env bash' 'exit 0' >scripts/hooks/dir-guard.sh
    git commit -qam subdir
    SAID="$(node "$TOOL" run --repo "$REPO" --out "$TMP/dirred" --base main 2>&1)"; RC=$?
    check "a call from a subdirectory is replayed there" '[ "$RC" -eq 1 ] && grep -q "REGRESSION idx=0 family=refused" <<<"$SAID"'
else
    echo "SKIP replay rows: no sandbox on this host"
fi

[ "$FAIL" -eq 0 ] || printf 'last run exit %s:\n%s\n' "$RC" "$SAID"
echo "test-guard-replay: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
