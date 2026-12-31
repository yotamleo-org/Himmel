#!/usr/bin/env bash
# shellcheck disable=SC2015  # A && B || C is intentional in the pass/fail reporting lines
# Tests for scripts/telegram/break-glass.sh and scripts/cr/cr-reset.sh
#: the shell half of the Telegram break-glass ops. Everything is
# a fixture: a bare origin + primary clone + linked worktree under mktemp, a
# fake HOME, and stubs for gh, systemctl, the bank preflight, the T3 send and thread lookup,
# chief.sh and close-wrapped-worker.sh. No real launch, merge or restart.
# BREAK_GLASS_SUT / CR_RESET_SUT override the scripts under test (RED control).
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SUT="${BREAK_GLASS_SUT:-$HERE/break-glass.sh}"
AA="$HERE/auto-action.sh"
CRR="${CR_RESET_SUT:-$HERE/../cr/cr-reset.sh}"
LOCK_LIB="$HERE/../lib/shared-branch-lock.sh"

TMP=$(mktemp -d "${TMPDIR:-/tmp}/test-break-glass.XXXXXX") || exit 1
trap 'rm -rf "$TMP"' EXIT
FAILED=0
assert_rc() {
    if [ "$3" = "$2" ]; then echo "PASS $1 (rc=$3)"
    else echo "FAIL $1 — expected rc=$2, got rc=$3"; cat "$TMP/err" 2>/dev/null; FAILED=$((FAILED + 1)); fi
}
assert_contains() {
    case "$3" in *"$2"*) echo "PASS $1" ;; *) echo "FAIL $1 — missing: $2"; FAILED=$((FAILED + 1)) ;; esac
}
assert_not_contains() {
    case "$3" in *"$2"*) echo "FAIL $1 — unexpectedly contains: $2"; FAILED=$((FAILED + 1)) ;; *) echo "PASS $1" ;; esac
}
wait_for() { local i=0; while [ ! -s "$1" ] && [ "$i" -lt 50 ]; do sleep 0.1; i=$((i + 1)); done; }

export HOME="$TMP/home"; mkdir -p "$HOME"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
git init -q --bare -b main "$TMP/origin.git"
git clone -q "$TMP/origin.git" "$TMP/seed" 2>/dev/null
mkdir -p "$TMP/seed/scripts/hooks"; echo v1 > "$TMP/seed/scripts/hooks/h.sh"
git -C "$TMP/seed" add -A; git -C "$TMP/seed" commit -qm "seed"; git -C "$TMP/seed" push -q origin main
git clone -q "$TMP/origin.git" "$TMP/primary"
PRIMARY="$TMP/primary"
echo v2 > "$TMP/seed/scripts/hooks/h.sh"; git -C "$TMP/seed" commit -qam "hook v2 (#12)"; git -C "$TMP/seed" push -q origin main
TIP="$(git -C "$TMP/seed" rev-parse HEAD)"
SEED1="$(git -C "$TMP/seed" rev-parse HEAD~1)"
MV12="{\"id\":\"PR_12\",\"state\":\"MERGED\",\"baseRefName\":\"main\",\"mergeCommit\":{\"oid\":\"$TIP\"}}"
MV11="{\"id\":\"PR_11\",\"state\":\"MERGED\",\"baseRefName\":\"main\",\"mergeCommit\":{\"oid\":\"$SEED1\"}}"

mkdir -p "$TMP/bin"
cat > "$TMP/bin/gh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$GH_LOG"
case "$1 $2" in
    "pr view") printf '%s\n' "${GH_VIEW:-}"; exit "${GH_VIEW_RC:-0}" ;;
    "api graphql")
        # GH_ADVANCE: main moves on while the revert PR is being opened.
        if [ -n "${GH_ADVANCE:-}" ]; then
            git -C "$GH_ADVANCE" commit -q --allow-empty -m advance && git -C "$GH_ADVANCE" push -q origin main
        fi
        printf '%s\n' "${GH_REVERT_NUM:-77}"; exit 0 ;;
    "pr merge")
        # GH_MERGE_ADVANCE: the first attempt fails (mergeability not computed
        # yet) and main moves on before the retry.
        if [ -n "${GH_MERGE_ADVANCE:-}" ] && [ ! -e "$GH_LOG.advanced" ]; then
            : > "$GH_LOG.advanced"
            git -C "$GH_MERGE_ADVANCE" commit -q --allow-empty -m "other work (#13)" && git -C "$GH_MERGE_ADVANCE" push -q origin main
            exit 1
        fi
        exit "${GH_MERGE_RC:-0}" ;;
esac
exit 0
EOF
cat > "$TMP/bin/systemctl" <<'EOF'
#!/usr/bin/env bash
exit "${SYSTEMCTL_CAT_RC:-0}"
EOF
cat > "$TMP/bin/record" <<'EOF'
#!/usr/bin/env bash
{ echo "pwd=$PWD"; echo "args=$*"; echo "bypass=${HIMMEL_HOOK_INTEGRITY_BYPASS_OK:-unset}"
  echo "other=${OTHER_GUARD_OK:-unset}"; echo "legrepo=${WORKER_SESSION_REPO:-unset}"; echo "token=${TELEGRAM_BOT_TOKEN:-unset}"; } > "$RECORD"
EOF
cat > "$TMP/bin/threadstub" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$THREAD_LOG"
[ -z "${THREAD_NONE:-}" ] || exit 3
[ -z "${THREAD_PRIMARY_ONLY:-}" ] || [ "$#" -eq 0 ] || exit 3
echo thr-fleet
EOF
cat > "$TMP/bin/sendstub" <<'EOF'
#!/usr/bin/env bash
flag=""; [ "$1" != --refuse-settled ] || { flag="$1"; shift; }
case "$2" in */wake-*|*/relaunch-*) ;; *) echo "not a message file: $2" >&2; exit 9 ;; esac
{ echo "flag=$flag"; echo "thread=$1"; echo "msg=$(cat "$2")"; echo "other=${OTHER_GUARD_OK:-unset}"; echo "token=${TELEGRAM_BOT_TOKEN:-unset}"; echo "bypass=${HIMMEL_HOOK_INTEGRITY_BYPASS_OK:-unset}"; } > "$SEND_REC"
[ "${SEND_RC:-0}" != 0 ] || echo "${SEND_OUT-sent $1 (chief)}"
exit "${SEND_RC:-0}"
EOF
cat > "$TMP/bin/chiefstub" <<'EOF'
#!/usr/bin/env bash
{ echo "pwd=$PWD"; echo "args=$*"; echo "bypass=${HIMMEL_HOOK_INTEGRITY_BYPASS_OK:-unset}"; echo "other=${OTHER_GUARD_OK:-unset}"; } > "$RECORD"
echo "doc: /handovers/successor-chief.md"
EOF
chmod +x "$TMP/bin/"*
if ! command -v setsid >/dev/null 2>&1; then
    mkdir -p "$TMP/nosetsid"
    cat > "$TMP/nosetsid/setsid" <<'EOF'
#!/bin/sh
exec "$@"
EOF
    chmod +x "$TMP/nosetsid/setsid"
    PATH="$TMP/nosetsid:$PATH"
