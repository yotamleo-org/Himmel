#!/usr/bin/env bash
# scripts/lib/test-merge-block-alert.sh -- fixture test for
# scripts/lib/merge-block-alert.sh.
#
# Pins the alert's contract: ONE stderr line always, ONE operator DM per
# (repo, PR, head), a failed delivery never changes the caller's status and
# releases the dedupe slot, and the DEFAULT sender never reaches the bridge
# under HIMMEL_TEST_FIXTURE=1 without a sandbox BRIDGE_ROOT.
#
# RED control: the dedupe case runs twice against a FRESH sentinel dir first and
# must see two DMs -- so the "one DM" assertion below cannot pass vacuously.
#
# Platform: POSIX bash 3.2+, needs jq (the alert reads access.json with it).
set -u

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LIB="${MBA_SRC:-$HERE/merge-block-alert.sh}"
PASS=0; FAIL=0
unset HIMMEL_CONSOLE_LEG HIMMEL_CONSOLE_NAME
pass() { PASS=$((PASS + 1)); }
fail() { FAIL=$((FAIL + 1)); echo "  FAIL: $1"; }
eq()   { if [ "$2" = "$3" ]; then pass; else fail "$1 (want '$2', got '$3')"; fi; }

if ! command -v jq >/dev/null 2>&1; then
    echo "SKIP: jq not installed"
    exit 0
fi

TMP=$(mktemp -d "${TMPDIR:-/tmp}/mba-test.XXXXXX") || exit 1
trap 'rm -rf "$TMP"' EXIT

mkdir -p "$TMP/bin"
cat > "$TMP/bin/sender" <<'EOF'
#!/usr/bin/env bash
printf '%s|%s\n' "$1" "$2" >> "$ALERT_LOG"
[ -z "${SENDER_FAIL:-}" ]
EOF
chmod +x "$TMP/bin/sender"
cat > "$TMP/bin/bun" <<'EOF'
#!/usr/bin/env bash
if [ "${3:-}" = alert ]; then
    printf '%s\n' "$(cat)" >> "$BUN_LOG"
    exit "${MBA_T3_RC:-0}"
fi
echo "bun $*" >> "$BUN_LOG"
EOF
chmod +x "$TMP/bin/bun"

cat > "$TMP/bin/branch-stub" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "${MBA_STUB_BRANCH:-}"
EOF
chmod +x "$TMP/bin/branch-stub"
export MERGE_BLOCK_ALERT_PR_BRANCH_CMD="$TMP/bin/branch-stub"
export MERGE_BLOCK_ALERT_HANDOVER_DIR="$TMP/no-handovers"
unset MBA_STUB_BRANCH MBA_HANDOVER_ROOT

ACCESS="$TMP/access.json"
printf '{"allowFrom":["-100777","555","666"]}\n' > "$ACCESS"

new_case() {
    CASE="$TMP/$1"; mkdir -p "$CASE" "$CASE/bridge/consoles" "$CASE/proc"
    : > "$CASE/alerts.log"; : > "$CASE/bun.log"; : > "$CASE/pgrep.pids"
    # shellcheck disable=SC2016  # the stub expands $0 when it runs
    printf '%s\n' '#!/usr/bin/env bash' \
        'echo x >> "$(dirname "$0")/pgrep.calls"' \
        '[ "${1:-}" = -x ] && [ -s "$(dirname "$0")/pgrep.pids" ] || exit 1' \
        'cat "$(dirname "$0")/pgrep.pids"' > "$CASE/pgrep"
    chmod +x "$CASE/pgrep"
}
run_alert() {
    local c="$1"; shift
    (
        # shellcheck disable=SC1090
        . "$LIB"
        MERGE_BLOCK_ALERT_DIR="$c/sentinels" ALERT_LOG="$c/alerts.log" BUN_LOG="$c/bun.log" \
        MERGE_BLOCK_ALERT_HANDOVER_DIR="${MBA_HANDOVER_ROOT-$c/handovers}" \
        TELEGRAM_ACCESS_PATH="${ACCESS_OVERRIDE:-$ACCESS}" MERGE_WATCH_ALERT_BRIDGE_ROOT="$c/bridge" \
        CLAUDE_SESSIONS_PROC="$c/proc" CLAUDE_SESSIONS_PGREP="${PGREP_OVERRIDE:-$c/pgrep}" \
        merge_block_alert "$@" 2>>"$c/err"
    )
}
sender_env() { export MERGE_BLOCK_ALERT_CMD="$TMP/bin/sender"; }
count() { grep -c . "$1" 2>/dev/null || true; }

sender_env

new_case c1
run_alert "$CASE" octo/demo 42 0123456789abcdef0123 "required check(s) FAILED: tests"
rc=$?
eq "1: returns 0" 0 "$rc"
eq "1: one DM" 1 "$(count "$CASE/alerts.log")"
eq "1: DM goes to the first positive allowFrom (skips the negative group id)" \
    "555|MERGE-BLOCKED octo/demo#42 @0123456789ab: required check(s) FAILED: tests" "$(cat "$CASE/alerts.log")"
if grep -q 'MERGE-BLOCKED octo/demo#42 @0123456789ab: required check(s) FAILED: tests' "$CASE/err"; then pass; else fail "1: stderr carries the MERGE-BLOCKED line"; fi

new_case c2a
run_alert "$CASE" octo/demo 42 aaaaaaaaaaaa "rule"
new_case c2b
run_alert "$CASE" octo/demo 42 aaaaaaaaaaaa "rule"
eq "2: control — a fresh sentinel dir sends its own DM" 1 "$(count "$CASE/alerts.log")"

new_case c3
run_alert "$CASE" octo/demo 42 aaaaaaaaaaaa "rule"
run_alert "$CASE" octo/demo 42 aaaaaaaaaaaa "rule again"
eq "3: same repo/PR/head -> ONE DM" 1 "$(count "$CASE/alerts.log")"
run_alert "$CASE" octo/demo 42 bbbbbbbbbbbb "rule"
eq "3: a new head alerts again" 2 "$(count "$CASE/alerts.log")"
run_alert "$CASE" octo/demo 43 bbbbbbbbbbbb "rule"
eq "3: a different PR alerts again" 3 "$(count "$CASE/alerts.log")"
if [ "$(grep -c 'MERGE-BLOCKED octo/demo#42 @aaaaaaaaaaaa: rule again' "$CASE/err")" = "1" ]; then pass; else fail "3: the stderr line is printed on EVERY call (only the DM is deduped)"; fi

new_case c4
SENDER_FAIL=1 run_alert "$CASE" octo/demo 42 aaaaaaaaaaaa "rule"
rc=$?
eq "4: failed delivery still returns 0" 0 "$rc"
if grep -q 'DM delivery failed' "$CASE/err"; then pass; else fail "4: says the delivery failed"; fi
run_alert "$CASE" octo/demo 42 aaaaaaaaaaaa "rule"
eq "4: the slot was released, a later run delivers (2 sends total)" 2 "$(count "$CASE/alerts.log")"

new_case c5
ACCESS_OVERRIDE="$TMP/missing.json" run_alert "$CASE" octo/demo 42 aaaaaaaaaaaa "rule"
rc=$?
eq "5: no access.json returns 0" 0 "$rc"
eq "5: no DM" 0 "$(count "$CASE/alerts.log")"
if grep -q 'no operator chat id readable' "$CASE/err"; then pass; else fail "5: says no operator id was readable"; fi
printf '{"allowFrom":["-100777"]}\n' > "$TMP/groups-only.json"
ACCESS_OVERRIDE="$TMP/groups-only.json" run_alert "$CASE" octo/demo 42 aaaaaaaaaaaa "rule"
eq "5: an access.json with only negative (group) ids sends nothing" 0 "$(count "$CASE/alerts.log")"

new_case c6
run_alert "$CASE" 'octo/demo;rm' 42 aaaaaaaaaaaa "rule"
rc=$?
eq "6: returns 0" 0 "$rc"
eq "6: a component outside [A-Za-z0-9._/-] sends no DM" 0 "$(count "$CASE/alerts.log")"
if grep -q 'MERGE-BLOCKED' "$CASE/err"; then pass; else fail "6: the stderr line is still printed"; fi

