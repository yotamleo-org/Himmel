#!/usr/bin/env bash
# test-wizard-commit-rules.sh: hermetic tests for the install wording and the Commit rules step.

set -uo pipefail

repo_root=$(git rev-parse --show-toplevel)
. "$repo_root/scripts/himmelctl/test/_hermetic-home.sh"
wizard="$repo_root/scripts/himmelctl/bin.js"
[ -f "$wizard" ] || { echo "FAIL: $wizard not found" >&2; exit 1; }
command -v node >/dev/null 2>&1 || { echo "FAIL: node required" >&2; exit 1; }

fail() { echo "FAIL: $1" >&2; exit 1; }
grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

node_bin=$(command -v node)
export HIMMELCTL_BASH=bash
# shellcheck source=../../lib/hermetic-path.sh
# shellcheck disable=SC1091
. "$repo_root/scripts/lib/hermetic-path.sh"

work=$(mktemp -d "${TMPDIR:-/tmp}/wizard-commit-rules.XXXXXX") || fail "mktemp -d failed"
work=$(cd "$work" && pwd -P) || fail "the work folder is gone"
trap 'rm -rf "$work"' EXIT
cwd="$work/cwd"; mkdir -p "$cwd"; cd "$cwd" || exit 1
HIMMELCTL_BIN_DIR="$work/isolated-bin"
export HIMMELCTL_BIN_DIR

stub="$work/stub"; mkdir -p "$stub"
link_hermetic_tool bash "$stub"; link_hermetic_tool jq "$stub"; link_hermetic_tool python3 "$stub"; link_hermetic_tool npm "$stub"
tpath="$stub:$(scrub_path "$PATH" graphify)"

fixture="$work/fixture"; mkdir -p "$fixture/scripts"
printf '#!/usr/bin/env bash\nexit 0\n' > "$fixture/scripts/adopt.sh"
cp "$fixture/scripts/adopt.sh" "$fixture/scripts/setup.sh"
chmod +x "$fixture/scripts/adopt.sh" "$fixture/scripts/setup.sh"

run_wizard() {
  local _h="$1"; shift
  PATH="$tpath" HOME="$_h" HIMMELCTL_CACHE_DIR="$_h.cache" \
    HIMMEL_LUNA_CONFIG_PATH="$_h.cache/luna-config.json" HIMMELCTL_INTERACTIVE=1 \
    HIMMELCTL_REPO_ROOT="$fixture" \
    "$node_bin" "$wizard" install "$@" 2>&1
}

run_apply() {
  local _h="$1" _cr="$2" _p _extra=""
  _p="$work/profile-$(basename "$1").json"
  [ -n "$_cr" ] && _extra=",\"commitRules\":$_cr"
  printf '{"schemaVersion":2,"profile":"starter","devOverlay":false,"scope":"project","vault":{"mode":"none","path":""},"handover":{"mode":"inline","path":""},"pluginSet":"lean","lanes":[],"lanesMeaningful":true,"alwaysOn":false,"channel":"stable"%s}\n' "$_extra" > "$_p"
  PATH="$tpath" HOME="$_h" HIMMELCTL_CACHE_DIR="$_h.cache" \
    HIMMEL_LUNA_CONFIG_PATH="$_h.cache/luna-config.json" HIMMELCTL_INTERACTIVE=0 \
    HIMMELCTL_REPO_ROOT="$fixture" \
    "$node_bin" "$wizard" install --from-profile "$_p" </dev/null 2>&1
}

h1="$work/h1"; mkdir -p "$h1"
out=$(run_apply "$h1" '{"tracker":"jira","ticketIdRequired":true}')
rc=$?
[ "$rc" -eq 0 ] || fail "case1: install should succeed (rc=$rc): $out"
conf1="$h1/.himmel/himmel.conf"
[ -f "$conf1" ] || fail "case1: $conf1 must exist after choosing jira + required: $out"
grepq "$(cat "$conf1")" '^TRACKER=jira$' || fail "case1: TRACKER=jira missing: $(cat "$conf1")"
grepq "$(cat "$conf1")" '^TICKET_ID_REQUIRED=1$' || fail "case1: TICKET_ID_REQUIRED=1 missing: $(cat "$conf1")"
grepq "$(cat "$conf1")" '^TICKET_ID_PATTERN=' && fail "case1: a blank pattern must not be written: $(cat "$conf1")"
echo "ok: case1 J7 jira + required writes TRACKER=jira and TICKET_ID_REQUIRED=1"