fi
export GH_LOG="$TMP/gh.log" BREAK_GLASS_GH="$TMP/bin/gh" BREAK_GLASS_SYSTEMCTL="$TMP/bin/systemctl"
export BREAK_GLASS_PRIMARY="$PRIMARY" BREAK_GLASS_MERGE_SLEEP=0 BREAK_GLASS_MERGE_TRIES=2
export BREAK_GLASS_BANK_CMD="echo BANK-STUB"
export LAUNCH_GUEST_COST_LEDGER="$TMP/no-vm-cost.jsonl"
export OTHER_GUARD_OK=1 TELEGRAM_BOT_TOKEN=secret-token-fixture

bg() { (unset CLAUDECODE; bash "$SUT" "$@") 2>"$TMP/err"; }

for op in station-status revert-main repin-hooks launch-worker cr-reset close-wrapped relaunch-chief restart-bridge allow-rule; do
    out=$(CLAUDECODE=1 bash "$SUT" "$op" 1 - 2>&1); rc=$?
    assert_rc "B1 $op refuses the agent marker" 19 "$rc"
done
out=$(CLAUDECODE=1 bash "$AA" repin-hooks - - 2>&1); rc=$?
assert_rc "B2 auto-action.sh routes a break-glass op to the executor (agent marker relayed)" 19 "$rc"
bg nope - - >/dev/null; assert_rc "B3 an unknown op is refused" 2 "$?"
bg station-status - >/dev/null; assert_rc "B4 a missing arg is bad input" 1 "$?"

before="$(git -C "$PRIMARY" rev-parse HEAD)"
out=$(bg station-status - -); rc=$?
assert_rc "S1 station-status succeeds" 0 "$rc"
assert_contains "S2 it reports load" "load " "$out"
assert_contains "S3 it relays the bank preflight" "BANK-STUB" "$out"
mkdir -p "$TMP/hd/.ledger"
printf '{"ticket":"H-9","vm":"v","account":"decoy","seconds":1,"usd":1,"usd_source":"x","ts":"%sT00:00:01Z"}\n' "$(date -u +%Y-%m-%d)" > "$TMP/hd/.ledger/vm-cost.jsonl"
out=$(HANDOVER_DIR="$TMP/hd" BREAK_GLASS_USAGE_CMD="echo USAGE-STUB" bg station-status - -)
assert_contains "station-status prefers BREAK_GLASS_USAGE_CMD" "USAGE-STUB" "$out"
assert_not_contains "S3b station-status reads no ledger but the suite's fixture" "decoy" "$out"
assert_contains "S4 it reports the primary branch and cleanliness" "primary main" "$out"
assert_contains "S5 it reports the last tick age" "last tick:" "$out"
[ "$(git -C "$PRIMARY" rev-parse HEAD)" = "$before" ] && echo "PASS S6 station-status changes nothing" || { echo "FAIL S6 station-status moved the primary"; FAILED=$((FAILED + 1)); }

export BRIDGE_ROOT="$TMP/bridge"; mkdir -p "$BRIDGE_ROOT/consoles" "$PRIMARY/scripts/telegram"
NOW="$(date +%s)"
i=0; while [ "$i" -lt 50 ]; do
    echo "hb=$((NOW - 900000 - i)) pid=1 key=k tick=ok state=waiting" > "$BRIDGE_ROOT/consoles/stale-$i.md.wait"; i=$((i + 1))
done
echo "hb=$((NOW - 5)) pid=2 key=k tick=ok state=waiting" > "$BRIDGE_ROOT/consoles/live-chief.md.wait"
echo "hb=$((NOW + 100000)) pid=3 key=k tick=ok state=waiting" > "$BRIDGE_ROOT/consoles/future.md.wait"
echo "hb=0$((NOW - 5)) pid=4 key=k tick=ok state=waiting" > "$BRIDGE_ROOT/consoles/zero-pad.md.wait"
i=0; while [ "$i" -lt 9 ]; do
    echo "hb=$((NOW - 3)) pid=5 key=k tick=ok state=sampling" > "$BRIDGE_ROOT/consoles/live-extra-$i.md.wait"; i=$((i + 1))
done
printf '%s\n' '#!/usr/bin/env bash' "printf '11\\tnamed-chief\\topus\\t200000\\n12\\t\\t\\t\\n'" > "$PRIMARY/scripts/telegram/chief-census.sh"
out=$(bg station-status - -); rc=$?
assert_rc "S7 station-status with 51 waiter files succeeds" 0 "$rc"
n=$(printf '%s\n' "$out" | grep -c '^waiter '); [ "$n" = 8 ] && echo "PASS S8 live waiter lines capped at 8" || { echo "FAIL S8 waiter lines: $n"; FAILED=$((FAILED + 1)); }
assert_contains "S9 the live waiter is listed" "waiter live-chief:" "$out"
assert_contains "S10 one summary line" "waiters: 11 live, 51 stale (oldest " "$out"
assert_contains "S11 the primary line is present" "primary main" "$out"
lines=$(printf '%s\n' "$out" | wc -l); [ "$lines" -lt 40 ] && echo "PASS S12 reply bounded ($lines lines)" || { echo "FAIL S12 $lines lines"; FAILED=$((FAILED + 1)); }
first_primary=$(printf '%s\n' "$out" | grep -n '^primary ' | cut -d: -f1); first_waiter=$(printf '%s\n' "$out" | grep -n '^waiter' | head -1 | cut -d: -f1)
{ [ -n "$first_primary" ] && [ "$first_primary" -lt "${first_waiter:-999}" ]; } && echo "PASS S13 primary precedes the waiters" || { echo "FAIL S13 primary missing or after waiters"; FAILED=$((FAILED + 1)); }
assert_contains "S14 a nameless census row is labelled" "(unnamed)" "$out"
assert_not_contains "S15 no blank census row" "  12	" "$out"
rm -f "$PRIMARY/scripts/telegram/chief-census.sh"; rm -rf "$BRIDGE_ROOT"
export LAUNCH_GUEST_COST_LEDGER="$TMP/vm-cost.jsonl"
TODAY="$(date -u +%Y-%m-%d)"
printf '{"ticket":"H-1","vm":"v","account":"acct-a","seconds":5,"usd":1.5,"usd_source":"x","ts":"%sT01:00:00Z"}\n{"ticket":"H-2","vm":"v","account":"acct-a","seconds":5,"usd":0.25,"usd_source":"x","ts":"%sT02:00:00Z"}\n{"ticket":"H-3","vm":"v","account":"acct-b","seconds":5,"usd":9,"usd_source":"x","ts":"2000-01-01T00:00:00Z"}\n' "$TODAY" "$TODAY" > "$LAUNCH_GUEST_COST_LEDGER"
out=$(bg station-status - -)
assert_contains "VS1 station-status shows today's VM spend per account on one line" "vm spend today: acct-a:1.75usd/2runs" "$out"
assert_not_contains "VS2 an account with no row today is not listed" "acct-b" "$out"
printf '{"ticket":"H-3","vm":"v","account":"acct-b","seconds":5,"usd":9,"usd_source":"x","ts":"2000-01-01T00:00:00Z"}\n' > "$LAUNCH_GUEST_COST_LEDGER"
out=$(bg station-status - -); rc=$?
assert_rc "VS3 old rows only: station-status still succeeds" 0 "$rc"
assert_not_contains "VS3 no row for today prints no VM spend line" "vm spend" "$out"
rm -f "$LAUNCH_GUEST_COST_LEDGER"
out=$(bg station-status - -); rc=$?
assert_rc "VS4 no ledger: station-status still succeeds" 0 "$rc"
assert_not_contains "VS4 no ledger prints no VM spend line" "vm spend" "$out"
export LAUNCH_GUEST_COST_LEDGER="$TMP/no-vm-cost.jsonl"
git -C "$PRIMARY" checkout -q -b side
bg repin-hooks - - >/dev/null; assert_rc "R1 primary off the default branch is left alone" 21 "$?"
git -C "$PRIMARY" checkout -q main
echo dirty >> "$PRIMARY/scripts/hooks/h.sh"
bg repin-hooks - - >/dev/null; assert_rc "R2 a primary with tracked changes is left alone" 21 "$?"
git -C "$PRIMARY" checkout -q -- scripts/hooks/h.sh
touch "$PRIMARY/untracked-note"
mkdir -p "$TMP/hooks"
# shellcheck disable=SC2016 # the hook expands these at run time, not here
printf '#!/usr/bin/env bash\necho "other=${OTHER_GUARD_OK:-unset} token=${TELEGRAM_BOT_TOKEN:-unset}" > "%s"\n' "$TMP/hookenv" > "$TMP/hooks/post-merge"
chmod +x "$TMP/hooks/post-merge"
git -C "$PRIMARY" config core.hooksPath "$TMP/hooks"
out=$(bg repin-hooks - -); rc=$?
assert_contains "R7 repin-hooks scrubs *_OK and the bot token before git runs" "other=unset token=unset" "$(cat "$TMP/hookenv" 2>/dev/null)"
git -C "$PRIMARY" config --unset core.hooksPath
assert_rc "R3 a clean primary (untracked files allowed) fast-forwards" 0 "$rc"
assert_contains "R4 it prints the new primary head" "primary=$TIP" "$out"
assert_contains "R5 the hooks on disk are the origin tip's" "v2" "$(cat "$PRIMARY/scripts/hooks/h.sh")"
echo local > "$PRIMARY/local.txt"; git -C "$PRIMARY" add local.txt; git -C "$PRIMARY" commit -qm local
bg repin-hooks - - >/dev/null; assert_rc "R6 a diverged primary is left alone" 22 "$?"
git -C "$PRIMARY" reset -q --hard "$TIP"

