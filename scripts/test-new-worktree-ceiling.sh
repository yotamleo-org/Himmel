#!/usr/bin/env bash
# test-new-worktree-ceiling.sh: _new-worktree.sh refuses to create a worktree
# once the live count under .claude/worktrees reaches HIMMEL_WORKTREE_CEILING
# (refuse, never degrade). Real scratch origin + scratch HOME; no network.
#
# Bash 3.2-safe; shellcheck-clean.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
NEW_WT="$SCRIPT_DIR/_new-worktree.sh"

PASS=0
FAIL=0
_pass() { printf 'PASS  %s\n' "$1"; PASS=$(( PASS + 1 )); }
_fail() { printf 'FAIL  %s\n  -> %s\n' "$1" "$2"; FAIL=$(( FAIL + 1 )); }

TMPBASE="${TMPDIR:-/tmp}/test-nwc-$$"
mkdir -p "$TMPBASE"
TMPBASE="$(cd "$TMPBASE" && pwd -P)"
# shellcheck disable=SC2064
trap 'rm -rf "$TMPBASE"' EXIT

export HOME="$TMPBASE/home"
mkdir -p "$HOME"
cd "$TMPBASE" || exit 1
# shellcheck source=scripts/lib/testlib-fixture-root-guard.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/lib/testlib-fixture-root-guard.sh"
export FRG_CHECK_HOME=1
export XDG_CONFIG_HOME="$HOME/.config"
export GIT_CONFIG_NOSYSTEM=1
unset GIT_CONFIG_GLOBAL GIT_CONFIG_SYSTEM
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE \
    GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES
unset FORGE GH_CMD HIMMEL_WORKTREE_CEILING
GH_CMD="$TMPBASE/gh-tripwire.sh"
printf '#!/bin/sh\nexit 1\n' > "$GH_CMD"
chmod +x "$GH_CMD"
export GH_CMD

ORIGIN="$TMPBASE/origin.git"
git init -q --bare "$ORIGIN"
REPO="$TMPBASE/repo"
git clone -q "$ORIGIN" "$REPO"
git -C "$REPO" config user.email "test@test.local"
git -C "$REPO" config user.name "Test"
git -C "$REPO" checkout -q -b main
git -C "$REPO" commit -q --allow-empty -m "init"
git -C "$REPO" push -q origin HEAD:main
git -C "$REPO" remote set-head origin main

mk() { frg_check "$TMPBASE" "$REPO" || return 1; ( cd "$REPO" && bash "$NEW_WT" "$1" --no-install ) >"$TMPBASE/out" 2>"$TMPBASE/err"; }

mkdir -p "$HOME/.himmel"
export HIMMEL_CONFIG_DIR="$HOME/.himmel"
wg_ceiling_on() { printf '{"policy":{"workflowGuards":{"worktree_ceiling":true}}}\n' > "$HOME/.himmel/config.json"; }
cfgset() { printf '{"policy":{"HIMMEL_WORKTREE_CEILING":%s,"workflowGuards":{"worktree_ceiling":true}}}\n' "$1" > "$HOME/.himmel/config.json"; }
live_claude() { git -C "$REPO" worktree list --porcelain | grep -c '^worktree .*/\.claude/worktrees/' || true; }

NAME="default OFF: worktree_ceiling switch off allows creation past HIMMEL_WORKTREE_CEILING=1"
rm -f "$HOME/.himmel/config.json"
rc=0; HIMMEL_WORKTREE_CEILING=1 mk fix/nwc-one || rc=$?
rc2=0; HIMMEL_WORKTREE_CEILING=1 mk fix/nwc-off-two || rc2=$?
if [ "$rc" -eq 0 ] && [ "$rc2" -eq 0 ] && [ -d "$REPO/.claude/worktrees/fix+nwc-off-two" ]; then
    _pass "$NAME"
else
    _fail "$NAME" "rc=$rc rc2=$rc2 err=[$(cat "$TMPBASE/err")]"
fi
git -C "$REPO" worktree remove --force "$REPO/.claude/worktrees/fix+nwc-off-two"

wg_ceiling_on

NAME="at the ceiling: second worktree is refused, nothing created"
rc=0; HIMMEL_WORKTREE_CEILING=1 mk fix/nwc-two || rc=$?
if [ "$rc" -ne 0 ] && [ ! -e "$REPO/.claude/worktrees/fix+nwc-two" ] \
    && grep -Fq "worktree ceiling" "$TMPBASE/err"; then
    _pass "$NAME"