new_case c7
(
    unset MERGE_BLOCK_ALERT_CMD
    # shellcheck disable=SC1090
    . "$LIB"
    PATH="$TMP/bin:$PATH" HIMMEL_TEST_FIXTURE=1 BRIDGE_ROOT='' BUN_LOG="$CASE/bun.log" \
    MERGE_BLOCK_ALERT_DIR="$CASE/sentinels" TELEGRAM_ACCESS_PATH="$ACCESS" \
    merge_block_alert octo/demo 42 aaaaaaaaaaaa "rule" 2>>"$CASE/err"
)
eq "7: HIMMEL_TEST_FIXTURE=1 without BRIDGE_ROOT never runs bun" 0 "$(count "$CASE/bun.log")"
eq "7: that refusal leaves no dedupe sentinel" 0 "$(find "$CASE/sentinels" -type f 2>/dev/null | wc -l | tr -d ' ')"
_mba_refused_after() (
    # shellcheck disable=SC1090
    . "$LIB"
    unset MERGE_BLOCK_ALERT_CMD
    HIMMEL_TEST_FIXTURE=1 BRIDGE_ROOT='' _mba_send 555 "refused"
    [ "$1" = 1 ] || { ALERT_LOG="$CASE/alerts.log" MERGE_BLOCK_ALERT_CMD="$TMP/bin/sender" _mba_send 555 "delivered"; }
    printf '%s' "${_MBA_REFUSED:-unset}"
)
eq "7: a fixture refusal sets the documented flag" 1 "$(_mba_refused_after 1)"
eq "7: the next send resets the flag" 0 "$(_mba_refused_after 0)"
new_case c7b
(
    unset MERGE_BLOCK_ALERT_CMD
    # shellcheck disable=SC1090
    . "$LIB"
    PATH="$TMP/bin:$PATH" HIMMEL_TEST_FIXTURE=1 BRIDGE_ROOT="$CASE/bridge" BUN_LOG="$CASE/bun.log" \
    MERGE_BLOCK_ALERT_DIR="$CASE/sentinels" TELEGRAM_ACCESS_PATH="$ACCESS" \
    merge_block_alert octo/demo 42 aaaaaaaaaaaa "rule" 2>>"$CASE/err"
)
if grep -q 'chief-route.ts reply --kind merge-blocked 555 MERGE-BLOCKED octo/demo#42 @aaaaaaaaaaaa' "$CASE/bun.log"; then pass; else fail "7: control — with a sandbox BRIDGE_ROOT the default sender runs bun chief-route.ts reply --kind merge-blocked <chat> (got: $(cat "$CASE/bun.log"))"; fi

if command -v timeout >/dev/null 2>&1; then
    # shellcheck disable=SC2016  # $HANG_MARK expands in the stub, not here
    printf '#!/usr/bin/env bash\ntouch "$HANG_MARK"\nsleep 30\n' > "$TMP/bin/hang-sender"
    chmod +x "$TMP/bin/hang-sender"
    new_case c7c
    _t0=$(date +%s)
    (
        # shellcheck disable=SC1090
        . "$LIB"
        HANG_MARK="$CASE/hang-started" \
        MERGE_BLOCK_ALERT_CMD="$TMP/bin/hang-sender" MERGE_BLOCK_ALERT_TIMEOUT_SECS=1 \
        MERGE_BLOCK_ALERT_DIR="$CASE/sentinels" TELEGRAM_ACCESS_PATH="$ACCESS" \
        merge_block_alert octo/demo 42 aaaaaaaaaaaa "rule" 2>>"$CASE/err"
    )
    _el=$(( $(date +%s) - _t0 ))
    if [ ! -f "$CASE/hang-started" ]; then fail "7c: the hung sender never started"
    elif [ "$_el" -lt 10 ]; then pass
    else fail "7c: a hung sender was not bounded (took ${_el}s)"; fi
fi

run_watch_alert() {
    local c="$1"; shift
    (
        # shellcheck disable=SC1090
        . "$LIB"
        MERGE_BLOCK_ALERT_DIR="$c/sentinels" ALERT_LOG="$c/alerts.log" BUN_LOG="$c/bun.log" \
        MERGE_BLOCK_ALERT_HANDOVER_DIR="$c/handovers" \
        TELEGRAM_ACCESS_PATH="${ACCESS_OVERRIDE:-$ACCESS}" MERGE_WATCH_ALERT_BRIDGE_ROOT="$c/bridge" \
        CLAUDE_SESSIONS_PROC="$c/proc" CLAUDE_SESSIONS_PGREP="${PGREP_OVERRIDE:-$c/pgrep}" \
        merge_watch_alert "$@" 2>>"$c/err"
    )
}
chief_inbox() { mkdir -p "$1/bridge/consoles"; : > "$1/bridge/consoles/$2.md"; }
chief_wait() { printf 'hb=%s pid=%s key=- tick=ok state=%s%s\n' "$(( $(date +%s) - ${3:-0} ))" "$$" "${4:-waiting}" "${5:+ exit=$5}" > "$1/bridge/consoles/$2.md.wait"; }
chief_census() {
    local pid=$((40000 + $(count "$1/pgrep.pids")))
    mkdir -p "$1/proc/$pid"; printf 'claude\0-n\0%s\0' "$2" > "$1/proc/$pid/cmdline"
    echo "$pid" >> "$1/pgrep.pids"
}
chief_case() { chief_inbox "$1" "$2"; chief_wait "$1" "$2"; chief_census "$1" "$2"; }
mk_author_repo() {
    git init --quiet "$1" &&
    git -C "$1" -c user.email=t@t -c user.name=t commit --allow-empty -m c1 --quiet --no-verify &&
    git -C "$1" -c user.email=t@t -c user.name=t commit --allow-empty -m c2 --quiet --no-verify &&
    printf '%s %s\n' "$(git -C "$1" rev-parse HEAD~1)" "$(git -C "$1" rev-parse HEAD)"
}

if command -v timeout >/dev/null 2>&1; then
new_case c8
chief_case "$CASE" opsdesk
MERGE_WATCH_POST_GO=1 HIMMEL_CONSOLE_LEG=1 HIMMEL_CONSOLE_NAME=opsdesk run_watch_alert "$CASE" octo/demo 42 aaaaaaaaaaaa "required check(s) FAILED: tests"
rc=$?
eq "8: returns 0" 0 "$rc"
eq "8: no operator DM" 0 "$(count "$CASE/alerts.log")"
eq "8: exactly one chief-inbox line" 1 "$(count "$CASE/bridge/consoles/opsdesk.md")"
if grep -q '\[merge-watch octo/demo#42\] MERGE-BLOCKED octo/demo#42 @aaaaaaaaaaaa: required check(s) FAILED: tests' "$CASE/bridge/consoles/opsdesk.md"; then pass; else fail "8: chief line carries the merge-watch tag and text (got: $(cat "$CASE/bridge/consoles/opsdesk.md" 2>/dev/null))"; fi

else
    echo "  SKIP: case 8 needs GNU timeout"
fi

new_case c9
HIMMEL_CONSOLE_LEG=1 HIMMEL_CONSOLE_NAME=opsdesk run_alert "$CASE" octo/demo 42 aaaaaaaaaaaa "gh pr merge refused"
eq "9: chief worker with no live chief, DMs the operator" 1 "$(count "$CASE/alerts.log")"

new_case c10
unset HIMMEL_CONSOLE_LEG HIMMEL_CONSOLE_NAME
run_watch_alert "$CASE" octo/demo 42 aaaaaaaaaaaa "required check(s) FAILED: tests"
eq "10a: HIMMEL_CONSOLE_LEG unset -> operator DM" 1 "$(count "$CASE/alerts.log")"
new_case c10b
unset HIMMEL_CONSOLE_NAME
MERGE_WATCH_POST_GO=1 HIMMEL_CONSOLE_LEG=1 run_watch_alert "$CASE" octo/demo 42 aaaaaaaaaaaa "required check(s) FAILED: tests"
eq "10b: chief-worker but no HIMMEL_CONSOLE_NAME -> operator DM" 1 "$(count "$CASE/alerts.log")"
new_case c10c
MERGE_WATCH_POST_GO=1 HIMMEL_CONSOLE_LEG=1 HIMMEL_CONSOLE_NAME=ghost run_watch_alert "$CASE" octo/demo 42 aaaaaaaaaaaa "required check(s) FAILED: tests"
eq "10c: chief name set but its inbox was never armed -> operator DM" 1 "$(count "$CASE/alerts.log")"
eq "10c: the never-armed inbox is NOT created" "absent" "$([ -e "$CASE/bridge/consoles/ghost.md" ] && echo present || echo absent)"

if command -v timeout >/dev/null 2>&1; then
new_case c11
chief_case "$CASE" opsdesk
MERGE_WATCH_POST_GO=1 HIMMEL_CONSOLE_LEG=1 HIMMEL_CONSOLE_NAME=opsdesk run_watch_alert "$CASE" octo/demo 42 aaaaaaaaaaaa "rule"
MERGE_WATCH_POST_GO=1 HIMMEL_CONSOLE_LEG=1 HIMMEL_CONSOLE_NAME=opsdesk run_watch_alert "$CASE" octo/demo 42 aaaaaaaaaaaa "rule again"
eq "11: repeated watch alerts for the same (repo,PR,head) -> ONE chief line" 1 "$(count "$CASE/bridge/consoles/opsdesk.md")"
eq "11: still no operator DM" 0 "$(count "$CASE/alerts.log")"
run_alert "$CASE" octo/demo 42 aaaaaaaaaaaa "gh pr merge refused"
eq "11: a later merge_block_alert for the same head is still delivered (separate sentinel from .watch)" 2 "$(count "$CASE/bridge/consoles/opsdesk.md")"
eq "11: and it reaches the live chief, not the operator (no console name set)" 0 "$(count "$CASE/alerts.log")"