: > "$GH_LOG"
GH_VIEW='{"id":"PR_1","state":"OPEN","baseRefName":"main"}' bg revert-main 12 - >/dev/null
assert_rc "V1 an unmerged PR is refused" 12 "$?"
GH_VIEW='{"id":"PR_1","state":"MERGED","baseRefName":"dev"}' bg revert-main 12 - >/dev/null
assert_rc "V2 a PR merged into another branch is refused" 12 "$?"
assert_not_contains "V3 a refused revert never calls the revert mutation" "graphql" "$(cat "$GH_LOG")"
GH_VIEW_RC=1 bg revert-main 12 - >/dev/null; assert_rc "V4 a gh failure is rc 13" 13 "$?"
bg revert-main 12x - >/dev/null; assert_rc "V5 a non-numeric PR is bad input" 1 "$?"
: > "$GH_LOG"
GH_VIEW="$MV11" bg revert-main 11 - >/dev/null
assert_rc "V11 a merged PR that is not main's HEAD is refused" 12 "$?"
assert_contains "V12 the refusal names main's HEAD PR" "#12" "$(cat "$TMP/err")"
assert_not_contains "V13 a non-HEAD revert never calls the revert mutation" "graphql" "$(cat "$GH_LOG")"
GH_VIEW="$MV12" GH_MERGE_RC=1 bg revert-main 12 - >/dev/null
assert_rc "V6 a revert PR that will not merge is rc 18 (left open)" 18 "$?"
: > "$GH_LOG"
out=$(GH_VIEW="$MV12" bg revert-main 12 -); rc=$?
assert_rc "V7 a merged PR is reverted, merged and the primary synced" 0 "$rc"
assert_contains "V8 it names the revert PR" "revert_pr=77" "$out"
assert_contains "V9 the merge is --admin squash (break-glass)" "pr merge 77 --squash --admin" "$(cat "$GH_LOG")"
assert_contains "V10 the primary sync ran after the merge" "primary=" "$out"
: > "$GH_LOG"
out=$(GH_VIEW="$MV12" bg revert-main 12 -); rc=$?
assert_rc "V14 a second /revert-main of the same PR is idempotent" 0 "$rc"
assert_contains "V15 it says the PR is already reverted" "already reverted" "$out"
assert_not_contains "V16 and never calls the revert mutation again" "graphql" "$(cat "$GH_LOG")"
git clone -q "$TMP/origin.git" "$TMP/primary2"
: > "$GH_LOG"
out=$(GH_VIEW="$MV12" BREAK_GLASS_PRIMARY="$TMP/primary2" bg revert-main 12 -)
assert_not_contains "V26 another checkout's revert record is not this one's" "already reverted" "$out"
assert_contains "V27 so that checkout reverts its own PR 12" "graphql" "$(cat "$GH_LOG")"
rm -rf "$TMP/primary2"
rm -rf "$HOME/.himmel/state/break-glass"
echo local > "$PRIMARY/local.txt"; git -C "$PRIMARY" add local.txt; git -C "$PRIMARY" commit -qm local
GH_VIEW="$MV12" bg revert-main 12 - >/dev/null; rc=$?
assert_rc "V17 a revert whose primary sync fails keeps the sync rc" 22 "$rc"
assert_contains "V18 it says already reverted, sync failed" "already reverted (revert PR 77), sync failed" "$(cat "$TMP/err")"
: > "$GH_LOG"
GH_VIEW="$MV12" bg revert-main 12 - >/dev/null
assert_contains "V19 the retry after a failed sync never reverts again" "already reverted (revert PR 77), sync failed" "$(cat "$TMP/err")"
assert_not_contains "V20 no second revert mutation" "graphql" "$(cat "$GH_LOG")"
git -C "$PRIMARY" reset -q --hard "$TIP"
rm -rf "$HOME/.himmel/state/break-glass"
: > "$TMP/notadir"
GH_VIEW="$MV12" BREAK_GLASS_STATE="$TMP/notadir/x" bg revert-main 12 - >/dev/null
assert_rc "V21 a merged revert that cannot be recorded is not success" 25 "$?"
assert_contains "V22 it says never to revert again" "do not /revert-main again" "$(cat "$TMP/err")"
: > "$GH_LOG"
GH_VIEW="$MV12" GH_ADVANCE="$TMP/seed" bg revert-main 12 - >/dev/null
assert_rc "V23 main moving past the PR before the merge is refused" 12 "$?"
assert_not_contains "V24 and the revert PR is left open, never --admin merged" "pr merge" "$(cat "$GH_LOG")"
assert_contains "V25 the refusal says main moved" "moved" "$(cat "$TMP/err")"
git -C "$TMP/seed" reset -q --hard "$TIP"; git -C "$TMP/seed" push -qf origin main
git -C "$PRIMARY" fetch -q origin
: > "$GH_LOG"; rm -f "$GH_LOG.advanced"
GH_VIEW="$MV12" GH_MERGE_ADVANCE="$TMP/seed" bg revert-main 12 - >/dev/null
assert_rc "V28 main moving between merge attempts is refused" 12 "$?"
assert_contains "V29 the refusal says main moved and the PR is left open" "moved past PR 12 before the merge; revert PR 77 left open" "$(cat "$TMP/err")"
n=$(grep -c '^pr merge' "$GH_LOG")
[ "$n" = 1 ] && echo "PASS V30 no --admin merge attempt after main moved" || { echo "FAIL V30 expected 1 merge attempt, got $n"; FAILED=$((FAILED + 1)); }
git -C "$TMP/seed" reset -q --hard "$TIP"; git -C "$TMP/seed" push -qf origin main
git -C "$PRIMARY" fetch -q origin; rm -f "$GH_LOG.advanced"

