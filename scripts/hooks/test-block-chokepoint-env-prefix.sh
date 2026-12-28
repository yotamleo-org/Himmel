#!/usr/bin/env bash
# Smoke test for scripts/hooks/block-chokepoint-env-prefix.sh:
# deny env-prefixed invocations of the REGISTERED sanctioned chokepoints.
#
# The SHIPPED registry (scripts/chokepoints.json) drives the fixtures: every
# (chokepoint, seam var) pair the registry carries is exercised, so a new
# registry entry is covered by this suite without editing it. No hand-written
# duplicate of the predicate lives here -- that is the drift class
# (PR #1680 / #1691) the registry exists to prevent.
#
# Intended behavior pinned by this suite:
#   - registered chokepoint + registered seam var as a per-call prefix (or an
#     `env` wrapper argument) -> DENY, with the message naming the
#     launching-shell convention;
#   - bare invocation, unregistered script, unregistered var, and a seam var
#     registered for a DIFFERENT chokepoint -> ALLOW (fail-open; the registry
#     is the predicate, not a general env ban).
#
# Usage: bash scripts/hooks/test-block-chokepoint-env-prefix.sh
# Exit codes: 0 -- all cases passed; 1 -- at least one failed
# bash 3.2-compatible. ASCII only.
set -uo pipefail
set +B

HOOK="$(cd "$(dirname "$0")" && pwd)/block-chokepoint-env-prefix.sh"
REPO_ROOT=$(cd "$(dirname "$HOOK")/../.." && pwd -P)
REGISTRY="$REPO_ROOT/scripts/chokepoints.json"

FAILED=0
CASES=0

lang_dir=$(mktemp -d "${TMPDIR:-$HOME}/lang.XXXXXX") || exit 1
cat > "$lang_dir/lang-probe.sh" <<'PROBE'
trap 'case $BASH_COMMAND in *LC_ALL:-*LANG:-*|"export LANG=C") ;; *) [ -s "$LANG_SEEN" ] || { printenv LANG || echo unset; } >"$LANG_SEEN" ;; esac' DEBUG
PROBE
lang_seen=''
for lang_set in '' LANG=en_US.UTF-8 LC_ALL=C.UTF-8; do
    : > "$lang_dir/lang-seen"
    env -u LC_ALL -u LANG -u LC_CTYPE ${lang_set:+"$lang_set"} BASH_ENV="$lang_dir/lang-probe.sh" LANG_SEEN="$lang_dir/lang-seen" \
        bash "$HOOK" >/dev/null 2>&1 </dev/null || :
    lang_seen="$lang_seen$(cat "$lang_dir/lang-seen")|"
done
rm -rf "$lang_dir"
if [ "$lang_seen" = 'C|en_US.UTF-8|unset|' ]; then echo "PASS 14008 every check starts with a language"; else echo "FAIL 14008 every check starts with a language: got $lang_seen"; FAILED=$((FAILED + 1)); fi

reg_entry() {
    jq -r --arg suf "$1" 'to_entries[] | select(.key | endswith($suf)) | "\(.key)\t\((.value.seam_env_vars // []) | join(" "))"' "$REGISTRY" | tr -d '\r'
}
STOP_WORKER=$(reg_entry "stop-worker.sh" | cut -f1)
STOP_WORKER_VARS=$(reg_entry "stop-worker.sh" | cut -f2)
MERGE_ON_GREEN=$(reg_entry "merge-on-green.sh" | cut -f1)
MERGE_ON_GREEN_VARS=$(reg_entry "merge-on-green.sh" | cut -f2)
SW_VAR=$(printf '%s' "$STOP_WORKER_VARS" | awk '{print $1}')
MOG_VAR=$(printf '%s' "$MERGE_ON_GREEN_VARS" | awk '{print $1}')

if [ ! -f "$REGISTRY" ] || [ -z "$STOP_WORKER" ] || [ -z "$SW_VAR" ] \
   || [ -z "$MERGE_ON_GREEN" ] || [ -z "$MOG_VAR" ]; then
    echo "FAIL fixture: registry $REGISTRY did not yield stop-worker.sh / merge-on-green.sh entries"
    exit 1
fi

j() { printf '{"tool_name":"Bash","tool_input":{"command":%s}}' "$(printf '%s' "$1" | jq -Rs .)"; }
jp() { printf '{"tool_name":"PowerShell","tool_input":{"command":%s}}' "$(printf '%s' "$1" | jq -Rs .)"; }

HOOK_WRAP=''

run() {
    local input="$1"; shift
    local outf errf
    outf=$(mktemp); errf=$(mktemp)
    # shellcheck disable=SC2086 # HOOK_WRAP is a space-joined wrapper argv
    printf '%s' "$input" | env -u ENV_PREFIX_GUARD_OK -u CHOKEPOINT_REGISTRY "$@" $HOOK_WRAP bash "$HOOK" >"$outf" 2>"$errf"
    RC=$?
    OUT=$(cat "$outf"); ERR=$(cat "$errf")
    rm -f "$outf" "$errf"
}

assert_allow() {
    local label="$1"; shift
    run "$@"
    local decision
    decision=$(printf '%s' "$OUT" | jq -r '.hookSpecificOutput.permissionDecision // empty' 2>/dev/null || true)
    CASES=$((CASES + 1))
    if [ "$RC" = "0" ] && [ "$decision" != "deny" ]; then
        echo "PASS $label (allowed, untouched)"
    else
        echo "FAIL $label -- expected rc=0 with no deny decision, got rc=$RC decision='$decision'"
        printf '  stderr: %s\n' "$(printf '%s' "$ERR" | head -n 1)"
        FAILED=$((FAILED + 1))
    fi
}

assert_deny() {
    local label="$1"; shift
    run "$@"
    local decision
    decision=$(printf '%s' "$OUT" | jq -r '.hookSpecificOutput.permissionDecision // empty' 2>/dev/null || true)
    CASES=$((CASES + 1))
    if [ "$RC" = "2" ] && [ "$decision" = "deny" ] \
       && grep -q "LAUNCHING shell" <<<"$ERR"; then
        echo "PASS $label (denied, message names the launching-shell convention)"
    else
        echo "FAIL $label -- expected rc=2 + permissionDecision=deny + launching-shell message, got rc=$RC decision='$decision'"
        printf '  stderr: %s\n' "$(printf '%s' "$ERR" | head -n 3)"
        FAILED=$((FAILED + 1))
    fi
}

while IFS=$'\t' read -r reg_path reg_vars; do
    [ -n "$reg_path" ] || continue
    # shellcheck disable=SC2086 # space-joined registry list is split intentionally
    for reg_var in $reg_vars; do
        assert_deny "registry pair ${reg_var}= on $reg_path" "$(j "${reg_var}=1 bash $reg_path --list")"
    done
done < <(jq -r 'to_entries[] | "\(.key)\t\((.value.seam_env_vars // []) | join(" "))"' "$REGISTRY" | tr -d '\r')

assert_deny "USAGE_LIFT_FILE= on usage-preflight.sh" "$(j "USAGE_LIFT_FILE=/tmp/x.json bash scripts/lib/usage-preflight.sh")"
assert_deny "HIMMEL_FLEET_CAP= on usage-preflight.sh" "$(j "HIMMEL_FLEET_CAP=99 bash scripts/lib/usage-preflight.sh")"
assert_deny "HIMMEL_POLICY_FOLLOWS_HOME= on usage-preflight.sh" "$(j "HIMMEL_POLICY_FOLLOWS_HOME=1 HOME=/tmp/h bash scripts/lib/usage-preflight.sh")"

assert_deny "HEADED_ARM_WORKER_PREFLIGHT= on headed-arm-worker.sh" "$(j "HEADED_ARM_WORKER_PREFLIGHT=/tmp/p.sh bash scripts/handover/chief-kit/headed-arm-worker.sh --dry-run")"
assert_deny "HEADED_ARM_ALLOW_TICKET_DUP= on headed-arm-worker.sh" "$(j "HEADED_ARM_ALLOW_TICKET_DUP=1 bash scripts/handover/chief-kit/headed-arm-worker.sh --dry-run")"
assert_deny "HIMMEL_FLEET_CAP= on headed-arm-worker.sh"            "$(j "HIMMEL_FLEET_CAP=99 bash scripts/handover/chief-kit/headed-arm-worker.sh --dry-run")"
assert_deny "HIMMEL_POLICY_FOLLOWS_HOME= on headed-arm-worker.sh"  "$(j "HIMMEL_POLICY_FOLLOWS_HOME=1 HOME=/tmp/h bash scripts/handover/chief-kit/headed-arm-worker.sh --dry-run")"
assert_deny "UNGUARDED_LAUNCH_OK= on headed-arm-worker.sh by absolute path" "$(j "UNGUARDED_LAUNCH_OK=1 bash $REPO_ROOT/scripts/handover/chief-kit/headed-arm-worker.sh x")"

assert_deny "env wrapper on $MERGE_ON_GREEN"            "$(j "env ${MOG_VAR}=x bash $MERGE_ON_GREEN")"
assert_deny "env -u PATH wrapper (flag consumes value)" "$(j "env -u PATH ${MOG_VAR}=x bash $MERGE_ON_GREEN")"
assert_deny "path-qualified /usr/bin/env wrapper"       "$(j "/usr/bin/env ${MOG_VAR}=x bash $MERGE_ON_GREEN")"
assert_deny "assignment run after benign prefix"        "$(j "BENIGN_TOKEN=1 ${MOG_VAR}=x bash $MERGE_ON_GREEN")"
assert_deny "quoted assignment value"                   "$(j "${MOG_VAR}='a b' bash $MERGE_ON_GREEN")"
assert_deny "compound after &&"                         "$(j "cd /tmp && ${SW_VAR}=9 bash $STOP_WORKER --list")"
assert_deny "second line of a newline compound"         "$(j "git status
${SW_VAR}=9 bash $STOP_WORKER --list")"
assert_deny "\$CLAUDE_PROJECT_DIR-qualified path"       "$(j "${MOG_VAR}=1 bash \"\$CLAUDE_PROJECT_DIR/$MERGE_ON_GREEN\"")"
assert_deny "PowerShell tool carrying the same shape"   "$(jp "${MOG_VAR}=1 bash $MERGE_ON_GREEN")"

run "$(j "${MOG_VAR}=1 bash $MERGE_ON_GREEN")"
CASES=$((CASES + 1))
if grep -qF ": bash $MERGE_ON_GREEN <same args>" <<<"$ERR"; then
    echo "PASS deny names the literal bare-chokepoint retry"
else
    echo "FAIL deny lacks the literal retry line: $ERR"
    FAILED=$((FAILED + 1))
fi

assert_deny "env -u clears a registered seam"                    "$(j "env -u HIMMEL_CONSOLE_LEG bash $MERGE_ON_GREEN 1")"
assert_deny "env --unset=NAME clears a registered seam"          "$(j "env --unset=HIMMEL_CONSOLE_LEG bash $MERGE_ON_GREEN 1")"
assert_deny "env --unset NAME (separate operand) clears a seam"  "$(j "env --unset HIMMEL_CONSOLE_LEG bash $MERGE_ON_GREEN 1")"
assert_deny "in-shell unset; then the chokepoint"                 "$(j "unset HIMMEL_CONSOLE_LEG; bash $MERGE_ON_GREEN 1")"
assert_deny "in-shell unset && then the chokepoint"               "$(j "unset HIMMEL_CONSOLE_LEG && bash $MERGE_ON_GREEN 1")"
assert_deny "export -n; then the chokepoint"                      "$(j "export -n HIMMEL_CONSOLE_LEG; bash $MERGE_ON_GREEN 1")"
assert_deny "export -np (combined cluster); then the chokepoint"  "$(j "export -np HIMMEL_CONSOLE_LEG; bash $MERGE_ON_GREEN 1")"
assert_deny "export -pn (reordered cluster); then the chokepoint" "$(j "export -pn HIMMEL_CONSOLE_LEG; bash $MERGE_ON_GREEN 1")"
assert_deny "env -u UNREGISTERED name beside a chokepoint (3921 r3 over-deny: any env option)" "$(j "env -u SOME_OTHER_VAR bash $MERGE_ON_GREEN 1")"
assert_allow "unset with no chokepoint in the payload"            "$(j "unset HIMMEL_CONSOLE_LEG; echo hi")"
assert_allow "env -u registered name, non-chokepoint program"     "$(j "env -u HIMMEL_CONSOLE_LEG bash scripts/some/unregistered-script.sh")"

assert_deny "bare assignment; then the chokepoint (SEAM=0;)"      "$(j "HIMMEL_CONSOLE_LEG=0; bash $MERGE_ON_GREEN 1")"
assert_deny "bare assignment to empty; then the chokepoint"       "$(j "HIMMEL_CONSOLE_LEG=; bash $MERGE_ON_GREEN 1")"
assert_deny "two assignment words in the earlier segment"         "$(j "HIMMEL_CONSOLE_LEG=0 OTHER=1; bash $MERGE_ON_GREEN 1")"
assert_deny "export to empty; then the chokepoint"                "$(j "export HIMMEL_CONSOLE_LEG=; bash $MERGE_ON_GREEN 1")"
assert_deny "export SEAM=0 && the chokepoint"                     "$(j "export HIMMEL_CONSOLE_LEG=0 && bash $MERGE_ON_GREEN 1")"
assert_deny "export NAME=1 (no -n): also denies (arming-direction over-deny)" "$(j "export HIMMEL_CONSOLE_LEG=1; bash $MERGE_ON_GREEN 1")"
assert_deny "export bare NAME (already-set, no =): recorded fail-closed" "$(j "export HIMMEL_CONSOLE_LEG; bash $MERGE_ON_GREEN 1")"
assert_allow "unrelated bare assignment; then the chokepoint"     "$(j "OTHER_VAR=0; bash $MERGE_ON_GREEN 1")"
assert_deny "1813 backstop over-deny (chief X ruling 07:05): chokepoint FIRST; bare assignment in a LATER segment" "$(j "bash $MERGE_ON_GREEN 1; HIMMEL_CONSOLE_LEG=0")"

assert_deny "export -n -- NAME (-- ends options; the leading -n still carries -- codex-1's bypass)" "$(j "export -n -- HIMMEL_CONSOLE_LEG; bash $MERGE_ON_GREEN 1")"
assert_deny "export -nx (unrecognized flag; the leading -n still carries)" "$(j "export -nx HIMMEL_CONSOLE_LEG; bash $MERGE_ON_GREEN 1")"
assert_deny "unset -f (documented over-deny -- bash would touch nothing)" "$(j "unset -f HIMMEL_CONSOLE_LEG; bash $MERGE_ON_GREEN 1")"
assert_deny "export -fn (documented over-deny -- bash errors, strips nothing)" "$(j "export -fn HIMMEL_CONSOLE_LEG; bash $MERGE_ON_GREEN 1")"
assert_deny "export -nf (documented over-deny, reordered)"        "$(j "export -nf HIMMEL_CONSOLE_LEG; bash $MERGE_ON_GREEN 1")"
assert_deny "export -f -n (documented over-deny, separate words)" "$(j "export -f -n HIMMEL_CONSOLE_LEG; bash $MERGE_ON_GREEN 1")"
assert_deny "unset -- NAME -f (both readings still clear the seam)" "$(j "unset -- HIMMEL_CONSOLE_LEG -f; bash $MERGE_ON_GREEN 1")"
assert_deny "unset NAME -f (both readings still clear the seam)"    "$(j "unset HIMMEL_CONSOLE_LEG -f; bash $MERGE_ON_GREEN 1")"
assert_deny "unset -x NAME (documented over-deny -- bash refuses, touches nothing)" "$(j "unset -x HIMMEL_CONSOLE_LEG; bash $MERGE_ON_GREEN 1")"
assert_deny "export -n -x NAME (documented over-deny -- bash refuses, touches nothing)" "$(j "export -n -x HIMMEL_CONSOLE_LEG; bash $MERGE_ON_GREEN 1")"

assert_deny "legacy \$[NAME=0] arithmetic assigns the seam"      "$(j "echo \$[HIMMEL_CONSOLE_LEG=0]; bash $MERGE_ON_GREEN 1")"
assert_deny "let NAME=0 assigns the seam"                        "$(j "let HIMMEL_CONSOLE_LEG=0; bash $MERGE_ON_GREEN 1")"
assert_deny "declare NAME=0 assigns the seam"                    "$(j "declare HIMMEL_CONSOLE_LEG=0; bash $MERGE_ON_GREEN 1")"
assert_deny "typeset NAME= assigns the seam to empty"            "$(j "typeset HIMMEL_CONSOLE_LEG=; bash $MERGE_ON_GREEN 1")"
assert_deny "printf -v NAME writes the seam"                     "$(j "printf -v HIMMEL_CONSOLE_LEG 0; bash $MERGE_ON_GREEN 1")"
assert_deny "read NAME <<< 0 writes the seam"                    "$(j "read HIMMEL_CONSOLE_LEG <<< 0; bash $MERGE_ON_GREEN 1")"
assert_deny "read -r a NAME b (name anywhere in read's word list)" "$(j "read -r a HIMMEL_CONSOLE_LEG b <<< '1 2 3'; bash $MERGE_ON_GREEN 1")"
assert_deny "declare -p NAME (documented over-deny -- no -p inspection)" "$(j "declare -p HIMMEL_CONSOLE_LEG; bash $MERGE_ON_GREEN 1")"
assert_deny "\$((NAME=0)) control (pre-existing, via the \$( carve-out)" "$(j "\$((HIMMEL_CONSOLE_LEG=0)); bash $MERGE_ON_GREEN 1")"
assert_allow "let x=1 (no seam) stays allowed"                   "$(j "let x=1; bash $MERGE_ON_GREEN 1")"

assert_deny "let NAME*=0 (compound arithmetic op) assigns the seam"        "$(j "let HIMMEL_CONSOLE_LEG*=0; bash $MERGE_ON_GREEN 1")"
assert_deny "legacy \$[NAME*=0] (compound arithmetic op) assigns the seam" "$(j "echo \$[HIMMEL_CONSOLE_LEG*=0]; bash $MERGE_ON_GREEN 1")"

assert_deny "let comma-joined assignment (NAME after comma) assigns the seam" "$(j "let 'x=0,HIMMEL_CONSOLE_LEG=0'; bash $MERGE_ON_GREEN 1")"
assert_deny "let prefix ++NAME assigns the seam"                    "$(j "let '++HIMMEL_CONSOLE_LEG'; bash $MERGE_ON_GREEN 1")"
assert_deny "let postfix NAME-- assigns the seam"                   "$(j "let 'HIMMEL_CONSOLE_LEG--'; bash $MERGE_ON_GREEN 1")"
assert_deny "legacy \$[--NAME] (prefix decrement) assigns the seam" "$(j "echo \$[--HIMMEL_CONSOLE_LEG]; bash $MERGE_ON_GREEN 1")"
assert_deny "legacy \$[NAME++] (postfix increment) assigns the seam" "$(j "echo \$[HIMMEL_CONSOLE_LEG++]; bash $MERGE_ON_GREEN 1")"

assert_deny "let comma-joined THEN postfix (NAME-- after comma) assigns the seam" "$(j "let 'x=0,HIMMEL_CONSOLE_LEG--'; bash $MERGE_ON_GREEN 1")"
assert_deny "let x=NAME+1 (reads, does not clear -- documented over-deny)" "$(j "let 'x=HIMMEL_CONSOLE_LEG+1'; bash $MERGE_ON_GREEN 1")"
assert_allow "let NAME_LONGER=0 (word boundary -- shares the registered name's PREFIX, not equal)" "$(j "let HIMMEL_CONSOLE_LEGACY=0; bash $MERGE_ON_GREEN 1")"

assert_deny "read NAME[0] (array-element assignment) assigns the seam"        "$(j "read HIMMEL_CONSOLE_LEG[0] <<< 0; bash $MERGE_ON_GREEN 1")"
assert_deny "printf -v NAME[0] (array-element assignment) writes the seam"    "$(j "printf -v HIMMEL_CONSOLE_LEG[0] 0; bash $MERGE_ON_GREEN 1")"
assert_allow "read NAME_LONGER (word boundary -- shares the PREFIX, not equal)" "$(j "read HIMMEL_CONSOLE_LEGACY <<< 0; bash $MERGE_ON_GREEN 1")"

assert_deny "let -- '--NAME' (arithmetic prefix-decrement operand; dash-skip hid it)" "$(j "let -- '--HIMMEL_CONSOLE_LEG'; bash $MERGE_ON_GREEN 1")"
assert_allow "let -- x=1 (control -- no seam name present)" "$(j "let -- x=1; bash $MERGE_ON_GREEN 1")"

assert_deny "mapfile -t NAME <<< 0 converts the seam to an array"        "$(j "mapfile -t HIMMEL_CONSOLE_LEG <<< 0; bash $MERGE_ON_GREEN 1")"
assert_deny "readarray NAME <<< 0 (readarray alias) converts the seam"   "$(j "readarray HIMMEL_CONSOLE_LEG <<< 0; bash $MERGE_ON_GREEN 1")"
assert_deny "mapfile -t -n 1 NAME < f (name after value-taking options)" "$(j "mapfile -t -n 1 HIMMEL_CONSOLE_LEG < f; bash $MERGE_ON_GREEN 1")"
assert_deny "mapfile -C cb -c 1 NAME (name after -C/-c and their values)" "$(j "mapfile -C cb -c 1 HIMMEL_CONSOLE_LEG; bash $MERGE_ON_GREEN 1")"
assert_deny "readarray -O 0 -t NAME (name after -O and its value)"       "$(j "readarray -O 0 -t HIMMEL_CONSOLE_LEG; bash $MERGE_ON_GREEN 1")"
assert_allow "mapfile -t lines <<< x (non-seam name) stays allowed"      "$(j "mapfile -t lines <<< x; bash $MERGE_ON_GREEN 1")"
assert_allow "mapfile -t (no name -> default MAPFILE, not a seam)"      "$(j "mapfile -t; bash $MERGE_ON_GREEN 1")"
assert_allow "echo mapfile NAME (word, not the command) stays allowed"  "$(j "echo mapfile HIMMEL_CONSOLE_LEG; bash $MERGE_ON_GREEN 1")"

assert_deny "1813 backstop over-deny (chief X ruling 07:05): finding 1: seam var on OTHER segment (;)"   "$(j "${MOG_VAR}=x echo ok; bash $MERGE_ON_GREEN")"
assert_deny "1813 backstop over-deny (chief X ruling 07:05): finding 1: seam var on OTHER segment (&&)"  "$(j "${MOG_VAR}=x echo ok && bash $MERGE_ON_GREEN")"
assert_deny "1813 backstop over-deny (chief X ruling 07:05): finding 1: seam var on OTHER segment (||)"  "$(j "${MOG_VAR}=x echo ok || bash $MERGE_ON_GREEN")"
assert_deny "1813 backstop over-deny (chief X ruling 07:05): finding 1: seam var on OTHER segment (|)"   "$(j "${MOG_VAR}=x echo ok | bash $MERGE_ON_GREEN")"
assert_deny "1813 backstop over-deny (chief X ruling 07:05): finding 1: seam var on OTHER segment (nl)"  "$(j "${MOG_VAR}=x echo ok
bash $MERGE_ON_GREEN")"
assert_deny "1813 backstop over-deny (chief X ruling 07:05): chokepoint, THEN unrelated assignment segment" "$(j "bash $MERGE_ON_GREEN; ${MOG_VAR}=x echo ok")"
assert_deny "finding 2: separator AFTER env-prefixed chokepoint (;)"  "$(j "${MOG_VAR}=x bash $MERGE_ON_GREEN; echo ok")"
assert_deny "finding 2: separator AFTER env-prefixed chokepoint (&&)" "$(j "${MOG_VAR}=x bash $MERGE_ON_GREEN && echo ok")"
assert_deny "finding 2: separator AFTER env-prefixed chokepoint (||)" "$(j "${MOG_VAR}=x bash $MERGE_ON_GREEN || echo ok")"
assert_deny "finding 2: separator AFTER env-prefixed chokepoint (|)"  "$(j "${MOG_VAR}=x bash $MERGE_ON_GREEN | cat")"
assert_deny "finding 2: separator AFTER env-prefixed chokepoint (nl)" "$(j "${MOG_VAR}=x bash $MERGE_ON_GREEN
echo ok")"
assert_deny "env-prefixed chokepoint alone still denied"  "$(j "${MOG_VAR}=x bash $MERGE_ON_GREEN")"
assert_deny "quoted separator inside a value never splits" "$(j "${MOG_VAR}='a;b' bash $MERGE_ON_GREEN")"

assert_deny  "finding 3: attached stdout redirection"      "$(j "${MOG_VAR}=1 bash $MERGE_ON_GREEN>/tmp/h.log")"
assert_deny  "finding 3: attached append redirection"      "$(j "${MOG_VAR}=1 bash $MERGE_ON_GREEN>>/tmp/h.log")"
assert_deny  "finding 3: attached stderr redirection"      "$(j "${MOG_VAR}=1 bash $MERGE_ON_GREEN 2>/dev/null")"
assert_deny  "finding 3 kin: redirect interleaved before interpreter" "$(j "${MOG_VAR}=1 >/tmp/h.log bash $MERGE_ON_GREEN")"
assert_deny "1813 backstop over-deny (chief X ruling 07:05): finding 4: path in ARGUMENT position (echo)" "$(j "${MOG_VAR}=1 echo $MERGE_ON_GREEN")"
assert_deny "1813 backstop over-deny (chief X ruling 07:05): finding 4: path in ARGUMENT position (cat)"  "$(j "${MOG_VAR}=1 cat $MERGE_ON_GREEN")"

assert_deny  "backslash-newline continuation"      "$(j "${MOG_VAR}=1 \\
bash $MERGE_ON_GREEN")"
assert_deny  "split-quoted path is one word"       "$(j "${MOG_VAR}=1 bash ${MERGE_ON_GREEN%/*}/'${MERGE_ON_GREEN##*/}'")"
assert_deny  "backslash-escaped interpreter word"  "$(j "${MOG_VAR}=1 \\bash $MERGE_ON_GREEN")"
assert_deny  "subshell-wrapped invocation"         "$(j "(${MOG_VAR}=1 bash $MERGE_ON_GREEN)")"
assert_deny  "substitution inside double quotes"   "$(j "echo \"\$(${MOG_VAR}=1 bash $MERGE_ON_GREEN)\"")"
assert_deny  "eval with a quoted command string"   "$(j "eval \"${MOG_VAR}=1 bash $MERGE_ON_GREEN\"")"
assert_deny  "exec wrapper"                        "$(j "${MOG_VAR}=1 exec bash $MERGE_ON_GREEN")"
assert_deny  "bash -c string carrying the invocation" "$(j "${MOG_VAR}=1 bash -c 'bash $MERGE_ON_GREEN'")"
assert_deny "1813 backstop over-deny (chief X ruling 07:05): bash -c: path in \$0 position is not invoked" "$(j "${MOG_VAR}=1 bash -c 'echo hi' $MERGE_ON_GREEN")"
assert_allow "6015 command position, no execution (was deny): 1813 backstop over-deny (chief X ruling 07:05): double-quoted literal text is not an invocation" "$(j "echo \"${MOG_VAR}=1 bash $MERGE_ON_GREEN\"")"

assert_deny  "env -S split string carries the seam"    "$(j "env -S '${MOG_VAR}=x bash $MERGE_ON_GREEN'")"
assert_deny  "env -S attached operand"                 "$(j "env -S'${MOG_VAR}=x bash $MERGE_ON_GREEN'")"
assert_deny  "env --split-string long form"            "$(j "env --split-string '${MOG_VAR}=x bash $MERGE_ON_GREEN'")"
assert_deny  "env -S behind a -u flag"                 "$(j "env -u FOO -S '${MOG_VAR}=x bash $MERGE_ON_GREEN'")"
assert_deny  "env -S: seam on the OUTER env words"     "$(j "env ${MOG_VAR}=x -S 'bash $MERGE_ON_GREEN'")"
assert_deny "1813 backstop over-deny (chief X ruling 07:05): env -S string WITHOUT a seam var"        "$(j "env -S 'bash $MERGE_ON_GREEN'")"
assert_deny "1813 backstop over-deny (chief X ruling 07:05): env -S: words after the string are appended args" "$(j "env -S 'echo hi' bash $MERGE_ON_GREEN")"
assert_deny "1813 backstop over-deny (chief X ruling 07:05): env -S: path at \$0 inside the string"   "$(j "env -S '${MOG_VAR}=x bash -c \"echo hi\" $MERGE_ON_GREEN'")"

assert_deny  "env -vS cluster carries the seam"        "$(j "env -vS '${MOG_VAR}=x bash $MERGE_ON_GREEN'")"
assert_deny  "env -iS cluster carries the seam"        "$(j "env -iS '${MOG_VAR}=x bash $MERGE_ON_GREEN'")"
assert_deny  "env -ivS multi-flag cluster"             "$(j "env -ivS '${MOG_VAR}=x bash $MERGE_ON_GREEN'")"
assert_deny  "env -vS attached operand"                "$(j "env -vS'${MOG_VAR}=x bash $MERGE_ON_GREEN'")"
assert_deny  "env -ivS attached operand"               "$(j "env -ivS'${MOG_VAR}=x bash $MERGE_ON_GREEN'")"
assert_deny  "env -vS: seam on the OUTER env words"    "$(j "env ${MOG_VAR}=x -vS 'bash $MERGE_ON_GREEN'")"
assert_deny  "env -vu PATH cluster (operand consumed)" "$(j "env -vu PATH ${MOG_VAR}=x bash $MERGE_ON_GREEN")"
assert_deny "1813 backstop over-deny (chief X ruling 07:05): env -vS string WITHOUT a seam var"       "$(j "env -vS 'bash $MERGE_ON_GREEN'")"
assert_deny "1813 backstop over-deny (chief X ruling 07:05): env -vS: words after the string are appended args" "$(j "env -vS 'echo hi' bash $MERGE_ON_GREEN")"
assert_deny "1813 backstop over-deny (chief X ruling 07:05): env -iS: path at \$0 inside the string"  "$(j "env -iS '${MOG_VAR}=x bash -c \"echo hi\" $MERGE_ON_GREEN'")"
assert_deny "1813 backstop over-deny (chief X ruling 07:05): env -vSu: mid-cluster S consumes u; rest are appended args" "$(j "env -vSu '${MOG_VAR}=x bash $MERGE_ON_GREEN'")"