else
    echo "  SKIP: case 11 needs GNU timeout"
fi

new_case c12
chief_case "$CASE" opsdesk
LONGHEAD=$(printf '%235s' '' | tr ' ' 'a')
MERGE_WATCH_POST_GO=1 HIMMEL_CONSOLE_LEG=1 HIMMEL_CONSOLE_NAME=opsdesk run_watch_alert "$CASE" octo/demo 42 "$LONGHEAD" "rule"
eq "12: watch-sentinel name-too-long falls back to operator DM" 1 "$(count "$CASE/alerts.log")"
eq "12: no chief-inbox line" 0 "$(count "$CASE/bridge/consoles/opsdesk.md")"

new_case c13
f="$CASE/opsdesk.md"; : > "$f"
(
    # shellcheck disable=SC1090
    . "$LIB"
    _mba_append_if_exists "$f" "- line one"
)
rc=$?
eq "13: appends to an existing file, returns 0" 0 "$rc"
eq "13: the line landed" "- line one" "$(cat "$f")"
eq "13: the append adds its own trailing newline" "- line one
x" "$(cat "$f"; echo x)"
(
    # shellcheck disable=SC1090
    . "$LIB"
    _mba_append_if_exists "$f" "- line two"
)
eq "13: a second append lands on its OWN line, not concatenated onto the first" "- line one
- line two" "$(cat "$f")"
f2="$CASE/ghost.md"
(
    # shellcheck disable=SC1090
    . "$LIB"
    _mba_append_if_exists "$f2" "- line one"
)
rc2=$?
eq "13: a missing file returns nonzero" 1 "$rc2"
eq "13: a missing file is NOT created" "absent" "$([ -e "$f2" ] && echo present || echo absent)"

new_case c14
mkdir -p "$CASE/home/.claude/handover/bridge/consoles"
: > "$CASE/home/.claude/handover/bridge/consoles/opsdesk.md"
chief_wait "$CASE/home/.claude/handover" "opsdesk" 0 waiting
chief_census "$CASE" opsdesk
(
    unset MERGE_BLOCK_ALERT_CMD
    # shellcheck disable=SC1090
    . "$LIB"
    PATH="$TMP/bin:$PATH" HOME="$CASE/home" HIMMEL_TEST_FIXTURE=1 BRIDGE_ROOT='' MERGE_WATCH_ALERT_BRIDGE_ROOT='' \
    CLAUDE_SESSIONS_PROC="$CASE/proc" CLAUDE_SESSIONS_PGREP="$CASE/pgrep" \
    MERGE_BLOCK_ALERT_DIR="$CASE/sentinels" ALERT_LOG="$CASE/alerts.log" BUN_LOG="$CASE/bun.log" \
    TELEGRAM_ACCESS_PATH="$ACCESS" MERGE_WATCH_POST_GO=1 HIMMEL_CONSOLE_LEG=1 HIMMEL_CONSOLE_NAME=opsdesk \
    merge_watch_alert octo/demo 42 aaaaaaaaaaaa "required check(s) FAILED: tests" 2>>"$CASE/err"
)
rc=$?
eq "14: returns 0" 0 "$rc"
eq "14: the default-path chief inbox gains no line" 0 "$(count "$CASE/home/.claude/handover/bridge/consoles/opsdesk.md")"
eq "14: no bun call" 0 "$(count "$CASE/bun.log")"
eq "14: no sentinel file is left" 0 "$(find "$CASE/sentinels" -type f 2>/dev/null | wc -l | tr -d ' ')"

new_case c15
chief_case "$CASE" opsdesk
HIMMEL_CONSOLE_LEG=1 HIMMEL_CONSOLE_NAME=opsdesk run_watch_alert "$CASE" --red octo/demo 42 aaaaaaaaaaaa "required check(s) FAILED: tests"
rc=$?
eq "15: returns 0" 0 "$rc"
eq "15: no chief-inbox line pre-GO" 0 "$(count "$CASE/bridge/consoles/opsdesk.md")"
eq "15: no operator DM pre-GO" 0 "$(count "$CASE/alerts.log")"
if grep -q 'MERGE-BLOCKED octo/demo#42 @aaaaaaaaaaaa: required check(s) FAILED: tests' "$CASE/err"; then pass; else fail "15: the MERGE-BLOCKED line still prints on stderr for the worker"; fi

unset HIMMEL_CONSOLE_LEG HIMMEL_CONSOLE_NAME MERGE_WATCH_POST_GO
AREPO="$TMP/arepo"
AREPO_SHAS=$(mk_author_repo "$AREPO") || { echo "  FAIL: mk_author_repo"; exit 1; }
C1=${AREPO_SHAS% *}; C2=${AREPO_SHAS#* }
author_watch() { local c="$1"; shift; ( cd "$AREPO" && run_watch_alert "$c" "$@" ); }
author_rec() { printf '%s/sentinels/octo_demo__42__%s.author' "$1" "$2"; }
has_author() { [ -f "$(author_rec "$1" "$2")" ] && echo present || echo absent; }

new_case a1
author_watch "$CASE" --red octo/demo 42 "$C2" "required check(s) FAILED: x"
eq "11274-author-watch: no DM" 0 "$(count "$CASE/alerts.log")"
if grep -q "your own PR's watch: not sent" "$CASE/err"; then pass; else fail "11274-author-watch: stderr says not sent (got: $(cat "$CASE/err"))"; fi
if grep -q -- '--red' "$CASE/err"; then fail "11274-author-watch: stderr carries --red"; else pass; fi
eq "11274-author-watch: .author record" present "$(has_author "$CASE" "$C2")"
if grep -q 'lane=unmarked' "$(author_rec "$CASE" "$C2")" 2>/dev/null; then pass; else fail "11274-author-watch: .author has lane=unmarked"; fi

new_case a1b
author_watch "$CASE" --red octo/demo 42 "$C1" "required check(s) FAILED: x"
eq "11274-author-child: no DM" 0 "$(count "$CASE/alerts.log")"
eq "11274-author-child: .author record" present "$(has_author "$CASE" "$C1")"

new_case a1c
chief_case "$CASE" opsdesk
HIMMEL_CONSOLE_LEG=1 HIMMEL_CONSOLE_NAME=opsdesk author_watch "$CASE" --red octo/demo 42 "$C2" "required check(s) FAILED: x"
eq "11274-author-leg: no DM" 0 "$(count "$CASE/alerts.log")"
eq "11274-author-leg: no chief-inbox line" 0 "$(count "$CASE/bridge/consoles/opsdesk.md")"
if grep -q 'lane=leg' "$(author_rec "$CASE" "$C2")" 2>/dev/null; then pass; else fail "11274-author-leg: .author has lane=leg"; fi

new_case a1d
(
    cd "$AREPO" || exit 1
    # shellcheck disable=SC1090
    . "$LIB"
    unset MERGE_BLOCK_ALERT_DIR
    HIMMEL_TEST_FIXTURE=1 ALERT_LOG="$CASE/alerts.log" TELEGRAM_ACCESS_PATH="$ACCESS" \
    merge_watch_alert --red octo/demo 42 "$C2" "required check(s) FAILED: x" 2>>"$CASE/err"
)
if grep -q "your own PR's watch: not sent" "$CASE/err"; then pass; else fail "11274-author-fixture-no-dir: the author path ran (got: $(cat "$CASE/err"))"; fi
eq "11274-author-fixture-no-dir: no .author under the repo's own sentinel dir" 0 \
    "$(set -- "$AREPO"/.git/himmel-merge-block-alert/*.author; if [ -e "$1" ]; then echo $#; else echo 0; fi)"

new_case a1e
author_watch "$CASE" --red octo/demo 42 "$C2" "required check(s) FAILED: x"
first_rec=$(cat "$(author_rec "$CASE" "$C2")" 2>/dev/null)
HIMMEL_CONSOLE_LEG=1 author_watch "$CASE" --red octo/demo 42 "$C2" "required check(s) FAILED: y"
eq "11274-author-first-wins: a second author call keeps the first record (and its at=)" "$first_rec" "$(cat "$(author_rec "$CASE" "$C2")" 2>/dev/null)"
case "$first_rec" in *at=*) pass ;; *) fail "11274-author-first-wins: the first record has an at= (got: $first_rec)" ;; esac