h1b="$work/h1b"; mkdir -p "$h1b/.himmel"
printf 'CR_PROFILE=keep-me\nTRACKER=local\n' > "$h1b/.himmel/himmel.conf"
out=$(run_apply "$h1b" '{"tracker":"jira","ticketIdRequired":true,"ticketIdPattern":"ABC-[0-9]+"}')
rc=$?
[ "$rc" -eq 0 ] || fail "case1b: install should succeed (rc=$rc): $out"
body=$(cat "$h1b/.himmel/himmel.conf")
grepq "$body" '^CR_PROFILE=keep-me$' || fail "case1b: unrelated key lost: $body"
[ "$(grep -c '^TRACKER=' <<< "$body")" -eq 1 ] || fail "case1b: TRACKER must appear once: $body"
grepq "$body" '^TRACKER=jira$' || fail "case1b: TRACKER not updated: $body"
grepq "$body" '^TICKET_ID_PATTERN=ABC-\[0-9\]+$' || fail "case1b: TICKET_ID_PATTERN missing: $body"
echo "ok: case1b existing himmel.conf keys are kept, TRACKER replaced in place"

h2="$work/h2"; mkdir -p "$h2"
out=$(run_apply "$h2" '{"tracker":"none"}')
rc=$?
[ "$rc" -eq 0 ] || fail "case2: install should succeed (rc=$rc): $out"
body=$(cat "$h2/.himmel/himmel.conf" 2>/dev/null) || fail "case2: himmel.conf must exist: $out"
grepq "$body" '^TRACKER=none$' || fail "case2: TRACKER=none missing: $body"
grepq "$body" '^TICKET_ID_REQUIRED=' && fail "case2: tracker none must not write TICKET_ID_REQUIRED: $body"
grepq "$out" '? ticket ID required' && fail "case2: tracker none must not ask for a required ticket ID"
echo "ok: case2 J7 none writes TRACKER=none and never asks for a ticket ID"

h2b="$work/h2b"; mkdir -p "$h2b/.himmel"
printf 'CR_PROFILE=keep-me\nTRACKER=jira\nTICKET_ID_REQUIRED=1\nTICKET_ID_PATTERN=OLD-[0-9]+\n' > "$h2b/.himmel/himmel.conf"
out=$(run_apply "$h2b" '{"tracker":"none"}')
rc=$?
[ "$rc" -eq 0 ] || fail "case2b: install should succeed (rc=$rc): $out"
body=$(cat "$h2b/.himmel/himmel.conf")
grepq "$body" '^TRACKER=none$' || fail "case2b: TRACKER=none missing: $body"
grepq "$body" '^TICKET_ID_REQUIRED=' && fail "case2b: stale TICKET_ID_REQUIRED kept under tracker none: $body"
grepq "$body" '^TICKET_ID_PATTERN=' && fail "case2b: stale TICKET_ID_PATTERN kept under tracker none: $body"
grepq "$body" '^CR_PROFILE=keep-me$' || fail "case2b: unrelated key lost: $body"
printf 'TICKET_ID_PATTERN=OLD-[0-9]+\n' > "$h2b/.himmel/himmel.conf"
out=$(run_apply "$h2b" '{"tracker":"jira","ticketIdRequired":false}')
body=$(cat "$h2b/.himmel/himmel.conf")
grepq "$body" '^TICKET_ID_PATTERN=' && fail "case2b: blank pattern must drop the old TICKET_ID_PATTERN: $body"
echo "ok: case2b omitted commit-rule keys are removed, not left stale"

h2c="$work/h2c"; mkdir -p "$h2c/.himmel"
printf 'TRACKER=local\nTICKET_ID_REQUIRED=0\n' > "$h2c/.himmel/himmel.conf.local"
printf 'TRACKER=jira\n' > "$h2c/.himmel/himmel.conf"
out=$(run_apply "$h2c" '{"tracker":"jira","ticketIdRequired":true}')
rc=$?
[ "$rc" -eq 0 ] || fail "case2c: install should succeed (rc=$rc): $out"
body=$(cat "$h2c/.himmel/himmel.conf.local")
grepq "$body" '^TRACKER=jira$' || fail "case2c: TRACKER=jira not written to the winning himmel.conf.local: $body"
grepq "$body" '^TICKET_ID_REQUIRED=1$' || fail "case2c: TICKET_ID_REQUIRED=1 not written to the winning himmel.conf.local: $body"
out=$(run_apply "$h2c" '{"tracker":"none"}')
body=$(cat "$h2c/.himmel/himmel.conf.local")
grepq "$body" '^TICKET_ID_REQUIRED=' && fail "case2c: stale TICKET_ID_REQUIRED left in himmel.conf.local: $body"
echo "ok: case2c commit rules follow a himmel.conf.local override"