git -C "$PRIMARY" worktree add -q "$TMP/wt" -b feat/worker-x
BUCKET="$TMP/bucket"; mkdir -p "$BUCKET"
FLEET="$BUCKET/HIMMEL-nextleg-2026-10-09ZZ-roadmap-console.fleet.json"
mkleg() { printf -- '---\nresume_cwd: %s\n---\n\n# ACME-1 — x — worker %s (claude-opus-5-5, native), 2026-10-09\n' "$2" "$1" > "$BUCKET/ACME-1-$1-x-2026-10-09.md"; }
mkleg N7 "$TMP/wt"; mkleg N8 "$TMP/gone"; mkleg N9 "$PRIMARY"
cat > "$FLEET" <<EOF
{"schema":1,"workers":[
 {"doc":"$BUCKET/ACME-1-N7-x-2026-10-09.md","label":"N7"},
 {"doc":"$BUCKET/ACME-1-N8-x-2026-10-09.md","label":"N8"},
 {"doc":"$BUCKET/ACME-1-N9-x-2026-10-09.md","label":"N9"},
 {"doc":"$BUCKET/a.md","label":"N5"},{"doc":"$BUCKET/b.md","label":"N5"}]}
EOF
export BREAK_GLASS_FLEET="$FLEET" RECORD="$TMP/worker.rec" BREAK_GLASS_STATE="$TMP/bgstate"
export BREAK_GLASS_THREAD_CMD="$TMP/bin/threadstub" BREAK_GLASS_SEND_CMD="$TMP/bin/sendstub" THREAD_LOG="$TMP/thread.log" SEND_REC="$TMP/send.rec"
rm -f "$RECORD"; bg launch-worker N7 bypass >/dev/null
assert_rc "L1 --hook-bypass is refused for a manifest worker (no recorded sha256)" 23 "$?"
rm -f "$RECORD"; out=$(bg launch-worker N7 -); rc=$?
assert_rc "L2 a manifest worker with a linked worktree is handed to the chief thread" 0 "$rc"
rec="$(cat "$SEND_REC" 2>/dev/null)"
assert_contains "L3 every other *_OK is scrubbed" "other=unset" "$rec"
assert_contains "L4 the bot token is scrubbed" "token=unset" "$rec"
assert_contains "L5 the wake names the worker's own worktree" "$TMP/wt" "$rec"
assert_contains "L6 the wake goes to the fleet chief's thread and names the doc" "thread=thr-fleet" "$rec"
assert_contains "L6b and the worker doc" "$BUCKET/ACME-1-N7-x-2026-10-09.md" "$rec"
assert_contains "L7 and the model named in the doc" "claude-opus-5-5" "$rec"
assert_contains "L7b the thread is looked up by the fleet's chief doc" "--doc ${FLEET%.fleet.json}.md" "$(cat "$THREAD_LOG")"
assert_contains "L7c the answer says the chief was asked" "asked chief thread thr-fleet to launch N7" "$out"
rm -f "$SEND_REC"; bg launch-worker N7 - >/dev/null
assert_contains "L8 without --hook-bypass nothing is exported" "bypass=unset" "$(cat "$SEND_REC" 2>/dev/null)"
THREAD_NONE=1 bg launch-worker N7 - >/dev/null; assert_rc "L8b no registered chief thread refuses the launch" 23 "$?"
assert_contains "L8d a settled chief thread is refused by the send" "flag=--refuse-settled" "$(cat "$SEND_REC" 2>/dev/null)"
rm -f "$SEND_REC"; THREAD_PRIMARY_ONLY=1 bg launch-worker N7 - >/dev/null; assert_rc "L8e the primary chief is not asked in place of the fleet's chief" 23 "$?"
SEND_RC=6 bg launch-worker N7 - >/dev/null; assert_contains "L8f a settled thread is named" "settled; nothing sent" "$(cat "$TMP/err")"
SEND_RC=1 bg launch-worker N7 - >/dev/null; assert_rc "L8c a failed wake is refused, not reported as launched" 23 "$?"
bg launch-worker N8 - >/dev/null; assert_rc "L9 a worker whose worktree is gone is refused" 23 "$?"
bg launch-worker N9 - >/dev/null; assert_rc "L10 the primary (not a linked worktree) is refused" 23 "$?"
bg launch-worker N5 bypass >/dev/null; assert_rc "L11 a label naming two workers is refused" 23 "$?"
bg launch-worker N4 bypass >/dev/null; assert_rc "L12 an unknown label with no launcher is refused" 23 "$?"
bg launch-worker 'N7;x' bypass >/dev/null; assert_rc "L13 a malformed label is bad input" 1 "$?"
bg launch-worker N7 yes >/dev/null; assert_rc "L14 a bad bypass flag is bad input" 1 "$?"
cat > "$BUCKET/launch-N6.sh" <<EOF
#!/usr/bin/env bash
RECORD="$TMP/launcher.rec" "$TMP/bin/record"
EOF
SIDECAR="${FLEET%.json}.launchers.sha256"
bg launch-worker N6 bypass >/dev/null; assert_rc "L15 a launcher with no recorded sha256 is refused" 23 "$?"
sha256sum "$BUCKET/launch-N6.sh" > "$SIDECAR"
rm -f "$TMP/launcher.rec"; out=$(bg launch-worker N6 bypass); rc=$?
assert_rc "L16 a launcher matching its recorded sha256 starts" 0 "$rc"
wait_for "$TMP/launcher.rec"; rec="$(cat "$TMP/launcher.rec" 2>/dev/null)"
assert_contains "L17 the launcher gets only the hook-integrity bypass" "bypass=1" "$rec"
assert_contains "L18 and no other *_OK" "other=unset" "$rec"
echo "# tampered" >> "$BUCKET/launch-N6.sh"
bg launch-worker N6 bypass >/dev/null; assert_rc "L19 a launcher edited after the chief recorded it is refused" 23 "$?"
MDIR="$TMP/manifests"; mkdir -p "$MDIR"; FLEET2="$MDIR/HIMMEL-nextleg-2026-10-09ZY-roadmap-console.fleet.json"
echo '{"schema":1,"workers":[]}' > "$FLEET2"
cat > "$BUCKET/launch-N2.sh" <<EOF
#!/usr/bin/env bash
RECORD="$TMP/launcher2.rec" "$TMP/bin/record"
EOF
sha256sum "$BUCKET/launch-N2.sh" > "${FLEET2%.json}.launchers.sha256"
rm -f "$TMP/launcher2.rec"; BREAK_GLASS_FLEET="$FLEET2" bg launch-worker N2 bypass >/dev/null; rc=$?
assert_rc "L20 a launcher in a bucket apart from the manifest starts from its sidecar path" 0 "$rc"
wait_for "$TMP/launcher2.rec"
[ -s "$TMP/launcher2.rec" ] && echo "PASS L21 and it ran" || { echo "FAIL L21 the bucket launcher never ran"; FAILED=$((FAILED + 1)); }
mkdir -p "$BUCKET/launch"
cat > "$BUCKET/launch/launch-N3.sh" <<EOF
#!/usr/bin/env bash
RECORD="$TMP/launcher3.rec" "$TMP/bin/record"
EOF
sha256sum "$BUCKET/launch/launch-N3.sh" > "${FLEET2%.json}.launchers.sha256"
rm -f "$TMP/launcher3.rec"; BREAK_GLASS_FLEET="$FLEET2" bg launch-worker N3 bypass >/dev/null; rc=$?
assert_rc "L20b a launcher recorded under launch/ passes the sha256 check" 0 "$rc"
wait_for "$TMP/launcher3.rec"
git init -q -b main "$TMP/foreign"; git -C "$TMP/foreign" commit -q --allow-empty -m f
git -C "$TMP/foreign" worktree add -q "$TMP/fwt" -b feat/foreign
mkleg N3 "$TMP/fwt"
jq --arg d "$BUCKET/ACME-1-N3-x-2026-10-09.md" '.workers += [{"doc":$d,"label":"N3"}]' "$FLEET" > "$TMP/fleet.new" && mv "$TMP/fleet.new" "$FLEET" || { echo "FAIL L22 setup: could not add N3 to the fleet"; exit 1; }
rm -f "$RECORD"; bg launch-worker N3 - >/dev/null; rc=$?; assert_rc "L22 a linked worktree of another repo is refused" 23 "$rc"
assert_contains "L22b and it is the worktree check that refuses" "is not a linked worktree of" "$(cat "$TMP/err")"
jq 'del(.workers[] | select(.label == "N3"))' "$FLEET" > "$TMP/fleet.new" && mv "$TMP/fleet.new" "$FLEET"
out=$(BREAK_GLASS_SEND_CMD="$TMP/bin/no-such-sender" bg launch-worker N7 -); rc=$?
assert_rc "L23 a sender that is not there is not reported as launched" 23 "$rc"
assert_not_contains "L24 and it never says asked" "asked chief" "$out"
OLDF="$BUCKET/HIMMEL-nextleg-2026-10-09ZW-roadmap-console.fleet.json"
jq '{schema, legs: .workers}' "$FLEET" > "$OLDF"
rm -f "$RECORD"; BREAK_GLASS_FLEET="$OLDF" bg launch-worker N7 - >/dev/null
assert_rc "L25 the old array is not read" 23 "$?"