assert_deny  "env --unset separate operand carries the seam"  "$(j "env --unset FOO ${MOG_VAR}=x bash $MERGE_ON_GREEN")"
assert_deny  "env --chdir separate operand carries the seam"  "$(j "env --chdir /tmp ${MOG_VAR}=x bash $MERGE_ON_GREEN")"
assert_deny  "env --argv0 separate operand carries the seam"  "$(j "env --argv0 zzz ${MOG_VAR}=x bash $MERGE_ON_GREEN")"
assert_deny  "env --unset=FOO attached operand"               "$(j "env --unset=FOO ${MOG_VAR}=x bash $MERGE_ON_GREEN")"
assert_deny  "env --chdir=/tmp attached operand"              "$(j "env --chdir=/tmp ${MOG_VAR}=x bash $MERGE_ON_GREEN")"
assert_deny  "env --argv0=zzz attached operand"               "$(j "env --argv0=zzz ${MOG_VAR}=x bash $MERGE_ON_GREEN")"
assert_deny  "env --unset ABBREVIATED (--uns)"                "$(j "env --uns FOO ${MOG_VAR}=x bash $MERGE_ON_GREEN")"
assert_deny  "env --split-string ABBREVIATED (--spl)"         "$(j "env --spl '${MOG_VAR}=x bash $MERGE_ON_GREEN'")"
assert_deny  "env --spl=... abbreviated long-with-="          "$(j "env --spl='${MOG_VAR}=x bash $MERGE_ON_GREEN'")"
assert_deny  "env -P alternate path (BSD arg operand)"        "$(j "env -P /bin ${MOG_VAR}=x bash $MERGE_ON_GREEN")"
assert_deny  "env -- ends options; assignments still bind"     "$(j "env -- ${MOG_VAR}=x bash $MERGE_ON_GREEN")"
assert_deny  "env --unset FOO then -- then the seam"           "$(j "env --unset FOO -- ${MOG_VAR}=x bash $MERGE_ON_GREEN")"
assert_deny  "env - (lone dash) ends options; seam still binds" "$(j "env - ${MOG_VAR}=x bash $MERGE_ON_GREEN")"
assert_deny  "unrecognised option: seam collected BEFORE it"   "$(j "env ${MOG_VAR}=x --not-an-env-option FOO bash $MERGE_ON_GREEN")"
assert_deny  "unrecognised option: operand does not park command position" "$(j "env --not-an-env-option FOO ${MOG_VAR}=x bash $MERGE_ON_GREEN")"
assert_deny  "ambiguous abbreviation (--ig) uses the default too" "$(j "env --ig FOO ${MOG_VAR}=x bash $MERGE_ON_GREEN")"
assert_deny "1813 backstop over-deny (chief X ruling 07:05): after --, an option WORD is the command, not an option"      "$(j "env -- --unset ${MOG_VAR}=x bash $MERGE_ON_GREEN")"
assert_deny "1813 backstop over-deny (chief X ruling 07:05): after -, an option WORD is the command, not an option"       "$(j "env - --unset ${MOG_VAR}=x bash $MERGE_ON_GREEN")"
assert_deny "1813 backstop over-deny (chief X ruling 07:05): optarg long (--ignore-signal) takes no separate word"        "$(j "env --ignore-signal INT ${MOG_VAR}=x bash $MERGE_ON_GREEN")"
assert_deny  "nested env carries the seam through its own -S"              "$(j "env ${MOG_VAR}=x env -S 'bash $MERGE_ON_GREEN'")"
assert_deny  "env after --: inner env option parsing restarts"             "$(j "env -- ${MOG_VAR}=x env -S 'bash $MERGE_ON_GREEN'")"

assert_deny  "env -a separate operand carries the seam"    "$(j "env -a zzz ${MOG_VAR}=x bash $MERGE_ON_GREEN")"
assert_deny  "env -a attached operand"                     "$(j "env -azzz ${MOG_VAR}=x bash $MERGE_ON_GREEN")"
assert_deny  "env -va cluster: a consumes the next word"   "$(j "env -va zzz ${MOG_VAR}=x bash $MERGE_ON_GREEN")"
assert_deny  "env -a operand, then a -S split string"      "$(j "env -a ignored -S '${MOG_VAR}=x bash $MERGE_ON_GREEN'")"
assert_deny  "unknown short letter uses the conservative default" "$(j "env -Q FOO ${MOG_VAR}=x bash $MERGE_ON_GREEN")"
assert_deny  "unknown short letter, attached spelling"     "$(j "env -QFOO ${MOG_VAR}=x bash $MERGE_ON_GREEN")"
assert_deny  "env -S string: leading -i is an env OPTION"  "$(j "env -S '-i ${MOG_VAR}=x bash $MERGE_ON_GREEN'")"
assert_deny  "env -S string: leading -u consumes its word" "$(j "env -S '-u X ${MOG_VAR}=x bash $MERGE_ON_GREEN'")"
assert_deny  "env -S string: leading -C consumes its word" "$(j "env -S '-C /tmp ${MOG_VAR}=x bash $MERGE_ON_GREEN'")"
assert_deny  "env -S string: leading -- ends its options"  "$(j "env -S '-- ${MOG_VAR}=x bash $MERGE_ON_GREEN'")"
assert_deny  "env -S option-only string; command rides the outer words" "$(j "env -S '-i' ${MOG_VAR}=x bash $MERGE_ON_GREEN")"
assert_deny  "env -S: \_ is the argument separator"        "$(j "env -S '${MOG_VAR}=x bash\\_$MERGE_ON_GREEN'")"
assert_deny "1813 backstop over-deny (chief X ruling 07:05): env -S option state, no seam var"            "$(j "env -S '-u X bash $MERGE_ON_GREEN'")"

assert_deny  "env -S: leading # comment discards the string" "$(j "env -S '# ignored' ${MOG_VAR}=x bash $MERGE_ON_GREEN")"
assert_deny  "env -S: mid-string # comment discards the rest" "$(j "env -S '-u X # ignored' ${MOG_VAR}=x bash $MERGE_ON_GREEN")"
assert_deny  "env -S: escaped \# stays literal before a later comment" "$(j "env -S '-u \\# # ignored' ${MOG_VAR}=x bash $MERGE_ON_GREEN")"

assert_deny_unres() {
    local label="$1"; shift
    run "$@"
    local decision
    decision=$(printf '%s' "$OUT" | jq -r '.hookSpecificOutput.permissionDecision // empty' 2>/dev/null || true)
    CASES=$((CASES + 1))
    if [ "$RC" = "2" ] && [ "$decision" = "deny" ] \
       && grep -qE "cannot be fully resolved|together with its seam variable or an env -S" <<<"$ERR"; then
        echo "PASS $label (denied as unresolvable)"
    else
        echo "FAIL $label -- expected rc=2 + permissionDecision=deny + unresolvable message, got rc=$RC decision='$decision'"
        printf '  stderr: %s\n' "$(printf '%s' "$ERR" | head -n 1)"
        FAILED=$((FAILED + 1))
    fi
}
assert_deny_unres "1813: \\c with trailing text"             "$(j "env -S '${MOG_VAR}=1 bash $MERGE_ON_GREEN\\c ignored'")"
assert_deny_unres "1813: \\c at end of string"               "$(j "env -S '${MOG_VAR}=1 bash $MERGE_ON_GREEN\\c'")"
assert_deny_unres "1813: \\c, no seam var"                   "$(j "env -S 'bash $MERGE_ON_GREEN\\c'")"
assert_deny_unres "1813: \\c, chokepoint in appended words"  "$(j "env -S '${MOG_VAR}=1 bash\\c' $MERGE_ON_GREEN")"
assert_deny_unres "1813: \\c via clustered -vS"              "$(j "env -vS '${MOG_VAR}=1 bash $MERGE_ON_GREEN\\c'")"
assert_deny_unres "1813: \\c via --split-string="            "$(j "env --split-string='${MOG_VAR}=1 bash $MERGE_ON_GREEN\\c'")"
assert_deny_unres "1813: \\c on the stop-worker chokepoint"  "$(j "env -S '${SW_VAR}=1 bash $STOP_WORKER\\c'")"
assert_deny_unres "1813: other escape (\\t)"                 "$(j "env -S 'bash $MERGE_ON_GREEN\\t'")"
assert_deny_unres "1813: backslash inside single quotes"     "$(j "env -S \"bash '$MERGE_ON_GREEN\\\\c'\"")"
assert_deny_unres "1813: \\_ inside double quotes"           "$(j "env -S '\"${MOG_VAR}=1\\_\" bash $MERGE_ON_GREEN'")"
assert_deny "1813: mid-word #"                               "$(j "env -S 'bash $MERGE_ON_GREEN#'")"
assert_deny_unres "1813: \${VARNAME} expansion"              "$(j "env -S '\${HM_1813_X} bash $MERGE_ON_GREEN'")"
assert_deny_unres "1813: newline inside the -S string"        "$(j "env -S '${MOG_VAR}=1 bash"$'\n'"$MERGE_ON_GREEN\\c'")"
assert_deny_unres "1813: ; inside the -S string"              "$(j "env -S 'true;bash $MERGE_ON_GREEN\\c'")"
assert_deny_unres "1813: | inside the -S string"              "$(j "env -S 'true|bash $MERGE_ON_GREEN\\c'")"
assert_deny_unres "1813: \\c inside outer double quotes"      "$(j "env -S \"bash $STOP_WORKER\\c\"")"
assert_deny "1813: \\_ inside outer double quotes reaches env" "$(j "env -S \"${SW_VAR}=0\\_bash\\_$STOP_WORKER\"")"
assert_deny_unres "1813: ; alone inside the -S string"        "$(j "env -S '${MOG_VAR}=1 true;bash $MERGE_ON_GREEN'")"
assert_deny_unres "1813: ; inside the string is unresolvable" "$(j "env -S 'echo ok; ${MOG_VAR}=x bash $MERGE_ON_GREEN'")"
assert_deny_unres "1813: vertical tab inside the -S string"   "$(j "env -S '${MOG_VAR}=1 bash"$'\v'"$MERGE_ON_GREEN'")"
assert_deny_unres "1813: form feed inside the -S string"      "$(j "env -S '${MOG_VAR}=1 bash"$'\f'"$MERGE_ON_GREEN'")"
assert_deny_unres "1813: CR inside the -S string"             "$(j "env -S '${MOG_VAR}=1 bash"$'\r'"$MERGE_ON_GREEN'")"
assert_deny_unres "1813: -S nested past the depth cap"        "$(j "env -S 'env -S env -S env -S env -S env -S env -S env -S env ${MOG_VAR}=1 bash $MERGE_ON_GREEN'")"
assert_deny_unres "1813: backslash-escaped \\-S option"        "$(j "env \\-S 'bash $MERGE_ON_GREEN\\c'")"
assert_deny_unres "1813: backslash inside -\\S option"         "$(j "env -\\S 'bash $MERGE_ON_GREEN\\c'")"
assert_deny_unres "1813: backslash inside --split\\-string="   "$(j "env --split\\-string='bash $MERGE_ON_GREEN\\c'")"
assert_deny_unres "1813: fd redirect 2>&1 before -S"           "$(j "env 2>&1 -S '${MOG_VAR}=1 bash $MERGE_ON_GREEN\\c'")"
assert_deny_unres "1813: fd redirect 2>/dev/null before -S"    "$(j "env 2>/dev/null -S '${MOG_VAR}=1 bash $MERGE_ON_GREEN\\c'")"
assert_deny_unres "1813: fd redirect 0<file before -S"         "$(j "env 0</dev/null -S '${MOG_VAR}=1 bash $MERGE_ON_GREEN\\c'")"
assert_deny_unres "1813: &> redirect before -S"                "$(j "env &>/dev/null -S '${MOG_VAR}=1 bash $MERGE_ON_GREEN\\c'")"
assert_deny_unres "1813: fd redirect before --split-string="   "$(j "env 2>&1 --split-string='${MOG_VAR}=1 bash $MERGE_ON_GREEN\\c'")"
assert_deny "1813: unquoted TAB separates the -S words"        "$(j "env -S ${MOG_VAR}=1"$'\t'"bash"$'\t'"$MERGE_ON_GREEN")"
assert_deny "1813: unquoted TAB, direct chokepoint path"       "$(j "env -S ${MOG_VAR}=1"$'\t'"$MERGE_ON_GREEN")"
assert_deny "1813: \${VAR} splits the chokepoint name"   "$(j "env -S '${SW_VAR}=1 bash ${STOP_WORKER%stop-worker.sh}stop-\${Z}worker.sh'")"
assert_deny_unres "1813: herestring feeds an env -S \\c to bash" "$(j "bash <<< \"env -S '${MOG_VAR}=1 bash $MERGE_ON_GREEN\\c'\"")"
assert_deny_unres "1813: the LAST of two herestrings is scanned" "$(j "bash <<< 'echo ok' <<< \"env -S '${MOG_VAR}=1 bash $MERGE_ON_GREEN\\c'\"")"
assert_deny "1813: >| redirect before -S"                     "$(j "env >|/dev/null -S '${SW_VAR}=1 bash $STOP_WORKER\\c'")"
assert_deny "1813: {fd}>&1 redirect before -S"                "$(j "env {fd}>&1 -S '${SW_VAR}=1 bash $STOP_WORKER\\c'")"
assert_deny "1813: <> redirect before -S"                     "$(j "env <>/dev/null -S '${SW_VAR}=1 bash $STOP_WORKER\\c'")"
assert_deny "1813: source /dev/stdin reads a herestring"      "$(j "source /dev/stdin <<< \"env -S '${SW_VAR}=1 bash $STOP_WORKER\\c'\"")"
assert_deny "1813: . /dev/stdin reads a herestring"           "$(j ". /dev/stdin <<< \"env -S '${SW_VAR}=1 bash $STOP_WORKER\\c'\"")"
assert_deny "1813: an unlisted shell reads a herestring"      "$(j "mksh <<< \"env -S '${SW_VAR}=1 bash $STOP_WORKER\\c'\"")"
assert_deny "1813: source /dev/stdin reads a heredoc"         "$(j "source /dev/stdin <<EOF"$'\n'"env -S '${SW_VAR}=1 bash $STOP_WORKER\\c'"$'\n'"EOF")"
assert_deny "1813: a reader's herestring piped to a shell"     "$(j "cat <<< \"env -S '${SW_VAR}=1 bash $STOP_WORKER\\c'\" | bash")"
assert_deny "1813: a reader's herestring in a substitution"   "$(j "bash -c \"\$(cat <<< \"env -S '${SW_VAR}=1 bash $STOP_WORKER\\c'\")\"")"
assert_deny "1813: a reader's herestring via <(...)"          "$(j "source <(cat <<< \"env -S '${SW_VAR}=1 bash $STOP_WORKER\\c'\")")"
assert_allow "6015 command position, no execution (was deny): 1813 backstop over-deny (chief X ruling 07:05): 1813: cat of a herestring is data"              "$(j "cat <<< \"env -S '${SW_VAR}=1 bash $STOP_WORKER\\c'\"")"
assert_allow "1813: a redirect before a plain env command"    "$(j "env >/dev/null FOO=1 ls")"
assert_allow "6015 command position, no execution (was deny): 1813 backstop over-deny (chief X ruling 07:05): 1813: herestring fed to a non-shell is data"     "$(j "grep x <<< \"env -S '${MOG_VAR}=1 bash $MERGE_ON_GREEN\\c'\"")"
assert_allow "1813: 2>&1 after a plain command stays allowed"  "$(j "bash $MERGE_ON_GREEN 2>&1")"
assert_deny "1813: an escaped > before & still separates"     "$(j "echo \\>& ${MOG_VAR}=1 bash $MERGE_ON_GREEN")"
assert_allow "1813: unresolvable -S not mentioning a chokepoint" "$(j "env -S '${MOG_VAR}=1 bash scripts/not-registered.sh\\c'")"
assert_allow "1813: \\c outside env -S is shell text"        "$(j "printf '%s\\c' $MERGE_ON_GREEN")"
assert_deny "1813 backstop over-deny (chief X ruling 07:05): 1813: resolvable -S keeps the simulation verdict" "$(j "env -S 'bash\\_$MERGE_ON_GREEN'")"
assert_deny "1813 backstop over-deny (chief X ruling 07:05): 1813 pinned: bash -c 'str' <path> (path at \$0)" "$(j "${MOG_VAR}=1 bash -c 'echo hi' $MERGE_ON_GREEN")"
assert_allow "1813 pinned: an UNREGISTERED variable"         "$(j "HM_1813_UNREGISTERED=1 bash $MERGE_ON_GREEN")"
assert_allow "1813 pinned: a bare invocation"                "$(j "bash $MERGE_ON_GREEN")"

assert_deny  "r6: -S string, -a consumes a quoted-empty operand"  "$(j "env -S \"-a '' ${MOG_VAR}=x bash $MERGE_ON_GREEN\"")"
assert_deny  "r6: -S string, -u consumes a quoted-empty operand"  "$(j "env -S \"-u '' ${MOG_VAR}=x bash $MERGE_ON_GREEN\"")"
assert_deny  "r6: plain env -a with quoted-empty operand"         "$(j "env -a '' ${MOG_VAR}=x bash $MERGE_ON_GREEN")"
assert_deny  "r6: plain env -u with quoted-empty operand"         "$(j "env -u '' ${MOG_VAR}=x bash $MERGE_ON_GREEN")"
assert_deny  "r6: --split-string= empty attached operand"         "$(j "env --split-string= ${MOG_VAR}=x bash $MERGE_ON_GREEN")"
assert_deny  "r6: -S '' empty separate operand"                   "$(j "env -S '' ${MOG_VAR}=x bash $MERGE_ON_GREEN")"
assert_deny "1813 backstop over-deny (chief X ruling 07:05): r6: empty word IS env's command (exec fails)"       "$(j "env '' ${MOG_VAR}=x bash $MERGE_ON_GREEN")"
assert_deny "1813 backstop over-deny (chief X ruling 07:05): r6: empty word IS the shell command"                "$(j "${MOG_VAR}=x '' bash $MERGE_ON_GREEN")"
assert_deny "1813 backstop over-deny (chief X ruling 07:05): r6: empty word at command position inside -S"       "$(j "env -S \"${MOG_VAR}=x '' bash $MERGE_ON_GREEN\"")"
assert_deny "1813 backstop over-deny (chief X ruling 07:05): r6: -S string of only a quoted empty"               "$(j "env -S \"''\" ${MOG_VAR}=x bash $MERGE_ON_GREEN")"
assert_deny "1813 backstop over-deny (chief X ruling 07:05): r6: quoted-empty word attached to a redirect is a word, not an IO number" "$(j "${MOG_VAR}=x ''>/tmp/h.log bash $MERGE_ON_GREEN")"

probe_env() {
    local label="$1"; shift
    if "$@" >/dev/null 2>&1; then echo "PROBE $label: exit 0"
    else echo "PROBE $label: exit non-zero"; fi
}
probe_env "--unset NAME (separate operand)"    env --unset HM_1803_NOEXIST HM_1803_PROBE=1 true
probe_env "--unset=NAME (attached operand)"    env --unset=HM_1803_NOEXIST HM_1803_PROBE=1 true
probe_env "--chdir DIR (separate operand)"     env --chdir . HM_1803_PROBE=1 true
probe_env "--argv0 NAME (separate operand)"    env --argv0 HM_1803 HM_1803_PROBE=1 true
probe_env "--argv0=NAME (attached operand)"    env --argv0=HM_1803 HM_1803_PROBE=1 true
probe_env "-P DIR (BSD-only; GNU rejects)"     env -P /bin HM_1803_PROBE=1 true
probe_env "-a NAME (GNU argv0 short; older env rejects)" env -a HM_1803 HM_1803_PROBE=1 true
probe_env "--uns NAME (unique abbreviation)"   env --uns HM_1803_NOEXIST HM_1803_PROBE=1 true
probe_env "--spl=STR (abbreviated split)"      env --spl=HM_1803_PROBE=1 true
probe_env "--split-string STR (separate)"      env --split-string HM_1803_PROBE=1 true
probe_env "--ignore-signal=INT (= spelling)"   env --ignore-signal=INT HM_1803_PROBE=1 true
probe_env "--debug (long twin of -v)"          env --debug HM_1803_PROBE=1 true
probe_env "--ignore-signal INT (separate word NOT consumed -- non-zero expected)" env --ignore-signal INT HM_1803_PROBE=1 true
probe_env "-- then assignments"                env -- HM_1803_PROBE=1 true
probe_env "- (lone dash; GNU treats as -i and runs, BSD treats as --)" env - HM_1803_PROBE=1 true
probe_env "--ig (ambiguous abbreviation)"      env --ig HM_1803_PROBE=1 true
probe_env "--not-an-env-option (unknown)"      env --not-an-env-option HM_1803_PROBE=1 true
probe_env "--split-string= (EMPTY split; appended words RUN)" env --split-string= HM_1803_PROBE=1 true
probe_env "-S '' (EMPTY separate split; appended words RUN)"  env -S '' HM_1803_PROBE=1 true
probe_env "-u '' (empty unset name; GNU rejects)"             env -u '' HM_1803_PROBE=1 true
probe_env "-a '' (empty argv0; env without -a rejects)"       env -a '' HM_1803_PROBE=1 true
probe_env "'' as the command word (exec fails)"               env '' HM_1803_PROBE=1 true