h3="$work/h3"; mkdir -p "$h3"
out=$(run_wizard "$h3" --dry-run <<INPUT
starter
project
none
inline

no
none
no
no

jira
yes

yes
INPUT
)
rc=$?
[ "$rc" -eq 0 ] || fail "case3: dry-run should succeed (rc=$rc): $out"
grepq "$out" 'would write TRACKER=jira, TICKET_ID_REQUIRED=1 to .*/\.himmel/himmel\.conf' \
  || fail "case3: dry-run must print the would-write line: $out"
[ ! -e "$h3/.himmel/himmel.conf" ] || fail "case3: dry-run must not write himmel.conf"
echo "ok: case3 --dry-run prints the would-write line and writes nothing"

h3b="$work/h3b"; mkdir -p "$h3b"
out=$(unset JIRA_PROJECT_KEY; run_wizard "$h3b" --dry-run <<INPUT
starter
project
none
inline

no
none
no
no


yes
INPUT
) || fail "case3b: wizard dry-run failed with JIRA_PROJECT_KEY unset"
grepq "$out" 'would write TRACKER=none to ' \
  || fail "case3b: a blank tracker answer with JIRA_PROJECT_KEY unset must default to none: $out"
h3c="$work/h3c"; mkdir -p "$h3c"
out=$(JIRA_PROJECT_KEY=ABC run_wizard "$h3c" --dry-run <<INPUT
starter
project
none
inline

no
none
no
no


yes

yes
INPUT
) || fail "case3b: wizard dry-run failed with JIRA_PROJECT_KEY=ABC"
grepq "$out" 'would write TRACKER=jira, TICKET_ID_REQUIRED=1 to ' \
  || fail "case3b: a blank tracker answer with JIRA_PROJECT_KEY set must stay jira: $out"
echo "ok: case3b the tracker defaults to none without JIRA_PROJECT_KEY and stays jira with it"

h4="$work/h4"; mkdir -p "$h4"
out=$(run_apply "$h4" '')
rc=$?
[ "$rc" -eq 0 ] || fail "case4: install should succeed (rc=$rc): $out"
[ -f "$h4/.himmel/himmel.conf" ] || fail "case4: config step must create himmel.conf"
[ "$(grep '[^[:space:]]' "$h4/.himmel/himmel.conf")" = "HIMMEL_REPO=$fixture" ] || fail "case4: declined commit-rule consent must write only the install anchor"
echo "ok: case4 declining commit-rule consent writes only the install anchor, no commit-rule keys"