OTHER=0123456789abcdef0123456789abcdef01234567
new_case a2
author_watch "$CASE" --red octo/demo 42 "$OTHER" "required check(s) FAILED: x"
eq "11274-other-head: one DM" 1 "$(count "$CASE/alerts.log")"
case "$(cat "$CASE/alerts.log")" in "555|MERGE-BLOCKED octo/demo#42 "*) pass ;; *) fail "11274-other-head: DM text starts MERGE-BLOCKED octo/demo#42 (got: $(cat "$CASE/alerts.log"))" ;; esac
if grep -q -- '--red' "$CASE/alerts.log"; then fail "11274-other-head: the DM carries --red"; else pass; fi
eq "11274-other-head: no .author" absent "$(has_author "$CASE" "$OTHER")"

new_case a2b
NOREPO_PARENT=$(cd "$TMP" && pwd -P)/norepo
mkdir -p "$NOREPO_PARENT/sub"
( cd "$NOREPO_PARENT/sub" && GIT_CEILING_DIRECTORIES="$NOREPO_PARENT" run_watch_alert "$CASE" --red octo/demo 42 "$C2" "required check(s) FAILED: x" )
eq "11274-no-repo: one DM" 1 "$(count "$CASE/alerts.log")"
eq "11274-no-repo: no .author" absent "$(has_author "$CASE" "$C2")"

new_case a2c
C3=$(git -C "$AREPO" -c user.email=t@t -c user.name=t commit-tree -p "$C1" -m c3 "$C1^{tree}") && git -C "$AREPO" branch side "$C3"
author_watch "$CASE" --red octo/demo 42 "$C3" "required check(s) FAILED: x"
eq "11274-not-ancestor: HEAD stays at C2" "$C2" "$(git -C "$AREPO" rev-parse HEAD)"
eq "11274-not-ancestor: one DM" 1 "$(count "$CASE/alerts.log")"
eq "11274-not-ancestor: no .author" absent "$(has_author "$CASE" "$C3")"

new_case a9
run_alert "$CASE" octo/demo 42 ab/cd "rule"
chief_case "$CASE" opsdesk
MERGE_WATCH_POST_GO=1 HIMMEL_CONSOLE_LEG=1 HIMMEL_CONSOLE_NAME=opsdesk run_watch_alert "$CASE" octo/demo 42 ab/cd "rule"
eq "11274-slash-head: no DM" 0 "$(count "$CASE/alerts.log")"
eq "11274-slash-head: no file created under the sentinel dir" 0 "$(find "$CASE/sentinels" -mindepth 1 2>/dev/null | wc -l | tr -d ' ')"
eq "11274-slash-head: no chief-inbox line" 0 "$(count "$CASE/bridge/consoles/opsdesk.md")"

new_case a3
MERGE_WATCH_POST_GO=1 author_watch "$CASE" --red octo/demo 42 "$C2" "required check(s) FAILED: x"
eq "11274-author-post-go: one DM" 1 "$(count "$CASE/alerts.log")"
eq "11274-author-post-go: no .author" absent "$(has_author "$CASE" "$C2")"

new_case a3b
author_watch "$CASE" octo/demo 42 "$C2" "required check(s) never reported within 60s: x"
eq "11274-not-red: one DM" 1 "$(count "$CASE/alerts.log")"
eq "11274-not-red: no .author" absent "$(has_author "$CASE" "$C2")"

new_case a3c
chief_case "$CASE" opsdesk
HIMMEL_CONSOLE_LEG=1 HIMMEL_CONSOLE_NAME=opsdesk run_watch_alert "$CASE" octo/demo 42 aaaaaaaaaaaa "required check(s) never reported within 60s: x"
eq "11274-leg-pre-go-not-red: one DM" 1 "$(count "$CASE/alerts.log")"
eq "11274-leg-pre-go-not-red: no chief-inbox line" 0 "$(count "$CASE/bridge/consoles/opsdesk.md")"

cat > "$TMP/bin/argc-sender" <<'EOF'
#!/usr/bin/env bash
printf '%s|%s|%s|%s\n' "$#" "$1" "$2" "${3-}" >> "$ALERT_LOG"
EOF
chmod +x "$TMP/bin/argc-sender"
new_case c16
(
    # shellcheck disable=SC1090
    . "$LIB"
    ALERT_LOG="$CASE/alerts.log" MERGE_BLOCK_ALERT_CMD="$TMP/bin/argc-sender" _mba_send 555 "page one" worker-silent
    ALERT_LOG="$CASE/alerts.log" MERGE_BLOCK_ALERT_CMD="$TMP/bin/argc-sender" _mba_send 555 "page two"
)
eq "16: the seam gets the kind as a third argument" "3|555|page one|worker-silent" "$(sed -n 1p "$CASE/alerts.log")"
eq "16: with no kind the seam gets two arguments, as before" "2|555|page two|" "$(sed -n 2p "$CASE/alerts.log")"
(
    unset MERGE_BLOCK_ALERT_CMD
    # shellcheck disable=SC1090
    . "$LIB"
    PATH="$TMP/bin:$PATH" HIMMEL_TEST_FIXTURE=1 BRIDGE_ROOT="$CASE/bridge" BUN_LOG="$CASE/bun.log" \
    _mba_send 555 "page three" worker-silent
    PATH="$TMP/bin:$PATH" HIMMEL_TEST_FIXTURE=1 BRIDGE_ROOT="$CASE/bridge" BUN_LOG="$CASE/bun.log" \
    _mba_send 555 "page four"
)
if grep -q 'chief-route.ts reply --kind worker-silent 555 page three$' "$CASE/bun.log"; then pass; else fail "16: the default sender runs chief-route.ts reply --kind worker-silent <chat> <text> (got: $(cat "$CASE/bun.log"))"; fi
if grep -q 'chief-route.ts reply 555 page four$' "$CASE/bun.log"; then pass; else fail "16: with no kind the default sender is unchanged (got: $(cat "$CASE/bun.log"))"; fi

new_case c18
( MERGE_BLOCK_ALERT_CMD="$TMP/bin/argc-sender" run_alert "$CASE" octo/demo 42 aaaaaaaaaaaa "required check(s) FAILED: tests" )
eq "18: the merge-blocked DM passes its kind as the third argument" "3|555|MERGE-BLOCKED octo/demo#42 @aaaaaaaaaaaa: required check(s) FAILED: tests|merge-blocked" "$(cat "$CASE/alerts.log")"

if command -v bun >/dev/null 2>&1; then
    cat > "$TMP/bin/route-sender" <<'EOF'
#!/usr/bin/env bash
if [ -n "${3-}" ]; then exec bun "$ROUTE_TS" reply --kind "$3" "$1" "$2"; fi
exec bun "$ROUTE_TS" reply "$1" "$2"
EOF
    chmod +x "$TMP/bin/route-sender"
    new_case c17; mkdir -p "$CASE/home" "$CASE/mirror"
    r17() { ROUTE_TS="$HERE/../telegram/chief-route.ts" BRIDGE_ROOT="$CASE/bridge" HOME="$CASE/home" HIMMEL_TEST_FIXTURE=1 HIMMEL_JIRA_MIRROR="$CASE/mirror" TELEGRAM_ACCESS_PATH="$ACCESS" "$TMP/bin/route-sender" "$@" >/dev/null 2>&1; }
    outbox17() { local n; n="$(count "$CASE/bridge/sessions/__chat__/outbox.jsonl")"; echo "${n:-0}"; }
    r17 555 "worker-silent page" worker-silent
    eq "17: a worker-silent page (kind passed) stays off the operator outbox" 0 "$(outbox17)"
    ( # shellcheck disable=SC1090
      . "$LIB"; ROUTE_TS="$HERE/../telegram/chief-route.ts" BRIDGE_ROOT="$CASE/bridge" HOME="$CASE/home" HIMMEL_TEST_FIXTURE=1 HIMMEL_JIRA_MIRROR="$CASE/mirror" \
        MERGE_BLOCK_ALERT_CMD="$TMP/bin/route-sender" MERGE_BLOCK_ALERT_DIR="$CASE/sentinels" TELEGRAM_ACCESS_PATH="$ACCESS" \
        merge_block_alert octo/demo 42 aaaaaaaaaaaa "required check(s) FAILED: tests" >/dev/null 2>>"$CASE/err" )
    eq "17: a merge-blocked page (no kind) lands in the operator outbox (R1.2)" 1 "$(outbox17)"
else
    echo "  SKIP: 17 needs bun"
fi

EX5="a required check never reported or the required set is unreadable (check-ci exit 5)"
RV="a required review is outstanding on this pull request"
NR="required check(s) never reported within 60s: x"
H=aaaaaaaaaaaa
marker() { printf '%s/sentinels/octo_demo__42__%s.transient' "$1" "${2:-$H}"; }
plant() { mkdir -p "$1/sentinels"; printf 'ppid=%s at=%s\n' "$2" "$3" > "$(marker "$1" "${4:-$H}")"; }
as_chief() { HIMMEL_CONSOLE_LEG=1 HIMMEL_CONSOLE_NAME="${CHIEF_NAME:-opsdesk}" "$@"; }
via() { local v="$1"; shift; if [ "$v" = mwa ]; then MERGE_WATCH_POST_GO=1 run_watch_alert "$@"; else run_alert "$@"; fi; }
nfiles() { find "$1/sentinels" -type f 2>/dev/null | wc -l | tr -d ' '; }
chief_lines() { count "$1/bridge/consoles/${2:-opsdesk}.md"; }
now=$(date +%s)