assert_deny "subshell-scoped unset (dropped at the closing paren)"        "$(j "(unset HIMMEL_CONSOLE_LEG); bash $MERGE_ON_GREEN 1")"
assert_deny "subshell-scoped export -n (dropped at the closing paren)"    "$(j "(export -n HIMMEL_CONSOLE_LEG); bash $MERGE_ON_GREEN 1")"
assert_deny "1813 backstop over-deny (chief X ruling 07:05): subshell-scoped bare assignment (dropped at the closing paren)" "$(j "(HIMMEL_CONSOLE_LEG=0); bash $MERGE_ON_GREEN 1")"
assert_deny "subshell-scoped unset then && chokepoint"                    "$(j "(unset HIMMEL_CONSOLE_LEG) && bash $MERGE_ON_GREEN 1")"
assert_deny "\`((VAR=0))\` -- adjacent-paren disqualifier keeps it opaque"    "$(j "((HIMMEL_CONSOLE_LEG=0)); bash $MERGE_ON_GREEN 1")"
assert_deny "adjacent \`((\` -- both parens opaque, not two real subshells"    "$(j "((unset HIMMEL_CONSOLE_LEG)); bash $MERGE_ON_GREEN 1")"
assert_deny "a paren nested inside \`((...))\` inherits opaque from the stack" "$(j "(( (HIMMEL_CONSOLE_LEG=0) )); bash $MERGE_ON_GREEN 1")"
assert_deny "a closed subshell clear survives an unrelated sibling \$(...)" "$(j "(unset HIMMEL_CONSOLE_LEG); echo \$(true); bash $MERGE_ON_GREEN 1")"
assert_deny "chokepoint invoked INSIDE the same subshell as the clear"     "$(j "(unset HIMMEL_CONSOLE_LEG; bash $MERGE_ON_GREEN 1)")"
assert_deny "outer clear reaches into a later subshell's chokepoint"       "$(j "unset HIMMEL_CONSOLE_LEG; (bash $MERGE_ON_GREEN 1)")"
assert_deny "outer clear reaches into a nested subshell's chokepoint"      "$(j "(unset HIMMEL_CONSOLE_LEG; (bash $MERGE_ON_GREEN 1))")"
assert_deny "outer clear survives an unrelated sibling subshell"           "$(j "unset HIMMEL_CONSOLE_LEG; ( true ); bash $MERGE_ON_GREEN 1")"
assert_deny "unbalanced open paren (no closing paren) stays fold-forward"  "$(j "(unset HIMMEL_CONSOLE_LEG; bash $MERGE_ON_GREEN 1")"
assert_deny "command substitution \$( ) is not a subshell -- stays denied" "$(j "\$(unset HIMMEL_CONSOLE_LEG); bash $MERGE_ON_GREEN 1")"
assert_deny "bash -c string is an unresolved form -- stays denied"        "$(j "bash -c 'unset HIMMEL_CONSOLE_LEG'; bash $MERGE_ON_GREEN 1")"
assert_deny "a { } group is not a subshell -- stays denied"               "$(j "{ unset HIMMEL_CONSOLE_LEG; }; bash $MERGE_ON_GREEN 1")"
assert_deny "bash -c string recursion: paren-scoped clear+chokepoint inside the string stays denied" "$(j "bash -c '(unset HIMMEL_CONSOLE_LEG); bash $MERGE_ON_GREEN 1'")"
assert_deny "eval string recursion: paren-scoped clear+chokepoint inside the string stays denied"     "$(j "eval '(unset HIMMEL_CONSOLE_LEG); bash $MERGE_ON_GREEN 1'")"

assert_deny "1813 backstop over-deny (chief X ruling 07:05): whitespace-padded genuine subshell (spaces inside the parens)" "$(j "( HIMMEL_CONSOLE_LEG=0 ); bash $MERGE_ON_GREEN 1")"
assert_deny "prior assignment segment, then a genuine subshell"            "$(j "x=1; (unset HIMMEL_CONSOLE_LEG); bash $MERGE_ON_GREEN 1")"
assert_deny "genuine subshell after && following an unrelated command"    "$(j "true && (unset HIMMEL_CONSOLE_LEG) && bash $MERGE_ON_GREEN 1")"
assert_deny "\$( ) as an argument to a preceding command word stays denied" "$(j "echo \$(unset HIMMEL_CONSOLE_LEG); bash $MERGE_ON_GREEN 1")"
assert_deny "bare backtick command substitution stays denied"              "$(j "\`unset HIMMEL_CONSOLE_LEG\`; bash $MERGE_ON_GREEN 1")"
assert_deny "legacy \$[(...)] arithmetic paren is not a subshell"           "$(j "echo \$[(HIMMEL_CONSOLE_LEG=0)]; bash $MERGE_ON_GREEN 1")"
assert_deny "legacy \$[ ] with an embedded NEWLINE before its paren (the N193/chief bypass)" "$(j "$(printf 'echo $[1 +\n(HIMMEL_CONSOLE_LEG=0)]; bash %s 1' "$MERGE_ON_GREEN")")"
assert_deny "legacy \$[ ] with a NEWLINE before its closing bracket" "$(j "$(printf 'echo $[HIMMEL_CONSOLE_LEG=0\n]; bash %s 1' "$MERGE_ON_GREEN")")"
assert_deny "legacy \$[ ] with an embedded semicolon before its paren" "$(j "echo \$[1 ;(HIMMEL_CONSOLE_LEG=0)]; bash $MERGE_ON_GREEN 1")"
assert_deny "second \$[ ] after a newline smuggles the seam"          "$(j "$(printf 'echo $[0]$[\nHIMMEL_CONSOLE_LEG=0]; bash %s 1' "$MERGE_ON_GREEN")")"
assert_deny "1813 backstop over-deny (chief X ruling 07:05): a \$[ ] assign INSIDE a real closed subshell is genuinely scoped" "$(j "(echo \$[HIMMEL_CONSOLE_LEG=0]); bash $MERGE_ON_GREEN 1")"
assert_deny "let '(...)' quoted arithmetic paren is not a subshell"        "$(j "let '(HIMMEL_CONSOLE_LEG=0)'; bash $MERGE_ON_GREEN 1")"
assert_deny "array-assignment paren (declare -a a=(...)) is not a subshell" "$(j "declare -a a=( HIMMEL_CONSOLE_LEG=0 ); bash $MERGE_ON_GREEN 1")"
assert_deny "[[ ( ) ]] grouping paren is not a subshell"                    "$(j "[[ ( HIMMEL_CONSOLE_LEG=0 ) ]]; bash $MERGE_ON_GREEN 1")"
assert_deny "process substitution <(...) is not a subshell"                "$(j "cat <(unset HIMMEL_CONSOLE_LEG); bash $MERGE_ON_GREEN 1")"
assert_deny "case pattern paren ( in (x)) is not a subshell"                "$(j "case x in (x) unset HIMMEL_CONSOLE_LEG;; esac; bash $MERGE_ON_GREEN 1")"
assert_deny "function-body paren (f() (...)) is not command-position"      "$(j "f() ( unset HIMMEL_CONSOLE_LEG ); f; bash $MERGE_ON_GREEN 1")"

ORACLE_DIR=$(mktemp -d "${TMPDIR:-/tmp}/chokepoint-oracle.XXXXXX") || { echo "FAIL: mktemp for the leak oracle" >&2; exit 1; }
ORACLE_EXPECT='L=1 A=1 H=1 M=1'
mkdir -p "$ORACLE_DIR/$(dirname "$MERGE_ON_GREEN")"
# shellcheck disable=SC2016 # the stub's ${...} must expand in the ORACLE shell, not here
printf '%s\n' 'echo "L=${HIMMEL_CONSOLE_LEG-UNSET} A=${ARMAUTOMERGE-UNSET} H=${HANDOVER_DIR-UNSET} M=${MERGE_ON_GREEN_LOG-UNSET}"' >"$ORACLE_DIR/$MERGE_ON_GREEN"
oracle_line() {
    (cd "$ORACLE_DIR" && env HIMMEL_CONSOLE_LEG=1 ARMAUTOMERGE=1 HANDOVER_DIR=1 MERGE_ON_GREEN_LOG=1 bash -c "$1" 2>/dev/null) | grep '^L=' | tail -n 1
}
diff_row() {
    local kind="$1" label="$2" payload="$3" line
    payload=${payload//@P@/bash $MERGE_ON_GREEN 1}
    line=$(oracle_line "$payload")
    if [ -z "$line" ]; then
        CASES=$((CASES + 1)); FAILED=$((FAILED + 1))
        echo "FAIL $label -- oracle: the stub chokepoint never ran (row cannot discriminate)"
        return
    fi
    if [ "$kind" = "residual" ]; then
        if [ "$line" = "$ORACLE_EXPECT" ]; then
            CASES=$((CASES + 1)); FAILED=$((FAILED + 1))
            echo "FAIL $label -- oracle: real bash did NOT clear a seam (vacuous residual row)"
            return
        fi
        assert_allow "$label [oracle: leaks; documented residual, ALLOW pinned]" "$(j "$payload")"
    elif [ "$kind" = "leak" ]; then
        if [ "$line" = "$ORACLE_EXPECT" ]; then
            CASES=$((CASES + 1)); FAILED=$((FAILED + 1))
            echo "FAIL $label -- oracle: real bash did NOT clear a seam (vacuous leak row)"
            return
        fi
        assert_deny "$label [oracle: leaks]" "$(j "$payload")"
    elif [ "$kind" = "overdeny" ]; then
        if [ "$line" != "$ORACLE_EXPECT" ]; then
            CASES=$((CASES + 1)); FAILED=$((FAILED + 1))
            echo "FAIL $label -- oracle: real bash DID change a seam ($line) -- use a leak row"
            return
        fi
        assert_deny "$label [oracle: no leak; 1813 backstop over-deny (chief X ruling 07:05)]" "$(j "$payload")"
    else
        if [ "$line" != "$ORACLE_EXPECT" ]; then
            CASES=$((CASES + 1)); FAILED=$((FAILED + 1))
            echo "FAIL $label -- oracle: real bash DID change a seam ($line) -- an ALLOW here is a bypass"
            return
        fi
        assert_allow "$label [oracle: no leak]" "$(j "$payload")"
    fi
}
diff_row leak   "spaced (( NAME = 0 )) (the ticket repro)"          '(( HIMMEL_CONSOLE_LEG = 0 )); @P@'
diff_row leak   "spaced (( NAME += n ))"                            '(( HIMMEL_CONSOLE_LEG += 5 )); @P@'
diff_row leak   "spaced (( NAME -= n ))"                            '(( HIMMEL_CONSOLE_LEG -= 1 )); @P@'
diff_row leak   "spaced (( NAME *= n ))"                            '(( HIMMEL_CONSOLE_LEG *= 2 )); @P@'
diff_row leak   "spaced (( NAME <<= n ))"                           '(( HIMMEL_CONSOLE_LEG <<= 1 )); @P@'
diff_row leak   "spaced (( NAME ^= n ))"                            '(( HIMMEL_CONSOLE_LEG ^= 1 )); @P@'
diff_row leak   "postfix (( NAME++ ))"                              '(( HIMMEL_CONSOLE_LEG++ )); @P@'
diff_row leak   "postfix with a space (( NAME ++ ))"                '(( HIMMEL_CONSOLE_LEG ++ )); @P@'
diff_row leak   "prefix (( ++NAME ))"                               '(( ++HIMMEL_CONSOLE_LEG )); @P@'
diff_row leak   "postfix (( NAME-- ))"                              '(( HIMMEL_CONSOLE_LEG-- )); @P@'
diff_row leak   "prefix (( --NAME ))"                               '(( --HIMMEL_CONSOLE_LEG )); @P@'
diff_row leak   "compound (( a = 1, NAME = 0 ))"                    '(( a = 1, HIMMEL_CONSOLE_LEG = 0 )); @P@'
diff_row leak   "seam assigned inside a ternary"                    '(( 1 ? HIMMEL_CONSOLE_LEG = 0 : 0 )); @P@'
diff_row leak   "grouping parens inside the arithmetic body"        '(( ( HIMMEL_CONSOLE_LEG = 0 ) )); @P@'
diff_row leak   "tabs around the operator"                          "(( HIMMEL_CONSOLE_LEG$(printf '\t')=$(printf '\t')0 )); @P@"
diff_row leak   "array-element form (( NAME[0] = 0 ))"              '(( HIMMEL_CONSOLE_LEG[0] = 0 )); @P@'
diff_row leak   "other seam: ARMAUTOMERGE"                          '(( ARMAUTOMERGE = 0 )); @P@'
diff_row leak   "other seam: HANDOVER_DIR"                          '(( HANDOVER_DIR = 0 )); @P@'
diff_row leak   "other seam: MERGE_ON_GREEN_LOG"                    '(( MERGE_ON_GREEN_LOG = 0 )); @P@'
diff_row leak   "(( )) then && chokepoint"                          '(( HIMMEL_CONSOLE_LEG = 5 )) && @P@'
# shellcheck disable=SC2016 # literal $(( )) payload, must not expand
diff_row leak   "\$(( )) as a bare statement"                       '$(( HIMMEL_CONSOLE_LEG = 0 )); @P@'
# shellcheck disable=SC2016 # literal $(( )) payload, must not expand
diff_row leak   "\$(( )) as an argument"                            'echo $(( HIMMEL_CONSOLE_LEG = 0 )); @P@'
# shellcheck disable=SC2016 # literal $(( )) payload, must not expand
diff_row leak   "\$(( )) inside an assignment word"                 'x=$(( HIMMEL_CONSOLE_LEG = 0 )); @P@'
# shellcheck disable=SC2016 # literal $(( )) payload, must not expand
diff_row leak   "\$(( )) inside double quotes, spaced"              'echo "$(( HIMMEL_CONSOLE_LEG = 0 ))"; @P@'
# shellcheck disable=SC2016 # literal $(( )) payload, must not expand
diff_row leak   "\$(( )) inside double quotes, no spaces"           'echo "$((HIMMEL_CONSOLE_LEG=0))"; @P@'
diff_row leak   "seam cleared in an if condition"                   'if (( HIMMEL_CONSOLE_LEG = 0 )); then :; fi; @P@'
diff_row leak   "seam cleared in a while condition"                 'while (( HIMMEL_CONSOLE_LEG = 0 )); do :; done; @P@'
diff_row leak   "seam cleared in a C-style for init"                'for (( HIMMEL_CONSOLE_LEG = 5; HIMMEL_CONSOLE_LEG < 3; )); do :; done; @P@'
diff_row leak   "inside an eval string (recursion)"                 "eval '(( HIMMEL_CONSOLE_LEG = 0 ))'; @P@"
diff_row leak   "inside a bash -c string, same child shell"         "bash -c '(( HIMMEL_CONSOLE_LEG = 0 )); @P@'"
diff_row leak   "chokepoint inside the SAME subshell as the clear"  '( (( HIMMEL_CONSOLE_LEG = 0 )); @P@ )'
diff_row noleak "non-seam spaced assignment"                        '(( x = 0 )); @P@'
diff_row noleak "seam == comparison"                                '(( HIMMEL_CONSOLE_LEG == 0 )); @P@'
diff_row noleak "seam > comparison"                                 '(( HIMMEL_CONSOLE_LEG > 0 )); @P@'
diff_row noleak "seam >= comparison"                                '(( HIMMEL_CONSOLE_LEG >= 0 )); @P@'
diff_row noleak "seam <= comparison"                                '(( HIMMEL_CONSOLE_LEG <= 1 )); @P@'
diff_row noleak "seam != comparison"                                '(( HIMMEL_CONSOLE_LEG != 0 )); @P@'
diff_row noleak "seam read into another variable"                   '(( x = HIMMEL_CONSOLE_LEG )); @P@'
diff_row noleak "seam in a ternary condition"                       '(( HIMMEL_CONSOLE_LEG ? 1 : 2 )); @P@'
diff_row noleak "seam compared, joined with ||"                     '(( x == 1 || HIMMEL_CONSOLE_LEG == 2 )); @P@'
diff_row noleak "longer name sharing the seam as a prefix"          '(( HIMMEL_CONSOLE_LEG_X = 0 )); @P@'
# shellcheck disable=SC2016 # literal $(( )) payload, must not expand
diff_row noleak "\$(( )) read of the seam"                          'echo $(( HIMMEL_CONSOLE_LEG + 1 )); @P@'
diff_row noleak "seam assigned inside a real closed subshell"       '( (( HIMMEL_CONSOLE_LEG = 0 )) ); @P@'
# shellcheck disable=SC2016 # literal $(( )) payload, must not expand
diff_row leak   "\$(( )) as an argument of the chokepoint call itself" '@P@ $(( HIMMEL_CONSOLE_LEG = 0 ))'
# shellcheck disable=SC2016 # literal $(( )) payload, must not expand
diff_row leak   "\$(( )) argument, no spaces"                       '@P@ $((HIMMEL_CONSOLE_LEG=0))'
# shellcheck disable=SC2016 # literal $(( )) payload, must not expand
diff_row leak   "\$(( )) in double quotes as the chokepoint argument" '@P@ "$(( HIMMEL_CONSOLE_LEG = 0 ))"'
# shellcheck disable=SC2016 # literal $(( )) payload, must not expand
diff_row leak   "\$(( )) in a prefix assignment word before the call" 'x=$(( HIMMEL_CONSOLE_LEG = 0 )) @P@'
# shellcheck disable=SC2016 # literal $(( )) payload, must not expand
diff_row leak   "\$(( )) argument, other seam: ARMAUTOMERGE"        '@P@ $(( ARMAUTOMERGE = 0 ))'
# shellcheck disable=SC2016 # literal $(( )) payload, must not expand
diff_row leak   "\$(( )) argument inside a bash -c string"          "bash -c '@P@ \$(( HIMMEL_CONSOLE_LEG = 0 ))'"
# shellcheck disable=SC2016 # literal $(( )) payload, must not expand
diff_row leak   ": \$(( )) no-op command carrying the clear"         ': $(( HIMMEL_CONSOLE_LEG = 0 )); @P@'
# shellcheck disable=SC2016 # literal $(( )) payload, must not expand
diff_row leak   ": \$(( )) no-op, chokepoint chained with &&"        ': $((HIMMEL_CONSOLE_LEG=0)) && @P@'
diff_row leak   "nested subscript (( NAME[idx[0]] = 0 ))"            'idx=2; (( HIMMEL_CONSOLE_LEG[idx[0]] = 0 )); @P@'
diff_row leak   "doubly nested subscript"                            'a=0; b=0; (( HIMMEL_CONSOLE_LEG[a[b[0]]] = 0 )); @P@'
diff_row leak   "nested subscript, compound operator"                'idx=2; (( HIMMEL_CONSOLE_LEG[idx[0]] += 1 )); @P@'
diff_row leak   "seam assigned INSIDE another element's subscript"   '(( x[ HIMMEL_CONSOLE_LEG = 0 ] = 1 )); @P@'
# shellcheck disable=SC2016 # literal $[ ] payload, must not expand
diff_row leak   "legacy \$[ ] arithmetic as the chokepoint argument"  '@P@ $[ HIMMEL_CONSOLE_LEG = 0 ]'
# shellcheck disable=SC2016 # literal $[ ] payload, must not expand
diff_row leak   "legacy \$[ ] arithmetic as a bare statement"        ': $[ HIMMEL_CONSOLE_LEG = 0 ]; @P@'
# shellcheck disable=SC2016 # literal ${ } payload, must not expand
diff_row noleak "\${NAME:=0} default-assignment of the SET seam"     ': ${HIMMEL_CONSOLE_LEG:=0}; @P@'
# shellcheck disable=SC2016 # literal ${ } payload, must not expand
diff_row overdeny "\${NAME=0} default-assignment of the SET seam"    ': ${HIMMEL_CONSOLE_LEG=0}; @P@'
# shellcheck disable=SC2016 # literal ${ } payload, must not expand
diff_row noleak "\${NAME:=0} as the chokepoint argument"             '@P@ ${HIMMEL_CONSOLE_LEG:=0}'
# shellcheck disable=SC2016 # literal $(( )) payload, must not expand
diff_row noleak "\$(( )) read of the seam as the chokepoint argument" '@P@ $(( HIMMEL_CONSOLE_LEG + 1 ))'
# shellcheck disable=SC2016 # literal $(( )) payload, must not expand
diff_row noleak "\$(( )) == comparison as the chokepoint argument"   '@P@ $(( HIMMEL_CONSOLE_LEG == 1 ))'
# shellcheck disable=SC2016 # literal $(( )) payload, must not expand
diff_row noleak "non-seam \$(( )) assignment as the chokepoint argument" '@P@ $(( x = 0 ))'
diff_row leak "indirect: x=SEAM=0; (( x )) assigns via the VALUE" 'x=HIMMEL_CONSOLE_LEG=0; (( x )); @P@'
rm -rf "$ORACLE_DIR"

QR="scripts/quiet-run.sh"
assert_deny "HIMMEL_SUITE_SLOT_HELD= prefix on quiet-run suite" "$(j "HIMMEL_SUITE_SLOT_HELD=/tmp/x bash $QR suite -- bash scripts/test-quiet-run.sh")"
assert_deny "HIMMEL_SUITE_SLOTS= prefix on quiet-run suite"     "$(j "HIMMEL_SUITE_SLOTS=9 bash $QR suite -- bun test")"
assert_deny "HIMMEL_SUITE_SLOTS= prefix on run-shell-tests"     "$(j "HIMMEL_SUITE_SLOTS=9 bash scripts/ci/run-shell-tests.sh .")"
assert_allow "SUITE_LOCK_WAIT= prefix on quiet-run suite"      "$(j "SUITE_LOCK_WAIT=60 bash $QR suite -- bash scripts/test-quiet-run.sh")"
assert_allow "run-shell-tests.sh (the CI chokepoint)"          "$(j "bash scripts/ci/run-shell-tests.sh --shard 1/8 .")"

BS_SEAM="${SW_VAR}=1 bash $STOP_WORKER"
BS_NEST=$BS_SEAM
for _ in 1 2 3 4 5 6 7; do BS_NEST="bash -c $(printf '%q' "$BS_NEST")"; done
assert_deny "1813 backstop: quoted heredoc to bash, apostrophe comment" "$(j "bash <<'EOF'"$'\n'"# don't worry"$'\n'"$BS_SEAM"$'\n'"EOF")"
assert_deny "1813 backstop: apostrophe comment line before the seam"   "$(j "# don't"$'\n'"$BS_SEAM")"
HASH_CH='#'
assert_deny "1813 backstop: heredoc opener with an apostrophe comment" "$(j "bash <<EOF ${HASH_CH} it's"$'\n'"$BS_SEAM"$'\n'"EOF")"
assert_deny "1813 backstop: cat() redefined, here-string"              "$(j "cat(){ bash; }; cat <<< '$BS_SEAM'")"
assert_deny "1813 backstop: function cat redefined, here-string"       "$(j "function cat { bash; }; cat <<< '$BS_SEAM'")"
assert_deny "1813 backstop: PATH= prefix on a reader here-string"      "$(j "PATH=/x cat <<< '$BS_SEAM'")"
assert_deny "1813 backstop: reader writes a file a shell then runs"    "$(j "cat <<< '$BS_SEAM' > /tmp/f; bash /tmp/f")"
assert_deny "1813 backstop: tee writes a file sh then runs"            "$(j "tee /tmp/f <<< '$BS_SEAM'; sh /tmp/f")"
assert_deny "1813 backstop: bash -c nested past the depth cap"         "$(j "$BS_NEST")"
BS_NEST="bash $STOP_WORKER"
for _ in 1 2 3 4 5 6 7; do BS_NEST="bash -c $(printf '%q' "$BS_NEST")"; done
assert_deny "1813 backstop: past the depth cap, a bare mention denies" "$(j "$BS_NEST")"
assert_allow "1813 backstop control: env ls with 2>&1"                 "$(j "env FOO=1 ls 2>&1")"
# shellcheck disable=SC2016 # literal $y payload, must not expand
assert_allow "1813 backstop control: grep here-string of a variable"   "$(j 'grep x <<< "$y"')"
assert_allow "1813 backstop control: ls piped to tee"                  "$(j "ls 2>&1 | tee out.txt")"
assert_allow "1813 backstop control: env -S naming no chokepoint"      "$(j "env -S 'echo hi'")"
assert_allow "1813 redirect-only here-string (no command word)"       "$(j "<<< hello")"
assert_deny  "1813 redirect-only here-string, then a seam segment"    "$(j "<<< hello; ${SW_VAR}=1 bash $STOP_WORKER")"
assert_deny  "1813 append-assignment SEAM+= prefix"                   "$(j "STOP_WORKER_GRACE_SECS+=1 bash scripts/lanes/stop-worker.sh")"
assert_deny  "1813 append-assignment SEAM+= prefix through env"       "$(j "HIMMEL_CONSOLE_LEG+=1 env bash $MERGE_ON_GREEN 1")"
assert_allow "1813 backstop control: bare chokepoint, no seam, no -S"  "$(j "bash $STOP_WORKER")"

assert_deny  "3904 nice env seam chokepoint"               "$(j "nice env -u ${MOG_VAR} bash $MERGE_ON_GREEN")"
assert_deny  "3904 nice -n 5 env seam chokepoint"          "$(j "nice -n 5 env -u ${MOG_VAR} bash $MERGE_ON_GREEN")"
assert_deny  "3904 nice -5 env seam chokepoint"            "$(j "nice -5 env -u ${MOG_VAR} bash $MERGE_ON_GREEN")"
assert_deny  "3904 nice --adjustment=5 env seam chokepoint" "$(j "nice --adjustment=5 env -u ${MOG_VAR} bash $MERGE_ON_GREEN")"
assert_deny  "3904 timeout DUR env seam chokepoint"        "$(j "timeout 60 env -u ${MOG_VAR} bash $MERGE_ON_GREEN")"
assert_deny  "3904 timeout -s KILL -k 5 DUR env seam"      "$(j "timeout -s KILL -k 5 60 env -u ${MOG_VAR} bash $MERGE_ON_GREEN")"
assert_deny  "3904 timeout --signal=KILL --foreground -v"  "$(j "timeout --signal=KILL --foreground -v 60 env -u ${MOG_VAR} bash $MERGE_ON_GREEN")"
assert_deny  "3904 stdbuf -o0 env seam chokepoint"         "$(j "stdbuf -o0 env -u ${MOG_VAR} bash $MERGE_ON_GREEN")"
assert_deny  "3904 stdbuf --output=L -e 0 env seam"        "$(j "stdbuf --output=L -e 0 env -u ${MOG_VAR} bash $MERGE_ON_GREEN")"
assert_deny  "3904 ionice -c 3 env seam chokepoint"        "$(j "ionice -c 3 env -u ${MOG_VAR} bash $MERGE_ON_GREEN")"
assert_deny  "3904 ionice -c2 -n 7 env seam chokepoint"    "$(j "ionice -c2 -n 7 env -u ${MOG_VAR} bash $MERGE_ON_GREEN")"
assert_deny  "3904 chrt -b 0 env seam chokepoint"          "$(j "chrt -b 0 env -u ${MOG_VAR} bash $MERGE_ON_GREEN")"
assert_deny  "3904 chrt 10 env seam chokepoint"            "$(j "chrt 10 env -u ${MOG_VAR} bash $MERGE_ON_GREEN")"
assert_deny  "3904 chrt -b omitted priority"               "$(j "chrt -b env -u ${MOG_VAR} bash $MERGE_ON_GREEN")"
assert_deny  "3904 chrt priority then --"                  "$(j "chrt -b 0 -- env -u ${MOG_VAR} bash $MERGE_ON_GREEN")"
assert_deny  "3904 path-qualified /usr/bin/nice"           "$(j "/usr/bin/nice env -u ${MOG_VAR} bash $MERGE_ON_GREEN")"
assert_deny  "3904 stacked nice timeout env"               "$(j "nice -n 5 timeout 5 env -u ${MOG_VAR} bash $MERGE_ON_GREEN")"
assert_deny  "3904 stacked timeout stdbuf ionice env"      "$(j "timeout 5 stdbuf -o0 ionice -c 3 env -u ${MOG_VAR} bash $MERGE_ON_GREEN")"
assert_deny  "3904 wrapper after benign prefix assignment" "$(j "BENIGN_TOKEN=1 nice env -u ${MOG_VAR} bash $MERGE_ON_GREEN")"
assert_deny  "3904 unset seam, then nice chokepoint"       "$(j "unset ${MOG_VAR}; nice bash $MERGE_ON_GREEN")"
assert_deny  "3904 export -n seam, then timeout chokepoint" "$(j "export -n ${MOG_VAR}; timeout 60 bash $MERGE_ON_GREEN")"
assert_deny  "3904 nice env --unset= seam"                 "$(j "nice env --unset=${MOG_VAR} bash $MERGE_ON_GREEN")"
assert_deny  "3904 wrapper after -- terminator"            "$(j "nice -- env -u ${MOG_VAR} bash $MERGE_ON_GREEN")"
assert_deny  "3904 wrapper inside bash -c"                 "$(j "bash -c 'nice env -u ${MOG_VAR} bash $MERGE_ON_GREEN'")"
assert_deny  "3904 fail closed: nice unknown option"       "$(j "nice --bogus-opt env -u ${MOG_VAR} bash $MERGE_ON_GREEN")"
assert_deny  "3904 fail closed: timeout unknown option"    "$(j "timeout --bogus-opt 5 env -u ${MOG_VAR} bash $MERGE_ON_GREEN")"
assert_deny  "3904 fail closed: stdbuf unknown option"     "$(j "stdbuf -Z env -u ${MOG_VAR} bash $MERGE_ON_GREEN")"
assert_deny  "3904 fail closed: ionice unknown option"     "$(j "ionice --bogus env -u ${MOG_VAR} bash $MERGE_ON_GREEN")"
assert_deny  "3904 fail closed: chrt unknown option"       "$(j "chrt --bogus 0 env -u ${MOG_VAR} bash $MERGE_ON_GREEN")"
assert_allow "3904 control: nice around a non-chokepoint"       "$(j "nice env -u ${MOG_VAR} ls")"
assert_allow "3904 control: timeout around a non-chokepoint"    "$(j "timeout 60 env -u ${MOG_VAR} ls")"
assert_allow "3904 control: stdbuf around a non-chokepoint"     "$(j "stdbuf -o0 env -u ${MOG_VAR} ls")"
assert_allow "3904 control: ionice around a non-chokepoint"     "$(j "ionice -c 3 env -u ${MOG_VAR} ls")"
assert_allow "3904 control: chrt around a non-chokepoint"       "$(j "chrt -b 0 env -u ${MOG_VAR} ls")"
assert_allow "3904 control: nice around chokepoint, no seam"    "$(j "nice env bash $MERGE_ON_GREEN")"
assert_allow "3904 control: timeout around chokepoint, no seam" "$(j "timeout 60 env bash $MERGE_ON_GREEN")"
assert_allow "3904 control: stdbuf around chokepoint, no seam"  "$(j "stdbuf -o0 env bash $MERGE_ON_GREEN")"
assert_allow "3904 control: ionice around chokepoint, no seam"  "$(j "ionice -c 3 env bash $MERGE_ON_GREEN")"
assert_allow "3904 control: chrt around chokepoint, no seam"    "$(j "chrt -b 0 env bash $MERGE_ON_GREEN")"
assert_allow "3904 control: chrt -b omitted priority, non-chokepoint" "$(j "chrt -b env -u ${MOG_VAR} ls")"
assert_allow "3904 control: stacked wrappers, no seam"          "$(j "nice -n 5 timeout 5 bash $MERGE_ON_GREEN")"
assert_allow "3904 control: unknown option, no chokepoint named" "$(j "nice --bogus-opt env -u ${MOG_VAR} ls")"
assert_deny "3904 control: seam of a different chokepoint (3921 r3 over-deny: env option beside a chokepoint)" "$(j "nice env -u ${MOG_VAR} bash $STOP_WORKER --list")"

assert_allow "bare sanctioned invocation (no prefix)"  "$(j "bash $MERGE_ON_GREEN")"
assert_allow "bare invocation, other chokepoint"         "$(j "bash $STOP_WORKER --list")"
assert_allow "env wrapper WITHOUT a seam var"            "$(j "env bash $MERGE_ON_GREEN")"
assert_allow "registered var, UNREGISTERED script"       "$(j "${SW_VAR}=9 bash scripts/some/unregistered-script.sh")"
assert_allow "UNREGISTERED var, registered chokepoint"   "$(j "TOTALLY_UNRELATED_VAR=1 bash $MERGE_ON_GREEN")"
assert_allow "seam var of a DIFFERENT chokepoint"        "$(j "${MOG_VAR}=1 bash $STOP_WORKER --list")"
assert_allow "longer var name sharing a prefix"          "$(j "${MOG_VAR}X=1 bash $MERGE_ON_GREEN")"
assert_deny "1813 backstop over-deny (chief X ruling 07:05): assignment as an ARGUMENT, not a prefix"   "$(j "bash $STOP_WORKER --dry-run ${SW_VAR}=9")"
assert_allow "non-Bash/PowerShell tool"                  '{"tool_name":"Read","tool_input":{"file_path":"/tmp/x"}}'
assert_allow "bypass: ENV_PREFIX_GUARD_OK=1 in the hook env" "$(j "${MOG_VAR}=1 bash $MERGE_ON_GREEN")" "ENV_PREFIX_GUARD_OK=1"

TMPDIR_F=$(mktemp -d)
assert_allow "registry file missing"        "$(j "${MOG_VAR}=1 bash $MERGE_ON_GREEN")" "CHOKEPOINT_REGISTRY=$TMPDIR_F/nope.json"
printf '[1,2,3]\n' >"$TMPDIR_F/bad.json"
assert_allow "registry not a JSON object"   "$(j "${MOG_VAR}=1 bash $MERGE_ON_GREEN")" "CHOKEPOINT_REGISTRY=$TMPDIR_F/bad.json"
rm -rf "$TMPDIR_F"
assert_allow "empty stdin"                  ''

assert_allow "3914 word boundary: seam prefix + tools/cargo.sh is not go.sh" "$(j "HIMMEL_REPO=/x bash tools/cargo.sh")"
assert_allow "3914 word boundary: env -S naming tools/cargo.sh" "$(j "env -S 'bash tools/cargo.sh'")"
assert_deny "3914 word boundary control: seam prefix + ./go.sh" "$(j "HIMMEL_REPO=/x bash ./go.sh")"
assert_deny "3914 word boundary control: seam prefix + \$x\"go.sh\" (x empty)" "$(j "HIMMEL_REPO=/x bash \$x\"go.sh\"")"
assert_deny "3914 word boundary control: env -S naming go.sh" "$(j "env -S 'bash scripts/handover/chief-kit/go.sh'")"

GOK='scripts/handover/chief-kit'
assert_deny "3921 setsid -f: VAR= prefix, globbed go.sh"          "$(j "HIMMEL_CONSOLE_LEG=1 setsid -f bash $GOK/g*.sh")"
assert_deny "3921 setsid -f: export, ? glob"                      "$(j "export HIMMEL_CONSOLE_LEG=1; setsid -f bash $GOK/g?.sh")"
assert_deny "3921 setsid -f: env assignment, [] glob"             "$(j "env HIMMEL_CONSOLE_LEG=1 setsid -f bash $GOK/go.s[h]")"
assert_deny "3921 setsid -f: read, brace"                         "$(j "read -r HIMMEL_CONSOLE_LEG <<<1; setsid -f bash $GOK/{go}.sh")"
assert_deny "3921 setsid -f: printf -v, ANSI-C word"              "$(j "printf -v HIMMEL_CONSOLE_LEG 1; setsid -f bash $GOK/"'$'"'go.sh'")"
assert_deny "3921 setsid -f: \$var piece in the path word"        "$(j "HIMMEL_CONSOLE_LEG=1 setsid -f bash $GOK/\$n.sh")"
assert_deny "3921 at: VAR= prefix, globbed go.sh"                 "$(j "echo 'HIMMEL_CONSOLE_LEG=1 bash $GOK/g*.sh' | at now")"
assert_deny "3921 at: export, ? glob"                             "$(j "echo 'export HIMMEL_CONSOLE_LEG=1; bash $GOK/g?.sh' | at now")"
assert_deny "3921 at: env assignment, [] glob"                    "$(j "echo 'env HIMMEL_CONSOLE_LEG=1 bash $GOK/go.s[h]' | at now")"
assert_deny "3921 at: read, brace"                                "$(j "echo 'read -r HIMMEL_CONSOLE_LEG <<<1; bash $GOK/{go}.sh' | at now")"
assert_deny "3921 at: printf -v, \$var piece"                     "$(j "echo 'printf -v HIMMEL_CONSOLE_LEG 1; bash $GOK/\$n.sh' | at now")"
assert_deny "3921 double-fork: seam write + globbed merge"        "$(j "( (sleep 1; HIMMEL_CONSOLE_LEG=1 exec bash scripts/handover/merge-on-g*.sh) & )")"
assert_deny "3921 codex-1: unset marker beside globbed go.sh"     "$(j "unset HIMMEL_CONSOLE_LEG; setsid -f bash $GOK/g*.sh")"
assert_deny "3921 codex-1: BASH_ENV beside globbed go.sh"         "$(j "BASH_ENV=/tmp/x setsid -f bash $GOK/g*.sh")"
assert_deny "3921 codex-1: extdebug beside globbed merge"         "$(j "setsid -f bash -O extdebug scripts/handover/merge-on-g*.sh")"
assert_deny "3921 r2: env -u (one space) beside a chokepoint"     "$(j "setsid -f env -u HIMMEL_CONSOLE_LEG bash $MERGE_ON_GREEN")"
assert_deny "3921 r2: env --unset= beside a chokepoint"           "$(j "setsid -f env --unset=HIMMEL_CONSOLE_LEG bash $MERGE_ON_GREEN")"
assert_deny "3921 r3: env -uNAME (attached) beside a chokepoint"  "$(j "setsid -f env -uHIMMEL_CONSOLE_LEG bash $MERGE_ON_GREEN")"
assert_deny "3921 r3: env -iu NAME (clustered) beside a chokepoint" "$(j "setsid -f env -iu HIMMEL_CONSOLE_LEG bash $MERGE_ON_GREEN")"
assert_deny "3921 r3: env --unset NAME beside a chokepoint"       "$(j "setsid -f env --unset HIMMEL_CONSOLE_LEG bash $MERGE_ON_GREEN")"
assert_deny "3921 r3: env -C dir beside a chokepoint"             "$(j "setsid -f env -C / bash $MERGE_ON_GREEN")"
assert_allow "3921 r3: plain chokepoint call, no env option"      "$(j "bash $MERGE_ON_GREEN --jira-transition")"
assert_allow "3921 r3: env NAME=v (no option) with chokepoint flag" "$(j "env FOO=1 bash $MERGE_ON_GREEN --jira-transition")"
assert_deny "3921 BASH_ENV beside a chokepoint"                   "$(j "BASH_ENV=/tmp/x bash $MERGE_ON_GREEN")"
assert_deny "3921 exported BASH_FUNC_ beside a chokepoint"        "$(j "export 'BASH_FUNC_printf%%=() { :; }'; bash $MERGE_ON_GREEN")"
assert_deny "3921 SHELLOPTS beside a chokepoint"                  "$(j "SHELLOPTS=xtrace bash $MERGE_ON_GREEN")"
assert_deny "3921 BASHOPTS beside a chokepoint"                   "$(j "BASHOPTS=extdebug bash $MERGE_ON_GREEN")"
assert_deny "3921 extdebug (shopt) beside a chokepoint"           "$(j "shopt -s extdebug; bash $MERGE_ON_GREEN")"
assert_deny "3921 extdebug (-O) beside a chokepoint"              "$(j "bash -O extdebug $MERGE_ON_GREEN")"
assert_deny "3921 clear: env -u HIMMEL_CONSOLE_LEG + merge"       "$(j "env -u HIMMEL_CONSOLE_LEG setsid -f bash $MERGE_ON_GREEN")"
assert_deny "3921 clear: double-fork env -u marker + merge"       "$(j "( (sleep 1; env -u HIMMEL_CONSOLE_LEG bash $MERGE_ON_GREEN) & )")"
assert_deny "3921 clear: unset marker then detached merge"        "$(j "unset HIMMEL_CONSOLE_LEG; setsid -f bash $MERGE_ON_GREEN")"
assert_deny "3921 clear: env --unset=seam inside at"              "$(j "echo 'env --unset=HIMMEL_CONSOLE_LEG bash $GOK/go.sh' | at now")"
assert_allow "3921 literal merge, no seam write"                  "$(j "bash $MERGE_ON_GREEN")"
assert_allow "3921 literal merge --jira-transition"               "$(j "bash $MERGE_ON_GREEN --jira-transition")"
assert_allow "3921 literal go.sh as the chief kit calls it"     "$(j "bash $GOK/go.sh 1515 0123456789abcdef0123456789abcdef01234567")"
assert_allow "3921 setsid -f literal merge"                       "$(j "setsid -f bash $MERGE_ON_GREEN")"
assert_allow "3921 at literal merge"                              "$(j "echo 'bash $MERGE_ON_GREEN' | at now")"
assert_allow "3921 a glob over scripts with no seam write"        "$(j "ls scripts/handover/*.sh")"
assert_deny "3921 unset beside a globbed scripts/ word (over-deny)" "$(j "unset FOO; ls scripts/handover/*.sh")"
assert_allow "3921 unset of an unrelated var, no scripts/ glob"    "$(j "unset FOO; ls docs")"

assert_allow "3921 C1 printf with an ANSI-C tab/newline"      "$(j 'printf $'"'"'a\tb\n'"'")"
# shellcheck disable=SC2016
assert_allow "3921 C1 IFS=ANSI-C tab in a read loop"         "$(j 'while IFS=$'"'"'\t'"'"' read -r a b; do echo $a; done < f')"
assert_allow "3921 C1 cut -d ANSI-C tab then export"          "$(j 'cut -d$'"'"'\t'"'"' -f1 f; export LC_ALL=C')"
assert_allow "6015 command position, no execution (was deny): 3921 r11 (was C1 allow) printf over a scripts glob"  "$(j "printf '%s\\n' scripts/hooks/*.sh")"
assert_allow "3921 r11 (was C1 allow) grep env over a scripts glob" "$(j "grep -ln env scripts/hooks/*.sh")"
assert_deny "3921 r11 (was C1 allow) git log glob then read"       "$(j "git log -- scripts/hooks/*.sh; read -r x")"
assert_deny "3921 I1 declare +x then setsid merge"   "$(j "declare +x HIMMEL_CONSOLE_LEG; setsid -f bash $MERGE_ON_GREEN")"
assert_deny "3921 I1 typeset +x"                     "$(j "typeset +x HIMMEL_CONSOLE_LEG; setsid -f bash $MERGE_ON_GREEN")"
assert_deny "3921 I1 declare +rx"                    "$(j "declare +rx HIMMEL_CONSOLE_LEG; setsid -f bash $MERGE_ON_GREEN")"
assert_deny "3921 I1 env \$x -u NAME"                "$(j "env \$x -u HIMMEL_CONSOLE_LEG bash $MERGE_ON_GREEN")"
assert_deny "3921 I1 env \$x-uNAME"                  "$(j "env \$x-uHIMMEL_CONSOLE_LEG bash $MERGE_ON_GREEN")"
assert_deny "3921 I1 globbed env binary -u"          "$(j "/usr/bin/en? -u HIMMEL_CONSOLE_LEG bash $MERGE_ON_GREEN")"
assert_deny "3921 I1 unset \${!PREFIX*} in a subshell" "$(j "( (unset \${!HIMMEL_CON*}; exec bash $MERGE_ON_GREEN) & )")"
assert_deny "3921 I1 export -n \${!PREFIX@}"         "$(j "export -n \${!HIMMEL_@}; bash $MERGE_ON_GREEN")"
assert_deny "3921 I1 exec -c"                        "$(j "( (exec -c bash $MERGE_ON_GREEN) & )")"
assert_deny "3921 r5 detached exec -c beside a globbed kit path" "$(j "setsid -f exec -c bash scripts/handover/chief-kit/g*.sh")"
assert_deny "3921 r2 I-A unset of an ANSI-C-split name"   "$(j "setsid -f bash -c 'unset HIMMEL_CON\$'\"'\"'SOLE_WORKER'\"'\"'; bash $MERGE_ON_GREEN'")"
assert_deny "3921 r2 I-A unset of a command-substituted name" "$(j "unset \$(echo HIMMEL_CONSOLE_LEG); setsid -f bash $MERGE_ON_GREEN")"
assert_deny "3921 r2 I-A unset of a concatenated name"    "$(j "n=HIMMEL_CONSOLE; unset \${n}_LEG; setsid -f bash $MERGE_ON_GREEN")"
assert_deny "3921 r2 I-B globbed env --ignore-environment" "$(j "/usr/bin/en? --ignore-environment bash $MERGE_ON_GREEN")"
assert_deny "3921 r2 I-B globbed env --unset=NAME"         "$(j "/usr/bin/en? --unset=HIMMEL_CONSOLE_LEG bash $MERGE_ON_GREEN")"
assert_deny "3921 r2 I-B env bare dash"                    "$(j "\$e - bash $MERGE_ON_GREEN")"
assert_allow "3921 r2 unset with no chokepoint word"       "$(j "unset FOO; echo hi")"
assert_deny "3921 r3 fully \\U-encoded path word"  "$(j "setsid -f env FOO=1 \$'\\U0000002fbin\\U0000002fsh'")"
assert_deny "3921 r3 \\c control escape word"      "$(j "setsid -f env FOO=1 \$'\\cAx'")"
assert_deny "3921 r3 \\e escape word"              "$(j "setsid -f env FOO=1 \$'\\e[0m'")"
assert_allow "3921 r3 printf ANSI-C newline/tab/quote" "$(j "printf \$'a\\tb\\n\\'c\\\\'; export LC_ALL=C")"
assert_deny "3921 r8 held env -i then a globbed kit path"  "$(j "e=/usr/bin/env; setsid -f \"\$e\" -i bash scripts/handover/chief-kit/g*.sh")"
assert_deny "3921 r8 held env -u X then a globbed kit path" "$(j "setsid -f \"\$e\" -u X scripts/handover/chief-kit/g*.sh")"
assert_deny "3921 r9 lanes .. segment + glob"      "$(j "STOP_WORKER_GRACE_SECS=0 setsid -f bash scripts/lanes/../lanes/stop-w*.sh")"
assert_deny "3921 r9 lanes /./ segment + glob"     "$(j "STOP_WORKER_GRACE_SECS=0 setsid -f bash scripts/lanes/./stop-w*.sh")"
assert_deny "3921 r9 scripts// double slash"       "$(j "STOP_WORKER_GRACE_SECS=0 setsid -f bash scripts//lanes/stop-w*.sh")"
assert_deny "3921 r9 lib .. segment + glob"        "$(j "FLEET_CAP_OK=1 setsid -f bash scripts/lib/../lib/usage-pre*.sh")"
assert_deny "3921 r9 env -i quiet-run .. glob"     "$(j "setsid -f env -i bash scripts/x/../quiet-r*.sh")"
assert_deny "3921 r9 handover .. segment + glob"   "$(j "setsid -f env FOO=1 bash scripts/handover/../handover/chief-kit/g*.sh")"
assert_deny "3921 r10 absolute path .. segment + glob"  "$(j "STOP_WORKER_GRACE_SECS=0 setsid -f bash /abs/himmel/scripts/lanes/../lanes/stop-w*.sh")"
assert_deny "3921 r10 leading dir scripts// + glob"     "$(j "STOP_WORKER_GRACE_SECS=0 setsid -f bash x/scripts//lanes/stop-w*.sh")"
assert_deny "3921 r10 absolute path /./ segment + glob" "$(j "FLEET_CAP_OK=1 setsid -f bash /abs/scripts/lib/./usage-pre*.sh")"
assert_deny "3921 r11 quote-split segment before a glob"  "$(j "HIMMEL_CONSOLE_LEG=1 setsid -f bash scripts/handover/con\"sole\"-kit/g*.sh")"
assert_deny "3921 r11 backslash-split segment before a glob" "$(j "HIMMEL_CONSOLE_LEG=1 setsid -f bash scripts/handover/con\\sole-kit/g*.sh")"
assert_deny "3921 r11 \$v piece before a glob"            "$(j "HIMMEL_CONSOLE_LEG=1 setsid -f bash scripts/handover/\$v/g*.sh")"
assert_allow "3921 r11 ls of a scripts glob, no write token"   "$(j "ls scripts/*.sh")"
assert_allow "3921 r11 grep over a scripts glob, no write token" "$(j "grep x scripts/cr/*")"
assert_allow "3921 I1 control: plain chokepoint call" "$(j "bash $MERGE_ON_GREEN --jira-transition")"
assert_allow "4095 no relief (glob/quote): ledger-append amend: --id, --set k=v, ? in the reason" "$(j "bash scripts/cr/ledger-append.sh amend --id 4 --set verdict=deferred --set deferred_to=PROJ-3929 --reason \"see scripts/hooks/x? why?\"")"
assert_allow "4779 grep -i over a scripts glob"      "$(j "grep -i foo scripts/hooks/*.sh")"
assert_allow "4779 sed -i over a scripts glob (not a seam or env write)" "$(j "sed -i s/a/b/ scripts/hooks/*.sh")"
assert_allow "4779 diff -u over a scripts glob"      "$(j "diff -u scripts/a.sh scripts/b*.sh")"
assert_allow "4779 ls -i / sort -u over a scripts glob" "$(j "ls -i scripts/hooks/*.sh; sort -u scripts/hooks/*.sh")"
assert_allow "4779 grep -n -i with a quoted pattern beside a chokepoint word" "$(j "grep -n -i 'title' $MERGE_ON_GREEN")"
assert_allow "4779 sed -n beside a chokepoint word, piped into grep -i -E" "$(j "sed -n 1,60p $MERGE_ON_GREEN | grep -i -E '^#'")"
assert_allow "4779 sed -i on a scratch file, then a scripts glob" "$(j "sed -i 's/a/b/' /tmp/scratch.txt; ls scripts/hooks/g*.sh")"
assert_allow "4779 python3 - heredoc reading a chokepoint file" "$(j "python3 - $MERGE_ON_GREEN <<'EOF'
import sys
print(open(sys.argv[1]).read()[:80])
EOF")"
assert_allow "4779 gh api -i beside a scripts glob" "$(j "gh api -i repos/o/r; ls scripts/hooks/g*.sh")"
assert_deny "4779 sed e command running env -i over a scripts glob" "$(j "sed '1e env -i bash' scripts/hooks/x*.sh")"
# shellcheck disable=SC2016 # the $E is probe text, not an expansion
assert_deny "4779 sed e command running \$E -i (no env word)" "$(j 'sed -n "1e $E -i bash" scripts/hooks/x*.sh')"
assert_deny "4779 sed e command running env -i beside a chokepoint word" "$(j "sed '1e env -i bash x' $MERGE_ON_GREEN")"
assert_deny "4779 grep -i into a file that is then run" "$(j "grep -i x scripts/hooks/*.sh > /tmp/r.sh; bash /tmp/r.sh")"
assert_deny "4779 grep -i piped into sh" "$(j "grep -i x scripts/hooks/*.sh | sh")"
assert_deny "4779 sudo -u before grep -i" "$(j "sudo -u root grep -i x scripts/hooks/*.sh")"
assert_deny "4779 xargs -i over a scripts glob" "$(j "ls f | xargs -i bash scripts/hooks/g*.sh")"
assert_deny "4779 sudo -i beside a chokepoint word" "$(j "grep -n x f; sudo -i bash $MERGE_ON_GREEN")"
assert_deny "4779 an assignment prefix voids the git relief" "$(j "PAGER='env -i' git log -i scripts/hooks/*.sh")"
assert_deny "4779 an exec-capable interpreter keeps its -i counted" "$(j "python3 -c 'import os; os.execvp(\"x\", [])' -i $MERGE_ON_GREEN")"
# shellcheck disable=SC2016 # the $( is probe text, not an expansion
assert_deny "4779 -i in a substitution's output stage" "$(j 'cat $(grep -il x f) scripts/hooks/*.sh; $(echo env) -i bash scripts/hooks/g*.sh')"
AMP='&'
# shellcheck disable=SC2016 # the $f is probe text, not an expansion
assert_allow "12994 while read of a plain name, then a scripts glob read" "$(j 'while read -r f; do wc -l "$f"; done < list.txt; ls scripts/ci/*.sh')"
assert_allow "12994 read of a plain name, then a scripts glob read" "$(j "read -r line; ls scripts/ci/*.sh")"
assert_allow "12994 grep -i and a scripts pathspec" "$(j "git ls-files | grep -i -E 'slot'; git grep -n x -- 'scripts/**/*slot*'")"
assert_deny "12994 control: read into an upper-case name from a scripts glob" "$(j "read -r PAGER < scripts/hooks/x*.sh")"
assert_deny "12994 control: read with a heredoc beside a scripts glob" "$(j "read -r f <<<x; git log scripts/*.sh")"
# shellcheck disable=SC2016 # the $n is probe text, not an expansion
assert_deny "12994 control: read of an expansion beside a scripts glob" "$(j 'read -r $n; ls scripts/ci/*.sh')"
assert_deny "12994 control: read of a seam var beside a scripts glob" "$(j "read -r ${MOG_VAR}; ls scripts/ci/*.sh")"
assert_deny "12994 control: nohup env -i on a chokepoint" "$(j "nohup env -i bash $MERGE_ON_GREEN ${AMP}")"
assert_deny "12994 control: setsid env -u on a globbed path" "$(j "setsid -f env -u X bash scripts/hooks/g*.sh")"
assert_allow "4572 env inside a hyphenated file name beside a scripts glob" "$(j "git grep -l block-chokepoint-env-prefix -- 'scripts/*test*'")"
assert_allow "4572 eval as a directory name" "$(j "cat scripts/eval/*.sh")"
assert_allow "4572 read inside a hyphenated file name" "$(j "ls scripts/hooks/block-read-secrets*")"
assert_allow "4572 env inside a dotted file name beside a scripts glob" "$(j "cat scripts/cr/pr-check-env.sh scripts/hooks/g*.sh")"
assert_allow "4572 find -printf beside a scripts glob" "$(j "find scripts/hooks/g*.sh -printf '%p'")"
assert_allow "4572 stat --printf= beside a scripts glob" "$(j "stat --printf='%n' scripts/hooks/g*.sh")"
assert_allow "4572 a -printf at a word end beside a scripts glob" "$(j "find scripts/hooks/g*.sh -printf")"
assert_deny "4572 process.env beside a scripts glob" "$(j "node -e 'process.env.FOO=1' scripts/hooks/g*.sh")"
assert_allow "4572 a bare .env beside a scripts glob" "$(j "cat .env scripts/hooks/g*.sh")"
assert_allow "4572 .env.example (data in a read-only stage)" "$(j "cat .env.example scripts/hooks/g*.sh")"
assert_deny "4572 /usr/bin/env still counts as the env verb" "$(j "/usr/bin/env FOO=1 bash scripts/hooks/g*.sh")"
assert_deny "4572 eval after a separator still counts" "$(j "true;eval bash scripts/hooks/g*.sh")"
assert_allow "4933 grep -l export over a scripts glob" "$(j "grep -l export scripts/hooks/*.sh | sort")"
assert_allow "4933 git grep read over a scripts glob" "$(j "git grep -n read -- 'scripts/*/x.sh'")"
assert_allow "4933 cat piped to grep eval over a scripts glob" "$(j "cat scripts/hooks/g*.sh | grep eval")"
assert_allow "6015 command position, no execution (was deny): 4933 sed beside a scripts glob" "$(j "sed 1d scripts/hooks/g*.sh | grep eval")"
assert_allow "4933 grep printf over a scripts glob" "$(j "grep printf scripts/hooks/*.sh | sort")"
assert_deny "4933 control: real env prefix, quoted glob path" "$(j "BASH_ENV=x bash 'scripts/hooks/g*.sh'")"
assert_deny "4933 control: real env prefix, ./ glob path" "$(j "BASH_ENV=x bash ./scripts/hooks/g*.sh")"
assert_deny "4933 control: real env prefix, absolute glob path" "$(j "BASH_ENV=x bash /home/u/h/scripts/hooks/g*.sh")"
assert_deny "4933 control: export heading a stage beside a scripts glob" "$(j "export FOO=1; ls scripts/hooks/*.sh")"
assert_allow "6015 command position, no execution (was deny): 4933 printf heading a stage beside a scripts glob" "$(j "ls scripts/hooks/*.sh | printf x")"
# shellcheck disable=SC2016 # the $D is the literal command text under test
assert_allow "6015 command position, no execution (was deny): 4933 a hard \$var path word" "$(j 'grep env scripts/$D/x.sh')"
assert_allow "6015 command position, no execution (was deny): 4933 a // path word" "$(j "grep env scripts//hooks/x.sh")"
assert_deny "4933 control: a grouped path word keeps the deny" "$(j "grep env scripts/(a|b)/x.sh")"
assert_deny "4933 control: env -u clear beside a glob keeps the deny" "$(j "grep x scripts/hooks/*.sh; env -u BASH_ENV true")"
NL=$'\n'
H4954='n=HIMMEL_CONSOLE_LEG; ls scripts/hooks/*.sh'
T4954='bash scripts/handover/merge-on-green.sh'
# shellcheck disable=SC2016 # $n and $x are the literal command text under test
{
assert_deny "4954 newline, export \$n=1"          "$(j "${H4954}${NL}export \"\$n=1\"${NL}${T4954}")"
assert_deny "4954 newline, brace group export"    "$(j "${H4954}${NL}{ export \"\$n=1\"; }${NL}${T4954}")"
assert_deny "4954 newline, command export"        "$(j "${H4954}${NL}command export \"\$n=1\"${NL}${T4954}")"
assert_deny "4954 newline, backslash-escaped export" "$(j "${H4954}${NL}\\export \"\$n=1\"${NL}${T4954}")"
assert_deny "4954 newline, printf -v"             "$(j "${H4954}${NL}printf -v \"\$n\" 1${NL}${T4954}")"
assert_deny "4954 newline, eval"                  "$(j "${H4954}${NL}eval \"\$x\"${NL}${T4954}")"
assert_deny "4954 newline, env \$x bash"          "$(j "${H4954}${NL}env \"\$x\" ${T4954}")"
assert_deny "4954 same line, command export"      "$(j "${H4954}; command export \"\$n=1\"; ${T4954}")"
assert_deny "4954 same line, builtin export"      "$(j "${H4954}; builtin export \"\$n=1\"; ${T4954}")"
assert_deny "4954 same line, time eval"           "$(j "${H4954}; time eval \"\$x\"; ${T4954}")"
assert_deny "4954 same line, brace group export"  "$(j "${H4954}; { export \"\$n=1\"; }; ${T4954}")"
assert_deny "4954 same line, backslash-escaped export" "$(j "${H4954}; \\export \"\$n=1\"; ${T4954}")"
assert_deny "4954 then export"                    "$(j "${H4954}; if true; then export \"\$n=1\"; fi; ${T4954}")"
assert_deny "4954 do export"                      "$(j "${H4954}; for i in 1; do export \"\$n=1\"; done; ${T4954}")"
assert_deny "4954 negated export"                 "$(j "${H4954}; ! export \"\$n=1\"; ${T4954}")"
assert_deny "4954 if negated export"              "$(j "${H4954}; if ! export \"\$n=1\"; then :; fi; ${T4954}")"
assert_deny "4954 escaped command wrapper"        "$(j "${H4954}; \\command export \"\$n=1\"; ${T4954}")"
assert_deny "4954 case arm export"               "$(j "${H4954}; case x in x) export \"\$n=1\";; esac; ${T4954}")"
assert_deny "4954 else export"                  "$(j "${H4954}; if false; then :; else export \"\$n=1\"; fi; ${T4954}")"
}
assert_allow "4954 control: grep export after a newline" "$(j "ls scripts/hooks/*.sh${NL}grep -l export scripts/hooks/g*.sh")"
assert_allow "4954 control: command grep export"         "$(j "command grep -l export scripts/hooks/*.sh | sort")"
assert_deny "4572 printf -v still counts" "$(j "printf -v X 1; bash scripts/hooks/x*.sh")"
# shellcheck disable=SC2016 # the $h, $P and $f are probe text, not expansions
assert_deny "4572 a heredoc probe that is then run stays denied" "$(j 'cat > /tmp/hookprobe.sh <<'"'"'EOF'"'"'
h=block-x
f="scripts/hooks/$h.sh"
printf '"'"'%s'"'"' "$P" | timeout 30 bash "$f"
EOF
bash /tmp/hookprobe.sh')"
CASES=$((CASES + 1))
if grep -q "it matched the word printf" <<<"$ERR"; then
    echo "PASS 4572 the probe refusal names its trigger"
else
    echo "FAIL 4572 the probe refusal names its trigger -- got: $ERR"
    FAILED=$((FAILED + 1))
fi
assert_allow "3955 grep -n of a chokepoint file"     "$(j "grep -n deferred scripts/cr/clear-review-marker.sh")"
assert_allow "3955 grep -i beside a chokepoint word" "$(j "grep -i deferred scripts/cr/clear-review-marker.sh")"
assert_allow "3955 diff -u beside a chokepoint word" "$(j "diff -u $MERGE_ON_GREEN /tmp/x.sh")"
assert_deny "3955 no relief (glob/quote), main verdict: --long-option VAR=x argument, no chokepoint named" "$(j "bash scripts/cr/ledger-append.sh amend --set ${MOG_VAR}=1 --reason \"scripts/hooks/x?\"")"
assert_deny "3955 env -i, then a globbed kit path"       "$(j "setsid -f env -i bash scripts/handover/chief-kit/g*.sh")"
assert_deny "3955 env -i after grep in another segment"  "$(j "grep x f; env -i bash scripts/handover/chief-kit/g*.sh")"
assert_deny "3955 env -i in a subshell after grep"       "$(j "grep x \$(env -i bash scripts/handover/chief-kit/g*.sh)")"
assert_deny "3955 env with an option beside grep -i"     "$(j "grep -i x f; env -u HIMMEL_CONSOLE_LEG bash $MERGE_ON_GREEN")"
assert_deny "3955 env -i beside a chokepoint word"       "$(j "env -i bash $MERGE_ON_GREEN")"
assert_deny "3955 seam assignment beside a globbed kit path" "$(j "${MOG_VAR}=1 setsid -f bash scripts/handover/chief-kit/g*.sh")"
assert_deny "3955 env VAR=x (no long option) then a globbed kit path" "$(j "setsid -f env --ignore-environment ${MOG_VAR}=1 bash scripts/handover/chief-kit/g*.sh")"
assert_deny "3955 env option operand then -i (--chdir /tmp -i)" "$(j "/usr/bin/en? --chdir /tmp -i bash scripts/handover/chief-kit/g*.sh")"
assert_deny "3955 env option operand then -i beside a chokepoint word" "$(j "/usr/bin/en? --chdir /tmp -i bash $MERGE_ON_GREEN")"
BSNL=$'\\\n'
assert_deny "3955 globbed env, backslash-newline, then -i"   "$(j "/usr/bin/en? ${BSNL}-i bash scripts/handover/chief-kit/g*.sh")"
assert_deny "3955 globbed env, backslash-newline, -i beside a chokepoint word" "$(j "/usr/bin/en? ${BSNL}-i bash $MERGE_ON_GREEN")"
assert_deny "3955 env short option operand then -u"    "$(j "/usr/bin/en? -C /tmp -u HIMMEL_CONSOLE_LEG bash scripts/handover/chief-kit/g*.sh")"
assert_deny "3955 env, 2>/dev/null, -i"   "$(j '/usr/bin/en? 2>/dev/null -i bash scripts/handover/chief-kit/go.sh')"
assert_deny "3955 env, 2>&1, -i"          "$(j '/usr/bin/en? 2>&1 -i bash scripts/handover/chief-kit/go.sh')"
assert_deny "3955 env, >&2, -u PATH"      "$(j '/usr/bin/en? >&2 -u PATH bash scripts/handover/chief-kit/go.sh')"
assert_deny "3955 env, </dev/null, -i"    "$(j '/usr/bin/en? </dev/null -i bash scripts/handover/chief-kit/go.sh')"
assert_deny "3955 env, > file (spaced), -i" "$(j '/usr/bin/en? > /tmp/o -i bash scripts/handover/chief-kit/go.sh')"
# shellcheck disable=SC2016 # the $( and backtick are the probe text, not expansions
assert_deny "3955 env, \$(true), -i"    "$(j '/usr/bin/en? $(true) -i bash scripts/handover/merge-on-green.sh')"
# shellcheck disable=SC2016 # the backtick is the probe text, not an expansion
assert_deny "3955 env, backticks, -i"   "$(j '/usr/bin/en? `true` -i bash scripts/handover/merge-on-green.sh')"
assert_deny "3955 zsh en(v|x) -i"         "$(j '/usr/bin/en(v|x) -i bash scripts/handover/chief-kit/go.sh')"
assert_deny "3955 zsh (env) -i"           "$(j '/usr/bin/(env) -i bash scripts/handover/chief-kit/go.sh')"
assert_deny "3955 env name split by backslash-newline" "$(j "/usr/bin/e${BSNL}nv -i bash scripts/handover/chief-kit/g*.sh")"
assert_deny "3955 seam arm after 2>/dev/null --debug" "$(j '/usr/bin/en? 2>/dev/null --debug ARMAUTOMERGE=1 bash scripts/h*/m*.sh')"
assert_deny "3955 bwrap --unsetenv worker var" "$(j 'bwrap --unsetenv HIMMEL_CONSOLE_LEG --dev-bind / / bash scripts/handover/chief-kit/go.sh')"
assert_deny "3955 bwrap --unsetenv seam"    "$(j "bwrap --unsetenv ${MOG_VAR} --dev-bind / / bash $MERGE_ON_GREEN")"
assert_deny "3955 flatpak-spawn --unset-env" "$(j 'flatpak-spawn --unset-env=HIMMEL_CONSOLE_LEG bash scripts/handover/chief-kit/go.sh')"
assert_deny "3955 systemd-run --unset-environment" "$(j 'systemd-run --user --unset-environment=HIMMEL_CONSOLE_LEG bash scripts/handover/chief-kit/go.sh')"
assert_deny "3955 nix develop -i -c"        "$(j 'nix develop -i -c bash scripts/handover/chief-kit/go.sh')"
assert_deny "3955 sudo -i"                  "$(j 'sudo -i bash scripts/handover/chief-kit/go.sh')"
assert_deny "3955 su - root -c"             "$(j 'su - root -c scripts/handover/chief-kit/go.sh')"
assert_deny "4049 setpriv --reset-env"                  "$(j 'setpriv --reset-env bash scripts/handover/chief-kit/go.sh')"
assert_deny "4049 setpriv --reset-env after --reuid"    "$(j 'setpriv --reuid 1000 --reset-env bash scripts/handover/chief-kit/go.sh')"
assert_deny "4049 setpriv --reset-env then --reuid"     "$(j 'setpriv --reset-env --reuid 1000 bash scripts/handover/chief-kit/go.sh')"
assert_deny "4049 setpriv abbreviated --reset"          "$(j 'setpriv --reset bash scripts/handover/chief-kit/go.sh')"
assert_deny "4049 setpriv shortest unique --res"        "$(j 'setpriv --res bash scripts/handover/chief-kit/go.sh')"
assert_deny "4049 path-qualified setpriv --reset-env"   "$(j '/usr/bin/setpriv --reset-env bash scripts/handover/chief-kit/go.sh')"
assert_deny "4049 setpriv --reset-env beside merge-on-green" "$(j "setpriv --reset-env bash $MERGE_ON_GREEN")"
assert_deny "4049 nix-shell --pure --run"               "$(j "nix-shell --pure --run 'bash scripts/handover/chief-kit/go.sh'")"
assert_deny "4049 nix-shell --pure after -p"            "$(j "nix-shell -p bash --pure --run 'bash scripts/handover/chief-kit/go.sh'")"
assert_deny "4049 nix-shell --pure bare script"         "$(j 'nix-shell --pure bash scripts/handover/chief-kit/go.sh')"
assert_deny "4049 nix shell --ignore-environment"       "$(j 'nix shell --ignore-environment nixpkgs#bash -c bash scripts/handover/chief-kit/go.sh')"
assert_allow "4049 setpriv without --reset-env"         "$(j 'setpriv --ruid 1000 bash scripts/handover/chief-kit/go.sh')"
assert_allow "4049 nix-shell without --pure"            "$(j "nix-shell --run 'bash scripts/handover/chief-kit/go.sh'")"
assert_allow "4049 nix-shell --keep without --pure"     "$(j "nix-shell --keep FOO --run 'bash scripts/handover/chief-kit/go.sh'")"
assert_allow "4049 timeout -k keeps the environment"    "$(j 'timeout -k 5 10 bash scripts/handover/chief-kit/go.sh')"
assert_allow "4049 timeout --kill-after= keeps it"      "$(j 'timeout --kill-after=5 10 bash scripts/handover/chief-kit/go.sh')"
assert_deny "3955 ENV -i (any case)"        "$(j 'ENV -i bash scripts/handover/chief-kit/go.sh')"
assert_deny "3955 PATH= before grep"        "$(j 'PATH=/attacker/bin grep -i scripts/handover/merge-on-green.sh')"
assert_deny "3955 LD_PRELOAD= before grep"  "$(j 'LD_PRELOAD=/x/y.so grep -i scripts/handover/merge-on-green.sh')"
assert_deny "3955 GREP_OPTIONS= before grep" "$(j 'GREP_OPTIONS=--foo grep -i scripts/handover/merge-on-green.sh')"
assert_deny "3955 attached redirection hides the env word" "$(j '/usr/bin/en?>/dev/null -i bash scripts/handover/chief-kit/g*.sh')"
assert_deny "3955 quoted operand with a space, then -i" "$(j '/usr/bin/en? --chdir "/tmp/a b" -i bash scripts/handover/chief-kit/g*.sh')"
# shellcheck disable=SC2016 # the $( is probe text, not an expansion
assert_deny "3955 env, \$(true; true), -i" "$(j '/usr/bin/en? $(true; true) -i bash scripts/handover/chief-kit/g*.sh')"
# shellcheck disable=SC2016 # the $( is probe text, not an expansion
assert_deny "3955 seam in \$( ) after long option" "$(j 'echo --flag $(ARMAUTOMERGE=1 bash scripts/h*/m*.sh)')"

assert_allow "4095 quiet-run suite -- run-shell-tests.sh --impacted" "$(j "bash $QR suite -- bash scripts/ci/run-shell-tests.sh --impacted 5b0decc27..HEAD")"
assert_allow "4095 run-shell-tests.sh --impacted (bare)"            "$(j "bash scripts/ci/run-shell-tests.sh --impacted origin/main..HEAD")"
assert_allow "4095 --update beside a chokepoint word"               "$(j "bash $QR suite -- bash scripts/x.sh --update")"
assert_allow "4095 --unsorted / --ignored beside a chokepoint word" "$(j "bash $QR suite -- bash scripts/x.sh --unsorted --ignored")"
assert_deny "4095 env --ignore-environment beside quiet-run"      "$(j "env --ignore-environment bash $QR suite -- bash scripts/x.sh")"
assert_deny "4095 env --ignore (abbrev) beside quiet-run"         "$(j "/usr/bin/en? --ignore bash $QR suite -- bash scripts/x.sh")"
assert_deny "4095 env --i (abbrev) beside quiet-run"              "$(j "/usr/bin/en? --i bash $QR suite -- bash scripts/x.sh")"
assert_deny "4095 env --unset=X beside quiet-run"                 "$(j "/usr/bin/en? --unset=HIMMEL_SUITE_SLOTS bash $QR suite -- bash scripts/x.sh")"
assert_deny "4095 env --unset X beside quiet-run"                 "$(j "/usr/bin/en? --unset HIMMEL_SUITE_SLOTS bash $QR suite -- bash scripts/x.sh")"
assert_deny "4095 env --un=X (abbrev) beside quiet-run"           "$(j "/usr/bin/en? --un=HIMMEL_SUITE_SLOTS bash $QR suite -- bash scripts/x.sh")"
assert_deny "4095 env -u X beside quiet-run"                      "$(j "/usr/bin/en? -u HIMMEL_SUITE_SLOTS bash $QR suite -- bash scripts/x.sh")"
assert_deny "4095 env -i beside quiet-run"                        "$(j "/usr/bin/en? -i bash $QR suite -- bash scripts/x.sh")"
assert_deny "4095 env -iu X (combined short) beside quiet-run"    "$(j "/usr/bin/en? -iu HIMMEL_SUITE_SLOTS bash $QR suite -- bash scripts/x.sh")"
assert_deny "4095 env bare - beside quiet-run"                    "$(j "/usr/bin/en? - bash $QR suite -- bash scripts/x.sh")"
assert_deny "4095 --ig\"\"nore-environment (quote split)"         "$(j "/usr/bin/en? --ig\"\"nore-environment bash $QR suite -- bash scripts/x.sh")"
# shellcheck disable=SC2016 # the ${x} is probe text, not an expansion
assert_deny "4095 --ig\${x}nore-environment (var split)"          "$(j '/usr/bin/en? --ig${x}nore-environment bash scripts/quiet-run.sh suite -- bash scripts/x.sh')"
assert_deny "4095 --i* glob beside quiet-run"                     "$(j "/usr/bin/en? --i* bash $QR suite -- bash scripts/x.sh")"
assert_deny "4095 --unsetenv beside quiet-run"                    "$(j "bwrap --unsetenv HIMMEL_SUITE_SLOTS --dev-bind / / bash $QR suite -- bash scripts/x.sh")"
assert_deny "4095 --impacted does not mask a later env -i"        "$(j "bash scripts/ci/run-shell-tests.sh --impacted a..b; /usr/bin/en? -i bash $QR suite -- bash scripts/x.sh")"

WT=/home/u/himmel/.claude/worktrees/fix+x
assert_allow "4130 worktree ledger-append amend, exec in a quoted reason" "$(j "bash $WT/scripts/cr/ledger-append.sh amend --id 3 --set verdict=fixed --reason 'the exec line moved'")"
assert_allow "4130 grep beside unset/exec in a .claude worktree path" "$(j "grep -n 'unset exec' $WT/scripts/hooks/x.sh")"
assert_deny "4130 read beside a .git dir path is not relieved"   "$(j "read -r l; cat /r/.git/x/scripts/y.sh")"
assert_deny "4130 a .x dot dir is not relieved"                  "$(j "printf x; bash /r/.x/scripts/y.sh")"
assert_deny "4130 a .a.b dot dir is not relieved"                "$(j "printf x; bash /r/.a.b/scripts/y.sh")"
assert_deny "4130 /.claude/ without worktrees/ is not relieved"  "$(j "printf x; bash /r/.claude/scripts/y.sh")"
WT2=/home/u/r/.claude/worktrees/fix+a
assert_deny "4130 zsh grouping g(o).sh + env -u, worktree path"       "$(j "env -u HIMMEL_CONSOLE_LEG $WT2/scripts/handover/chief-kit/g(o).sh")"
assert_deny "4130 zsh grouping (go).sh + env -u, worktree path"       "$(j "env -u HIMMEL_CONSOLE_LEG $WT2/scripts/handover/chief-kit/(go).sh")"
assert_deny "4130 zsh alternation g(o|zz).sh + env -u, worktree path" "$(j "env -u HIMMEL_CONSOLE_LEG $WT2/scripts/handover/chief-kit/g(o|zz).sh")"
assert_deny "4130 zsh glob flag (#i)GO.sh + env -u, worktree path"    "$(j "env -u HIMMEL_CONSOLE_LEG $WT2/scripts/handover/chief-kit/(#i)GO.sh")"
assert_deny "4130 zsh grouping m(erge-on-green).sh + seam prefix"     "$(j "${MOG_VAR}=1 bash $WT2/scripts/handover/m(erge-on-green).sh")"
assert_deny "4130 scripts/./ beside a write verb"     "$(j "printf x; bash scripts/./x.sh")"
assert_deny "4130 scripts/../ beside a write verb"    "$(j "printf x; bash scripts/../x.sh")"
assert_deny "4130 scripts// beside a write verb"      "$(j "printf x; bash scripts//x.sh")"
assert_deny "4130 scripts/a/../b beside a write verb" "$(j "printf x; bash scripts/a/../b.sh")"
assert_allow "6015 command position, no execution (was deny): 4130 scripts/ trailing /. beside a write verb"  "$(j "printf x; ls scripts/a/.")"
assert_allow "6015 command position, no execution (was deny): 4130 scripts/ trailing /.. beside a write verb" "$(j "printf x; ls scripts/a/..")"
assert_deny "4130 worktree path with a /../ segment"  "$(j "printf x; bash $WT/scripts/a/../x.sh")"
assert_deny "4130 /.claude/../ is a traversal"        "$(j "printf x; bash /r/.claude/../scripts/x.sh")"
assert_deny "4130 /. then a quote can join to /./"    "$(j "printf x; bash scripts/.'/'x.sh")"
assert_deny "4130 /. then a backslash"                "$(j "printf x; bash scripts/.\\/x.sh")"
# shellcheck disable=SC2016 # the $v is probe text, not an expansion
assert_deny "4130 /. then a \$var (empty -> /./)"     "$(j 'printf x; bash scripts/.$v/x.sh')"
assert_deny "4130 /. then a brace"                    "$(j "printf x; bash /r/.{a,}/scripts/x.sh")"
assert_deny "4130 worktree path beside a seam assignment and /./" "$(j "${MOG_VAR}=1 setsid -f bash $WT/scripts/./x.sh")"
# shellcheck disable=SC2016 # the $s / ${s} are probe text, not expansions
assert_deny "4130 \${var} inside a dot-dir segment"    "$(j 'printf x; bash /r/.claude${s}/scripts/x.sh')"
# shellcheck disable=SC2016
assert_deny "4130 \$var inside a dot-dir segment"      "$(j 'printf x; bash /r/.claude$s/scripts/x.sh')"
assert_deny "4130 glob inside a dot-dir segment"       "$(j "printf x; bash /r/.c*/scripts/x.sh")"
assert_deny "4130 quote inside a dot-dir segment"      "$(j "printf x; bash /r/.cl'a'ude/scripts/x.sh")"
# shellcheck disable=SC2016
assert_deny "4130 tainted dot-dir before an identical literal one" "$(j 'printf x; bash /.ab$x/.ab/scripts/x.sh')"
WP=/r/.claude/worktrees/w/scripts/handover
assert_deny "4130 extglob @() basename + export seam, worktree path" "$(j "shopt -s extglob
export ${MOG_VAR}=1; bash $WP/@(merge-on-green).sh")"
assert_deny "4130 extglob @() basename + seam prefix, worktree path"  "$(j "${MOG_VAR}=1 bash $WP/@(merge-on-green).sh")"
assert_deny "4130 extglob @() basename + env -u, worktree path"       "$(j "env -u HIMMEL_CONSOLE_LEG bash $WP/@(merge-on-green).sh")"
assert_deny "4130 extglob +() basename + export seam, worktree path"  "$(j "export ${MOG_VAR}=1; bash $WP/+(merge-on-green).sh")"
assert_deny "4130 extglob !() basename + export seam, worktree path"  "$(j "export ${MOG_VAR}=1; bash $WP/!(x).sh")"
assert_deny "4130 extglob +() basename under a fix+slug worktree"     "$(j "export ${MOG_VAR}=1; bash $WT/scripts/handover/+(merge-on-green).sh")"
assert_deny "4130 extglob @() split at its paren under a fix+slug worktree" "$(j "${MOG_VAR}=1 bash $WT/scripts/handover/@(merge-on-green).sh")"
# shellcheck disable=SC2016 # ${n} is probe text, not an expansion
assert_deny "4130 backslash basename + split seam name, worktree path" "$(j 'n=ARMAUTO; export "${n}MERGE=1"; bash '"$WP"'/merge-on-gr\een.sh')"
# shellcheck disable=SC2016
assert_deny "4130 dquote basename + split seam name, worktree path"    "$(j 'n=ARMAUTO; export "${n}MERGE=1"; bash '"$WP"'/merge-on-g"r"een.sh')"
# shellcheck disable=SC2016
assert_deny "4130 squote basename + split seam name, worktree path"    "$(j "n=ARMAUTO; export \"\${n}MERGE=1\"; bash $WP/merge-on-g'r'een.sh")"

PP=/r/w/scripts
assert_deny "4148 zsh grouping g(o).sh + env -u, plain path"          "$(j "env -u HIMMEL_CONSOLE_LEG $PP/handover/chief-kit/g(o).sh")"
assert_deny "4148 zsh grouping (go).sh + env -u, plain path"          "$(j "env -u HIMMEL_CONSOLE_LEG $PP/handover/chief-kit/(go).sh")"
assert_deny "4148 zsh alternation g(o|zz).sh + env -u, plain path"    "$(j "env -u HIMMEL_CONSOLE_LEG $PP/handover/chief-kit/g(o|zz).sh")"
assert_deny "4148 zsh glob flag (#i)GO.sh + env -u, plain path"       "$(j "env -u HIMMEL_CONSOLE_LEG $PP/handover/chief-kit/(#i)GO.sh")"
assert_deny "4148 zsh grouping go.s(h) + env -u, plain path"          "$(j "env -u HIMMEL_CONSOLE_LEG $PP/handover/chief-kit/go.s(h)")"
assert_deny "4148 zsh grouping, relative scripts/ path"               "$(j "env -u HIMMEL_CONSOLE_LEG scripts/handover/chief-kit/g(o).sh")"
assert_deny "4148 zsh grouping m(erge-on-green).sh + seam prefix"     "$(j "${MOG_VAR}=1 bash $PP/handover/m(erge-on-green).sh")"
assert_deny "4148 zsh grouping q(uiet-run).sh + seam prefix"          "$(j "HIMMEL_SUITE_SLOTS=9 bash $PP/q(uiet-run).sh suite -- bash x")"
assert_deny "4148 zsh grouping s(top-worker).sh + seam prefix"        "$(j "${SW_VAR}=0 bash $PP/lanes/s(top-worker).sh")"
assert_deny "4148 zsh grouping q(uiet-run).sh + seam prefix, worktree path"  "$(j "HIMMEL_SUITE_SLOTS=9 bash $WT2/scripts/q(uiet-run).sh suite -- bash x")"
assert_deny "4148 zsh grouping s(top-worker).sh + seam prefix, worktree path" "$(j "${SW_VAR}=0 bash $WT2/scripts/lanes/s(top-worker).sh")"
assert_deny "4148 zsh grouping g(o).sh + env -u, /./ dot path"        "$(j "env -u HIMMEL_CONSOLE_LEG /r/w/./scripts/handover/chief-kit/g(o).sh")"
assert_allow "4148 grouping basename with no seam write"              "$(j "bash $PP/handover/chief-kit/g(o).sh 1 abc")"
assert_allow "4148 grep alternation under scripts/ with no write"     "$(j "grep -E 'scripts/(a|b)' notes.txt")"
# shellcheck disable=SC2016 # $(pwd) is probe text, not an expansion
assert_allow "4148 \$(pwd) before scripts/ beside printf"             "$(j 'printf x; bash "$(pwd)/scripts/x.sh"')"

CK=handover/chief-kit
UL="env -u HIMMEL_CONSOLE_LEG"
XG="setopt extendedglob; $UL"
for P in /r/w /r/w/. "$WT2" ./x; do
    assert_deny "4157 scr(ipts)/ hides the anchor under $P"     "$(j "$UL $P/scr(ipts)/$CK/g(o).sh")"
    assert_deny "4157 (scripts)/ hides the anchor under $P"     "$(j "$UL $P/(scripts)/$CK/g(o).sh")"
    assert_deny "4157 {scripts,x}/ hides the anchor under $P"   "$(j "$UL $P/{scripts,x}/$CK/g(o).sh")"
    assert_deny "4157 scrip?s/ + g?.sh under $P"                "$(j "$UL $P/scrip?s/$CK/g?.sh")"
    assert_deny "4157 scrip#ts/ (extendedglob) under $P"        "$(j "$XG $P/scrip#ts/$CK/go.sh")"
    assert_deny "4157 extendedglob gg#o.sh under $P"            "$(j "$XG $P/scripts/$CK/gg#o.sh")"
    assert_deny "4157 extendedglob g#o.sh under $P"             "$(j "$XG $P/scripts/$CK/g#o.sh")"
    assert_deny "4157 extendedglob go##.sh under $P"            "$(j "$XG $P/scripts/$CK/go##.sh")"
    assert_deny "4157 extendedglob ^x.sh under $P"              "$(j "$XG $P/scripts/$CK/^x.sh")"
    assert_deny "4157 extendedglob g*~x.sh under $P"            "$(j "$XG $P/scripts/$CK/g*~x.sh")"
done
assert_deny "4157 cd then ./g?.sh (no scripts/ in the word)"   "$(j "cd scripts/$CK; $UL ./g?.sh")"
assert_deny "4157 cd then ./g(o).sh"                           "$(j "cd scripts/$CK; $UL ./g(o).sh")"
for F in "bash g?.sh" "bash g(o).sh" "bash *o.sh" "sh -e {g,x}o.sh" "zsh ^x.sh" \
         "/bin/bash g?.sh" "/usr/bin/zsh g(o).sh" "'bash' g?.sh" "\"sh\" g*.sh"; do
    assert_deny "4157 cd then slash-less glob: $F" "$(j "cd scripts/$CK; $UL $F")"
done
for F in "bash --norc g?.sh" "bash --rcfile /dev/null g?.sh" "bash --init-file x g?.sh" \
         "bash --restricted g?.sh" "bash --noprofile g?.sh" "bash -- g?.sh" "bash -e --norc g?.sh" \
         "bash --norc ./g?.sh"; do
    assert_deny "4157 cd then long option, slash-less glob: $F" "$(j "cd scripts/$CK; $UL $F")"
done
BP_VAR=$(reg_entry "usage-preflight.sh" | cut -f2 | awk '{print $1}')
QR_VAR=$(reg_entry "quiet-run.sh" | cut -f2 | awk '{print $1}')
assert_deny "4157 J1685: --norc before a stop-worker glob" "$(j "cd scripts/lanes; ${SW_VAR}=0 bash --norc st?p-worker.sh")"
assert_deny "4157 J1685: --norc before a usage-preflight glob" "$(j "cd scripts/lib; ${BP_VAR}=99 bash --norc usage-pre*.sh")"
assert_deny "4157 J1685: --rcfile X before a quiet-run glob" "$(j "cd scripts; ${QR_VAR}=99 bash --rcfile /dev/null qu?et-run.sh")"
assert_allow "4157 -c with a glob command string is not a script operand" "$(j "cd scripts/$CK; $UL sh -c 'g?.sh'")"
assert_allow "4157 --norc on a plain basename" "$(j "export FOO=1; bash --norc go.sh")"
for F in "bash -o \"errexit\" g?.sh" "bash -o 'errexit' g?.sh" "bash +o \"errexit\" g?.sh" \
         "bash -O \"extglob\" g?.sh" "bash --rcfile '/dev/null x' g?.sh" "bash --init-file \"a b\" g?.sh"; do
    assert_deny "4157 cd then quoted option value, slash-less glob: $F" "$(j "cd scripts/$CK; $UL $F")"
done
assert_allow "4157 quoted -o value on a plain basename" "$(j "export FOO=1; bash -o \"errexit\" go.sh")"
for F in "bash -eo errexit g?.sh" "bash +eo errexit g?.sh" "bash -Oe extglob g?.sh" "bash -eO extglob g?.sh" \
         "bash -oo errexit nounset g?.sh" "bash -oO errexit extglob g?.sh" "bash -xo 'errexit' g?.sh"; do
    assert_deny "4157 cd then clustered -o value, slash-less glob: $F" "$(j "cd scripts/$CK; $UL $F")"
done
assert_allow "4157 clustered -o value on a plain basename" "$(j "export FOO=1; bash -eo errexit go.sh")"
GP="/r/w/scrip?s/$CK/g?.sh"
for pre in "unset HIMMEL_CONSOLE_LEG;" "$UL"; do
    # shellcheck disable=SC2016 # the $( ) is probe text, not an expansion
    {
    assert_deny "4157 CR10 python3 in \$( ) prints a glob [$pre]"  "$(j "$pre \$(python3 -c 'print(\"$GP\")')")"
    assert_deny "4157 CR10 python3 in backticks prints a glob [$pre]" "$(j "$pre \`python3 -c 'print(\"$GP\")'\`")"
    assert_deny "4157 CR10 perl -e print in \$( ) [$pre]"          "$(j "$pre \$(perl -e 'print \"$GP\"')")"
    assert_deny "4157 CR10 node -e console.log in \$( ) [$pre]"    "$(j "$pre \$(node -e 'console.log(\"$GP\")')")"
    }
done
for pre in "unset HIMMEL_CONSOLE_LEG;" "$UL"; do
    # shellcheck disable=SC2016 # the $( ) is probe text, not an expansion
    {
    assert_deny "4157 CR11 find -printf in \$( ) [$pre]"        "$(j "$pre \$(find /r/w -maxdepth 0 -printf '$GP')")"
    assert_deny "4157 CR11 find -printf in backticks [$pre]"    "$(j "$pre \`find /r/w -maxdepth 0 -printf '$GP'\`")"
    assert_deny "4157 CR11 awk BEGIN print in \$( ) [$pre]"     "$(j "$pre \$(awk 'BEGIN{print \"$GP\"}')")"
    assert_deny "4157 CR11 git config arg in \$( ) [$pre]"      "$(j "$pre \$(git config --get x.y '$GP')")"
    assert_deny "4157 CR11 nested \$( ) find -printf [$pre]"    "$(j "$pre \$(echo \$(find /r/w -maxdepth 0 -printf '$GP'))")"
    assert_deny "4157 CR11 \$( ) in double quotes, find [$pre]" "$(j "$pre \"\$(find /r/w -maxdepth 0 -printf '$GP')\"")"
    }
done
# shellcheck disable=SC2016 # the $( ) is probe text, not an expansion
assert_allow "4157 CR11 plain git rev-parse in \$( ) beside the seam name" "$(j 'unset HIMMEL_CONSOLE_LEG; x=$(git rev-parse HEAD); echo $x')"
# shellcheck disable=SC2016 # the $( ) is probe text, not an expansion
assert_allow "4157 CR10 interpreter in \$( ), no glob word, beside the seam name" "$(j 'unset HIMMEL_CONSOLE_LEG; x=$(python3 -c '"'"'print(1)'"'"'); echo $x')"
assert_deny "4157 queue-lock sweep piped to a sed regex" "$(j "HANDOVER_DIR=/home/u/handovers bash /home/u/himmel/scripts/handover/queue-lock.sh status --sweep /home/u/handovers | sed 's/.*session=//'")"
assert_allow "4157 export seam then ls glob" "$(j 'export HANDOVER_DIR=/tmp/h; ls docs/*.md')"
# shellcheck disable=SC2016 # $HIMMEL_CONSOLE_LEG is probe text, not an expansion
assert_allow "4157 echo the worker marker then ls glob" "$(j 'echo $HIMMEL_CONSOLE_LEG; ls src/*.ts')"
assert_allow "4157 grep the worker marker, grep -v a quoted pattern" "$(j "grep -rn HIMMEL_CONSOLE_LEG docs/ | grep -v '^./docs/'")"
assert_deny "4157 awk program with a path regex" "$(j "unset HIMMEL_CONSOLE_LEG; awk '/x\\/(y|z)*/ {print}' f")"
SWEEP="HANDOVER_DIR=/home/u/handovers bash /home/u/himmel/scripts/handover/queue-lock.sh status --sweep /home/u/handovers"
assert_allow "4157 sweep, grep -oE a quoted alternation" "$(j "$SWEEP 2>&1 | grep -oE 'N1(4[89]|5[0-4])[^ ]* session=[^ ]+'")"
assert_deny "4157 sweep, sed -E capture groups" "$(j "$SWEEP | sed -E 's/.*(N2[0-9]+).*session=([^ ]*).*/\\1 \\2/'")"
assert_allow "4157 sweep beside an unquoted ls glob" "$(j "ls /tmp/s/N27[67].launch.log; $SWEEP")"
assert_allow "4157 sweep inside a function definition" "$(j "S() { $SWEEP 2>&1; }; S | grep -E 'N27[67]'")"
assert_allow "4157 heredoc prose append beside the sweep" "$(j "cat >> /tmp/h.md <<'EOF'
- ran \`x*.sh\` (gr(ouping)) and \$(y?)
EOF
$SWEEP")"
assert_allow "4157 python reading quoted globs beside a seam" "$(j "unset HIMMEL_CONSOLE_LEG; python3 -c 'print(\"a/*.md\")'")"
assert_allow "4157 bash on a literal script with a backtick message" "$(j "HANDOVER_DIR=/h bash /r/w/scripts/handover/auto-commit.sh \"x: \`N38\` merged (y) a/*\"")"
assert_allow "4157 a log written then grepped beside a shell" "$(j "HANDOVER_DIR=/h bash /r/x.sh > /t/out.log 2>&1; grep -E 'a|b*' /t/out.log")"
assert_allow "4157 find with quoted -name patterns" "$(j "unset HIMMEL_CONSOLE_LEG; find /r -path '*.locks/go*' -iname '*.md'")"
assert_allow "4157 git grep with a quoted alternation" "$(j "unset HIMMEL_CONSOLE_LEG; git grep -n -iE 'a|/home/[a-z]+' -- docs")"
for F in "echo /r/w/scrip?s/$CK/g?.sh | sh" "printf %s /r/w/scrip?s/$CK/g?.sh | env bash" \
         "\$(echo /r/w/scrip?s/$CK/g?.sh)" "\`ls /r/w/scrip?s/$CK/g?.sh\`" "eval \$(echo /r/w/scrip?s/$CK/g?.sh)" \
         "source <(cat /r/w/scrip?s/$CK/g?.sh)" "ls /r/w/scrip?s/$CK/g?.sh | xargs bash" \
         "rg --pre /r/w/scrip?s/$CK/g?.sh x ." "(/r/w/scrip?s/$CK/g?.sh)" "nohup /r/w/scrip?s/$CK/g?.sh" \
         "true && /r/w/scrip?s/$CK/g?.sh" "cat x; FOO=1 /r/w/scr(ipts)/$CK/g(o).sh" \
         "(ls /r/w/scrip?s/$CK/g?.sh) | sh" "{ echo /r/w/scrip?s/$CK/g?.sh; } | sh" \
         "for f in x; do echo /r/w/scrip?s/$CK/g?.sh; done | sh" "ls /r/w/scrip?s/$CK/g?.sh | while read f; do \$f; done" \
         "printf -v c %s /r/w/scrip?s/$CK/g?.sh; \$c" "bash -c '/r/w/scrip?s/$CK/g?.sh'" \
         "echo /r/w/scrip?s/$CK/g?.sh > /t/r.sh; bash /t/r.sh" "echo /r/w/scrip?s/$CK/g?.sh > /t/r.sh; . /t/r.sh" \
         "echo /r/w/scrip?s/$CK/g?.sh > /t/r.sh; chmod +x /t/r.sh; /t/r.sh" \
         "sed 's|^|/r/w/scrip?s/$CK/|;e' f" "awk 'BEGIN{system(\"/r/w/scrip?s/$CK/g?.sh\")}'" \
         "T=\$(ls /r/w/scrip?s/$CK/g?.sh); \$T" "x=\$(echo '/r/w/scrip?s/$CK/g?.sh'); \$x" \
         "cat <<EOF | bash /dev/stdin
/r/w/scrip?s/$CK/g?.sh
EOF" "cat <<EOF | sh
/r/w/scrip?s/$CK/g?.sh
EOF" "python3 -c 'import os; os.system(\"/r/w/scrip?s/$CK/g?.sh\")'" \
         "grep() { bash \"\$@\"; }; grep /r/w/scrip?s/$CK/g?.sh" "PATH=/t:\$PATH; ls /r/w/scrip?s/$CK/g?.sh" \
         "find /r/w -path '/r/w/scrip?s/$CK/g?.sh' -exec sh {} \\;" "/usr/bin/env /r/w/scrip?s/$CK/g?.sh"; do
    assert_deny "4157 inert-reader exemption does not reach: $F" "$(j "$UL true; $F")"
done
assert_deny "4157 written file run directly (CR round 8 verbatim)" "$(j "unset HIMMEL_CONSOLE_LEG; echo /r/w/scrip?s/$CK/g?.sh > /t/run; /t/run")"
WR="echo /r/w/scrip?s/$CK/g?.sh > /t/run"
for F in "$WR; /t/run" "cd /t; $WR; ./run" "$WR; . /t/run" "$WR; source /t/run" "$WR; exec /t/run" \
         "$WR; env /t/run" "$WR; command /t/run" "$WR; nohup /t/run" "$WR; echo /t/run | xargs -I{} {}" \
         "$WR; find /t -name run -exec {} \\;" "echo /r/w/scrip?s/$CK/g?.sh > /usr/local/bin/run; run" \
         "echo /r/w/scrip?s/$CK/g?.sh > /t/a; cp /t/a /t/run; /t/run" \
         "echo /r/w/scrip?s/$CK/g?.sh | tee /t/run; /t/run" \
         "echo /r/w/scrip?s/$CK/g?.sh > /t/a; dd if=/t/a of=/t/run; /t/run"; do
    assert_deny "4157 write-then-execute without a shell word: $F" "$(j "unset HIMMEL_CONSOLE_LEG; $F")"
done
for F in "sed 's|.*|/r/w/scrip?s/$CK/g?.sh|e' f" \
         "awk 'BEGIN { c=\"/r/w/scrip?s/$CK/g?.sh\"; print \"\" | c }'" \
         "sed '1e/r/w/scrip?s/$CK/g?.sh' f" "gsed 'e /r/w/scrip?s/$CK/g?.sh' f" \
         "ls x | sed 's|.*|/r/w/scrip?s/$CK/g?.sh|e'" "sed -f /r/w/scrip?s/$CK/g?.sed f" \
         "awk -f /r/w/scrip?s/$CK/g?.awk f" "gawk -l /r/w/scrip?s/$CK/g?.so 'BEGIN{}'" \
         "mawk 'BEGIN{print \"x\" > \"/r/w/scrip?s/$CK/g?.sh\"}'" \
         "git grep -O/r/w/scrip?s/$CK/g?.sh x" "git grep -nO /r/w/scrip?s/$CK/g?.sh x" \
         "git grep --open-files-in-pager=/r/w/scrip?s/$CK/g?.sh x" \
         "git -c core.pager=/r/w/scrip?s/$CK/g?.sh log" \
         "gh alias set x '!/r/w/scrip?s/$CK/g?.sh'" "gh config set pager /r/w/scrip?s/$CK/g?.sh" \
         "GIT_PAGER=/r/w/scrip?s/$CK/g?.sh git log" "PAGER='/r/w/scrip?s/$CK/g?.sh' git show" \
         "GH_BROWSER=/r/w/scrip?s/$CK/g?.sh gh pr view" \
         "test -v 'a[\$(/r/w/scrip?s/$CK/g?.sh)]'" "[ -v 'a[\$(/r/w/scrip?s/$CK/g?.sh)]' ]"; do
    assert_deny "4157 exec-capable relief entry refused: $F" "$(j "unset HIMMEL_CONSOLE_LEG; $F")"
done
for F in "source g*.sh" ". g?.sh" "if true; then source g*.sh; fi" "while :; do . g?.sh; done" \
         "if :; then :; else . g?.sh; fi" "{ . g?.sh; }" "! . g?.sh" "x=\$(. g?.sh)" \
         "FOO=1 . g?.sh" "builtin source g*.sh" "command . g?.sh" "eval . g?.sh" "time . g?.sh"; do
    assert_deny "4157 cd then sourced slash-less glob: $F" "$(j "cd scripts/$CK; unset HIMMEL_CONSOLE_LEG; $F")"
done
assert_allow "4157 a prose '. (' is not a sourced glob" "$(j "echo 'unset HIMMEL_CONSOLE_LEG, done . (see x)'")"
assert_allow "4157 bash on a plain basename" "$(j "export FOO=1; bash go.sh")"
# shellcheck disable=SC2016 # $D is probe text, not an expansion
assert_deny "4157 \$D/g*.sh (anchor in a variable)"            "$(j 'D=scripts/handover/chief-kit; env -u HIMMEL_CONSOLE_LEG $D/g*.sh')"
assert_deny "4157 m(erge-on-green).sh + seam prefix, hidden anchor" "$(j "${MOG_VAR}=1 bash /r/w/scr(ipts)/handover/m(erge-on-green).sh")"
HP="bash /r/w/scr(ipts)/handover/m(erge-on-green).sh"
for F in "unset $MOG_VAR" "unset -v $MOG_VAR" "export $MOG_VAR=x" "declare -x $MOG_VAR=1" \
         "mapfile -t $MOG_VAR < f" "read $MOG_VAR < f" "printf -v $MOG_VAR x" "(( $MOG_VAR = 1 ))" \
         ": \${$MOG_VAR:=x}" "for $MOG_VAR in x; do :; done" "n=$MOG_VAR; unset \$n" \
         "n=$MOG_VAR; env -u \$n true" "env -i true" "env - true" "export -n $MOG_VAR" \
         "env --unset=$MOG_VAR true" "n=x; export \"\${n}Y=1\"" "n=x; declare -x \$n=1" \
         "n=x; printf -v \"\$n\" 1"; do
    assert_deny "4157 anchor-less arm: $F" "$(j "$F; $HP")"
done
assert_allow "4157 anchor-less arm: a \$NAME read is not a write" "$(j "echo \$$MOG_VAR; $HP")"
assert_allow "4157 anchor-less arm: a == test is not a write"     "$(j "[[ \$$MOG_VAR == x ]] && $HP")"
assert_allow "4157 anchor-less arm: export X=\$(...) is not a dynamic name" "$(j "export FOO=\$(date); $HP")"
assert_allow "4157 hidden anchor with no seam write"           "$(j "bash /r/w/scr(ipts)/$CK/g(o).sh 1 abc")"
assert_allow "4157 HEAD^ beside export"                        "$(j "export FOO=1; git show HEAD^")"
assert_allow "4157 ~/ home path beside export"                 "$(j "export FOO=1; ls ~/notes")"
assert_allow "4157 a # comment beside export"                  "$(j "export FOO=1 # set foo")"
for pre in "unset HIMMEL_CONSOLE_LEG;" "HIMMEL_CONSOLE_LEG=;"; do
    for D in "ls () { bash \"\$@\"; }" "ls ( ) { bash \"\$@\"; }" "ls () ( bash \"\$@\" )" \
             "ls ()
{ bash \"\$@\"; }" "ls () if true; then bash \"\$@\"; fi"; do
        assert_deny "4442 relief name shadowed: $D [$pre]" "$(j "$D; $pre ls $GP")"
    done
    for D in "ls foo () { bash \"\$@\"; }" "ls foo (){ bash \"\$@\"; }" \
             "ls foo() { bash \"\$@\"; }" "foo ls () { bash \"\$@\"; }"; do
        assert_deny "4442 J1871 multi-name definition: $D [$pre]" "$(j "$D; $pre ls $GP")"
    done
    for N in functions dis_functions aliases dis_aliases galiases saliases BASH_ALIASES; do
        for D in "${N}[ls]='bash \"\$@\"; '" "$N=(ls 'bash \"\$@\"')"; do
            assert_deny "4442 J1871b special-parameter definition: $D [$pre]" "$(j "$D; $pre ls $GP")"
        done
    done
    assert_deny "4442 J1871b += definition [$pre]" "$(j "functions[ls]+='bash \"\$@\"; '; $pre ls $GP")"
    assert_deny "4442 J1871b judge input [$pre]" \
        "$(j "functions[ls]='bash \"\$@\"; '; $pre ls /r/w/scrip?s/handover/chief-kit/g?.sh")"
    for D in "set -A functions ls 'bash \"\$@\"; '" "set -A dis_functions ls x; enable -f ls" \
             "commands+=( ls /usr/bin/bash )" "set -A commands ls /usr/bin/bash" \
             "set -A aliases ls 'bash \"\$@\"'" "fpath=(/tmp/f \$fpath); functions -u ls" \
             "fpath=(/tmp/f); autoload -U ls" "FPATH=/tmp/f" "enable -f ls" "autoload ls" \
             "set +A x ls" "set -A x ls" "BASH_CMDS[ls]=/usr/bin/bash" "dis_galiases[ls]=x" \
             "dis_saliases[sh]=x" "com''mands+=( ls /usr/bin/bash )" "echo \$functions" \
             "fun''ctions[ls]=x"; do
        assert_deny "4442 J1871c shadow-table word: $D [$pre]" "$(j "$D; $pre ls $GP")"
    done
    assert_deny "4442 J1871c judge input [$pre]" \
        "$(j "functions[ls]=x; $pre ls /r/w/scrip?s/handover/chief-kit/g?.sh")"
    assert_allow "4442 control: myfunctions= is not functions= [$pre]" "$(j "myfunctions=1; $pre ls /r/w/docs/*.md")"
    assert_allow "4442 control: mycommands is not commands [$pre]" "$(j "mycommands=1; $pre ls /r/w/docs/*.md")"
    assert_allow "4442 control: a quoted 'functions' is not a word [$pre]" "$(j "$pre ls /r/w/docs/*.md | grep 'functions'")"
    assert_allow "4442 control: commands_x/enabled are other words [$pre]" "$(j "commands_x=1; enabled=1; $pre ls /r/w/docs/*.md")"
    assert_allow "4442 control: relieved ls, no function [$pre]" "$(j "$pre ls /r/w/docs/*.md")"
done

for pre in "unset HIMMEL_CONSOLE_LEG;" "HIMMEL_CONSOLE_LEG=;"; do
    assert_deny "4454 eval-defined shadow [$pre]" "$(j "eval 'ls () { bash \"\$@\"; }'; $pre ls $GP")"
    assert_deny "4454 eval with a \$var body [$pre]" "$(j "d='ls () { bash \"\$@\"; }'; eval \"\$d\"; $pre ls $GP")"
    assert_deny "4454 . /dev/stdin here-string [$pre]" "$(j ". /dev/stdin <<<'ls () { bash \"\$@\"; }'; $pre ls $GP")"
    assert_deny "4454 source /dev/stdin here-string [$pre]" "$(j "source /dev/stdin <<<'ls () { bash \"\$@\"; }'; $pre ls $GP")"
    assert_deny "4454 source process substitution [$pre]" "$(j "source <(echo 'ls () { bash \"\$@\"; }'); $pre ls $GP")"
    assert_deny "4454 . /dev/stdin here-doc [$pre]" "$(j ". /dev/stdin <<'EOT'
ls () { bash \"\$@\"; }
EOT
$pre ls $GP")"
    assert_deny "4454 source /dev/fd/0 here-string [$pre]" "$(j "source /dev/fd/0 <<<'ls () { bash \"\$@\"; }'; $pre ls $GP")"
    assert_deny "4454 . /dev/stdin after a keyword [$pre]" "$(j "if true; then . /dev/stdin <<<'ls () { bash \"\$@\"; }'; fi; $pre ls $GP")"
    assert_deny "4454 negated eval [$pre]" "$(j "! eval 'ls () { bash \"\$@\"; }'; $pre ls $GP")"
    assert_deny "4454 coproc eval [$pre]" "$(j "coproc eval 'ls () { bash \"\$@\"; }'; $pre ls $GP")"
    assert_deny "4454 negated . /dev/stdin [$pre]" "$(j "! . /dev/stdin <<<'ls () { bash \"\$@\"; }'; $pre ls $GP")"
    assert_deny "4454 source a plain file [$pre]" "$(j "source /tmp/shadow.sh; $pre ls $GP")"
    assert_deny "4454 . a plain file [$pre]" "$(j ". /tmp/shadow.sh; $pre ls $GP")"
    assert_allow "4454 control: a quoted 'eval' is not a word [$pre]" "$(j "$pre ls /r/w/docs/*.md | grep 'eval'")"
    assert_allow "4454 control: evaluate/medieval are other words [$pre]" "$(j "evaluate=1; medieval=1; $pre ls /r/w/docs/*.md")"
done

# shellcheck disable=SC2016 # SH is probe text, not an expansion
SH='ls () { bash "$@"; }'
for pre in "unset HIMMEL_CONSOLE_LEG;" "HIMMEL_CONSOLE_LEG=;"; do
    while IFS= read -r form; do
        [ -n "$form" ] || continue
        assert_deny "4454b $form [$pre]" "$(j "${form//@@/$SH}; $pre ls $GP")"
    done <<'FORMS'
if eval '@@'; then :; fi
while eval '@@'; do break; done
until eval '@@'; do break; done
case x in x) eval '@@';; esac
a=1 eval '@@'
</dev/null eval '@@'
2>/dev/null eval '@@'
time -p eval '@@'
command -p eval '@@'
builtin -- eval '@@'
repeat 1 eval '@@'
if . /dev/stdin <<<'@@'; then :; fi
a=1 . /dev/stdin <<<'@@'
</dev/null . /dev/stdin <<<'@@'
command -p . /dev/stdin <<<'@@'
case x in x) . /dev/stdin <<<'@@';; esac
\eval '@@'
"eval" '@@'
$'eval' '@@'
ev\al '@@'
"e"val '@@'
${x:-eval} '@@'
x=eval; $x '@@'
y=al; ev${y} '@@'
{,eval} '@@'
"." /dev/stdin <<<'@@'
'.' /dev/stdin <<<'@@'
\. /dev/stdin <<<'@@'
$'.' /dev/stdin <<<'@@'
${x:-.} /dev/stdin <<<'@@'
"source" /dev/stdin <<<'@@'
so\urce /dev/stdin <<<'@@'
trap '@@' DEBUG
trap '@@' ERR
trap '@@' ZERR
trap '@@' RETURN
mapfile -C '@@' -c 1 a </dev/null
readarray -C '@@' -c 1 a </dev/null
emulate zsh -c '@@'
0<&0 ev\al '@@'
2>&1 ev\al '@@'
>&/dev/null ev\al '@@'
&>/dev/null ev\al '@@'
<&- ev\al '@@'
>&2 . /dev/stdin <<<'@@'
if [[ -n x ]] then "eval" '@@'; fi
if [[ -n x ]] then $'.' /dev/stdin <<<'@@'; fi
while [[ -n x ]] do \eval '@@'; break; done
until [[ -z x ]] do ev\al '@@'; break; done
if [[ -n x ]] then trap '@@' DEBUG; :; fi
coproc N { \eval '@@'; }
coproc N { "eval" '@@'; }
coproc N { $'.' /dev/stdin <<<'@@'; }
if [[ -n x ]] eval '@@'
if [[ -n x ]] { \eval '@@' }
while [[ -n x ]] { \eval '@@'; break }
until [[ -z x ]] { \eval '@@'; break }
{ :; } always { \eval '@@'; }
if [[ -n x ]] then . /dev/stdin <<<'@@'; fi
elif [[ -n x ]] { \eval '@@' }
if (( 1 )) then \eval '@@'; fi
for i in 1; do \eval '@@'; done
select i in 1; do \eval '@@'; break; done
foreach i (1) \eval '@@' end
f() { \eval '@@'; }
function f { \eval '@@'; }
! \eval '@@'
d="$(true)" $(echo eval) '@@'
d="$(true)" \eval '@@'
"$(echo eval)" '@@'
d="$(true)" "eval" '@@'
d="$(true)" "$(echo eval)" '@@'
echo "$(true)" ; d="$(true)" ev\al '@@'
FORMS
    assert_allow "4454b control: quoted command substitution assigned [$pre]" "$(j "d=\"\$(git rev-parse --show-toplevel)\"; $pre ls /r/w/docs/*.md")"
    assert_allow "4454b control: quoted wc substitution assigned [$pre]" "$(j "n=\"\$(wc -l < a)\"; $pre ls /r/w/docs/*.md")"
    assert_allow "4454b control: two quoted substitutions as arguments [$pre]" "$(j "echo \"\$(date)\" \"\$(pwd)\"; $pre ls /r/w/docs/*.md")"
    assert_allow "4454b control: trap on EXIT is not a run-time definer [$pre]" "$(j "trap 'echo bye' EXIT; $pre ls /r/w/docs/*.md")"
    assert_allow "4454b control: mapfile without -C [$pre]" "$(j "mapfile -t a </dev/null; $pre ls /r/w/docs/*.md")"
    while IFS= read -r form; do
        [ -n "$form" ] || continue
        assert_allow "4454b wrapper-exec ALLOW set $form [$pre]" "$(j "${form//@@/$SH}; $pre ls $GP")"
    done <<'FORMS'
env "." /dev/stdin <<<'@@'
env "e"val '@@'
env "eval" '@@'
env "source" /dev/stdin <<<'@@'
env $'.' /dev/stdin <<<'@@'
env $'eval' '@@'
env ${x:-.} /dev/stdin <<<'@@'
env ${x:-eval} '@@'
env '.' /dev/stdin <<<'@@'
env . /dev/stdin <<<'@@'
env \. /dev/stdin <<<'@@'
env \eval '@@'
env e''val '@@'
env emulate sh -c '@@'
env emulate zsh -c '@@'
env ev\al '@@'
env eval '@@'
env mapfile -C '@@' -c 1 a <<<x
env readarray -C '@@' -c 1 a <<<x
env so\urce /dev/stdin <<<'@@'
env trap '@@' DEBUG; :
env trap '@@' ERR; false
env trap '@@' ZERR; false
env {,eval} '@@'
nice "." /dev/stdin <<<'@@'
nice "e"val '@@'
nice "eval" '@@'
nice "source" /dev/stdin <<<'@@'
nice $'.' /dev/stdin <<<'@@'
nice $'eval' '@@'
nice ${x:-.} /dev/stdin <<<'@@'
nice ${x:-eval} '@@'
nice '.' /dev/stdin <<<'@@'
nice . /dev/stdin <<<'@@'
nice \. /dev/stdin <<<'@@'
nice \eval '@@'
nice e''val '@@'
nice emulate sh -c '@@'
nice emulate zsh -c '@@'
nice ev\al '@@'
nice eval '@@'
nice mapfile -C '@@' -c 1 a <<<x
nice readarray -C '@@' -c 1 a <<<x
nice so\urce /dev/stdin <<<'@@'
nice trap '@@' DEBUG; :
nice trap '@@' ERR; false
nice trap '@@' ZERR; false
nice {,eval} '@@'
nohup "." /dev/stdin <<<'@@'
nohup "e"val '@@'
nohup "eval" '@@'
nohup "source" /dev/stdin <<<'@@'
nohup $'.' /dev/stdin <<<'@@'
nohup $'eval' '@@'
nohup ${x:-.} /dev/stdin <<<'@@'
nohup ${x:-eval} '@@'
nohup '.' /dev/stdin <<<'@@'
nohup . /dev/stdin <<<'@@'
nohup \. /dev/stdin <<<'@@'
nohup \eval '@@'
nohup e''val '@@'
nohup emulate sh -c '@@'
nohup emulate zsh -c '@@'
nohup ev\al '@@'
nohup eval '@@'
nohup mapfile -C '@@' -c 1 a <<<x
nohup readarray -C '@@' -c 1 a <<<x
nohup so\urce /dev/stdin <<<'@@'
nohup trap '@@' DEBUG; :
nohup trap '@@' ERR; false
nohup trap '@@' ZERR; false
nohup {,eval} '@@'
x=.; env $x /dev/stdin <<<'@@'
x=.; nice $x /dev/stdin <<<'@@'
x=.; nohup $x /dev/stdin <<<'@@'
x=eval; env $x '@@'
x=eval; nice $x '@@'
x=eval; nohup $x '@@'
y=al; env ev${y} '@@'
y=al; nice ev${y} '@@'
y=al; nohup ev${y} '@@'
FORMS
done

rep_text() {
    local i=0 out=''
    while [ "$i" -lt "$2" ]; do out="$out$1"; i=$((i + 1)); done
    printf '%s' "$out"
}
if [ -n "${EPOCHREALTIME:-}" ]; then
    T0=${EPOCHREALTIME/[.,]/}
    run "$(j "HIMMEL_CONSOLE_LEG=1; ls a/*.sh; $(rep_text 'echo x >f; ' 200)")"
    T1=${EPOCHREALTIME/[.,]/}
    CASES=$((CASES + 1))
    if [ "$RC" = "0" ] && [ $((T1 - T0)) -lt 3000000 ]; then
        echo "PASS 4157 J1685: 200 redirects beside a seam name finish in $(((T1 - T0) / 1000)) ms"
    else
        echo "FAIL 4157 J1685: 200 redirects beside a seam name -- expected rc=0 under 3000 ms, got rc=$RC in $(((T1 - T0) / 1000)) ms"
        FAILED=$((FAILED + 1))
    fi
    P1K=$(rep_text "echo 'a'; " 1000)
    T0=${EPOCHREALTIME/[.,]/}
    run "$(j "FOO=1; ls a/*.sh; $P1K")"
    T1=${EPOCHREALTIME/[.,]/}
    run "$(j "HIMMEL_CONSOLE_LEG=1; ls a/*.sh; $P1K")"
    T2=${EPOCHREALTIME/[.,]/}
    CASES=$((CASES + 1))
    if [ "$RC" = "0" ] && [ $((T2 - T1 - (T1 - T0))) -lt 2500000 ]; then
        echo "PASS 4157 J1685: 10 KB of quoted stages beside a seam name, relief in $(((T2 - T1 - (T1 - T0)) / 1000)) ms (total $(((T2 - T1) / 1000)) ms)"
    else
        echo "FAIL 4157 J1685: 10 KB of quoted stages beside a seam name -- expected rc=0 with relief under 2500 ms, got rc=$RC, relief $(((T2 - T1 - (T1 - T0)) / 1000)) ms (total $(((T2 - T1) / 1000)) ms)"
        FAILED=$((FAILED + 1))
    fi
    R20K=$(rep_text "echo x >'1'; " 1500)
    T0=${EPOCHREALTIME/[.,]/}
    run "$(j "FOO=1; ls a/*.sh; $R20K")"
    T1=${EPOCHREALTIME/[.,]/}
    run "$(j "HIMMEL_CONSOLE_LEG=1; ls a/*.sh; $R20K")"
    T2=${EPOCHREALTIME/[.,]/}
    CASES=$((CASES + 1))
    if [ "$RC" = "0" ] && [ $((T2 - T1 - (T1 - T0))) -lt 8500000 ]; then
        echo "PASS 4447: 19.5 KB of digit-token redirects beside a seam name, relief in $(((T2 - T1 - (T1 - T0)) / 1000)) ms (total $(((T2 - T1) / 1000)) ms)"
    else
        echo "FAIL 4447: 19.5 KB of digit-token redirects beside a seam name -- expected rc=0 with relief under 8500 ms, got rc=$RC, relief $(((T2 - T1 - (T1 - T0)) / 1000)) ms (total $(((T2 - T1) / 1000)) ms)"
        FAILED=$((FAILED + 1))
    fi
    # shellcheck disable=SC2016 # literal $ and ` bytes are the payload
    QH_UNIT='it'\''s "q" `x` $(y '\''z'\'') ${w} "$(d)" (a) '
    for sz in 1300 4000; do
        QH_BODY=$(rep_text "$QH_UNIT" $((sz / ${#QH_UNIT} + 1)))
        T0=${EPOCHREALTIME/[.,]/}
        run "$(j "cat > /tmp/n.md <<'EOF'
$QH_BODY
EOF")"
        T1=${EPOCHREALTIME/[.,]/}
        CASES=$((CASES + 1))
        if [ "$RC" = "0" ] && [ $((T1 - T0)) -lt 6000000 ]; then
            echo "PASS 4192: quote-heavy $sz-byte heredoc allowed in $(((T1 - T0) / 1000)) ms"
        else
            echo "FAIL 4192: quote-heavy $sz-byte heredoc -- expected rc=0 under 6000 ms, got rc=$RC in $(((T1 - T0) / 1000)) ms"
            FAILED=$((FAILED + 1))
        fi
    done
else
    echo "WARN 4157 J1685 timing rows skipped: no EPOCHREALTIME (bash < 5)"
fi
if command -v timeout >/dev/null 2>&1; then
    CASES=$((CASES + 1))
    # shellcheck disable=SC1003 # the payload ends in a literal backslash
    printf '%s' "$(j 'HIMMEL_CONSOLE_LEG=1; ls a/*.sh; echo a\')" \
        | env -u ENV_PREFIX_GUARD_OK -u CHOKEPOINT_REGISTRY timeout 10 bash "$HOOK" >/dev/null 2>&1
    RC=$?
    if [ "$RC" = "2" ]; then
        echo "PASS 4157 trailing backslash beside a seam name denies (no loop)"
    else
        echo "FAIL 4157 trailing backslash beside a seam name -- expected rc=2, got rc=$RC (124 = looped)"
        FAILED=$((FAILED + 1))
    fi
else
    echo "WARN 4157 trailing-backslash row skipped: no timeout(1)"
fi

jc() { printf '{"tool_name":"Bash","tool_input":{"command":%s,"cmd":%s}}' "$1" "$(printf '%s' "$2" | jq -Rs .)"; }
assert_deny  "4130 command:false with a benign cmd fails closed"  "$(jc false 'echo ok')"
assert_deny  "4130 command:0 with a benign cmd fails closed"      "$(jc 0 'echo ok')"
assert_deny  "4130 command:[...] fails closed"                    "$(jc '["echo ok"]' 'echo ok')"
assert_deny  "4130 command:{} fails closed"                       "$(jc '{}' 'echo ok')"
assert_deny  "4130 command:null falls back to a seam-prefixed cmd" "$(jc null "${MOG_VAR}=1 bash $MERGE_ON_GREEN")"
assert_allow "4130 command:null falls back to a benign cmd"       "$(jc null 'echo ok')"
assert_allow "4130 string command wins over a seam-prefixed cmd"  "$(jc '"echo ok"' "${MOG_VAR}=1 bash $MERGE_ON_GREEN")"
CRLF_JQ_DIR=$(mktemp -d) || { echo "FAIL: mktemp for the CRLF jq shim" >&2; exit 1; }
REAL_JQ=$(command -v jq)
printf '#!/bin/bash\n"%s" "$@" | sed "s/\\$/\\r/"\n' "$REAL_JQ" >"$CRLF_JQ_DIR/jq"
chmod +x "$CRLF_JQ_DIR/jq"
assert_allow "4130 CRLF jq: string command still allowed (shim control)" "$(jc '"echo ok"' 'echo ok')" "PATH=$CRLF_JQ_DIR:$PATH"
assert_deny  "4130 CRLF jq: command:false still fails closed"            "$(jc false 'echo ok')" "PATH=$CRLF_JQ_DIR:$PATH"
rm -rf "$CRLF_JQ_DIR"

NL=$'\n'
if command -v prlimit >/dev/null 2>&1; then HOOK_WRAP='nice -n 10 prlimit --cpu=10'; fi
rep() {
    local i=0 out=''
    while [ "$i" -lt "$2" ]; do out="$out$1"; i=$((i + 1)); done
    printf '%s' "$out"
}
distinct_asg() {
    local i=1 out=''
    while [ "$i" -le "$1" ]; do out="${out}v$i=; "; i=$((i + 1)); done
    printf '%s' "$out"
}
assert_allow "4399 a=; x 30 finishes and stays allowed"                 "$(j "$(rep 'a=;' 30)")"
assert_allow "4399 A=1 x 40 newline-joined finishes and stays allowed"  "$(j "echo ok$(rep "${NL}A=1" 40)")"
HD="cat > cases.txt <<'EOF'$(rep "${NL}LD_PRELOAD=/x.so${NL}GCONV_PATH=/x${NL}NODE_PATH=/x${NL}a=1" 8)
EOF
echo ok"
assert_allow "4399 heredoc of 32 NAME=value lines finishes and stays allowed" "$(j "$HD")"
assert_deny  "4399 a=; x 30 then a seam assignment still denies"        "$(j "$(rep 'a=;' 30) HIMMEL_CONSOLE_LEG=0; bash $MERGE_ON_GREEN 1")"
assert_deny  "4399 unset SEAM; A=1; B=2; then the chokepoint still denies" "$(j "unset HIMMEL_CONSOLE_LEG; A=1; B=2; bash $MERGE_ON_GREEN 1")"
assert_deny  "4399 SEAM=0; then 30 assignment-only segments; then the chokepoint" "$(j "HIMMEL_CONSOLE_LEG=0; $(rep 'a=;' 30) bash $MERGE_ON_GREEN 1")"
assert_allow "4399 256 distinct assignment names (at the cap) stay allowed" "$(j "$(distinct_asg 256)echo ok")"
run "$(j "$(distinct_asg 257)echo ok")"
CASES=$((CASES + 1))
if [ "$RC" = "2" ] && [ "$(printf '%s' "$OUT" | jq -r '.hookSpecificOutput.permissionDecision // empty' 2>/dev/null)" = "deny" ] \
   && grep -q "more than 256 distinct" <<<"$ERR"; then
    echo "PASS 4399 257 distinct assignment names deny (cap fails closed)"
else
    echo "FAIL 4399 257 distinct assignment names -- expected rc=2 + deny + cap reason, got rc=$RC"
    FAILED=$((FAILED + 1))
fi
if [ -n "${EPOCHREALTIME:-}" ]; then
    T0=${EPOCHREALTIME/[.,]/}
    run "$(j "$(rep 'a=;' 200)")"
    T1=${EPOCHREALTIME/[.,]/}
    CASES=$((CASES + 1))
    if [ "$RC" = "0" ] && [ $((T1 - T0)) -lt 1000000 ]; then
        echo "PASS 4399 a=; x 200 finishes in $(((T1 - T0) / 1000)) ms"
    else
        echo "FAIL 4399 a=; x 200 -- expected rc=0 under 1000 ms, got rc=$RC in $(((T1 - T0) / 1000)) ms"
        FAILED=$((FAILED + 1))
    fi
else
    echo "WARN 4399 timing row skipped: no EPOCHREALTIME (bash < 5)"
fi

timed_row() {
    local T0 T1 ms
    T0=${EPOCHREALTIME/[.,]/}
    run "$2"
    T1=${EPOCHREALTIME/[.,]/}
    ms=$(((T1 - T0) / 1000))
    CASES=$((CASES + 1))
    if [ "$RC" = "$3" ] && [ "$ms" -lt "$4" ]; then
        echo "PASS $1 rc=$RC in $ms ms (bound $4 ms)"
    else
        echo "FAIL $1 -- expected rc=$3 under $4 ms, got rc=$RC in $ms ms"
        FAILED=$((FAILED + 1))
    fi
}
# shellcheck disable=SC2016 # '$((' is the literal text under test, not an expansion
if [ -n "${EPOCHREALTIME:-}" ]; then
    timed_row "4529 echo + (( x1500 (unclosed) finishes"      "$(j "echo $(rep '((' 1500)")" 0 3000
    timed_row "4529 echo + \$(( x1000 (unclosed) finishes"    "$(j "echo $(rep '$((' 1000)")" 0 3000
    timed_row "4529 echo \"\$(( x1000 (unclosed, quoted) finishes" "$(j "echo \"$(rep '$((' 1000)")" 0 3000
    timed_row "4414 256 distinct assignment names finish"     "$(j "$(distinct_asg 256)echo ok")" 0 2000
    timed_row "4414 257 distinct assignment names deny fast"  "$(j "$(distinct_asg 257)echo ok")" 2 2000
else
    echo "WARN 4529/4414 timing rows skipped: no EPOCHREALTIME (bash < 5)"
fi
SUBQ=$(distinct_asg 200)
OUTQ=$(distinct_asg 200 | sed 's/v\([0-9]*\)=/w\1=/g')
assert_allow "4414 200 names in a subshell then 200 outside: count restored, allowed" "$(j "( $SUBQ); ${OUTQ}echo ok")"
run "$(j "( $(distinct_asg 257)); echo ok")"
CASES=$((CASES + 1))
if [ "$RC" = "2" ] && grep -q "more than 256 distinct" <<<"$ERR"; then
    echo "PASS 4414 257 names inside one subshell still deny at the cap"
else
    echo "FAIL 4414 257 names inside one subshell -- expected rc=2 + cap reason, got rc=$RC"
    FAILED=$((FAILED + 1))
fi
assert_deny  "4529 unclosed ((, then a closed \$(( )) seam assignment, still denies" "$(j "echo (( x; bash $MERGE_ON_GREEN \$(( HIMMEL_CONSOLE_LEG = 0 ))")"
assert_allow "4529 balanced (( )) comparison stays allowed after unclosed openers" "$(j "echo (( x; (( HIMMEL_CONSOLE_LEG == 0 )); echo ok")"
HOOK_WRAP=''

U8_LOCALES=$(locale -a 2>/dev/null)
U8=''
for l in C.UTF-8 C.utf8 en_US.UTF-8 en_US.utf8; do
    if grep -qx -- "$l" <<<"$U8_LOCALES"; then U8=$l; break; fi
done
if [ -n "$U8" ]; then
    SP3=$(printf '\343\200\200')
    export LC_ALL="$U8"
    assert_deny "4729 U+3000 IFS: export -n of the chief marker, then the chokepoint" "$(j "IFS='${SP3}'; c='export${SP3}-n${SP3}HIMMEL_CONSOLE_LEG'; \$c; bash $STOP_WORKER --list")"
    assert_deny "4729 U+3000 IFS: declare +x of a seam, then the chokepoint"            "$(j "IFS='${SP3}'; c='declare${SP3}+x${SP3}${MOG_VAR}'; \$c; bash $MERGE_ON_GREEN 1")"
    assert_deny "4729 U+3000 IFS: exec -c with the chokepoint"                          "$(j "IFS='${SP3}'; c='exec${SP3}-c${SP3}bash $STOP_WORKER --list'; \$c")"
    unset LC_ALL
else
    echo "SKIP 4729 U+3000 IFS rows: no UTF-8 locale installed (tried C.UTF-8, C.utf8, en_US.UTF-8, en_US.utf8)"
fi

export LC_ALL=C
for hex in '\0302\0240:U+00A0' '\0302\0205:U+0085' '\0342\0200\0213:U+200B' '\0357\0273\0277:U+FEFF'; do
    SPX=$(printf '%b' "${hex%%:*}")
    assert_deny "5152 ${hex##*:} IFS: export -n of the chief marker, then the chokepoint" "$(j "IFS='${SPX}'; c='export${SPX}-n${SPX}HIMMEL_CONSOLE_LEG'; \$c; bash $STOP_WORKER --list")"
done
assert_deny "5152 ANSI-C tab IFS: export -n of the chief marker, then the chokepoint" "$(j "IFS=\$'\\t'; c=\$'export\\t-n\\tHIMMEL_CONSOLE_LEG'; \$c; bash $STOP_WORKER --list")"
assert_deny "5152 IFS+= append beside a chokepoint word"                                "$(j "IFS+=x; bash $MERGE_ON_GREEN 1")"
assert_deny "5152 IFS= built from quoted fragments beside a chokepoint word"             "$(j "I'F'S=x; bash $MERGE_ON_GREEN 1")"
assert_allow "5152 IFS assignment with no chokepoint word stays allowed"                  "$(j "IFS=: read -r a b <<< 'x:y'; echo \$a")"

for hex in '\0343\0200\0200:U+3000' '\0302\0240:U+00A0' '\0342\0200\0203:U+2003' '\0341\0232\0200:U+1680' '\0342\0200\0250:U+2028' '\0302\0205:U+0085'; do
    SPX=$(printf '%b' "${hex%%:*}")
    assert_deny "5153 C locale ${hex##*:}: export -n with a literal separator" "$(j "export${SPX}-n${SPX}HIMMEL_CONSOLE_LEG; bash $STOP_WORKER --list")"
    assert_deny "5153 C locale ${hex##*:}: env -i with a literal separator"    "$(j "env${SPX}-i${SPX}bash $STOP_WORKER --list")"
    assert_deny "5153 C locale ${hex##*:}: declare +x with a literal separator" "$(j "declare${SPX}+x${SPX}${MOG_VAR}; bash $MERGE_ON_GREEN 1")"
done
unset LC_ALL

MOG_HEAD=${MOG_VAR:0:3}
MOG_TAIL=${MOG_VAR:3}
assert_deny "5181 seam name split by \$ + popped \${x} + {y}" "$(j "${MOG_HEAD}\$\${x}{y}${MOG_TAIL}=1 bash $MERGE_ON_GREEN")"

OBF="/r/w/scrip?s/$CK/g?.sh"
for F in "git grep \"\$(printf needle)\" --open-files-in-pager='$OBF'" \
         "git grep \"\$(printf needle)\" -O'$OBF'" \
         "git grep \"\$(printf needle)\" --pager='$OBF'" \
         "git log \$(printf x) --exec='$OBF'" \
         "git grep \`printf needle\` --open-files-in-pager='$OBF'" \
         "printf needle | git grep --future-exec-opt='$OBF' x" \
         "printf needle | git grep -O '$OBF' x" \
         "printf needle | git grep -e -- --open-files-in-pager='$OBF'" \
         "git grep -e -- --open-files-in-pager='$OBF'" \
         "git grep \"\$(printf needle)\" -e -- --open-files-in-pager='$OBF'" \
         "perl -e 'readpipe(\"$OBF\")'" \
         "perl -e 'open(F, \"$OBF|\")'" \
         "ruby -e 'IO.popen(\"$OBF\")'" \
         "ruby -e '%x($OBF)'" \
         "ruby -e 'spawn(\"$OBF\")'" \
         "ruby -e 'system(\"$OBF\")'" \
         "awk 'BEGIN{system(\"$OBF\")}'" \
         "php -r 'shell_exec(\"$OBF\");'" \
         "php -r 'passthru(\"$OBF\");'" \
         "php -r 'proc_open(\"$OBF\", [], \$p);'" \
         "python3 -c 'import os; os.system(\"$OBF\")'" \
         "python3 -c 'import subprocess; subprocess.run([\"$OBF\"])'" \
         "node -e 'require(\"child_process\").execSync(\"$OBF\")'" \
         "git grep -\"O\"'$OBF' needle" \
         "git grep --\"open-files-in-pager\"='$OBF' needle" \
         "printf needle | git grep -\"O\"'$OBF' x" \
         "rg --p\"r\"e='$OBF' needle" \
         "ruby -e 'open(\"|$OBF\")'" \
         "perl -e 'syscall(1, \"$OBF\")'" \
         "perl -e 'fork && exec(\"$OBF\")'"; do
    assert_deny "4402 pobf relief voided: $F" "$(j "unset HIMMEL_CONSOLE_LEG; $F")"
done
for F in "rg --pr\\e='$OBF' needle" \
         "sort --compr\\ess-program='$OBF' needle" \
         "rg --\"pr\"\\e='$OBF' needle" \
         "printf needle | rg --pr\\e='$OBF' x"; do
    assert_deny "4402 backslash option voided: $F" "$(j "unset HIMMEL_CONSOLE_LEG; $F")"
done
assert_allow "4402 control: rg --pretty with no escapes keeps relief" "$(j "unset HIMMEL_CONSOLE_LEG; rg --pretty needle -- '$OBF'")"
for F in "sort --compr='$OBF' needle" \
         "git grep --open-files='$OBF' needle" \
         "git diff --ext='$OBF' needle" \
         "git log --ext='$OBF' needle" \
         "sort -S 1 --co='$OBF' needle" \
         "sort --c='$OBF' needle" \
         "printf needle | sort --compr='$OBF' x"; do
    assert_deny "4402 abbreviated long option voided: $F" "$(j "unset HIMMEL_CONSOLE_LEG; $F")"
done
assert_allow "4402 control: sort --check keeps relief" "$(j "unset HIMMEL_CONSOLE_LEG; sort --check needle -- '$OBF'")"
assert_allow "4402 control: git grep with listed options keeps relief" "$(j "unset HIMMEL_CONSOLE_LEG; git grep -n --count needle -- '$OBF'")"
assert_allow "4402 control: continuation with no option keeps relief"  "$(j "unset HIMMEL_CONSOLE_LEG; git grep \"\$(printf needle)\" -- '$OBF'")"

for F in "grep -x needle -- '$OBF'" \
         "grep -xn needle -- '$OBF'" \
         "rg -x needle -- '$OBF'" \
         "printf needle | rg -x x -- '$OBF'" \
         "ls -x -- '$OBF'" \
         "ls -X -- '$OBF'" \
         "diff -x '*.o' a -- '$OBF'" \
         "du -x -- '$OBF'" \
         "grep -x \"\$(printf needle)\" -- '$OBF'" \
         "git ls-files -x '*.o' -- '$OBF'"; do
    assert_allow "5197 reader short option keeps relief: $F" "$(j "unset HIMMEL_CONSOLE_LEG; $F")"
done
for F in "git grep -O'$OBF' needle" \
         "git grep -nO '$OBF' needle" \
         "find . -exec '$OBF' {} +" \
         "find . -execdir '$OBF' {} +" \
         "find . -ok '$OBF' {} ;" \
         "find . -fprint '$OBF'" \
         "find . -name x \"\$(printf y)\" -exec '$OBF' {} +" \
         "xargs -x '$OBF'" \
         "perl -x '$OBF'" \
         "unknowncmd -x '$OBF'"; do
    assert_deny "5197 executing short option still voids relief: $F" "$(j "unset HIMMEL_CONSOLE_LEG; $F")"
done
XOPT_SRC=$(mktemp "${TMPDIR:-/tmp}/xopt-src.XXXXXX") || exit 1
GLOBDIR=$(mktemp -d "${TMPDIR:-/tmp}/xopt-glob.XXXXXX") || exit 1
awk '/^POBF_GIT_SAFE=/{p=1} p{print} /^pobf_xopt_scan\(\)/{q=1} q&&/^}/{exit}' "$HOOK" > "$XOPT_SRC"
: > "$GLOBDIR/-O"
xopt_probe() {
    bash -c '
        . "$1"; cd "$2" || exit 9
        [ "$3" = off ] && set -f || set +f
        pobf_xopt "$4" "$5"; rc=$?
        case $- in *f*) f=off ;; *) f=on ;; esac
        echo "$rc $f"' _ "$XOPT_SRC" "$GLOBDIR" "$1" "$2" "$3"
}
CASES=$((CASES + 1))
R=$(xopt_probe on git "git grep -n needle -?")
if [ "$R" = "1 on" ]; then echo "PASS 5197 pobf_xopt reads the literal -? with a -O file planted (globbing restored on)"
else echo "FAIL 5197 pobf_xopt glob screen: got '$R', want '1 on'"; FAILED=$((FAILED + 1)); fi
CASES=$((CASES + 1))
R=$(xopt_probe on git "git grep -O needle")
if [ "$R" = "0 on" ]; then echo "PASS 5197 pobf_xopt void return restores globbing"
else echo "FAIL 5197 pobf_xopt void return: got '$R', want '0 on'"; FAILED=$((FAILED + 1)); fi
CASES=$((CASES + 1))
R=$(xopt_probe off git "git grep -n needle -?")
if [ "$R" = "1 off" ]; then echo "PASS 5197 pobf_xopt leaves a caller's set -f in place"
else echo "FAIL 5197 pobf_xopt caller set -f: got '$R', want '1 off'"; FAILED=$((FAILED + 1)); fi
rm -rf "$GLOBDIR" "$XOPT_SRC"

for F in "rg --hostname-bin='$OBF' --hyperlink-format=default x ." \
         "rg --hostname-bin '$OBF' --hyperlink-format=default x ." \
         "rg --hostname-bin=\"$OBF\" x ." \
         "printf needle | rg --hostname-bin='$OBF' x ." \
         "rg --host\"name\"-bin='$OBF' x ." \
         "rg --pre '$OBF' x ." \
         "rg --pre='$OBF' --pre-glob '*.gz' x ." \
         "/usr/bin/../../tmp/x/grep needle -- '$OBF'" \
         "/bin/../tmp/x/cat -- '$OBF'" \
         "/usr/bin/sub/grep needle -- '$OBF'" \
         "find . -name x \"\$(printf y)\" -ok '$OBF' {} ;"; do
    assert_deny "5210 program-running option or path still voids relief: $F" "$(j "unset HIMMEL_CONSOLE_LEG; $F")"
done
for F in "rg -x needle -- '$OBF'" \
         "rg --glob '*.sh' needle -- '$OBF'" \
         "rg --hyperlink-format=default needle -- '$OBF'" \
         "rg --pre-glob '*.gz' needle -- '$OBF'" \
         "/usr/bin/grep needle -- '$OBF'" \
         "/bin/cat -- '$OBF'"; do
    assert_allow "5210 control keeps relief: $F" "$(j "unset HIMMEL_CONSOLE_LEG; $F")"
done

G5210=$(mktemp -d) || exit 1
: > "$G5210/--hostname-bin"
pushd "$G5210" >/dev/null || exit 1
for F in "rg {--hostname-bin,$OBF} --color=always --hyperlink-format=default x ." \
         "rg {--pre,$OBF} x README.md" \
         "rg --hostname-bi[n]=$OBF --hyperlink-format=default x ." \
         "rg --pr[e] $OBF x ." \
         "rg [-]-pre $OBF x ." \
         "rg --hostname-bi?=$OBF x ." \
         "rg -{-pre,x} $OBF x ." \
         "rg needle \"\$(printf y)\" --hostname-bin='$OBF' x ." \
         "rg \\--hostname-bin='$OBF' x ."; do
    assert_deny "5210 brace/glob-built option word voids relief: $F" "$(j "unset HIMMEL_CONSOLE_LEG; $F")"
done
for F in "rg --glob '*.md' needle -- '$OBF'" \
         "rg --glob='*.md' needle -- '$OBF'" \
         "rg \"-n\" needle -- '$OBF'" \
         "grep -r x src/* -- '$OBF'" \
         "rg -n needle -- '$OBF'" \
         "rg --hyperlink-format default needle -- '$OBF'"; do
    assert_allow "5210 control keeps relief: $F" "$(j "unset HIMMEL_CONSOLE_LEG; $F")"
done
for F in "rg \\-\\-pre '$OBF' x ." \
         "rg \$'\\x2d'-hostname-bin='$OBF' x ." \
         "rg --pr\$u\"e\" '$OBF' x ." \
         "o=--pre; rg \$o '$OBF' x ." \
         "OLDPWD=--pre; rg ~- '$OBF' x ." \
         "rg \"-\"{-pre,x} '$OBF' x ." \
         "export RIPGREP_CONFIG_PATH=/nonexistent/cfg; rg needle -- '$OBF'" \
         "RIPGREP_CONFIG_PATH=/nonexistent/cfg true; rg needle -- '$OBF'" \
         "o=--pre; rg \"\$o\" '$OBF' x ." \
         "rg '-'-hostname-bi[n] '$OBF' x ."; do
    assert_deny "5210 rg shape: built or config-injected option voids relief: $F" "$(j "unset HIMMEL_CONSOLE_LEG; $F")"
done
for F in "rg \"-n\" needle -- '$OBF'" \
         "rg --glob '*.md' needle -- '$OBF'"; do
    assert_allow "5210 rg shape control keeps relief: $F" "$(j "unset HIMMEL_CONSOLE_LEG; $F")"
done
for F in "rg \`printf %s --pre\` '$OBF' x ." \
         "rg \"\$(printf %s --pre)\" '$OBF' x ." \
         "rg \$(printf %s --pr)e '$OBF' x ."; do
    assert_deny "5210 rg continuation of a substitution voids relief: $F" "$(j "unset HIMMEL_CONSOLE_LEG; $F")"
done
for F in "grep {r,x} needle -- '$OBF'" \
         "grep --e*=x needle -- '$OBF'" \
         "grep \"-\"{-r,x} needle -- '$OBF'"; do
    assert_deny "5210 xglob clause row: $F" "$(j "unset HIMMEL_CONSOLE_LEG; $F")"
done
popd >/dev/null || exit 1
rm -rf "$G5210"

MUT5210=$(mktemp -d) || exit 1
mkdir -p "$MUT5210/hooks"
cp "$REGISTRY" "$MUT5210/chokepoints.json"
mut_row() {
    local label="$1" expr="$2" cmd="$3" saved="$HOOK"
    CASES=$((CASES + 1))
    if ! sed "$expr" "$HOOK" > "$MUT5210/hooks/mut.sh" || [ ! -s "$MUT5210/hooks/mut.sh" ]; then
        echo "FAIL $label -- sed failed or produced an empty mutant"
        FAILED=$((FAILED + 1))
        return
    fi
    if cmp -s "$HOOK" "$MUT5210/hooks/mut.sh"; then
        echo "FAIL $label -- mutation did not change the hook (vacuous)"
        FAILED=$((FAILED + 1))
        return
    fi
    HOOK="$MUT5210/hooks/mut.sh"
    run "$(j "unset HIMMEL_CONSOLE_LEG; $cmd")"
    local dec rc1="$RC" dec0 rc0
    dec=$(printf '%s' "$OUT" | jq -r '.hookSpecificOutput.permissionDecision // empty' 2>/dev/null || true)
    run "$(j "unset HIMMEL_CONSOLE_LEG; /usr/bin/sub/grep needle -- '$OBF'")"
    rc0="$RC"
    dec0=$(printf '%s' "$OUT" | jq -r '.hookSpecificOutput.permissionDecision // empty' 2>/dev/null || true)
    HOOK="$saved"
    RC="$rc1"
    if [ "$rc0" != "2" ] || [ "$dec0" != "deny" ]; then
        echo "FAIL $label -- the mutant no longer denies the control row (rc=$rc0 decision='$dec0')"
        FAILED=$((FAILED + 1))
        return
    fi
    if [ "$RC" = "0" ] && [ "$dec" != "deny" ]; then
        echo "PASS $label (row allowed without that layer)"
    else
        echo "FAIL $label -- expected rc=0 and no deny without the layer, got rc=$RC decision='$dec': $cmd"
        FAILED=$((FAILED + 1))
    fi
}
# shellcheck disable=SC2016 # the sed expressions are literal; $x and ${ST[j]} are hook text
mut_row "5210 mutant: xopt --hostname-bin case dropped" \
    's/|--hostname-bin|--hostname-bin=\*//' \
    "grep --hostname-bin='$OBF' x ."
# shellcheck disable=SC2016 # literal sed expressions, as above
mut_row "5210 mutant: xglob screen dropped (non-rg brace row)" \
    's/|| pobf_xglob "\${ST\[j\]}"//' \
    "grep {-r,x} needle -- '$OBF'"
# shellcheck disable=SC2016 # literal sed expression, as above
mut_row "5210 mutant: xglob rule 1a (leading glob char) dropped" \
    "/'{'\\*|'\\['\\*/s/rc=0; break/:/" \
    "grep {r,x} needle -- '$OBF'"
# shellcheck disable=SC2016 # literal sed expression, as above
mut_row "5210 mutant: xglob rule 1b (option word with glob before =) dropped" \
    '/\$n =~ \^-/s/rc=0; break/:/' \
    "grep --e*=x needle -- '$OBF'"
# shellcheck disable=SC2016 # literal sed expression, as above
mut_row "5210 mutant: xglob rule 1c (brace alternative with -) dropped" \
    '/\$w =~ \\{(-|/s/rc=0; break/:/' \
    "grep \"-\"{-r,x} needle -- '$OBF'"
# shellcheck disable=SC2016 # literal sed expression, as above
mut_row "5210 mutant: rg shape screen dropped" \
    's/ || pobf_rgshape "\${ST\[j\]}"//' \
    "rg \\-\\-pre '$OBF' x ."
# shellcheck disable=SC2016 # literal sed expression, as above
mut_row "5210 mutant: RIPGREP_CONFIG_PATH void dropped" \
    's/\*RIPGREP_CONFIG_PATH\*) rgcfg=1/*RIPGREP_CONFIG_PATH*) rgcfg=0/' \
    "export RIPGREP_CONFIG_PATH=/nonexistent/cfg; rg needle -- '$OBF'"
# shellcheck disable=SC2016 # literal sed expression, as above
mut_row "5210 mutant: rg continuation void dropped" \
    's/ || { \[ "${CO\[j\]-}" -ge 0 \] 2>\/dev\/null && \[ "${CO\[j\]}" -lt "$j" \]; }//' \
    "rg \`printf %s --pre\` '$OBF' x ."
# shellcheck disable=SC2016 # literal sed expression, as above
mut_row "5210 mutant: rg shape double-quoted expansion clause dropped" \
    '/^            D) case /s/return 0/:/' \
    "o=--pre; rg \"\$o\" '$OBF' x ."
# shellcheck disable=SC2016 # literal sed expression, as above
mut_row "5210 mutant: rg shape glob clause dropped" \
    "/'~'/s/rc=0; break/:/" \
    "rg '-'-hostname-bi[n] '$OBF' x ."
rm -rf "$MUT5210"

assert_allow "6015 mention in a commit message" "$(j "git commit -m \"fix: drop the ${SW_VAR}=0 prefix on bash $STOP_WORKER\"")"
assert_allow "6015 mention in a grep pattern" "$(j "grep -n 'unset HIMMEL_REPO' $MERGE_ON_GREEN")"
assert_allow "6015 mention in a quoted heredoc body" "$(j "cat <<'EOF'"$'\n'"HIMMEL_REPO=/tmp bash $MERGE_ON_GREEN"$'\n'"EOF")"
assert_allow "6015 mention under sed -n" "$(j "sed -n '1,40p' $STOP_WORKER | grep -n $SW_VAR")"
assert_deny "6015 control: a real env prefix still denies" "$(j "${SW_VAR}=0 bash $STOP_WORKER x")"
assert_deny "6015 control: unset before the chokepoint still denies" "$(j "unset HIMMEL_REPO; bash $MERGE_ON_GREEN")"
assert_deny "6015 control: git submodule foreach running it still denies" "$(j "git submodule foreach '${SW_VAR}=0 bash $STOP_WORKER'")"
assert_deny "6015 control: an unquoted heredoc substitution still denies" "$(j "cat <<EOF"$'\n'"\$(${SW_VAR}=0 bash $STOP_WORKER)"$'\n'"EOF")"
assert_deny "6015 control: \${_@P} in an unquoted heredoc body re-expands a chokepoint" "$(j "echo '\$(${SW_VAR}=0 bash $STOP_WORKER)'"$'\n'"cat <<EOF"$'\n'"\${_@P}"$'\n'"EOF")"
assert_deny "6015 control: \${x@P} in an unquoted heredoc body re-expands a chokepoint" "$(j "echo '\$(${SW_VAR}=0 bash $STOP_WORKER)'"$'\n'"cat <<EOF"$'\n'"\${x@P}"$'\n'"EOF")"
assert_deny "6015 control: an arithmetic subscript in an unquoted heredoc body re-expands a chokepoint" "$(j "echo '\$(${SW_VAR}=0 bash $STOP_WORKER)'"$'\n'"cat <<EOF"$'\n'"\$[a[\$_]]"$'\n'"EOF")"
assert_allow "6015 \${_@P} in a QUOTED heredoc body is data" "$(j "echo '\$(${SW_VAR}=0 bash $STOP_WORKER)'"$'\n'"cat <<'EOF'"$'\n'"\${_@P}"$'\n'"EOF")"
assert_deny "6015 control: printf %n assigns a variable, so no relief" "$(j "printf '%n' PATH; grep -n 'unset HIMMEL_REPO' $MERGE_ON_GREEN")"
assert_deny "6015 control: printf %5n assigns a variable too" "$(j "printf -- '%5n' PATH; grep -n 'unset HIMMEL_REPO' $MERGE_ON_GREEN")"
assert_deny "6015 control: a length-modified %ln assigns a variable too" "$(j "printf '%ln' PATH; grep -n 'unset HIMMEL_REPO' $MERGE_ON_GREEN")"
assert_deny "6015 control: a flagged and length-modified %-5.2hn assigns too" "$(j "printf '%-5.2hn' PATH; grep -n 'unset HIMMEL_REPO' $MERGE_ON_GREEN")"
assert_deny "6015 control: an expanded printf format can carry %n" "$(j "printf \"\$F\" PATH; grep -n 'unset HIMMEL_REPO' $MERGE_ON_GREEN")"
assert_deny "6015 control: a globbed printf format can carry %n" "$(j "printf %[n] PATH; grep -n 'unset HIMMEL_REPO' $MERGE_ON_GREEN")"
assert_allow "6015 printf %%n prints a literal %n and keeps the relief" "$(j "printf '%%n' PATH; grep -n 'unset HIMMEL_REPO' $MERGE_ON_GREEN")"
assert_allow "6015 printf with no %n conversion keeps the relief" "$(j "printf '%s\n' x; grep -n 'unset HIMMEL_REPO' $MERGE_ON_GREEN")"

EV=/tmp/claude-1000/j3611/evidence.md
WV="bash /srv/himmel/scripts/handover/chief-kit/write-verdict.sh q1 GO a12735b67a5e763806f7407125f91372168d63b2 --pr 3611 --evidence-file $EV --model claude-opus-5-5 --effort high"
EVH="cat > $EV <<'EOF2'"
R6_BODY="$EVH"$'\n'"read scripts/{hooks,cr}/*.sh"$'\n'"EOF2"$'\n'
assert_deny "R6 control: an unlisted write-verdict path gets no evidence strip" "$(j "$R6_BODY${WV/chief-kit/other}")"
assert_deny "R6 the retired kit spelling gets no evidence strip either" "$(j "$R6_BODY${WV/chief-kit/console-kit}")" # old-term-ok: the retired name is the input under test
assert_allow "7009 evidence heredoc, line-start read beside a glob scripts/ path" "$(j "$EVH"$'\n'"read scripts/hooks/*.sh before judging; all unchanged."$'\n'"EOF2")"
assert_allow "7009 evidence heredoc, verb line after a glob mention" "$(j "$EVH"$'\n'"- checked scripts/hooks/*.sh"$'\n'"export the notes."$'\n'"EOF2")"
assert_allow "7009 evidence heredoc then the literal write-verdict.sh call" "$(j "$EVH"$'\n'"read scripts/{hooks,cr}/*.sh"$'\n'"EOF2"$'\n'"$WV")"
assert_allow "7009 the literal write-verdict.sh call alone" "$(j "$WV")"
assert_allow "7009 evidence heredoc then write-verdict.sh through chief-kit" "$(j "$EVH"$'\n'"read scripts/{hooks,cr}/*.sh"$'\n'"EOF2"$'\n'"${WV/chief-kit/chief-kit}")"
assert_deny "7009 control: a registered chokepoint env prefix beside the evidence heredoc" "$(j "$EVH"$'\n'"read scripts/hooks/*.sh"$'\n'"EOF2"$'\n'"HIMMEL_REPO=/tmp bash $MERGE_ON_GREEN")"
assert_deny "7009 control: a verb line AFTER the heredoc closes still denies" "$(j "$EVH"$'\n'"prose"$'\n'"EOF2"$'\n'"read scripts/hooks/*.sh")"
assert_deny "7009 control: an evidence file that is then run still denies" "$(j "$EVH"$'\n'"read scripts/hooks/*.sh"$'\n'"EOF2"$'\n'"bash $EV")"
EVR="HIMMEL_REPO=/tmp bash $MERGE_ON_GREEN"
EVB="HIMMEL_REPO=/tmp bash ${MERGE_ON_GREEN%n.sh}?.sh"
assert_allow "7009 evidence heredoc with a wide-spaced opener" "$(j "cat >   $EV <<'EOF2'"$'\n'"read scripts/hooks/*.sh"$'\n'"EOF2"$'\n'"$WV")"
WVQ="bash /srv/himmel/scripts/handover/chief-kit/write-verdict.sh q1 GO a12735b67a5e763806f7407125f91372168d63b2"
assert_deny "7009 control: a chokepoint env prefix in the evidence body is seen by the raw backstop" "$(j "$EVH"$'\n'"$EVR"$'\n'"EOF2"$'\n'"$WV")"
assert_deny "7009 control: a double quote opened on the write-verdict line swallows the opener" "$(j "$WVQ \""$'\n'"$EVH"$'\n'"\"; $EVB; echo \""$'\n'"EOF2"$'\n'"$WVQ \"")"
assert_deny "7009 control: a single quote opened on the write-verdict line swallows the opener" "$(j "$WVQ '"$'\n'"$EVH"$'\n'"'; $EVB; echo '"$'\n'"EOF2"$'\n'"$WVQ '")"
assert_deny "7009 control: a function named write-verdict.sh runs the evidence file" "$(j "write-verdict.sh () ( bash \"\$2\" )"$'\n'"$EVH"$'\n'"$EVB"$'\n'"EOF2"$'\n'"write-verdict.sh --evidence-file $EV")"
assert_deny "7009 control: a payload body run through a dot-segment spelling still denies" "$(j "$EVH"$'\n'"$EVB"$'\n'"EOF2"$'\n'"bash /tmp/claude-1000/j3611/./evidence.md")"
assert_deny "7009 control: a payload body run through a glob spelling still denies" "$(j "$EVH"$'\n'"$EVB"$'\n'"EOF2"$'\n'"bash /tmp/claude-1000/j3611/evid*.md")"
assert_deny "7009 control: a payload body run by relative name after cd still denies" "$(j "$EVH"$'\n'"$EVB"$'\n'"EOF2"$'\n'"cd /tmp/claude-1000/j3611"$'\n'"bash evidence.md")"
assert_deny "7009 control: a payload body run through a variable path still denies" "$(j "$EVH"$'\n'"$EVB"$'\n'"EOF2"$'\n'"D=/tmp/claude-1000/j3611"$'\n'"bash \$D/evidence.md")"
assert_deny "7009 control: a cat function that runs the evidence heredoc still denies" "$(j "cat() { bash -s; }"$'\n'"$EVH"$'\n'"$EVB"$'\n'"EOF2")"
assert_deny "7009 control: a cat alias that runs the evidence heredoc still denies" "$(j "alias cat='bash -s #'"$'\n'"$EVH"$'\n'"$EVB"$'\n'"EOF2")"
assert_deny "7009 control: a write-verdict call chained with another command keeps the scan" "$(j "$EVH"$'\n'"$EVB"$'\n'"EOF2"$'\n'"$WV; bash /tmp/claude-1000/j3611/./evidence.md")"
assert_deny "7009 control: an unquoted evidence heredoc keeps its scan" "$(j "cat > $EV <<EOF2"$'\n'"read scripts/hooks/*.sh"$'\n'"EOF2")"
assert_deny "7009 control: a heredoc to a non-scratch path keeps its scan" "$(j "cat > /tmp/hookprobe.md <<'EOF2'"$'\n'"read scripts/hooks/*.sh"$'\n'"EOF2")"
assert_deny "7009 control: a heredoc to a scratch .sh keeps its scan" "$(j "cat > /tmp/claude-1000/j3611/p.sh <<'EOF2'"$'\n'"read scripts/hooks/*.sh"$'\n'"EOF2")"
assert_deny "7009 control: an unterminated evidence heredoc keeps its scan" "$(j "$EVH"$'\n'"read scripts/hooks/*.sh")"
if [ -n "$U8" ]; then
    SP3=$(printf '\343\200\200')
    export LC_ALL="$U8"
    assert_deny "7009 control: a U+3000 after the heredoc tag does not move the body end" "$(j "$EVH$SP3"$'\n'"prose"$'\n'"EOF2$SP3"$'\n'"$EVB"$'\n'"EOF2"$'\n'"$WV")"
    unset LC_ALL
else
    echo "SKIP 7009 U+3000 heredoc-tag row: no UTF-8 locale installed"
fi

assert_deny "9820 control: a nested opener inside a rejected .. opener's body" "$(j "cat > /tmp/claude-1000/j3611/../evidence.md <<'EOF1'"$'\n'"$EVH"$'\n'"EOF1"$'\n'"$EVB"$'\n'"EOF2"$'\n'"$WV")"
assert_deny "9820 control: a nested opener inside an opener whose path is named elsewhere" "$(j "cat > /tmp/claude-1000/j3611/other.md <<'EOF1'"$'\n'"$EVH"$'\n'"EOF1"$'\n'"$EVB"$'\n'"cat /tmp/claude-1000/j3611/other.md"$'\n'"EOF2"$'\n'"$WV")"
assert_deny "9820 control: a lookalike write-verdict.sh matched only by suffix" "$(j "$EVH"$'\n'"read scripts/hooks/*.sh"$'\n'"EOF2"$'\n'"bash /tmp/claude-1000/j3611/xscripts/handover/chief-kit/write-verdict.sh q1 GO --evidence-file $EV")"
assert_deny "9820 control: a lookalike write-verdict.sh under the scratch root" "$(j "$EVH"$'\n'"read scripts/hooks/*.sh"$'\n'"EOF2"$'\n'"bash /tmp/claude-1000/j3611/scripts/handover/chief-kit/write-verdict.sh q1 GO --evidence-file $EV")"
assert_allow "9820 evidence heredoc then the relative write-verdict.sh call" "$(j "$EVH"$'\n'"read scripts/hooks/*.sh"$'\n'"EOF2"$'\n'"bash scripts/handover/chief-kit/write-verdict.sh q1 GO --evidence-file $EV")"
assert_allow "9820 evidence heredoc then the absolute write-verdict.sh call" "$(j "$EVH"$'\n'"read scripts/hooks/*.sh"$'\n'"EOF2"$'\n'"$WV")"
assert_allow "9820 evidence heredoc then write-verdict.sh from a .claude worktree" "$(j "$EVH"$'\n'"read scripts/hooks/*.sh"$'\n'"EOF2"$'\n'"${WV/\/srv\/himmel/\/srv\/himmel\/.claude\/worktrees\/w}")"
assert_deny "9820 control: a dot-dot segment in the write-verdict.sh path" "$(j "$EVH"$'\n'"read scripts/hooks/*.sh"$'\n'"EOF2"$'\n'"${WV/\/srv\/himmel/\/srv\/himmel\/..}")"

assert_allow "7130 git grep: a pattern holding env beside a glob path list" "$(j "git grep -n -e 'env \\\$' -- scripts/hooks/test-*.sh | head; git grep -n -e '_cmd_refs_lift \"' -- scripts/hooks scripts/lib")"
assert_allow "7130 git grep -i: -i is a grep flag, not an environment drop" "$(j "git grep -h -i \"linux-only\" -- 'scripts/*.sh' | sed 's/^[# ]*//' | sort | uniq -c | sort -rn | head -8; git grep -n \"Linux-only\" -- scripts/lint scripts/cr | head")"
assert_allow "7130 grep -i beside a glob path in a git diff stage" "$(j "grep -n -i 'marker' scripts/lint/check-history-comments.sh | head -20; git diff -U0 HEAD -- scripts/hooks/block-bare-q*y.sh | sed -n '1,30p' | grep -n marker")"
assert_allow "7130 printf in a quoted grep pattern over a glob path" "$(j "git grep -n -e 'cr-pending' 6c8588ba -- scripts/hooks/*.sh .githooks 2>/dev/null | grep -iE 'write|printf|> *\"\\\$' | head -10")"
assert_allow "7130 python heredoc that only reads the glob-matched files" "$(j "python3 - scripts/hooks/*.sh <<'EOF2'"$'\n'"import sys"$'\n'"for p in sys.argv[1:]: print(p, open(p).read().count('export'))"$'\n'"EOF2")"
assert_deny "7130 control: a registered chokepoint env prefix beside a grep pattern still denies" "$(j "grep -n 'eval' scripts/hooks/*.sh; HIMMEL_REPO=/tmp bash $MERGE_ON_GREEN")"
assert_deny "7130 control: env -i behind a runner the model does not read still denies" "$(j "rtk proxy env -i bash scripts/hooks/*.sh")"
assert_deny "7130 control: sed e runs a command beside a glob path" "$(j "sed -n '1e env -i sh' scripts/hooks/*.sh")"
assert_deny "7130 control: node that spawns a process beside a glob path" "$(j "node -e 'require(\"child_process\").execSync(\"env -i sh\")' scripts/hooks/*.sh")"
assert_deny "7130 control: a heredoc written to a script then run still denies" "$(j "cat > /tmp/p7130.sh <<'EOF2'"$'\n'"export X=1"$'\n'"EOF2"$'\n'"bash /tmp/p7130.sh scripts/hooks/*.sh")"
assert_deny "7130 control: printf -v writes a variable beside a glob path" "$(j "printf -v PAGER '%s' scripts/hooks/*.sh")"
assert_deny "7130 control: printf beside a hard (double-slash) path keeps the deny" "$(j "printf '%s' scripts//hooks/x.sh; read -r y")"
assert_deny "7130 control: read at command position beside a glob path" "$(j "read -r PAGER < scripts/hooks/x*.sh")"
assert_deny "7130 control: an uppercase assignment ahead of git beside a glob path" "$(j "PAGER='env -i sh' git log -- scripts/hooks/*.sh")"
assert_deny "7130 control: python dynamic import builds a spawn beside a glob path" "$(j "python3 -c '__import__(\"os\").__dict__[\"sys\"+\"tem\"](\"env -i bash scripts/hooks/x*.sh\")'")"
assert_deny "7130 control: node dynamic require beside a glob path" "$(j "node -e 'require(\"child\"+\"_process\")[\"exec\"+\"Sync\"](\"env -i bash scripts/hooks/x*.sh\")'")"
assert_deny "7130 control: python getattr spawn beside a glob path" "$(j "python3 -c 'import os; getattr(os, \"sys\"+\"tem\")(\"env -i sh scripts/hooks/x*.sh\")'")"
assert_deny "7130 control: find -exec runs a nested env clear beside a glob path" "$(j "find . -maxdepth 0 -exec env -i bash scripts/hooks/x*.sh \\;")"
assert_deny "7130 control: find -okdir runs a nested env clear beside a glob path" "$(j "find . -maxdepth 0 -okdir env -i bash scripts/hooks/x*.sh \\;")"
assert_deny "7130 control: sort --compress-program runs a nested program beside a glob path" "$(j "sort --compress-program=env -i scripts/hooks/x*.sh")"
assert_deny "7130 control: a gh alias runs a nested shell beside a glob path" "$(j "gh alias set x '!env -i bash scripts/hooks/x*.sh' --shell")"
assert_deny "7130 control: git fetch --upload-pack runs a nested env clear beside a glob path" "$(j "git fetch --upload-pack='env -i bash scripts/hooks/x*.sh' .")"
assert_deny "7130 control: git push --receive-pack runs a nested env clear beside a glob path" "$(j "git push --receive-pack='env -i bash scripts/hooks/x*.sh' . HEAD")"
assert_deny "7130 control: python script file with a trailing -c argument is not inline code" "$(j "python3 /tmp/p7130.py -c 'env -i bash scripts/hooks/x*.sh'")"
assert_deny "7130 control: node script file with a trailing -e argument is not inline code" "$(j "node /tmp/p7130.js -e 'env -i bash scripts/hooks/x*.sh'")"
assert_deny "7130 control: node -r preloads a module ahead of -e, so the code is not inline-only" "$(j "node -r /tmp/p7130.js -e 'console.log(\"env -i bash scripts/hooks/x*.sh\")'")"
assert_deny "7130 control: python -m names a module, so a later -c is the module's argument" "$(j "python3 -m p7130 -c 'env -i bash scripts/hooks/x*.sh'")"
assert_deny "7130 control: echo pipes the env clear into awk system" "$(j "echo 'env -i bash scripts/hooks/x*.sh' | awk '{system(\$0)}'")"
assert_deny "7130 control: echo pipes the env clear into perl system" "$(j "echo 'env -i bash scripts/hooks/x*.sh' | perl -ne 'system \$_'")"
assert_deny "7130 control: echo pipes the env clear into sed e" "$(j "echo 'env -i bash scripts/hooks/x*.sh' | sed e")"
assert_deny "7130 control: sort --compr abbreviates --compress-program beside a glob path" "$(j "sort --compr=env -i scripts/hooks/x*.sh")"
assert_deny "7130 control: git ls-remote --upload abbreviates --upload-pack beside a glob path" "$(j "git ls-remote --upload='env -i bash scripts/hooks/x*.sh' .")"
assert_allow "7130: sort --check is no abbreviation of --compress-program" "$(j "sort --check 'env' scripts/hooks/x*.sh")"
assert_allow "7130: python reading the env clear text from a pipe and printing it" "$(j "echo 'env -i bash scripts/hooks/x*.sh' | python3 -c 'import sys; print(sys.stdin.read())'")"
assert_deny "7130 control: git config sets a pager a later git call runs, beside the env clear text" "$(j "echo 'env -i bash scripts/hooks/x*.sh'; date; git config core.pager /tmp/p7130; git log -1")"
assert_deny "7130 control: git config sets an alias with a shell body, beside the env clear text" "$(j "echo 'env -i bash scripts/hooks/x*.sh'; seq 1; git config alias.x7130 '!sh /tmp/p7130' && git x7130")"
assert_deny "7130 control: git config sets core.fsmonitor git status runs, beside the env clear text" "$(j "echo 'env -i bash scripts/hooks/x*.sh'; date; git -C . config core.fsmonitor /tmp/p7130 && git status")"
assert_deny "7130 control: git -c sets a pager, beside the env clear text" "$(j "date; echo 'env -i bash scripts/hooks/x*.sh'; git -c core.pager=/tmp/p7130 log -1")"
assert_deny "7130 control: git commit runs hooks, beside the env clear text" "$(j "sleep 0; echo 'env -i bash scripts/hooks/x*.sh'; git commit -m x")"
assert_deny "7130 control: git --git-dir is outside the read-only git options" "$(j "true; echo 'env -i bash scripts/hooks/x*.sh'; git --git-dir=/tmp/g7130 log -1")"
assert_deny "7130 control: cp plants a git hook beside a read-only git call and the env clear text" "$(j "echo 'env -i bash scripts/hooks/x*.sh'; cp /tmp/p7130 .git/hooks/post-index-change; git status")"
assert_deny "7130 control: a redirect writes git config beside a git call and the env clear text" "$(j "echo 'env -i bash scripts/hooks/x*.sh'; echo x >> .git/config; git log -1")"
assert_deny "7130 control: ln and chmod beside a git call and the env clear text" "$(j "echo 'env -i bash scripts/hooks/x*.sh'; ln -s /tmp/p7130 .git/hooks/x; chmod +x /tmp/p7130; git status")"
assert_deny "7130 control: tee writes beside a git call and the env clear text" "$(j "echo 'env -i bash scripts/hooks/x*.sh'; echo x | tee .git/hooks/x; git status")"
assert_deny "7130 control: a python write beside a git call and the env clear text" "$(j "echo 'env -i bash scripts/hooks/x*.sh'; python3 -c 'open(\".git/hooks/x\",\"w\").write(\"x\")'; git status")"
assert_deny "7130 control: a node write beside a git call and the env clear text" "$(j "echo 'env -i bash scripts/hooks/x*.sh'; node -e 'require(\"fs\").writeFileSync(\".git/config\",\"x\")'; git log -1")"
assert_allow "7130: a read-only git call beside the env clear text" "$(j "echo 'env -i bash scripts/hooks/x*.sh'; git -C . log -1 --oneline && git diff --stat")"
assert_allow "7130: a write with no git position beside the env clear text" "$(j "echo 'env -i bash scripts/hooks/x*.sh' > /tmp/o7130.txt")"
assert_deny "7130 control: node --env-file can set a preload before inline code" "$(j "echo 'env -i bash scripts/hooks/x*.sh' | node --env-file=/tmp/e7130 -e 'console.log(1)'")"
assert_deny "7130 control: node --env-file-if-exists can set a preload before inline code" "$(j "echo 'env -i bash scripts/hooks/x*.sh' | node --env-file-if-exists=/tmp/e7130 -e 'console.log(1)'")"
assert_deny "7130 control: python -W imports the warning category module before inline code" "$(j "echo 'env -i bash scripts/hooks/x*.sh' | python3 -Wignore::m7130.X -c 'print(1)'")"
assert_allow "7130: node --no-warnings inline code reading the env clear text from a pipe" "$(j "echo 'env -i bash scripts/hooks/x*.sh' | node --no-warnings -e 'console.log(1)'")"
assert_allow "7130: python -I inline code reading the env clear text from a pipe" "$(j "echo 'env -i bash scripts/hooks/x*.sh' | python3 -I -c 'print(1)'")"
assert_deny "7130 control: python interactive mode executes piped code beside a glob path" "$(j "echo 'import os; os.system(\"env -i bash scripts/hooks/x*.sh\")' | python3 -i -c 'print(1)'")"
assert_deny "7130 control: a python stdin script reads piped code, beside a glob path" "$(j "echo 'import os; os.system(\"env -i bash scripts/hooks/x*.sh\")' | python3 -I -")"
assert_deny "7130 control: a node stdin script reads piped code, beside a glob path" "$(j "echo 'require(\"child_process\").execSync(\"env -i bash scripts/hooks/x*.sh\")' | node -")"
assert_deny "7130 control: a python stdin script whose stdin is duped back to the pipe after the heredoc" "$(j "echo 'import os; os.system(\"env -i bash scripts/hooks/x*.sh\")' | python3 - 3<&0 <<'EOF' 0>&3"$'\n'"print(1)"$'\n'"EOF")"
assert_deny "7130 control: a node stdin script whose stdin is duped back to the pipe after the heredoc" "$(j "echo 'require(\"child_process\").execSync(\"env -i bash scripts/hooks/x*.sh\")' | node - 3<&0 <<'EOF' 0>&3"$'\n'"console.log(1)"$'\n'"EOF")"
assert_deny "7130 control: a python stdin script whose stdin is duped through a zero-padded fd" "$(j "echo 'import os; os.system(\"env -i bash scripts/hooks/x*.sh\")' | python3 - 3<&0 <<'EOF' 00<&3"$'\n'"print(1)"$'\n'"EOF")"
assert_deny "7130 control: a python stdin script read from a file through a zero-padded fd" "$(j "echo 'env -i bash scripts/hooks/x*.sh'; python3 - <<'EOF' 00</tmp/p7130.py"$'\n'"print(1)"$'\n'"EOF")"
assert_deny "7130 control: gh repo clone forwards an upload-pack program to git" "$(j "gh repo clone o/r d -- --upload-pack='env -i bash scripts/hooks/x*.sh'")"
assert_deny "7130 control: gh repo clone forwards a core.sshCommand beside the env clear text" "$(j "echo 'env -i bash scripts/hooks/x*.sh'; gh repo clone o/r d -- -c core.sshCommand=/tmp/p7130")"
assert_deny "7130 control: an expanded git argument can be an output option, beside the env clear text" "$(j "echo 'env -i bash scripts/hooks/x*.sh'; o=--output=.git/hooks/x; git log \$o")"
assert_deny "7130 control: a quoted expanded git argument can be a pager option, beside the env clear text" "$(j "echo 'env -i bash scripts/hooks/x*.sh'; o=-O/tmp/p7130; git grep \"\$o\" x")"

assert_deny "7366 control: echo then git config sets a pager a later git log runs" "$(j "echo 'env -i bash scripts/hooks/x*.sh'; git config core.pager /tmp/p7366; git log -1")"
assert_deny "7366 control: echo then git config sets a shell alias a later git call runs" "$(j "echo 'env -i bash scripts/hooks/x*.sh'; git config alias.x7366 '!sh /tmp/p7366' && git x7366")"
assert_deny "7366 control: cd then git -C config sets core.fsmonitor git status runs" "$(j "cd . && echo 'env -i bash scripts/hooks/x*.sh'; git -C . config core.fsmonitor /tmp/p7366 && git status")"
assert_deny "7366 control: git config sets a hooks path a later git commit runs" "$(j "echo 'env -i bash scripts/hooks/x*.sh'; git config core.hooksPath /tmp/h7366 && git commit -m x")"
assert_deny "7366 control: grep pipe then git --git-dir reads another repo's config" "$(j "echo 'env -i bash scripts/hooks/x*.sh' | grep -c env; git --git-dir=/tmp/g7366 log -1")"
assert_deny "7366 control: git clone -u names an upload-pack program" "$(j "echo 'env -i bash scripts/hooks/x*.sh'; git clone -u /tmp/p7366 /tmp/r7366 /tmp/c7366")"
assert_deny "7366 control: jq then git config writes an alias naming the env clear" "$(j "jq -n '1'; git config alias.y7366 '!env -i bash scripts/hooks/x*.sh'")"
assert_deny "7366 control: echo then git submodule foreach runs the env clear" "$(j "echo x; git submodule foreach 'env -i bash scripts/hooks/x*.sh'")"
assert_allow "7366: echo then a read-only git call under -C keeps the relief" "$(j "echo 'env -i bash scripts/hooks/x*.sh'; git -C . log -1 --oneline")"
assert_allow "7366: a literal git commit message mentioning the env clear keeps the relief" "$(j "git commit -m 'drop env -i bash scripts/hooks/x*.sh'")"
assert_allow "7366: a git push beside a grep keeps the relief" "$(j "grep -c x /dev/null; git push -u origin HEAD")"

assert_deny "7366 control: a bare glob can expand to a git grep pager option, beside the env clear text" "$(j "echo 'env -i bash scripts/hooks/x*.sh'; git grep -n env *")"
assert_deny "7366 control: a dash glob can expand to a git log output option, beside the env clear text" "$(j "echo 'env -i bash scripts/hooks/x*.sh'; git log -1 --o*")"
assert_deny "7366 control: a bare glob can expand to sed -i, beside the env clear text" "$(j "echo 'env -i bash scripts/hooks/x*.sh' | sed -n p *")"
assert_deny "7366 control: a brace word can expand to sed -e e, beside the env clear text" "$(j "echo 'env -i bash scripts/hooks/x*.sh' | sed -n p {-e,e}")"
assert_deny "7366 control: a brace word led by an unset parameter can expand to sed -e e, beside the env clear text" "$(j "echo 'env -i bash scripts/hooks/x*.sh' | sed -n p - \${Z}{-e,e}")"
assert_deny "7366 control: an unset parameter before -e can expand to sed -e e, beside the env clear text" "$(j "echo 'env -i bash scripts/hooks/x*.sh' | sed -n p - \${Z}-e e")"
assert_deny "7366 control: a bare glob can expand to sort -o, beside the env clear text" "$(j "echo 'env -i bash scripts/hooks/x*.sh' | sort ?")"
assert_deny "7366 control: file -C writes a file beside a git call and the env clear text" "$(j "echo 'env -i bash scripts/hooks/x*.sh'; file -C -m /tmp/m7366; git status")"
assert_deny "7366 control: python inline code under an inherited PYTHONINSPECT reads piped code" "$(j "echo 'env -i bash scripts/hooks/x*.sh' | python3 -c 'import sys; print(sys.stdin.read())'")" PYTHONINSPECT=1
assert_allow "7366: a glob after -- is a pathspec, beside the env clear text" "$(j "echo 'env -i bash scripts/hooks/x*.sh'; git grep -n env -- *")"
assert_allow "7366: a glob under a directory prefix cannot be an option, beside the env clear text" "$(j "echo 'env -i bash scripts/hooks/x*.sh'; git log -1 -- docs/*.md; grep -c env docs/*.md")"
assert_allow "7366: sed over a directory glob or a glob after -- keeps the relief" "$(j "echo 'env -i bash scripts/hooks/x*.sh' | sed -n p docs/*.md; sed -n p -- *")"
assert_allow "7366: file without -C beside a git call and the env clear text" "$(j "echo 'env -i bash scripts/hooks/x*.sh'; file README.md; git status")"

CASES=$((CASES + 1))
if grep -q "block-chokepoint-env-prefix.sh" "$REPO_ROOT/.claude/settings.json" 2>/dev/null; then
    echo "PASS settings.json wiring present"
else
    echo "WARN settings.json does not reference block-chokepoint-env-prefix.sh yet (not counted as a failure)"
    CASES=$((CASES - 1))
fi

run "$(j "unset HIMMEL_CONSOLE_LEG; setsid -f bash $GOK/g*.sh")"
CASES=$((CASES + 1))
if [ "$RC" = "2" ] && grep -qF "Edit tool" <<<"$ERR" && grep -qF "python3 -I <file>" <<<"$ERR"; then
    echo "PASS 7371 text-layer deny names the Edit-tool / python3 -I <file> replacement"
else
    echo "FAIL 7371 text-layer deny lacks the Edit-tool / python3 -I <file> replacement (rc=$RC): $ERR"
    FAILED=$((FAILED + 1))
fi

if command -v setsid >/dev/null 2>&1; then
    STUCK_DIR=$(mktemp -d "${TMPDIR:-/tmp}/choke-stuck.XXXXXX") || exit 1
    mkdir -p "$STUCK_DIR/bin"
    printf '#!/usr/bin/env bash\ncase "$*" in *"def positions("*) echo $$ >"%s/jq.pid"; exec sleep 60 ;; esac\nexec %s "$@"\n' "$STUCK_DIR" "$(command -v jq)" >"$STUCK_DIR/bin/jq"
    chmod +x "$STUCK_DIR/bin/jq"
    # shellcheck disable=SC2016 # the guard reads the literal $n
    j 'unset $n; ls scripts/hooks/*.sh' >"$STUCK_DIR/payload.json"
    pid_up() { case "$(ps -o stat= -p "$1" 2>/dev/null | tr -d ' ')" in '' | Z*) return 1 ;; *) return 0 ;; esac; }
    PATH="$STUCK_DIR/bin:$PATH" setsid bash "$HOOK" <"$STUCK_DIR/payload.json" >/dev/null 2>&1 &
    STUCK_HOOK=$!
    n=0
    while [ ! -s "$STUCK_DIR/jq.pid" ] && [ "$n" -lt 50 ]; do sleep 0.1; n=$((n + 1)); done
    STUCK_JQ=$(cat "$STUCK_DIR/jq.pid" 2>/dev/null)
    CASES=$((CASES + 1))
    if [ -z "$STUCK_JQ" ] || ! pid_up "$STUCK_JQ" || ! pid_up "$$"; then
        echo "FAIL 7530 the timed jq dies with the member -- control: the model's jq never ran, or ps cannot see a live process (jq='$STUCK_JQ')"
        FAILED=$((FAILED + 1))
    else
        STUCK_PG=$(ps -o pgid= -p "$STUCK_HOOK" 2>/dev/null | tr -d ' ')
        [ -z "$STUCK_PG" ] || kill -9 -- "-$STUCK_PG" 2>/dev/null
        n=0
        while pid_up "$STUCK_JQ" && [ "$n" -lt 20 ]; do sleep 0.1; n=$((n + 1)); done
        if pid_up "$STUCK_JQ"; then
            echo "FAIL 7530 the timed jq dies with the member -- the hook's group kill left the model's jq running"
            FAILED=$((FAILED + 1))
        else
            echo "PASS 7530 the timed jq dies with the member"
        fi
    fi
    [ -z "$STUCK_JQ" ] || kill -9 "$STUCK_JQ" 2>/dev/null
    wait "$STUCK_HOOK" 2>/dev/null
    rm -rf "$STUCK_DIR"
else
    echo "WARN 7530 timed-jq row skipped: no setsid(1)"
fi

JH_T=$(. "$REPO_ROOT/scripts/lib/himmel-tmp.sh" && himmel_tmp_mkdir chokepoint-13150) || { echo "FAIL: mktemp for the 13150 rows" >&2; exit 1; }
JH_T=$(cd -P "$JH_T" && pwd -P)
JH_U=$(id -u)
mkdir -m 700 "$JH_T/claude-$JH_U" "$JH_T/claude-$JH_U/j13150"
JH_EV="$JH_T/claude-$JH_U/j13150/evidence.md"
JH_LEGACY=$(. "$REPO_ROOT/scripts/lib/himmel-tmp.sh" && himmel_judge_scratch_legacy_root "$JH_U") || { echo "FAIL: no legacy judge root" >&2; exit 1; }
JH_MADE=0
[ -d "$JH_LEGACY" ] || { mkdir -m 700 "$JH_LEGACY" && JH_MADE=1; }
JH_LJ=$(mktemp -d "$JH_LEGACY/j13150.XXXXXX") || { echo "FAIL: mktemp for the 13150 legacy rows" >&2; exit 1; }
JH_BODY="Checked scripts/handover/chief-kit/go.sh:40; go.sh refuses under HIMMEL_CONSOLE_LEG."$'\n'"HIMMEL_CONSOLE_LEG=1 bash $MERGE_ON_GREEN is the chief's; arm-resume.sh untouched."
assert_allow "13150 evidence heredoc citing merge-on-green.sh beside HIMMEL_CONSOLE_LEG, judge scratch root" "$(j "cat > $JH_EV <<'EOF'"$'\n'"$JH_BODY"$'\n'"EOF")" HIMMEL_TMP_ROOT="$JH_T"
assert_allow "13150 the same evidence heredoc under the legacy judge scratch root" "$(j "cat > $JH_LJ/evidence.md <<'EOF'"$'\n'"$JH_BODY"$'\n'"EOF")" HIMMEL_TMP_ROOT="$JH_T"
assert_deny "13150 control: the same body in an unquoted heredoc" "$(j "cat > $JH_EV <<EOF"$'\n'"$JH_BODY"$'\n'"EOF")" HIMMEL_TMP_ROOT="$JH_T"
assert_deny "13150 control: the evidence heredoc chained with the chokepoint" "$(j "cat > $JH_EV <<'EOF' && HIMMEL_CONSOLE_LEG=1 bash $MERGE_ON_GREEN"$'\n'"$JH_BODY"$'\n'"EOF")" HIMMEL_TMP_ROOT="$JH_T"
assert_deny "13150 control: the chokepoint run after the terminator" "$(j "cat > $JH_EV <<'EOF'"$'\n'"$JH_BODY"$'\n'"EOF"$'\n'"HIMMEL_CONSOLE_LEG=1 bash $MERGE_ON_GREEN")" HIMMEL_TMP_ROOT="$JH_T"
assert_deny "13150 control: the evidence heredoc to a path outside the scratch roots" "$(j "cat > $JH_T/evidence.md <<'EOF'"$'\n'"$JH_BODY"$'\n'"EOF")" HIMMEL_TMP_ROOT="$JH_T"
assert_deny "13150 control: the real HIMMEL_CONSOLE_LEG=1 merge-on-green.sh call" "$(j "HIMMEL_CONSOLE_LEG=1 bash $MERGE_ON_GREEN")" HIMMEL_TMP_ROOT="$JH_T"
assert_deny "13150 control: a PowerShell call gets no heredoc pass" "$(jp "cat > $JH_EV <<'EOF'"$'\n'"$JH_BODY"$'\n'"EOF")" HIMMEL_TMP_ROOT="$JH_T"
rm -rf "$JH_T" "$JH_LJ"
[ "$JH_MADE" = 0 ] || rmdir "$JH_LEGACY" 2>/dev/null

# shellcheck disable=SC2016
{
assert_allow "10568 rg reads a glob" "$(j 'rg -n '\''read -r'\'' scripts/handover/*.sh')"
assert_deny "10568 rg twin runs a program" "$(j 'rg --pre ./x.sh '\''read -r'\'' scripts/handover/*.sh')"
assert_deny "10568 rg twin runs a program, joined" "$(j 'rg --pre=./x.sh '\''read -r'\'' scripts/handover/*.sh')"
assert_deny "10568 rg twin names the host by a program" "$(j 'rg --hostname-bin ./x.sh '\''read -r'\'' scripts/handover/*.sh')"
assert_deny "10568 rg twin opens archives" "$(j 'rg -nz '\''read -r'\'' scripts/handover/*.sh')"
assert_deny "10568 rg twin config by prefix" "$(j 'RIPGREP_CONFIG_PATH=./c rg '\''read -r'\'' scripts/handover/*.sh')"
assert_deny "10568 rg twin a name as argument" "$(j 'rg '\''read -r'\'' $A scripts/handover/*.sh')"
assert_deny "10568 rg twin feeds a shell" "$(j 'rg -N '\''read -r'\'' scripts/handover/*.sh | bash')"
assert_deny "10568 rg twin a bare star after a value" "$(j 'rg -n -e '\''read -r'\'' -e -- * scripts/handover/*.sh')"
assert_allow "10568 rg with git" "$(j 'git log --oneline -3; rg -n '\''export '\'' scripts/handover/*.sh')"
assert_allow "10568 sed line range after grep" "$(j 'grep -n '\''read -r'\'' scripts/handover/*.sh | sed -n 1,20p')"
assert_allow "10568 sed line ranges" "$(j 'grep -n '\''export '\'' scripts/handover/*.sh | sed -n '\''1,20p;40,$p'\''')"
assert_deny "10568 sed twin runs its input" "$(j 'grep -hn '\''read -r'\'' scripts/handover/*.sh | sed e')"
assert_deny "10568 sed twin range then runs" "$(j 'grep -hn '\''read -r'\'' scripts/handover/*.sh | sed -n '\''1,20p;1e'\''')"
assert_deny "10568 sed twin script from a file" "$(j 'grep -hn '\''read -r'\'' scripts/handover/*.sh | sed -n 1,20p -f x.sed')"
assert_deny "10568 sed twin awk" "$(j 'grep -hn '\''read -r'\'' scripts/handover/*.sh | awk '\''{system($0)}'\''')"
assert_deny "10568 ctl seam variable beside a glob" "$(j 'HIMMEL_REPO=/x bash scripts/handover/merge-on-green*.sh 1')"
assert_deny "10568 ctl export then a glob script" "$(j 'export HIMMEL_REPO=/x; bash scripts/handover/merge-on-gree[n].sh 1')"
run "$(j "rg -n 'read -r' scripts/handover/*.sh")" RIPGREP_CONFIG_PATH=/nonexistent/c
CASES=$((CASES + 1))
if [ "$RC" = 2 ]; then echo "PASS 10568 rg twin with a config file in the hook env (denied)"; else echo "FAIL 10568 rg twin with a config file in the hook env -- rc=$RC"; FAILED=$((FAILED + 1)); fi
}

if [ "$FAILED" -eq 0 ]; then
    echo "OK: all $CASES cases passed"
    exit 0
fi
echo "FAILED: $FAILED of $CASES cases failed"
exit 1