cat > "$TMP/bin/closer" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$CLOSE_LOG"
case "$3" in */ACME-1-N7-*) exit 0 ;; *) echo "refusing: last marker is LIVE" >&2; exit 3 ;; esac
EOF
chmod +x "$TMP/bin/closer"
export BREAK_GLASS_CLOSE_CMD="$TMP/bin/closer" CLOSE_LOG="$TMP/close.log"
out=$(bg close-wrapped - -); rc=$?
assert_rc "C1 close-wrapped over the fleet succeeds even when some workers refuse" 0 "$rc"
assert_contains "C2 it closes the wrapped worker" "closed ACME-1-N7-x-2026-10-09.md" "$out"
assert_contains "C3 and counts the rest as left" "closed=1 left=4" "$out"
assert_contains "C4 each close goes through close-wrapped-worker.sh --fleet" "--fleet $FLEET $BUCKET/ACME-1-N8-x-2026-10-09.md" "$(cat "$CLOSE_LOG")"
out=$(bg close-wrapped N8 -); rc=$?
assert_rc "C5 a named worker that is not wrapped is refused" 1 "$rc"
assert_contains "C6 with the closer's reason" "last marker is LIVE" "$out"
bg close-wrapped N5 - >/dev/null; assert_rc "C7 a label naming two workers is refused" 23 "$?"
bg close-wrapped N7 - >/dev/null; assert_rc "C8 a named wrapped worker closes" 0 "$?"
BAD="$TMP/bad/HIMMEL-nextleg-2026-10-09ZX-roadmap-console.fleet.json"; mkdir -p "${BAD%/*}"; echo '{"legs":[' > "$BAD"
: > "$CLOSE_LOG"
BREAK_GLASS_FLEET="$BAD" bg close-wrapped - - >/dev/null
assert_rc "C9 a malformed manifest refuses the fleet-wide close" 23 "$?"
assert_contains "C10 it says the manifest is unreadable" "cannot read" "$(cat "$TMP/err")"
BREAK_GLASS_FLEET="$BAD" bg close-wrapped N7 - >/dev/null
assert_contains "C11 and a named close says so too" "cannot read" "$(cat "$TMP/err")"
BREAK_GLASS_FLEET="$BAD" bg launch-worker N7 - >/dev/null
assert_rc "C12 launch-worker on a malformed manifest is refused" 23 "$?"
assert_contains "C13 without falling through to a launcher" "cannot read" "$(cat "$TMP/err")"