else
    _fail "$NAME" "rc=$rc err=[$(cat "$TMPBASE/err")]"
fi

NAME="raising the ceiling lets the same branch through"
rc=0; HIMMEL_WORKTREE_CEILING=2 mk fix/nwc-two || rc=$?
if [ "$rc" -eq 0 ] && [ -d "$REPO/.claude/worktrees/fix+nwc-two" ]; then
    _pass "$NAME"
else
    _fail "$NAME" "rc=$rc err=[$(cat "$TMPBASE/err")]"
fi

NAME="default ceiling (unset env) does not refuse a small fleet"
rc=0; mk fix/nwc-three || rc=$?
if [ "$rc" -eq 0 ]; then
    _pass "$NAME"
else
    _fail "$NAME" "rc=$rc err=[$(cat "$TMPBASE/err")]"
fi

NAME="config ceiling beats a higher env ceiling: creation is refused"
LIVE_NOW=$(live_claude)
cfgset "$LIVE_NOW"
rc=0; HIMMEL_WORKTREE_CEILING=500 mk fix/nwc-cfg || rc=$?
if [ "$rc" -ne 0 ] && [ ! -e "$REPO/.claude/worktrees/fix+nwc-cfg" ] && grep -Fq "worktree ceiling" "$TMPBASE/err"; then
    _pass "$NAME"
else
    _fail "$NAME" "rc=$rc err=[$(cat "$TMPBASE/err")]"
fi

NAME="config ceiling raised above env lets the branch through"
cfgset $(( LIVE_NOW + 5 ))
rc=0; HIMMEL_WORKTREE_CEILING=1 mk fix/nwc-cfg || rc=$?
if [ "$rc" -eq 0 ] && [ -d "$REPO/.claude/worktrees/fix+nwc-cfg" ]; then
    _pass "$NAME"
else
    _fail "$NAME" "rc=$rc err=[$(cat "$TMPBASE/err")]"
fi

NAME="t3 worktrees count against the same ceiling"
mkdir -p "$HOME/.t3/worktrees/proj"
git -C "$REPO" worktree add -q -b nwc-t3 "$HOME/.t3/worktrees/proj/nwc-t3"
BOTH=$(( $(live_claude) + 1 ))
cfgset "$BOTH"
rc=0; mk fix/nwc-t3-over || rc=$?
if [ "$rc" -ne 0 ] && [ ! -e "$REPO/.claude/worktrees/fix+nwc-t3-over" ] && grep -Fq "worktree ceiling" "$TMPBASE/err"; then
    _pass "$NAME"
else
    _fail "$NAME" "rc=$rc both=$BOTH err=[$(cat "$TMPBASE/err")]"
fi
wg_ceiling_on
git -C "$REPO" worktree remove --force "$HOME/.t3/worktrees/proj/nwc-t3"

REAL_GIT=$(command -v git)
SHIMDIR="$TMPBASE/shim"
mkdir -p "$SHIMDIR"
cat > "$SHIMDIR/git" <<SHIM
#!/bin/sh
case " \$* " in
    *" worktree add "*) [ -n "\${GIT_SHIM_SLOW_ADD:-}" ] && sleep "\$GIT_SHIM_SLOW_ADD" ;;
    *" worktree list "*)
        [ "\${GIT_SHIM_FAIL_LIST:-}" = 1 ] && { echo "fatal: shim" >&2; exit 128; }
        [ -n "\${GIT_SHIM_LOCKED_LIST:-}" ] && flock -n "\$GIT_SHIM_LOCKED_LIST" true && { echo "fatal: shim: listed without the creation lock" >&2; exit 128; } ;;
esac
exec "$REAL_GIT" "\$@"
SHIM
chmod +x "$SHIMDIR/git"