new_case r1
plant "$CASE" $$ "$now"
chief_case "$CASE" opsdesk
as_chief run_alert "$CASE" octo/demo 42 $H "$EX5"
eq "R1: a bound, fresh marker sends nothing to the operator" 0 "$(count "$CASE/alerts.log")"
eq "R1: and nothing to the chief" 0 "$(chief_lines "$CASE")"
eq "R1: no sentinel, the marker is removed" 0 "$(nfiles "$CASE")"
if grep -q "MERGE-BLOCKED octo/demo#42 @$H: $EX5" "$CASE/err"; then pass; else fail "R1: stderr keeps the MERGE-BLOCKED line"; fi

new_case r2
plant "$CASE" 1 "$now"
run_alert "$CASE" octo/demo 42 $H "$EX5"
eq "R2: a marker bound to another process does not silence" 1 "$(count "$CASE/alerts.log")"

new_case r3
plant "$CASE" $$ $((now - 601))
run_alert "$CASE" octo/demo 42 $H "$EX5"
eq "R3: an expired marker does not silence" 1 "$(count "$CASE/alerts.log")"
eq "R3: and is removed" absent "$([ -e "$(marker "$CASE")" ] && echo present || echo absent)"

new_case r3b1
mkdir -p "$CASE/sentinels"; : > "$(marker "$CASE")"
run_alert "$CASE" octo/demo 42 $H "$EX5"
eq "R3b: an empty marker does not silence" 1 "$(count "$CASE/alerts.log")"
new_case r3b2
plant "$CASE" $$ $((now + 1000))
run_alert "$CASE" octo/demo 42 $H "$EX5"
eq "R3b: a future at= does not silence" 1 "$(count "$CASE/alerts.log")"
new_case r3b3
plant "$CASE" "0$$" "$now"
run_alert "$CASE" octo/demo 42 $H "$EX5"
eq "R3b: a ppid that only starts like \$\$ does not silence" 1 "$(count "$CASE/alerts.log")"

new_case r3c
plant "$CASE" $$ $((now - 600))
run_alert "$CASE" octo/demo 42 $H "$EX5"
eq "R3c: a marker 600 s old is expired" 1 "$(count "$CASE/alerts.log")"
eq "R3c: and is removed" absent "$([ -e "$(marker "$CASE")" ] && echo present || echo absent)"

new_case r4
plant "$CASE" $$ "$now"
run_alert "$CASE" octo/demo 42 $H "$NR"
eq "R4: a marker never silences another rule" 1 "$(count "$CASE/alerts.log")"
eq "R4: and is left untouched" present "$([ -e "$(marker "$CASE")" ] && echo present || echo absent)"

new_case r5
plant "$CASE" $$ "$now" bbbbbbbbbbbb
run_alert "$CASE" octo/demo 42 $H "$EX5"
eq "R5: a marker for another head does not silence" 1 "$(count "$CASE/alerts.log")"

new_case r6
plant "$CASE" $$ "$now"
run_alert "$CASE" octo/demo 42 $H "$EX5"
eq "R6: the marker call sends nothing" 0 "$(count "$CASE/alerts.log")"
run_alert "$CASE" octo/demo 42 $H "$EX5"
eq "R6: the same rule with no marker pages once" 1 "$(count "$CASE/alerts.log")"

new_case r16
run_alert "$CASE" octo/demo 42 $H "$RV"
run_alert "$CASE" octo/demo 42 $H "$RV"
eq "R16: a second call for one head is still one operator page" 1 "$(count "$CASE/alerts.log")"

new_case r10
chief_inbox "$CASE" opsdesk
HIMMEL_CONSOLE_LEG=1 run_alert "$CASE" octo/demo 42 $H "$RV"
eq "R10: a chief worker with no HIMMEL_CONSOLE_NAME and no live chief pages the operator" 1 "$(count "$CASE/alerts.log")"
eq "R10: and the unarmed chief gets nothing" 0 "$(chief_lines "$CASE")"

new_case r15
chief_inbox "$CASE" opsdesk
run_alert "$CASE" octo/demo 42 $H "$RV"
eq "R15: not a chief worker, no live chief, one operator page" 1 "$(count "$CASE/alerts.log")"
eq "R15: the unarmed chief is not told" 0 "$(chief_lines "$CASE")"

new_case r15b
chief_inbox "$CASE" opsdesk
as_chief run_watch_alert "$CASE" --red octo/demo 42 $H "required check(s) FAILED: tests"
eq "R15b: a pre-GO --red with no live chief sends nothing to the operator" 0 "$(count "$CASE/alerts.log")"
eq "R15b: nor to the chief" 0 "$(chief_lines "$CASE")"