export BREAK_GLASS_CHIEF_CMD="$TMP/bin/chiefstub" RECORD="$TMP/chief.rec"
out=$(bg relaunch-chief roadmap-chief -); rc=$?
assert_rc "K1 relaunch-chief runs chief.sh next" 0 "$rc"
rec="$(cat "$RECORD" 2>/dev/null)"
assert_contains "K2 with the chief name and no --arm" "args=next --name roadmap-chief" "$rec"
assert_not_contains "K2b nothing is armed" "--arm" "$rec"
assert_contains "K3 from the primary" "pwd=$PRIMARY" "$rec"
assert_contains "K4 with no hook-integrity bypass" "bypass=unset" "$rec"
assert_contains "K5 and every *_OK scrubbed" "other=unset" "$rec"
assert_contains "K5b the chief thread is woken onto the new doc" "msg=Operator break-glass relaunch: load the successor doc /handovers/successor-chief.md" "$(cat "$SEND_REC")"
assert_contains "K5c the thread is the one registered under the chief name" "--name roadmap-chief" "$(cat "$THREAD_LOG")"
assert_contains "K5d the answer names the thread and doc" "woke chief thread thr-fleet onto /handovers/successor-chief.md" "$out"
: > "$RECORD"
THREAD_NONE=1 bg relaunch-chief roadmap-chief - >/dev/null; assert_rc "K5e no registered chief thread is refused" 23 "$?"
assert_not_contains "K5e2 and no successor is made" "args=next" "$(cat "$RECORD")"
THREAD_PRIMARY_ONLY=1 bg relaunch-chief roadmap-chief - >/dev/null; assert_rc "K5f the primary chief is not woken in place of the named one" 23 "$?"
SEND_OUT="" bg relaunch-chief roadmap-chief - >/dev/null; assert_rc "K5g a silent success of the sender is not reported as woken" 23 "$?"
assert_contains "K5h the first line, which is what the phone shows, names the doc and says not to repeat" "successor doc /handovers/successor-chief.md is made, do not run /relaunch-chief again" "$(head -n 1 "$TMP/err")"
assert_not_contains "K5i and it does not point the named chief's doc at /arm" "/arm" "$(cat "$TMP/err")"
SEND_RC=6 bg relaunch-chief roadmap-chief - >/dev/null
assert_contains "K5j a settled thread says the same in its first line" "do not run /relaunch-chief again" "$(head -n 1 "$TMP/err")"
: > "$TMP/statefile"
BREAK_GLASS_STATE="$TMP/statefile" bg relaunch-chief roadmap-chief - >/dev/null
assert_contains "K5k an unwritable state path still names the doc first" "successor doc /handovers/successor-chief.md is made, do not run /relaunch-chief again" "$(head -n 1 "$TMP/err")"
bg relaunch-chief - - >/dev/null
assert_contains "K6 the default name is console" "--name console" "$(cat "$RECORD")"
bg relaunch-chief 'Bad;Name' - >/dev/null; assert_rc "K7 a bad chief name is bad input" 1 "$?"

export BREAK_GLASS_RESTART_CMD="$TMP/bin/record" RECORD="$TMP/restart.rec"
out=$(bg restart-bridge - -); rc=$?
assert_rc "X1 restart-bridge schedules the restart" 0 "$rc"
[ -s "$RECORD" ] && echo "PASS X2 the restart command ran" || { echo "FAIL X2 restart command not run"; FAILED=$((FAILED + 1)); }
SYSTEMCTL_CAT_RC=1 bg restart-bridge - - >/dev/null; assert_rc "X3 a missing unit is rc 20" 20 "$?"

RULE='Bash(bash scripts/example/reviewed.sh:*)'
jq -n --arg r "$RULE" '{"reviewed-one":$r,"multi-line":"Bash(a)\nBash(b)","trailing-nl":"Bash(a)\n","not-string":7}' > "$TMP/rules.json"
rule_hash() { printf '%s' "$1" | sha256sum | cut -d' ' -f1; }
RH="$(rule_hash "$RULE")"
MFH="$(rule_hash 'Bash(bash scripts/handover/merge-forward-check.sh:*)')"
AR_TARGET="$TMP/ar/fixture-allow.json"
export BREAK_GLASS_ALLOW_REGISTRY="$TMP/rules.json" BREAK_GLASS_ALLOW_TARGET="$AR_TARGET"
mkdir -p "$TMP/ar"
bg allow-rule nope - >/dev/null; assert_rc "A1 an id missing from the registry is refused" 26 "$?"
[ ! -e "$AR_TARGET" ] && echo "PASS A2 and nothing is written" || { echo "FAIL A2 target created for an unknown id"; FAILED=$((FAILED + 1)); }
for bad in 'Bash(ls:*)' 'Bad_Id' '--x' 'a b' ''; do
    bg allow-rule "$bad" - >/dev/null; rc=$?
    [ "$rc" = 1 ] || [ "$rc" = 26 ] && [ ! -e "$AR_TARGET" ] && echo "PASS A3 free text '$bad' is refused (rc=$rc), nothing written" || { echo "FAIL A3 free text '$bad' rc=$rc"; FAILED=$((FAILED + 1)); }
done
bg allow-rule multi-line - >/dev/null; assert_rc "A4 a multi-line registry entry is refused" 26 "$?"
bg allow-rule not-string - >/dev/null; assert_rc "A5 a non-string registry entry is refused" 26 "$?"
BREAK_GLASS_ALLOW_REGISTRY="$TMP/absent.json" bg allow-rule reviewed-one "$RH" >/dev/null; assert_rc "A6 a missing registry is rc 20" 20 "$?"
out=$(bg allow-rule reviewed-one "$RH"); rc=$?
assert_rc "A7 a known id is applied to an absent target" 0 "$rc"
[ "$(jq -r '.permissions.allow[0]' "$AR_TARGET")" = "$RULE" ] && [ "$(jq '.permissions.allow | length' "$AR_TARGET")" = 1 ] \
    && echo "PASS A8 exactly the registry text was added" || { echo "FAIL A8 target: $(cat "$AR_TARGET" 2>/dev/null)"; FAILED=$((FAILED + 1)); }
out2=$(bg allow-rule reviewed-one "$RH"); rc=$?
assert_rc "A9 a second apply is a no-op" 0 "$rc"
assert_contains "A10 and says so" "already present" "$out2"
[ "$(jq '.permissions.allow | length' "$AR_TARGET")" = 1 ] && [ -z "$(find "$TMP/ar" -name '*.bak-*')" ] \
    && echo "PASS A11 no duplicate, no backup for a no-op" || { echo "FAIL A11 duplicate or backup on a no-op"; FAILED=$((FAILED + 1)); }
printf '{"permissions":{"allow":["Bash(keep:*)"],"deny":["Bash(x)"]},"env":{"K":"v"}}\n' > "$AR_TARGET"
before="$(cat "$AR_TARGET")"
out=$(bg allow-rule reviewed-one "$RH"); rc=$?
assert_rc "A12 a rule is added to an existing target" 0 "$rc"
bak="$(find "$TMP/ar" -name '*.bak-*' | head -n 1)"
[ -n "$bak" ] && [ "$(cat "$bak")" = "$before" ] && echo "PASS A13 the pre-write content is backed up verbatim" || { echo "FAIL A13 backup missing or differs"; FAILED=$((FAILED + 1)); }
[ "$(jq -c '.permissions.allow' "$AR_TARGET")" = "[\"Bash(keep:*)\",\"$RULE\"]" ] && [ "$(jq -c '.permissions.deny,.env' "$AR_TARGET" | tr '\n' ' ')" = '["Bash(x)"] {"K":"v"} ' ] \
    && echo "PASS A14 other keys and rules are preserved" || { echo "FAIL A14 target: $(cat "$AR_TARGET")"; FAILED=$((FAILED + 1)); }