GUARD="$SCRIPT_DIR/hooks/guard-t3-route.sh"
CEILING_LIB="$SCRIPT_DIR/lib/worktree-ceiling.sh"
export HIMMEL_ROUTE_LEDGER="$TMPBASE/route-ledger.jsonl"
unset ROUTE_GUARD_OK HIMMEL_USAGE_STORE HIMMEL_ROUTE_TICKET HIMMEL_ROUTE_LEG HIMMEL_ROUTE_TRUST HIMMEL_ROUTE_CLASS
T3P=mcp__t3-code__
ROUTED='"modelSelection":{"instanceId":"claudeAgent_worker-impl","model":"claude-sonnet-5-6","options":[{"id":"effort","value":"medium"}]}'
t3_payload() { printf '{"session_id":"s","tool_use_id":"t","tool_name":"%st3_thread_launch","tool_input":{"title":"W","message":"ROUTE: build\\nbody",%s%s}}' "$T3P" "$ROUTED" "$1"; }
agent_payload() { printf '{"session_id":"s","tool_use_id":"t","tool_name":"Agent","tool_input":{"prompt":"x","isolation":"%s"}}' "$1"; }
guard() { ( cd "$REPO" && printf '%s' "$1" | bash "$GUARD" >"$TMPBASE/gout" 2>"$TMPBASE/gerr" ); }
LIVE_G=$(bash "$CEILING_LIB" count --primary "$REPO")
WT_STRAT=',"workspaceStrategy":{"type":"worktree","baseRef":"origin/main"}'

NAME="at the ceiling: a T3 worktree launch is refused with the same count as _new-worktree.sh"
cfgset "$LIVE_G"
rc=0; guard "$(t3_payload "$WT_STRAT")" || rc=$?
mk fix/nwc-same-count || true
WANT="worktree ceiling reached ($LIVE_G live >= $LIVE_G)"
if [ "$rc" -eq 2 ] && grep -Fq "$WANT" "$TMPBASE/gerr" && grep -Fq "$WANT" "$TMPBASE/err"; then
    _pass "$NAME"
else
    _fail "$NAME" "rc=$rc want=[$WANT] guard=[$(head -c 400 "$TMPBASE/gerr")] claude=[$(cat "$TMPBASE/err")]"
fi

NAME="at the ceiling: the route bypass does not lift the worktree ceiling"
rc=0; ROUTE_GUARD_OK=1 guard "$(t3_payload "$WT_STRAT")" || rc=$?
if [ "$rc" -eq 2 ] && grep -Fq "worktree ceiling" "$TMPBASE/gerr"; then
    _pass "$NAME"
else
    _fail "$NAME" "rc=$rc guard=[$(head -c 400 "$TMPBASE/gerr")]"
fi

NAME="at the ceiling: a native Agent launch with worktree isolation is refused"
rc=0; guard "$(agent_payload worktree)" || rc=$?
if [ "$rc" -eq 2 ] && grep -Fq "worktree ceiling" "$TMPBASE/gerr"; then
    _pass "$NAME"
else
    _fail "$NAME" "rc=$rc guard=[$(head -c 400 "$TMPBASE/gerr")]"
fi

NAME="at the ceiling: a delegate_task with worktree isolation is refused"
DELEGATE='{"session_id":"s","tool_use_id":"t","tool_name":"mcp__t3-code__delegate_task","tool_input":{"task":"ROUTE: build\nbody","role":"implementation","isolation":"worktree","target":{"providerInstanceId":"claudeAgent_worker-impl","model":"claude-sonnet-5-6","options":{"effort":"medium"}}}}'
rc=0; guard "$DELEGATE" || rc=$?
if [ "$rc" -eq 2 ] && grep -Fq "worktree ceiling" "$TMPBASE/gerr"; then
    _pass "$NAME"
else
    _fail "$NAME" "rc=$rc guard=[$(head -c 400 "$TMPBASE/gerr")]"
fi

NAME="at the ceiling: launches that create no worktree are not refused by the ceiling"
rc=0; guard "$(t3_payload ',"workspaceStrategy":{"type":"root"}')" || rc=$?
rc2=0; guard "$(agent_payload shared)" || rc2=$?
if [ "$rc" -eq 0 ] && [ "$rc2" -eq 0 ]; then
    _pass "$NAME"
else
    _fail "$NAME" "root rc=$rc agent rc=$rc2 guard=[$(head -c 400 "$TMPBASE/gerr")]"
fi

NAME="raising the config ceiling lets the same T3 worktree launch through on the next launch"
cfgset $(( LIVE_G + 5 ))
rc=0; guard "$(t3_payload "$WT_STRAT")" || rc=$?
if [ "$rc" -eq 0 ]; then
    _pass "$NAME"
else
    _fail "$NAME" "rc=$rc guard=[$(head -c 400 "$TMPBASE/gerr")]"
fi

NAME="config beats env on the T3 path: a higher env ceiling does not lift a config ceiling"
cfgset "$LIVE_G"
rc=0; HIMMEL_WORKTREE_CEILING=500 guard "$(t3_payload "$WT_STRAT")" || rc=$?
if [ "$rc" -eq 2 ] && grep -Fq "worktree ceiling" "$TMPBASE/gerr"; then
    _pass "$NAME"