if command -v timeout >/dev/null 2>&1; then
    new_case r7
    chief_case "$CASE" opsdesk
    as_chief run_alert "$CASE" octo/demo 42 $H "$RV"
    eq "R7: a live chief gets the block" 1 "$(chief_lines "$CASE")"
    eq "R7: the operator gets nothing" 0 "$(count "$CASE/alerts.log")"
    eq "R7: .chief holds the chief name" opsdesk "$(cat "$CASE/sentinels/octo_demo__42__$H.chief" 2>/dev/null)"
    if [ -s "$CASE/err" ] && ! grep -qv '^MERGE-BLOCKED' "$CASE/err"; then pass; else fail "R7: a chief with no successor prints only the MERGE-BLOCKED line"; fi

    new_case r7t
    chief_inbox "$CASE" ops-chief; chief_wait "$CASE" ops-chief
    mkdir -p "$CASE/proc/40000" "$CASE/cfg/sessions"; echo 40000 > "$CASE/pgrep.pids"
    printf '%s\0' claude --output-format stream-json > "$CASE/proc/40000/cmdline"
    printf '40000 (claude) S 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 777 20\n' > "$CASE/proc/40000/stat"
    printf '{"pid":40000,"procStart":"777","entrypoint":"t3-code","name":"ops-chief"}' > "$CASE/cfg/sessions/40000.json"
    SESSION_NAME_REGISTRY_FILE="" CLAUDE_CONFIG_DIR="$CASE/cfg" HIMMEL_CONSOLE_LEG=1 HIMMEL_CONSOLE_NAME=ops-chief run_alert "$CASE" octo/demo 42 $H "$RV"
    eq "R7t: a live chief that only the session registry names gets the block" 1 "$(count "$CASE/bridge/consoles/ops-chief.md")"
    eq "R7t: the operator gets nothing" 0 "$(count "$CASE/alerts.log")"

    for v in mba mwa; do
        new_case "r8$v"; chief_inbox "$CASE" opsdesk; chief_wait "$CASE" opsdesk 301 waiting; chief_census "$CASE" opsdesk
        as_chief via $v "$CASE" octo/demo 42 $H "$RV"
        eq "R8 $v: a stale heartbeat pages the operator" 1 "$(count "$CASE/alerts.log")"
        eq "R8 $v: and the chief gets nothing" 0 "$(chief_lines "$CASE")"

        new_case "r9$v"; chief_inbox "$CASE" opsdesk; chief_wait "$CASE" opsdesk 0 exited signal; chief_census "$CASE" opsdesk
        as_chief via $v "$CASE" octo/demo 42 $H "$RV"
        eq "R9 $v: an exited chief (not a wake) pages the operator" 1 "$(count "$CASE/alerts.log")"
        eq "R9 $v: and gets nothing" 0 "$(chief_lines "$CASE")"

        new_case "r9b$v"; chief_inbox "$CASE" opsdesk; chief_wait "$CASE" opsdesk 0 waiting
        as_chief via $v "$CASE" octo/demo 42 $H "$RV"
        eq "R9b $v: a fresh heartbeat the census does not list pages the operator" 1 "$(count "$CASE/alerts.log")"
        eq "R9b $v: and the chief gets nothing" 0 "$(chief_lines "$CASE")"
        eq "R9b $v: the census runs once" 1 "$(count "$CASE/pgrep.calls")"

        new_case "r9c$v"; chief_inbox "$CASE" opsdesk; chief_wait "$CASE" opsdesk 0 exited wake-inbox
        as_chief via $v "$CASE" octo/demo 42 $H "$RV"
        eq "R9c $v: a woken chief the census does not list pages the operator" 1 "$(count "$CASE/alerts.log")"
        eq "R9c $v: and gets nothing" 0 "$(chief_lines "$CASE")"

        new_case "r9e$v"; chief_case "$CASE" opsdesk
        printf '#!/usr/bin/env bash\nexit 3\n' > "$CASE/pgrep3"; chmod +x "$CASE/pgrep3"
        PGREP_OVERRIDE="$CASE/pgrep3" as_chief via $v "$CASE" octo/demo 42 $H "$RV"
        eq "R9e $v: a degraded census pages the operator" 1 "$(count "$CASE/alerts.log")"
        eq "R9e $v: and the chief gets nothing" 0 "$(chief_lines "$CASE")"
    done

    new_case r9d
    chief_inbox "$CASE" opsdesk; chief_wait "$CASE" opsdesk 0 exited wake-inbox; chief_census "$CASE" opsdesk
    as_chief run_alert "$CASE" octo/demo 42 $H "$RV"
    eq "R9d: a woken chief the census lists gets the block" 1 "$(chief_lines "$CASE")"
    eq "R9d: the operator gets nothing" 0 "$(count "$CASE/alerts.log")"

    new_case r9f
    chief_case "$CASE" opsdesk
    printf '#!/usr/bin/env bash\nsleep 10\n' > "$CASE/pgrep-slow"; chmod +x "$CASE/pgrep-slow"
    _t0=$(date +%s)
    PGREP_OVERRIDE="$CASE/pgrep-slow" MERGE_BLOCK_ALERT_TIMEOUT_SECS=1 as_chief run_alert "$CASE" octo/demo 42 $H "$RV"
    _el=$(( $(date +%s) - _t0 ))
    eq "R9f: a hung census pages the operator" 1 "$(count "$CASE/alerts.log")"
    eq "R9f: and the chief gets nothing" 0 "$(chief_lines "$CASE")"
    if [ "$_el" -lt 8 ]; then pass; else fail "R9f: the census was not bounded (took ${_el}s)"; fi

    new_case r11
    chief_case "$CASE" opsdesk
    as_chief via mwa "$CASE" octo/demo 42 $H "required check(s) FAILED: tests"
    as_chief via mba "$CASE" octo/demo 42 $H "$RV"
    eq "R11: a watch line then a refusal give the live chief two lines" 2 "$(chief_lines "$CASE")"
    eq "R11: the operator gets nothing" 0 "$(count "$CASE/alerts.log")"

    new_case r11b
    chief_inbox "$CASE" opsdesk
    as_chief via mwa "$CASE" octo/demo 42 $H "required check(s) FAILED: tests"
    as_chief via mba "$CASE" octo/demo 42 $H "$RV"
    eq "R11b: with no live chief the operator is paged once for both" 1 "$(count "$CASE/alerts.log")"
    eq "R11b: the chief gets nothing" 0 "$(chief_lines "$CASE")"

    new_case r11c
    chief_case "$CASE" opsdesk
    mkdir -p "$CASE/sentinels"; : > "$CASE/sentinels/octo_demo__42__$H.watch"
    as_chief run_alert "$CASE" octo/demo 42 $H "$RV"
    eq "R11c: an earlier .watch does not stop the refusal reaching the live chief" 1 "$(chief_lines "$CASE")"

    new_case r11d
    chief_case "$CASE" opsdesk
    as_chief run_alert "$CASE" octo/demo 42 $H "$RV"
    : > "$CASE/pgrep.pids"
    as_chief run_alert "$CASE" octo/demo 42 $H "$RV"
    eq "R11d: the told chief went away, so the second refusal pages the operator" 1 "$(count "$CASE/alerts.log")"
    eq "R11d: the chief got only the first" 1 "$(chief_lines "$CASE")"

    new_case r16b
    chief_case "$CASE" opsdesk
    as_chief run_alert "$CASE" octo/demo 42 $H "$RV"
    as_chief run_alert "$CASE" octo/demo 42 $H "$RV"
    eq "R16: a second call for a told, live chief tells no one" 1 "$(chief_lines "$CASE")"
    eq "R16: nor the operator" 0 "$(count "$CASE/alerts.log")"

    if [ "$(id -u)" != 0 ]; then
        new_case r12
        chief_case "$CASE" opsdesk; chmod 0444 "$CASE/bridge/consoles/opsdesk.md"
        as_chief run_alert "$CASE" octo/demo 42 $H "$RV"
        eq "R12: an inbox that cannot be appended pages the operator" 1 "$(count "$CASE/alerts.log")"
        eq "R12: and leaves no .chief" absent "$([ -e "$CASE/sentinels/octo_demo__42__$H.chief" ] && echo present || echo absent)"
    else
        echo "  SKIP: R12 needs a non-root run"
    fi

    new_case r13
    chief_inbox "$CASE" A; printf 'B\n' > "$CASE/bridge/consoles/A.md.handover"; chief_case "$CASE" B
    CHIEF_NAME=A as_chief run_alert "$CASE" octo/demo 42 $H "$RV"
    eq "R13: the block follows .handover to the live successor" 1 "$(chief_lines "$CASE" B)"
    eq "R13: the dead predecessor gets nothing" 0 "$(chief_lines "$CASE" A)"
    eq "R13: the operator gets nothing" 0 "$(count "$CASE/alerts.log")"

    new_case r13b
    chief_inbox "$CASE" A; printf 'B\n' > "$CASE/bridge/consoles/A.md.handover"; chief_case "$CASE" B
    CHIEF_NAME=A as_chief via mwa "$CASE" octo/demo 42 $H "required check(s) FAILED: tests"
    eq "R13b: a watch line follows .handover to the live successor" 1 "$(chief_lines "$CASE" B)"
    eq "R13b: the dead predecessor gets nothing" 0 "$(chief_lines "$CASE" A)"
    eq "R13b: the operator gets nothing" 0 "$(count "$CASE/alerts.log")"

    new_case r17
    chief_case "$CASE" opsdesk
    as_chief run_watch_alert "$CASE" octo/demo 42 $H "$NR"
    eq "R17: a pre-GO call without --red pages the operator even with a live chief" 1 "$(count "$CASE/alerts.log")"
    eq "R17: the chief gets nothing" 0 "$(chief_lines "$CASE")"
    eq "R17: no .chief" absent "$([ -e "$CASE/sentinels/octo_demo__42__$H.chief" ] && echo present || echo absent)"

    t3_owner() {
        mkdir -p "$1/handovers"
        printf -- '---\nresume_cwd: /x/.claude/worktrees/%s\n---\n# %s\n' "${4//\//+}" "$3" > "$1/handovers/$3.md"
        printf '{"schema":1,"workers":[{"label":"%s","doc":"%s","lane":"native"}]}\n' "$3" "$1/handovers/$3.md" > "$1/handovers/$2.fleet.json"
    }
    BR=fix/acme-11927-demo
    age_inbox() { touch -t "$3" "$1/bridge/consoles/$2.md"; }

    new_case t1
    chief_case "$CASE" opsdesk; chief_case "$CASE" ownerchief; age_inbox "$CASE" ownerchief 202001010000
    t3_owner "$CASE" ownerchief N11927 "$BR"
    MBA_STUB_BRANCH="$BR" run_alert "$CASE" octo/demo 42 $H "$RV"
    eq "T1: a T3 worker (no console name) block lands in its owning chief's inbox" 1 "$(chief_lines "$CASE" ownerchief)"
    eq "T1: and not in the newer chief's" 0 "$(chief_lines "$CASE" opsdesk)"
    eq "T1: the operator gets nothing" 0 "$(count "$CASE/alerts.log")"
    eq "T1: .chief holds the owner" ownerchief "$(cat "$CASE/sentinels/octo_demo__42__$H.chief" 2>/dev/null)"
    if grep -q 'route=owner chief=ownerchief' "$CASE/err"; then pass; else fail "T1: stderr logs the owner route (got: $(cat "$CASE/err"))"; fi

    new_case t2
    chief_case "$CASE" opsdesk; chief_case "$CASE" newest; age_inbox "$CASE" opsdesk 202001010000
    t3_owner "$CASE" opsdesk N19999 fix/other-branch
    MBA_STUB_BRANCH="$BR" run_alert "$CASE" octo/demo 42 $H "$RV"
    eq "T2: an unowned PR reaches the newest live chief" 1 "$(chief_lines "$CASE" newest)"
    eq "T2: not the older one" 0 "$(chief_lines "$CASE" opsdesk)"
    eq "T2: the operator gets nothing" 0 "$(count "$CASE/alerts.log")"
    if grep -q 'route=newest-live-chief chief=newest' "$CASE/err"; then pass; else fail "T2: stderr logs the newest-live-chief route (got: $(cat "$CASE/err"))"; fi

    new_case t3
    chief_case "$CASE" opsdesk; chief_inbox "$CASE" newest
    MBA_STUB_BRANCH="$BR" run_alert "$CASE" octo/demo 42 $H "$RV"
    eq "T3: the newest inbox is not live, so the live older chief is told" 1 "$(chief_lines "$CASE" opsdesk)"

    new_case t4
    chief_inbox "$CASE" opsdesk; chief_inbox "$CASE" ownerchief
    t3_owner "$CASE" ownerchief N11927 "$BR"
    MBA_STUB_BRANCH="$BR" run_alert "$CASE" octo/demo 42 $H "$RV"
    eq "T4: owned PR, no live chief at all: one operator page" 1 "$(count "$CASE/alerts.log")"
    eq "T4: nobody's inbox gets a line" 0 "$(( $(chief_lines "$CASE" opsdesk) + $(chief_lines "$CASE" ownerchief) ))"
    if grep -q 'route=operator' "$CASE/err"; then pass; else fail "T4: stderr logs the operator route (got: $(cat "$CASE/err"))"; fi

    new_case t5
    chief_case "$CASE" opsdesk; chief_inbox "$CASE" ownerchief
    t3_owner "$CASE" ownerchief N11927 "$BR"
    MBA_STUB_BRANCH="$BR" run_alert "$CASE" octo/demo 42 $H "$RV"
    eq "T5: the owner is not live, so the newest live chief is told" 1 "$(chief_lines "$CASE" opsdesk)"
    eq "T5: the operator gets nothing" 0 "$(count "$CASE/alerts.log")"

    new_case t6
    chief_case "$CASE" opsdesk; chief_case "$CASE" ownerchief; age_inbox "$CASE" ownerchief 202001010000
    t3_owner "$CASE" ownerchief N11927 "$BR"
    MBA_STUB_BRANCH='' run_alert "$CASE" octo/demo 42 $H "$RV"
    eq "T6: a PR whose branch cannot be read goes to the newest live chief" 1 "$(chief_lines "$CASE" opsdesk)"
    eq "T6: the operator gets nothing" 0 "$(count "$CASE/alerts.log")"

    new_case t7
    chief_case "$CASE" opsdesk; chief_case "$CASE" ownerchief; age_inbox "$CASE" ownerchief 202001010000
    t3_owner "$CASE" ownerchief N11927 "$BR"
    CHIEF_NAME=opsdesk MBA_STUB_BRANCH="$BR" as_chief run_alert "$CASE" octo/demo 42 $H "$RV"
    eq "T7: a set HIMMEL_CONSOLE_NAME still wins over the branch owner" 1 "$(chief_lines "$CASE" opsdesk)"
    eq "T7: the branch owner is not told" 0 "$(chief_lines "$CASE" ownerchief)"

    new_case t8
    chief_case "$CASE" opsdesk
    MBA_STUB_BRANCH="$BR" run_alert "$CASE" octo/demo 42 $H "required check(s) FAILED: tests"
    MBA_STUB_BRANCH="$BR" run_alert "$CASE" octo/demo 42 $H "required check(s) FAILED: tests"
    eq "T8: a failed required check with no chief name set reaches the live chief once" 1 "$(chief_lines "$CASE" opsdesk)"
    eq "T8: the same block repeated tells no one" 0 "$(count "$CASE/alerts.log")"

    new_case t9
    chief_case "$CASE" opsdesk; chief_case "$CASE" ownerchief; age_inbox "$CASE" ownerchief 202001010000
    t3_owner "$CASE" ownerchief N11927 "$BR"
    clean_git_env() { local v vars; vars=$(git rev-parse --local-env-vars) || return 1; for v in $vars; do unset "$v"; done; }
    if ( clean_git_env && git -C "$CASE" init -q ); then
        ( cd "$CASE" && clean_git_env && MBA_HANDOVER_ROOT='' HANDOVER_DIR='' MBA_STUB_BRANCH="$BR" run_alert "$CASE" octo/demo 42 $H "$RV" )
    else
        fail "T9: the fixture repo could not be created"
    fi
    eq "T9: with no seam and no HANDOVER_DIR, the manifests are read from the repo's inline handovers" 1 "$(chief_lines "$CASE" ownerchief)"
    eq "T9: and the newer chief is not told" 0 "$(chief_lines "$CASE" opsdesk)"

    new_case t10
    chief_case "$CASE" opsdesk; chief_case "$CASE" ownerchief; age_inbox "$CASE" ownerchief 202001010000
    t3_owner "$CASE" ownerchief N11927 'fix/team@v2%2'
    MBA_STUB_BRANCH='fix/team@v2%2' run_alert "$CASE" octo/demo 42 $H "$RV"
    eq "T10: a branch name carrying an @ and a % still reaches its owning chief" 1 "$(chief_lines "$CASE" ownerchief)"

    t3_brief() {
        local doc="$1/handovers/$3-N1-t3-demo-2026-12-24.md"
        mkdir -p "$1/handovers"
        {
            printf '# %s - a T3 thread bound to the chief - worker N1 (t3)\n\n' "$3"
            printf '> **Writes:** a.sh\n\n> **Completes ticket:** no\n\n'
            printf '> **Launch gate:** passed 2026-12-24T00:00:00Z (brief-lint.sh --core-only: core-check, spec-check, guard-lib)\n\n'
            printf '## Results (newest at the bottom)\n'
        } > "$doc"
        printf '{"schema":1,"workers":[{"doc":"%s","label":"N1","lane":"%s","lockless":true,"t3_thread":"pending"}]}\n' "$doc" "${4:-t3}" > "$1/handovers/$2.fleet.json"
    }
    age_manifest() { touch -t 202001010000 "$1/handovers/$2.fleet.json"; }
    two_chiefs() { chief_case "$1" opsdesk; chief_case "$1" ownerchief; age_inbox "$1" ownerchief 202001010000; }

    new_case o11; two_chiefs "$CASE"
    t3_brief "$CASE" ownerchief ACME-11927
    mkdir -p "$CASE/t3-0f3a9c1d-5e6f7a8b"
    ( cd "$CASE/t3-0f3a9c1d-5e6f7a8b" && MBA_STUB_BRANCH="$BR" run_alert "$CASE" octo/demo 42 $H "$RV" )
    eq "T11: a T3 brief as prepare writes it: the owner gets the block" 1 "$(chief_lines "$CASE" ownerchief)"
    eq "T11: and the newer chief does not" 0 "$(chief_lines "$CASE" opsdesk)"
    eq "T11: the log says how the owner was found" "merge-block-alert: route=owner chief=ownerchief (branch $BR, fleet manifest ownerchief, by ticket key)" "$(grep 'route=' "$CASE/err")"

    n=0
    for pair in "ACME-1192 $BR" "ACME-11927 fix/acme-1192-demo" "ACME-11927 fix/xacme-11927-demo" "ACME-11927 fix/no-key-here" "ACME-11927 fix/acme-500-demo" "ACME-11927 fix/acme-11927abc"; do
        n=$((n + 1)); new_case "o12-$n"; two_chiefs "$CASE"
        t3_brief "$CASE" ownerchief "${pair%% *}"
        MBA_STUB_BRANCH="${pair#* }" run_alert "$CASE" octo/demo 42 $H "$RV"
        eq "T12: brief ${pair%% *}, branch ${pair#* }: no owner, the newest live chief" "1 0" "$(chief_lines "$CASE" opsdesk) $(chief_lines "$CASE" ownerchief)"
        if grep -qF "route=newest-live-chief chief=opsdesk (no fleet manifest owns ${pair#* })" "$CASE/err"; then pass; else fail "T12: ${pair#* } logs no owner (got: $(cat "$CASE/err"))"; fi
    done

    new_case o13; two_chiefs "$CASE"; chief_case "$CASE" oldchief; age_inbox "$CASE" oldchief 202001010000
    t3_brief "$CASE" oldchief ACME-11927; age_manifest "$CASE" oldchief
    t3_brief "$CASE" ownerchief ACME-11927
    MBA_STUB_BRANCH=fix/ACME-11927 run_alert "$CASE" octo/demo 42 $H "$RV"
    eq "T13: two teams, one ticket: the newest manifest wins" "1 0 0" "$(chief_lines "$CASE" ownerchief) $(chief_lines "$CASE" oldchief) $(chief_lines "$CASE" opsdesk)"
    if grep -qF 'fleet manifest ownerchief, by ticket key)' "$CASE/err"; then pass; else fail "T13: the log says by ticket key (got: $(cat "$CASE/err"))"; fi

    new_case o14; two_chiefs "$CASE"; chief_case "$CASE" keychief; age_inbox "$CASE" keychief 202001010000
    t3_owner "$CASE" ownerchief N11927 "$BR"; age_manifest "$CASE" ownerchief
    t3_brief "$CASE" keychief ACME-11927
    MBA_STUB_BRANCH="$BR" run_alert "$CASE" octo/demo 42 $H "$RV"
    eq "T14: an exact match in an older manifest beats a newer key match" "1 0" "$(chief_lines "$CASE" ownerchief) $(chief_lines "$CASE" keychief)"
    if grep -qF "(branch $BR, fleet manifest ownerchief)" "$CASE/err"; then pass; else fail "T14: the exact match log is unchanged (got: $(cat "$CASE/err"))"; fi

    new_case o15; two_chiefs "$CASE"
    t3_brief "$CASE" ownerchief ACME-11927 native
    MBA_STUB_BRANCH="$BR" run_alert "$CASE" octo/demo 42 $H "$RV"
    eq "T15: a row of another lane is never matched by ticket key" "1 0" "$(chief_lines "$CASE" opsdesk) $(chief_lines "$CASE" ownerchief)"

    new_case o16; two_chiefs "$CASE"
    t3_brief "$CASE" ownerchief ACME-11927
    printf -- '---\nresume_cwd: /x/elsewhere\n---\n' >> "$CASE/handovers/ACME-11927-N1-t3-demo-2026-12-24.md"
    MBA_STUB_BRANCH="$BR" run_alert "$CASE" octo/demo 42 $H "$RV"
    eq "T16: a brief that names another folder is never matched by ticket key" "1 0" "$(chief_lines "$CASE" opsdesk) $(chief_lines "$CASE" ownerchief)"

    new_case o17; two_chiefs "$CASE"
    t3_brief "$CASE" ownerchief ACME-11927
    MBA_STUB_BRANCH=release-2026/fix/acme-11927-route run_alert "$CASE" octo/demo 42 $H "$RV"
    eq "T17: an earlier key-like part of the branch does not hide the ticket key" "1 0" "$(chief_lines "$CASE" ownerchief) $(chief_lines "$CASE" opsdesk)"

    new_case o18; two_chiefs "$CASE"
    t3_owner "$CASE" ownerchief N11927 "$BR"
    sed -i.bak 's/"lane":"native"/"lane":""/' "$CASE/handovers/ownerchief.fleet.json"
    MBA_STUB_BRANCH="$BR" run_alert "$CASE" octo/demo 42 $H "$RV"
    eq "T18: a row with an empty lane still matches by its folder" "1 0" "$(chief_lines "$CASE" ownerchief) $(chief_lines "$CASE" opsdesk)"