printf 'not json' > "$AR_TARGET"
bg allow-rule reviewed-one "$RH" >/dev/null; assert_rc "A15 an unparseable target is refused" 27 "$?"
[ "$(cat "$AR_TARGET")" = "not json" ] && echo "PASS A16 and left untouched" || { echo "FAIL A16 target rewritten"; FAILED=$((FAILED + 1)); }
printf '{"permissions":{"allow":"oops"}}\n' > "$AR_TARGET"
bg allow-rule reviewed-one "$RH" >/dev/null; assert_rc "A17 a non-array allow list is refused" 27 "$?"
printf '{"permissions":{"allow":false}}\n' > "$AR_TARGET"
bg allow-rule reviewed-one "$RH" >/dev/null; assert_rc "A21 a false allow list is refused, not replaced" 27 "$?"
[ "$(jq -c '.permissions.allow' "$AR_TARGET")" = "false" ] && echo "PASS A22 and left untouched" || { echo "FAIL A22 false allow replaced"; FAILED=$((FAILED + 1)); }
printf '{"permissions":{"allow":[]}}\n{"x":1}\n' > "$AR_TARGET"
bg allow-rule reviewed-one "$RH" >/dev/null; assert_rc "A24 a multi-document target is refused" 27 "$?"
bg allow-rule trailing-nl - >/dev/null; assert_rc "A23 a trailing newline in a registry entry is refused" 26 "$?"
printf '{"permissions":{"allow":[]}}\n' > "$TMP/ar/real-target.json"
ln -sf "$TMP/ar/real-target.json" "$TMP/ar/link-target.json"
BREAK_GLASS_ALLOW_TARGET="$TMP/ar/link-target.json" bg allow-rule reviewed-one "$RH" >/dev/null; assert_rc "A25 a symlinked target is refused" 27 "$?"
[ -L "$TMP/ar/link-target.json" ] && [ "$(jq -c '.permissions.allow' "$TMP/ar/real-target.json")" = "[]" ] \
    && echo "PASS A26 and the link and its destination are untouched" || { echo "FAIL A26 symlink replaced or destination written"; FAILED=$((FAILED + 1)); }
printf '{"permissions":{"allow":[]}}\n' > "$AR_TARGET"; chmod 0644 "$AR_TARGET"
bg allow-rule reviewed-one "$RH" >/dev/null; assert_rc "A27 a 0644 target is rewritten" 0 "$?"
ar_mode="$(stat -c %a "$AR_TARGET" 2>/dev/null || stat -f %Lp "$AR_TARGET")"
[ "$ar_mode" = "644" ] && echo "PASS A28 and keeps mode 0644" || { echo "FAIL A28 mode is $ar_mode"; FAILED=$((FAILED + 1)); }
rm -f "$AR_TARGET"
bg allow-rule reviewed-one - >/dev/null; rc=$?
[ "$rc" = 1 ] && [ ! -e "$AR_TARGET" ] && echo "PASS G1 no approved-text hash is refused, nothing written" || { echo "FAIL G1 rc=$rc"; FAILED=$((FAILED + 1)); }
bg allow-rule reviewed-one "$(rule_hash 'Bash(something:else)')" >/dev/null; rc=$?
[ "$rc" = 26 ] && [ ! -e "$AR_TARGET" ] && echo "PASS G2 a hash of other text is refused (rc 26), nothing written" || { echo "FAIL G2 rc=$rc"; FAILED=$((FAILED + 1)); }
bg allow-rule reviewed-one "not-a-hash" >/dev/null; rc=$?
[ "$rc" = 1 ] && [ ! -e "$AR_TARGET" ] && echo "PASS G3 a malformed hash is refused, nothing written" || { echo "FAIL G3 rc=$rc"; FAILED=$((FAILED + 1)); }
jq -n '{"reviewed-one":"Bash(bash scripts/example/swapped.sh:*)"}' > "$TMP/rules-swapped.json"
BREAK_GLASS_ALLOW_REGISTRY="$TMP/rules-swapped.json" bg allow-rule reviewed-one "$RH" >/dev/null; rc=$?
[ "$rc" = 26 ] && [ ! -e "$AR_TARGET" ] && echo "PASS G4 a registry rewritten after approval is refused, nothing written" || { echo "FAIL G4 rc=$rc"; FAILED=$((FAILED + 1)); }
printf '\357\273\277{"reviewed-one":"%s"}\n' "$RULE" > "$TMP/rules-bom.json"
BREAK_GLASS_ALLOW_REGISTRY="$TMP/rules-bom.json" bg allow-rule reviewed-one "$RH" >/dev/null; rc=$?
[ "$rc" != 0 ] && [ ! -e "$AR_TARGET" ] && echo "PASS G5 a BOM registry is refused (rc=$rc), nothing written" || { echo "FAIL G5 rc=$rc"; FAILED=$((FAILED + 1)); }
printf '{"reviewed-one":"%s"}\n{"reviewed-one":"%s"}\n' "$RULE" "$RULE" > "$TMP/rules-two.json"
BREAK_GLASS_ALLOW_REGISTRY="$TMP/rules-two.json" bg allow-rule reviewed-one "$RH" >/dev/null; rc=$?
[ "$rc" != 0 ] && [ ! -e "$AR_TARGET" ] && echo "PASS G6 a two-document registry is refused (rc=$rc), nothing written" || { echo "FAIL G6 rc=$rc"; FAILED=$((FAILED + 1)); }
printf '{"reviewed-one":"Bash(a\\ud800b)"}\n' > "$TMP/rules-sur.json"
BREAK_GLASS_ALLOW_REGISTRY="$TMP/rules-sur.json" bg allow-rule reviewed-one "$(rule_hash 'Bash(a'$'\357\277\275''b)')" >/dev/null; rc=$?
[ "$rc" != 0 ] && [ ! -e "$AR_TARGET" ] && echo "PASS G7 a lone-surrogate rule is refused (rc=$rc), nothing written" || { echo "FAIL G7 rc=$rc"; FAILED=$((FAILED + 1)); }
printf '{"reviewed-one":"%s"}\n{}\n' "$RULE" > "$TMP/rules-two-empty.json"
BREAK_GLASS_ALLOW_REGISTRY="$TMP/rules-two-empty.json" bg allow-rule reviewed-one "$RH" >/dev/null; rc=$?
[ "$rc" = 26 ] && [ ! -e "$AR_TARGET" ] && echo "PASS G8 a registry with a second {} document is refused (rc 26), nothing written" || { echo "FAIL G8 rc=$rc"; FAILED=$((FAILED + 1)); }
printf '{"reviewed-one":"Bash(a\\u2028b)"}\n' > "$TMP/rules-ls.json"
LS_HASH="$(rule_hash "Bash(a$(printf '\342\200\250')b)")"
for ls_loc in C en_US.UTF-8; do
    LC_ALL="$ls_loc" BREAK_GLASS_ALLOW_REGISTRY="$TMP/rules-ls.json" bg allow-rule reviewed-one "$LS_HASH" >/dev/null; rc=$?
    [ "$rc" = 26 ] && [ ! -e "$AR_TARGET" ] && echo "PASS G9 a U+2028 rule is refused (rc 26) under LC_ALL=$ls_loc, nothing written" || { echo "FAIL G9 LC_ALL=$ls_loc rc=$rc"; FAILED=$((FAILED + 1)); }