else
    _fail "$NAME" "rc=$rc guard=[$(head -c 400 "$TMPBASE/gerr")]"
fi

NAME="no config ceiling: the env ceiling applies to the T3 path when enabled, then the default admits a small fleet"
wg_ceiling_on
rc=0; HIMMEL_WORKTREE_CEILING="$LIVE_G" guard "$(t3_payload "$WT_STRAT")" || rc=$?
rc2=0; guard "$(t3_payload "$WT_STRAT")" || rc2=$?
if [ "$rc" -eq 2 ] && [ "$rc2" -eq 0 ]; then
    _pass "$NAME"
else
    _fail "$NAME" "env rc=$rc default rc=$rc2 guard=[$(head -c 400 "$TMPBASE/gerr")]"
fi

NAME="default OFF on T3 path: worktree launch is not refused by worktree ceiling"
rm -f "$HOME/.himmel/config.json"
rc=0; HIMMEL_WORKTREE_CEILING="$LIVE_G" guard "$(t3_payload "$WT_STRAT")" || rc=$?
if [ "$rc" -eq 0 ]; then
    _pass "$NAME"
else
    _fail "$NAME" "rc=$rc guard=[$(head -c 400 "$TMPBASE/gerr")]"
fi
wg_ceiling_on

NAME="unreadable worktree list: a T3 worktree launch is refused (fail closed)"
rc=0; GIT_SHIM_FAIL_LIST=1 PATH="$SHIMDIR:$PATH" guard "$(t3_payload "$WT_STRAT")" || rc=$?
if [ "$rc" -eq 2 ] && grep -Fq "cannot read worktree list" "$TMPBASE/gerr"; then
    _pass "$NAME"
else
    _fail "$NAME" "rc=$rc guard=[$(head -c 400 "$TMPBASE/gerr")]"
fi

NAME="unreadable worktree list: creation is refused (fail closed), nothing created"
rc=0; GIT_SHIM_FAIL_LIST=1 PATH="$SHIMDIR:$PATH" mk fix/nwc-failclosed || rc=$?
if [ "$rc" -ne 0 ] && [ ! -e "$REPO/.claude/worktrees/fix+nwc-failclosed" ] \
    && grep -Fq "cannot read worktree list" "$TMPBASE/err"; then
    _pass "$NAME"
else
    _fail "$NAME" "rc=$rc err=[$(cat "$TMPBASE/err")]"
fi

NAME="two concurrent creators at ceiling-1: exactly one succeeds"
if ! command -v flock >/dev/null 2>&1; then
    printf 'SKIP  %s (no flock: creation is unlocked by design)\n' "$NAME"
else
LIVE_BEFORE=$(git -C "$REPO" worktree list --porcelain | grep -c '^worktree .*/\.claude/worktrees/' || true)
CEIL=$(( LIVE_BEFORE + 1 ))
frg_check "$TMPBASE" "$REPO" || exit 1
( cd "$REPO" && GIT_SHIM_SLOW_ADD=2 HIMMEL_WORKTREE_CEILING=$CEIL PATH="$SHIMDIR:$PATH" bash "$NEW_WT" fix/nwc-raceA --no-install >/dev/null 2>"$TMPBASE/errA" ) & PA=$!
( cd "$REPO" && GIT_SHIM_SLOW_ADD=2 HIMMEL_WORKTREE_CEILING=$CEIL PATH="$SHIMDIR:$PATH" bash "$NEW_WT" fix/nwc-raceB --no-install >/dev/null 2>"$TMPBASE/errB" ) & PB=$!
rcA=0; wait "$PA" || rcA=$?
rcB=0; wait "$PB" || rcB=$?
LIVE_AFTER=$(git -C "$REPO" worktree list --porcelain | grep -c '^worktree .*/\.claude/worktrees/' || true)
if [ "$LIVE_AFTER" -eq "$CEIL" ] && { [ "$rcA" -eq 0 ] || [ "$rcB" -eq 0 ]; } && { [ "$rcA" -ne 0 ] || [ "$rcB" -ne 0 ]; }; then
    _pass "$NAME"
else
    _fail "$NAME" "rcA=$rcA rcB=$rcB live_after=$LIVE_AFTER ceiling=$CEIL errA=[$(cat "$TMPBASE/errA")] errB=[$(cat "$TMPBASE/errB")]"
fi
fi