h6="$work/h6"; mkdir -p "$h6"
out=$(run_wizard "$h6" --dry-run <<INPUT
starter
project
none
inline

no
none
no
no

jira
yes
[
^ABC-[0-9]+$
yes
INPUT
)
rc=$?
[ "$rc" -eq 0 ] || fail "case6: dry-run should succeed after a bad pattern is re-asked (rc=$rc): $out"
grepq "$out" 'the commit gate (grep -E) accepts' || fail "case6: a pattern the gate cannot compile must be refused with a reason: $out"
grepq "$out" 'would write .*TICKET_ID_PATTERN=\^ABC-\[0-9\]+\$' || fail "case6: the re-asked valid pattern must be the one written: $out"
grepq "$out" 'TICKET_ID_PATTERN=\[,' && fail "case6: the broken pattern must never reach the would-write line: $out"
echo "ok: case6 an interactive ticket pattern the commit gate cannot compile is re-asked"

h6b="$work/h6b"; mkdir -p "$h6b"
out=$(run_apply "$h6b" '{"tracker":"jira","ticketIdRequired":true,"ticketIdPattern":"["}')
rc=$?
[ "$rc" -ne 0 ] || fail "case6b: a saved profile with ticketIdPattern '[' must be refused by loadProfile: $out"
grepq "$out" "commitRules.ticketIdPattern" || fail "case6b: the refusal must name the field: $out"
[ ! -e "$h6b/.himmel/himmel.conf" ] || ! grep -q 'TICKET_ID_PATTERN' "$h6b/.himmel/himmel.conf" || fail "case6b: the broken pattern must not reach himmel.conf"
h6c="$work/h6c"; mkdir -p "$h6c"
out=$(run_apply "$h6c" '{"tracker":"jira","ticketIdRequired":true,"ticketIdPattern":"^ABC-[0-9]+$"}')
rc=$?
[ "$rc" -eq 0 ] || fail "case6b: a valid saved pattern must still be accepted (rc=$rc): $out"
grepq "$(cat "$h6c/.himmel/himmel.conf")" '^TICKET_ID_PATTERN=\^ABC-\[0-9\]+\$$' || fail "case6b: the valid pattern must be written"
echo "ok: case6b a saved profile with an uncompilable pattern is refused; a valid one is written"

h6d="$work/h6d"; mkdir -p "$h6d"
out=$(run_apply "$h6d" '{"tracker":"jira","ticketIdRequired":true,"ticketIdPattern":"--foo"}')
rc=$?
[ "$rc" -eq 0 ] || fail "case6d: a valid pattern that starts with a dash must be accepted (rc=$rc): $out"
echo "ok: case6d a pattern that starts with a dash is read as a pattern, not as a grep option"

out=$(node -e '
const src = require("fs").readFileSync(process.argv[1], "utf8");
const fn = src.match(/^function commitRulesPatternCompiles[\s\S]*?^}/m)[0];
const run = (r) => new Function("spawnSync", fn + "; return commitRulesPatternCompiles;")(() => r)("x");
console.log([
  { status: 0 }, { status: 1 }, { status: 2 },
  { status: null, error: new Error("ENOENT") },
  { status: null, error: new Error("ETIMEDOUT"), signal: "SIGTERM" },
  { status: null, signal: "SIGKILL" },
].map(run).join(" "));
' "$repo_root/scripts/himmelctl/bin.js" 2>&1)
[ "$out" = "true true false false false false" ] || fail "case6e: only grep status 0 or 1 may accept a pattern: $out"
echo "ok: case6e a grep that cannot run, times out or is killed refuses the pattern"

h7="$work/h7"; mkdir -p "$h7"
out=$(run_wizard "$h7" <<INPUT
starter
project
none
inline

no
none
no
no

jira
yes
^ABC-[0-9]+$
no
INPUT
)
rc=$?
[ "$rc" -eq 0 ] || fail "case7: install should succeed when the commit-rule consent is declined (rc=$rc): $out"
grepq "$out" 'would write\|wrote TRACKER' && fail "case7: a declined consent must not report writing commit rules: $out"
if [ -f "$h7/.himmel/himmel.conf" ]; then
  ! grep -q '[^[:space:]]' "$h7/.himmel/himmel.conf" || fail "case7: declined consent must leave himmel.conf without keys: $(cat "$h7/.himmel/himmel.conf")"
fi
echo "ok: case7 answering no at the interactive commit-rules consent writes no keys"

h5="$work/h5"; mkdir -p "$h5"
out=$(run_wizard "$h5" --dry-run </dev/null)
rc=$?
[ "$rc" -eq 0 ] || fail "case5: dry-run should succeed (rc=$rc): $out"
grepq "$out" 'starter.*guardrails, git gates and worktrees for this project' \
  || fail "case5: starter help must read the frame-11 wording: $out"
grepq "$out" '^  [0-9])* operator' && fail "case5: operator must be hidden without --contribute"
grepq "$out" '? pluginSet' && fail "case5: pluginSet must not be asked"
grepq "$out" '? cadences' || fail "case5: cadences question missing: $out"
cad=$(grep -A12 '? cadences' <<< "$out")
grepq "$cad" ' doctor ' || fail "case5: starter must offer doctor: $cad"
grepq "$cad" 'drift-fix' && fail "case5: starter must not offer drift-fix: $cad"
grepq "$cad" 'upstream-watch' && fail "case5: starter must not offer upstream-watch: $cad"
grepq "$out" 'commit these files on a branch' || fail "case5: summary must end with the branch line: $out"
outc=$(run_wizard "$h5" --dry-run --contribute </dev/null)
grepq "$outc" '^  [0-9])* operator' || fail "case5: operator must be offered with --contribute: $outc"
echo "ok: case5 frame-11 wording (starter help, operator hidden, no pluginSet, doctor only, branch line)"

gm="$work/gitmain"; mkdir -p "$gm"; git -C "$gm" init -q -b main
out=$(cd "$gm" && run_wizard "$h5" --dry-run </dev/null) \
  || fail "case5b: wizard failed on main: $out"
grepq "$out" 'commit these files on a branch' && fail "case5b: on main the summary must not send the user to a branch: $out"
grepq "$out" 'next: .*main' || fail "case5b: the next line must name main: $out"
grepq "$out" -- '--commit-install' || fail "case5b: the next line must give the --commit-install command: $out"
grepq "$out" "$fixture/scripts/adopt.sh" || fail "case5b: the command must name the adopt.sh it runs: $out"
git -C "$gm" checkout -q -b feat
out=$(cd "$gm" && run_wizard "$h5" --dry-run </dev/null) \
  || fail "case5b: wizard failed on feature branch: $out"
grepq "$out" 'commit these files on a branch' || fail "case5b: on a feature branch the plain line stays: $out"
echo "ok: case5b E-03 on main the summary offers the one allowed commit; on a branch it stays plain"

gq="$work/game"; git init -q "$gq"
ask_in_game() {
  (cd "$gq" && unset JIRA_PROJECT_KEY && run_wizard "$work/h8" --dry-run) <<INPUT
starter
project
none
inline

no
none
no
no

$1
yes
yes
INPUT
}
mkdir -p "$work/h8"
out=$(ask_in_game none) || fail "case8: wizard failed without an address: $out"
grepq "$out" 'Where are the tickets of this project?' || fail "case8: the question is missing: $out"
grepq "$out" '^ *[0-9]*) GitHub issues' && fail "case8: GitHub issues must not be offered without an address on GitHub: $out"
git -C "$gq" remote add origin git@github.com:someone/game.git
out=$(ask_in_game 2) || fail "case8: wizard failed on GitHub: $out"
grepq "$out" '^  2) GitHub issues — The issues of this project on GitHub\. Commits name one like #12\.$' || fail "case8: GitHub issues must be the second choice: $out"
grepq "$out" 'follow Conventional Commits' || fail "case8: the commit form must be explained: $out"
grepq "$out" 'ticket ID pattern' && fail "case8: GitHub has one form, so no pattern is asked: $out"
grepq "$out" "would write TRACKER=github, TICKET_ID_REQUIRED=1 to .*/game/\.himmel/project\.conf" || fail "case8: the choice must go to the project: $out"
echo "ok: case8 GitHub issues is offered only for a project on GitHub and is saved in that project"

agent="$work/agent"; cp -R "$HIMMELCTL_OPERATOR_PROC" "$agent"
printf '{"CLAUDECODE":"1"}\n' > "$agent/environ.json"
mkdir -p "$work/h9"
out=$(cd "$gq" && HIMMELCTL_OPERATOR_PROC="$agent" run_apply "$work/h9" '{"tracker":"local","ticketIdRequired":true}'); rc=$?
[ "$rc" -eq 3 ] || fail "case9: an agent's install must not set the commit rules of a project (rc=$rc): $out"
grepq "$out" 'operator-only.*env marker CLAUDECODE' || fail "case9: the refusal must name its reason: $out"
grepq "$out" 'himmelctl config set commit.tracker local' || fail "case9: the refusal must name the command for the user: $out"
[ ! -e "$gq/.himmel/project.conf" ] || fail "case9: the file of the project was written: $(cat "$gq/.himmel/project.conf")"
[ -z "$(git -C "$gq" config --get himmel.trackerPrefix)" ] || fail "case9: the short name of the tickets was written"
out=$(cd "$gq" && run_apply "$work/h9" '{"tracker":"local","ticketIdRequired":true}') && fail "case9: a list in the notes was taken without a notes vault: $out"
grepq "$out" 'himmelctl vault connect' || fail "case9: the refusal must say what to do: $out"
[ ! -e "$gq/.himmel/project.conf" ] || fail "case9: the refused list was written: $(cat "$gq/.himmel/project.conf")"
sed 's|"path":""|"path":"/old/notes"|' "$work/profile-h9.json" > "$work/profile-old.json"
out=$(cd "$gq" && PATH="$tpath" HOME="$work/h9" HIMMELCTL_CACHE_DIR="$work/h9.cache" HIMMEL_LUNA_CONFIG_PATH="$work/h9.cache/luna-config.json" HIMMELCTL_INTERACTIVE=0 \
  HIMMELCTL_REPO_ROOT="$fixture" "$node_bin" "$wizard" install --from-profile "$work/profile-old.json" </dev/null 2>&1) && fail "case9: an old path took the place of a vault: $out"
[ ! -e "$gq/.himmel/project.conf" ] || fail "case9: the list was written for an old path"
mkdir -p "$gq/.claude"
printf '{"env":{"LUNA_VAULT_PATH":"%s"}}\n' "$work/notes" > "$gq/.claude/settings.local.json"
out=$(cd "$gq" && run_apply "$work/h9" '{"tracker":"local","ticketIdRequired":true}') || fail "case9: the same install by the user failed: $out"
grepq "$(cat "$gq/.himmel/project.conf")" '^TRACKER=local$' || fail "case9: the user's choice must be written: $out"
echo "ok: case9 an install started by an agent leaves the commit rules of a project to the user"

echo "pending: J7 commit-msg gate row (gate honours the written keys in an adopter project)"

echo "PASS: test-wizard-commit-rules.sh"