else
    echo "  SKIP: R7-R13b, R17, T1-T18 need GNU timeout"
fi

FBDIR="$TMP/fallback-lib"; mkdir -p "$FBDIR"
cp "$HERE/merge-block-alert.sh" "$FBDIR/merge-block-alert.sh" || fail "signer fallback: the lib copy failed"
fb_signer() { ( unset HIMMEL_CONSOLE_LEG; unset -f chief_worker; export HIMMEL_SIGNER="$1"; . "$FBDIR/merge-block-alert.sh" >/dev/null 2>&1 || { echo sourcefail; exit 0; }; chief_worker; echo $? ); }
eq "signer fallback: no go-gate.sh beside the lib, so the inline predicate runs" "" "$([ -e "$FBDIR/go-gate.sh" ] && echo present)"
eq "signer fallback: HIMMEL_SIGNER=1 is barred (rc 0)" 0 "$(fb_signer 1)"
eq "signer fallback: HIMMEL_SIGNER=0 is not (rc 1)" 1 "$(fb_signer 0)"
eq "signer fallback: HIMMEL_SIGNER empty is not (rc 1)" 1 "$(fb_signer '')"
eq "signer fallback: HIMMEL_SIGNER=No is not (rc 1, case-insensitive)" 1 "$(fb_signer No)"