over_a_half_record() {
    local pid rc=0 limit=$(( 600 + $$ % 1000 )) tries=0 seen=0
    git -C "$REPO" worktree add -q --detach "$TMPBASE/half" || return 1
    exec 8>"$REPO/.git/himmel-worktree-create.lock"
    flock 8
    : >"$REPO/.git/worktrees/half/commondir"
    HIMMEL_WORKTREE_LOCK_TIMEOUT=$limit "$@" 8>&- & pid=$!
    while kill -0 "$pid" 2>/dev/null && ! pgrep -f -- "-w $limit 9" >/dev/null && [ "$tries" -lt 600 ]; do
        sleep 0.1
        tries=$(( tries + 1 ))
    done
    pgrep -f -- "-w $limit 9" >/dev/null || seen=1
    printf '../..\n' >"$REPO/.git/worktrees/half/commondir"
    exec 8>&-
    wait "$pid" || rc=$?
    [ "$seen" -eq 0 ] || [ "$rc" -ne 0 ] || rc=99
    git -C "$REPO" worktree remove --force "$TMPBASE/half"
    return "$rc"
}
resume_it() { frg_check "$TMPBASE" "$REPO" || return 1; ( cd "$REPO" && REUSE_MERGED_BRANCH_OK=1 bash "$NEW_WT" "$1" --resume --no-install ) >"$TMPBASE/out" 2>"$TMPBASE/err"; }

NAME="a creator takes the lock before it reads the records: a half-written one does not refuse it"
NAME_RESUME="--resume of a tree that is there lists the trees while it holds the creation lock"
if ! command -v flock >/dev/null 2>&1; then
    printf 'SKIP  %s (no flock: creation is unlocked by design)\n' "$NAME"
    printf 'SKIP  %s (no flock: creation is unlocked by design)\n' "$NAME_RESUME"
else
cfgset 100
frg_check "$TMPBASE" "$REPO" || exit 1
rc=0; over_a_half_record mk fix/nwc-half || rc=$?
if [ "$rc" -eq 0 ] && [ -d "$REPO/.claude/worktrees/fix+nwc-half" ]; then
    _pass "$NAME"
else
    _fail "$NAME" "rc=$rc err=[$(cat "$TMPBASE/err")]"
fi
rc=0; GIT_SHIM_LOCKED_LIST="$REPO/.git/himmel-worktree-create.lock" PATH="$SHIMDIR:$PATH" resume_it fix/nwc-half || rc=$?
if [ "$rc" -eq 0 ] && grep -q '^RESUMED ' "$TMPBASE/out"; then
    _pass "$NAME_RESUME"
else
    _fail "$NAME_RESUME" "rc=$rc err=[$(cat "$TMPBASE/err")]"
fi
wg_ceiling_on
fi

NAME="11433i --room prints the room and the ceiling, exits 0 and creates nothing"
ROOM_LIVE_EXPECT=$(git -C "$REPO" worktree list --porcelain | grep -c '^worktree .*/\.claude/worktrees/' || true)
ROOM_LIST_BEFORE=$(git -C "$REPO" worktree list --porcelain)
frg_check "$TMPBASE" "$REPO" || exit 1
rc=0; ( cd "$REPO" && HIMMEL_WORKTREE_CEILING=3 bash "$NEW_WT" --room ) >"$TMPBASE/out" 2>"$TMPBASE/err" || rc=$?
if [ "$rc" -eq 0 ] && [ "$(cat "$TMPBASE/out")" = "ROOM live=$ROOM_LIVE_EXPECT ceiling=3" ] \
    && [ "$ROOM_LIST_BEFORE" = "$(git -C "$REPO" worktree list --porcelain)" ]; then
    _pass "$NAME"
else
    _fail "$NAME" "rc=$rc out=[$(cat "$TMPBASE/out")] err=[$(cat "$TMPBASE/err")]"
fi

NAME="11433i --room with an unreadable worktree list exits 1"
frg_check "$TMPBASE" "$REPO" || exit 1
rc=0; ( cd "$REPO" && GIT_SHIM_FAIL_LIST=1 PATH="$SHIMDIR:$PATH" bash "$NEW_WT" --room ) >"$TMPBASE/out" 2>"$TMPBASE/err" || rc=$?
if [ "$rc" -eq 1 ] && ! grep -q '^ROOM' "$TMPBASE/out"; then
    _pass "$NAME"
else
    _fail "$NAME" "rc=$rc out=[$(cat "$TMPBASE/out")] err=[$(cat "$TMPBASE/err")]"
fi

echo ""
printf 'Results: %d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