done
REPO_ROOT="$(git -C "$HERE" rev-parse --show-toplevel)"
for ig in .claude/settings.local.json.bak-1700000000-42 .claude/settings.local.json.aB3dEf; do
    git -C "$REPO_ROOT" check-ignore -q "$ig" && echo "PASS A29 $ig is gitignored" || { echo "FAIL A29 $ig is not gitignored"; FAILED=$((FAILED + 1)); }
done
unset BREAK_GLASS_ALLOW_TARGET
mkdir -p "$PRIMARY/.claude"
out=$(bg allow-rule reviewed-one "$RH"); rc=$?
assert_rc "A18 the default target is applied" 0 "$rc"
[ "$(jq -r '.permissions.allow[0]' "$PRIMARY/.claude/settings.local.json")" = "$RULE" ] && [ ! -e "$PRIMARY/.claude/settings.json" ] \
    && echo "PASS A19 it is the primary's local file, not the tracked one" || { echo "FAIL A19 wrong default target"; FAILED=$((FAILED + 1)); }
rm -f "$PRIMARY/.claude/settings.local.json"
unset BREAK_GLASS_ALLOW_REGISTRY
bg allow-rule merge-forward-check "$MFH" >/dev/null; rc=$?
[ "$rc" = 0 ] && [ "$(jq -r '.permissions.allow[0]' "$PRIMARY/.claude/settings.local.json")" = 'Bash(bash scripts/handover/merge-forward-check.sh:*)' ] \
    && echo "PASS A20 the checked-in registry resolves its seed id" || { echo "FAIL A20 checked-in registry rc=$rc"; FAILED=$((FAILED + 1)); }
rm -f "$PRIMARY/.claude/settings.local.json"

crr() { (unset CLAUDECODE; CR_RESET_PRIMARY="$PRIMARY" CR_RESET_GH="$TMP/bin/gh" CR_RESET_LOCK_LIB="$LOCK_LIB" bash "$CRR" "$@") 2>"$TMP/err"; }
STATE="$PRIMARY/.git/cr-review-rounds"; mkdir -p "$STATE/feat"
echo 3 > "$STATE/feat/worker-x.round"; echo abc > "$STATE/feat/worker-x.head"; echo "a b c" > "$STATE/feat/worker-x.delta"
out=$(CLAUDECODE=1 bash "$CRR" 5 2>&1); rc=$?
assert_rc "Z1 cr-reset refuses the agent marker" 19 "$rc"
GH_VIEW='{"headRefName":"feat/worker-x","isCrossRepository":true,"state":"OPEN"}' crr 5 >/dev/null
assert_rc "Z2 a fork PR is refused" 12 "$?"
GH_VIEW='{"headRefName":"feat/worker-x","isCrossRepository":false,"state":"MERGED"}' crr 5 >/dev/null
assert_rc "Z3 a closed PR is refused" 12 "$?"
GH_VIEW='{"headRefName":"feat/unmapped","isCrossRepository":false,"state":"OPEN"}' crr 5 >/dev/null
assert_rc "Z4 a branch with no review-round state is refused" 12 "$?"
crr 5x >/dev/null; assert_rc "Z5 a non-numeric PR is bad input" 1 "$?"
[ -f "$STATE/feat/worker-x.round" ] && echo "PASS Z6 refusals leave the counters alone" || { echo "FAIL Z6 counters touched"; FAILED=$((FAILED + 1)); }
cat > "$TMP/badlock.sh" <<'EOF'
case "$1" in status) echo garbage ;; esac
exit 0
EOF
(unset CLAUDECODE; GH_VIEW='{"headRefName":"feat/worker-x","isCrossRepository":false,"state":"OPEN"}' CR_RESET_PRIMARY="$PRIMARY" \
    CR_RESET_GH="$TMP/bin/gh" CR_RESET_LOCK_LIB="$TMP/badlock.sh" bash "$CRR" 5) >/dev/null 2>"$TMP/err"
assert_rc "Z15 an unreadable counter-lock owner is refused" 5 "$?"
[ -f "$STATE/feat/worker-x.round" ] && echo "PASS Z16 and no counter moved" || { echo "FAIL Z16 counters moved under an unreadable lock owner"; FAILED=$((FAILED + 1)); }
out=$(GH_VIEW='{"headRefName":"feat/worker-x","isCrossRepository":false,"state":"OPEN"}' crr 5); rc=$?
assert_rc "Z7 an open same-repo PR with state is reset" 0 "$rc"
[ ! -e "$STATE/feat/worker-x.round" ] && [ ! -e "$STATE/feat/worker-x.head" ] && [ ! -e "$STATE/feat/worker-x.delta" ] \
    && echo "PASS Z8 .round/.head/.delta are reset" || { echo "FAIL Z8 counters not reset"; FAILED=$((FAILED + 1)); }
assert_contains "Z9 the old round is backed up with a timestamp suffix" "3" "$(cat "$STATE"/feat/worker-x.round.bak-* 2>/dev/null)"
out=$(GH_VIEW='{"headRefName":"feat/worker-x","isCrossRepository":false,"state":"OPEN"}' BREAK_GLASS_CR_RESET="$CRR" CR_RESET_PRIMARY="$PRIMARY" CR_RESET_GH="$TMP/bin/gh" CR_RESET_LOCK_LIB="$LOCK_LIB" bg cr-reset 5 -); rc=$?
assert_rc "Z10 break-glass cr-reset relays cr-reset.sh (nothing left to reset)" 12 "$rc"
echo 4 > "$STATE/feat/worker-x.round"
GH_VIEW='{"headRefName":"feat/worker-x","isCrossRepository":false,"state":"OPEN"}' crr 5 >/dev/null
n=$(find "$STATE/feat" -name 'worker-x.round.bak-*' | wc -l | tr -d ' ')
[ "$n" = 2 ] && echo "PASS Z11 a second reset keeps the first backup" || { echo "FAIL Z11 expected 2 round backups, got $n"; FAILED=$((FAILED + 1)); }
echo 5 > "$STATE/feat/worker-x.round"; echo def > "$STATE/feat/worker-x.head"
mkdir -p "$TMP/failmv"
cat > "$TMP/failmv/mv" <<EOF
#!/usr/bin/env bash
case "\$1" in *.round) exit 1 ;; esac
exec $(command -v mv) "\$@"
EOF
chmod +x "$TMP/failmv/mv"
PATH="$TMP/failmv:$PATH" GH_VIEW='{"headRefName":"feat/worker-x","isCrossRepository":false,"state":"OPEN"}' crr 5 >/dev/null
assert_rc "Z12 a backup that fails part-way is rc 5" 5 "$?"
[ "$(cat "$STATE/feat/worker-x.head" 2>/dev/null)" = def ] && [ "$(cat "$STATE/feat/worker-x.round" 2>/dev/null)" = 5 ] \
    && echo "PASS Z13 and the files already moved are put back" || { echo "FAIL Z13 a partial reset was left behind"; FAILED=$((FAILED + 1)); }

git -C "$PRIMARY" worktree remove --force "$TMP/wt" 2>/dev/null
echo
if [ "$FAILED" -eq 0 ]; then echo "ALL PASS"; else echo "$FAILED FAILED"; exit 1; fi