t3_case() {
    new_case "$1"
    printf '{}\n' > "$CASE/bridge/consoles/live-chief.json"
}
export PATH="$TMP/bin:$PATH" T3_SEND_BIN="$TMP/bin/bun"
h=123456789abc
t3_case t3-delivered
run_alert "$CASE" octo/demo 42 "$h" $'two\nlines' & first=$!
run_alert "$CASE" octo/demo 42 "$h" $'two\nlines'
wait "$first"
eq "T3: concurrent alerts for the same head send exactly once" \
    '[merge-watch octo/demo#42] MERGE-BLOCKED octo/demo#42 @123456789abc: two lines' "$(cat "$CASE/bun.log")"
eq "T3: a successful send does not page the operator" 0 "$(count "$CASE/alerts.log")"

t3_case t3-fallback
MBA_T3_RC=1 run_alert "$CASE" octo/demo 42 "$h" 'first try'
run_alert "$CASE" octo/demo 42 "$h" 'repeat'
eq "T3: an unconfirmed send pages the operator once" '1 1' "$(count "$CASE/bun.log") $(count "$CASE/alerts.log")"

t3_case t3-watch
HIMMEL_CONSOLE_LEG=1 run_watch_alert "$CASE" octo/demo 42 "$h" 'before GO'
HIMMEL_CONSOLE_LEG=1 MERGE_WATCH_POST_GO=1 run_watch_alert "$CASE" --red octo/demo 42 "$h" 'after GO'
eq "T3: pre-GO pages and post-GO tells the chief once" '1 1' "$(count "$CASE/bun.log") $(count "$CASE/alerts.log")"
eq "T3: only the post-GO text reached the chief" \
    '[merge-watch octo/demo#42] MERGE-BLOCKED octo/demo#42 @123456789abc: after GO' "$(cat "$CASE/bun.log")"

t3_case t3-watch-exit-5
HIMMEL_CONSOLE_LEG=1 MERGE_WATCH_POST_GO=1 run_watch_alert "$CASE" --red octo/demo 42 "$h" 'required check never reported'
run_alert "$CASE" octo/demo 42 "$h" 'required check never reported (check-ci exit 5)'
eq "T3: an exit-5 report for a watched head does not send another alert" '1 0' "$(count "$CASE/bun.log") $(count "$CASE/alerts.log")"

t3_case t3-watch-then-merge
HIMMEL_CONSOLE_LEG=1 MERGE_WATCH_POST_GO=1 MBA_T3_RC=1 run_watch_alert "$CASE" --red octo/demo 42 "$h" 'a check failed'
MBA_T3_RC=1 run_alert "$CASE" octo/demo 42 "$h" 'the merge was refused'
eq "T3: an unconfirmed watch send and a later merge block page the operator once" 1 "$(count "$CASE/alerts.log")"

t3_case t3-bun-off-path
mkdir -p "$CASE/home/.bun/bin" "$CASE/tools"
ln -s "$TMP/bin/bun" "$CASE/home/.bun/bin/bun"
for tool in bash cat dirname uname git realpath getent cut id stat; do
    found=$(PATH=/usr/bin:/bin command -v "$tool") && ln -s "$found" "$CASE/tools/$tool"
done
rc=0
# shellcheck disable=SC1090,SC2030,SC2031  # each case keeps its environment to itself
( . "$LIB"; unset MERGE_WATCH_ALERT_BRIDGE_ROOT
  export HOME="$CASE/home" PATH="$CASE/tools" BRIDGE_ROOT="$CASE/bridge" BUN_LOG="$CASE/bun.log"
  chief_alert_t3 'from a timer' ) || rc=$?
eq "T3: bun found only under the home directory still reaches the chief" '0 from a timer' "$rc $(cat "$CASE/bun.log")"

t3_case t3-broken-guard
mkdir -p "$CASE/lib"
printf 'exit 2\n' > "$CASE/lib/test-run-guard"
rc=0
# shellcheck disable=SC1090,SC2030,SC2031  # each case keeps its environment to itself
( . "$LIB"; unset MERGE_WATCH_ALERT_BRIDGE_ROOT; _MBA_LIB_DIR="$CASE/lib"
  export BRIDGE_ROOT="$CASE/bridge" BUN_LOG="$CASE/bun.log"
  chief_alert_t3 'the guard is broken' ) || rc=$?
eq "T3: only the guard's refusal stops an alert, not a guard that fails" '0 the guard is broken' "$rc $(cat "$CASE/bun.log" 2>/dev/null)"

t3_case t3-hermetic
mkdir -p "$CASE/home/.claude/handover/bridge/consoles"
printf '{}\n' > "$CASE/home/.claude/handover/bridge/consoles/live-chief.json"
rc=0
# shellcheck disable=SC1090,SC2030,SC2031  # each case keeps its environment to itself
( . "$LIB"; unset MERGE_WATCH_ALERT_BRIDGE_ROOT BRIDGE_ROOT HIMMEL_TEST_FIXTURE
  export HOME="$CASE/home" BUN_LOG="$CASE/bun.log"
  chief_alert_t3 'from a suite' ) || rc=$?
eq "T3: a suite with a stub sender and no bridge root never reaches the home bridge" '3 0' "$rc $(count "$CASE/bun.log")"

if [ "$(uname -s)" = Linux ]; then
    t3_case t3-refused
    HIMMEL_TEST_FIXTURE=1 HIMMEL_REAL_STATE_ASSUME_STATION=1 HIMMEL_REAL_STATE_EXTRA_ROOTS="$CASE/bridge" \
        run_alert "$CASE" octo/demo 42 "$h" 'refused'
    eq "T3: a refused test sends nothing and leaves no lock file" '0 0' \
        "$(count "$CASE/bun.log") $(find "$CASE/sentinels" -name '*.t3-lock*' 2>/dev/null | wc -l | tr -d ' ')"
fi

echo
echo "merge-block-alert: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
