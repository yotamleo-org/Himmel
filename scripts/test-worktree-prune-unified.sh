#!/usr/bin/env bash
# Hermetic test for the unified `worktree.sh prune --plan|--apply`.
# Scratch repo and a stub gh only; it never touches the live checkout or ~/.t3.
# Promise: fails if a merged T3 or provably stale-locked tree stays unpruned, --plan writes, or a kept tree loses work.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WORKTREE_SH="$SCRIPT_DIR/worktree.sh"
QUEUE_LOCK="$SCRIPT_DIR/handover/queue-lock.sh"

[ "$(uname -s)" != Darwin ] || { echo "SKIP: needs /proc and the Linux stale-lock rule"; exit 0; }
PASS=0
FAIL=0
bad() { echo "  FATAL SETUP: $1" >&2; exit 1; }
pass() { echo "  PASS: $1"; PASS=$((PASS+1)); }
fail() { echo "  FAIL: $1"; if [ $# -ge 2 ]; then printf '    %s\n' "$2"; fi; FAIL=$((FAIL+1)); }
expect() { local label="$1" out="$2"; shift 2; if "$@"; then pass "$label"; else fail "$label" "$out"; fi; }
is_dir() { [ -d "$1" ]; }
is_gone() { [ ! -d "$1" ]; }
has() { grep -qF -- "$2" <<<"$1"; }
hasnt() { ! grep -qF -- "$2" <<<"$1"; }
locked_in_list() { local rec; rec=$(git -C "$REPO" worktree list --porcelain | grep -A5 -F "$1" | grep '^locked'); [ -n "$rec" ]; }

TMP_ROOT=$(mktemp -d "${TMPDIR:?}/himmel-wt-unified.XXXXXX") || { echo "setup: mktemp failed" >&2; exit 1; }
SLEEPERS=()
# shellcheck disable=SC2317,SC2329  # invoked via trap
cleanup() {
    local p
    for p in ${SLEEPERS[@]+"${SLEEPERS[@]}"}; do kill "$p" 2>/dev/null || true; done
    [ -z "$TMP_ROOT" ] || rm -rf "$TMP_ROOT" 2>/dev/null || true
}
trap cleanup EXIT
# shellcheck source=scripts/lib/canon-path.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/lib/canon-path.sh"
TMP_ROOT=$(canon_path "$TMP_ROOT") || bad "canon_path"
export HOME="$TMP_ROOT/home" TMPDIR="$TMP_ROOT/tmp" HIMMEL_WORKTREE_LOG_DIR="$TMP_ROOT/worktree-logs"
mkdir -p "$TMPDIR" || bad "made-up temp folder"
unset T3_USERDATA T3CODE_HOME CLAUDE_CONFIG_DIR HIMMEL_INSTALLED_PLUGINS_JSON
mkdir -p "$HOME/.t3/userdata" || bad "made-up T3 folder"
python3 -I - "$HOME/.t3/userdata/statev2.sqlite" <<'PY' || bad "made-up T3 table"
import sqlite3, sys
con = sqlite3.connect(sys.argv[1])
con.execute("CREATE TABLE orchestration_v2_projection_threads (thread_id TEXT PRIMARY KEY, archived_at TEXT, deleted_at TEXT, payload_json TEXT)")
con.commit()
PY

REPO="$TMP_ROOT/repo"
git init -q --initial-branch=main "$REPO"
git -C "$REPO" config user.email t@test.com
git -C "$REPO" config user.name t
git -C "$REPO" config maintenance.auto false
printf 'base\n' > "$REPO/README"
printf '/ign.local\n' > "$REPO/.gitignore"
git -C "$REPO" add README .gitignore
git -C "$REPO" commit -q -m base
git -C "$REPO" remote add origin https://github.com/owner/repo.git
git -C "$REPO" update-ref refs/remotes/origin/main main

STUB_DIR="$TMP_ROOT/bin"
STATES="$TMP_ROOT/pr-states.txt"
: > "$STATES"
mkdir -p "$STUB_DIR"
cat > "$STUB_DIR/gh" <<'STUB'
#!/usr/bin/env bash
args="$*"
if grep -q "auth status" <<<"$args"; then exit 0; fi
if grep -q "repo view" <<<"$args"; then echo "owner/repo"; exit 0; fi
if grep -q "api --paginate repos/owner/repo/pulls" <<<"$args"; then
    while read -r branch state sha; do
        [ -n "$branch" ] || continue
        tip=$(git rev-parse "refs/heads/$branch" 2>/dev/null) || continue
        [ "${sha:-}" != stale ] || tip=0000000000000000000000000000000000000001
        printf 'owner/repo\t%s\t%s\t%s\n' "$branch" "$state" "$tip"
    done < "$STATES_FILE"
    exit 0
fi
exit 0
STUB
chmod +x "$STUB_DIR/gh"

mk_wt() {
    local path="$1" branch="$2"
    mkdir -p "$(dirname "$path")"
    git -C "$REPO" worktree add -q "$path" -b "$branch" >/dev/null 2>&1 || bad "worktree add $branch"
}
commit_in() { { git -C "$1" add -A && git -C "$1" commit -q -m "$2"; } || bad "commit in $1"; }

run_prune() {
    (
        export PATH="$STUB_DIR:$PATH" STATES_FILE="$STATES" FORGE=github HANDOVER_DIR="$TMP_ROOT/handover" WORKTREE_ORPHAN_HOURS="${PRUNE_IDLE_HOURS:-6}"
        cd "${PRUNE_CWD:-$REPO}" || exit 1
        set +e
        out=$(bash "$WORKTREE_SH" prune "$@" 2>&1)
        rc=$?
        printf '%s\nrc=%s\n' "$out" "$rc"
    )
}

T3="$TMP_ROOT/.t3/worktrees/proj"
W_T3_MERGED="$T3/t3-merged";  mk_wt "$W_T3_MERGED" feat/t3-merged
W_T3_OPEN="$T3/t3-open";      mk_wt "$W_T3_OPEN" feat/t3-open
W_T3_PID="$T3/t3-pid";        mk_wt "$W_T3_PID" feat/t3-pid
W_T3_FRESH="$T3/t3-fresh";    mk_wt "$W_T3_FRESH" feat/t3-fresh
W_T3_DIRTY="$T3/t3-dirty";    mk_wt "$W_T3_DIRTY" feat/t3-dirty
W_T3_NM="$T3/t3-nm";          mk_wt "$W_T3_NM" feat/t3-nm
W_T3_SRC="$T3/t3-src";        mk_wt "$W_T3_SRC" feat/t3-src
W_TMPDIR="$TMP_ROOT/himmel_tmp/scratch/wt"; mk_wt "$W_TMPDIR" feat/tmpdir
W_LOCK_A="$TMP_ROOT/wt-lock-a";        mk_wt "$W_LOCK_A" feat/lock-a
W_LOCK_MISMATCH="$TMP_ROOT/wt-lock-m"; mk_wt "$W_LOCK_MISMATCH" feat/lock-m
W_LOCK_OPEN="$TMP_ROOT/wt-lock-o";     mk_wt "$W_LOCK_OPEN" feat/lock-o
W_LOCK_NOPR="$TMP_ROOT/wt-lock-n";     mk_wt "$W_LOCK_NOPR" feat/lock-n
W_LOCK_REASON="$TMP_ROOT/wt-lock-r";    mk_wt "$W_LOCK_REASON" feat/lock-r
W_LOCK_DEAD="$TMP_ROOT/wt-lock-d";      mk_wt "$W_LOCK_DEAD" feat/lock-d
W_LOCK_LIVE="$TMP_ROOT/wt-lock-l";      mk_wt "$W_LOCK_LIVE" feat/lock-l
W_IGN_DEAD="$TMP_ROOT/wt-ign-d";  mk_wt "$W_IGN_DEAD" feat/ign-d
W_IGN_BARE="$TMP_ROOT/wt-ign-b";  mk_wt "$W_IGN_BARE" feat/ign-b
W_MERGED_LOG="$TMP_ROOT/wt-mlog"; mk_wt "$W_MERGED_LOG" feat/mlog

for w in "$W_T3_MERGED" "$W_T3_OPEN" "$W_T3_PID" "$W_T3_FRESH" "$W_T3_DIRTY" "$W_T3_NM" "$W_T3_SRC" "$W_TMPDIR" "$W_LOCK_A" "$W_LOCK_MISMATCH" "$W_LOCK_OPEN" "$W_LOCK_NOPR" "$W_LOCK_REASON" "$W_LOCK_DEAD" "$W_LOCK_LIVE" "$W_IGN_DEAD" "$W_IGN_BARE" "$W_MERGED_LOG"; do
    printf 'x\n' > "$w/work.txt"; commit_in "$w" "work in $(basename "$w")"
done
printf 'edit\n' >> "$W_T3_DIRTY/README"
mkdir -p "$TMP_ROOT/nm-target"
ln -s "$TMP_ROOT/nm-target" "$W_T3_NM/node_modules"
printf 'real source\n' > "$W_T3_SRC/new-module.js"
ln -s "$TMP_ROOT/nm-target" "$W_TMPDIR/node_modules"
for w in "$W_LOCK_A" "$W_LOCK_MISMATCH" "$W_LOCK_OPEN" "$W_LOCK_NOPR"; do git -C "$REPO" worktree lock "$w"; done
git -C "$REPO" worktree lock --reason "must keep it until publish" "$W_LOCK_REASON"
dead_pid=$(sh -c 'echo $$')
git -C "$REPO" worktree lock --reason "claude agent x (pid $dead_pid)" "$W_LOCK_DEAD"
git -C "$REPO" worktree lock --reason "claude agent x (pid $$)" "$W_LOCK_LIVE"

mkdir -p "$TMP_ROOT/handover"
doc="$TMP_ROOT/handover/doc-fresh.md"
printf -- '---\nresume_cwd: %s\ntemplate_version: 3\n---\n\n# fixture\n' "$W_T3_FRESH" > "$doc"
HANDOVER_DIR="$TMP_ROOT/handover" bash "$QUEUE_LOCK" acquire "$doc" "fixture-fresh-$$" >/dev/null 2>&1 || bad "queue-lock acquire"

printf 'keep\n' > "$W_IGN_DEAD/ign.local"
printf 'keep\n' > "$W_IGN_BARE/ign.local"
printf 'my notes\n' > "$W_MERGED_LOG/investigation.log"
git -C "$REPO" worktree lock --reason "claude agent x (pid $dead_pid)" "$W_IGN_DEAD"
git -C "$REPO" worktree lock "$W_IGN_BARE"
( cd "$W_T3_PID" && exec sleep 300 ) & SLEEPERS+=("$!")

cat > "$STATES" <<'EOF'
feat/t3-merged merged
feat/t3-open open
feat/t3-pid merged
feat/t3-fresh merged
feat/t3-dirty merged
feat/t3-nm merged
feat/t3-src merged
feat/tmpdir merged
feat/lock-a merged
feat/lock-m merged stale
feat/lock-o open
feat/lock-r merged
feat/lock-d merged
feat/lock-l merged
feat/ign-d merged
feat/ign-b merged
feat/mlog merged
EOF

snapshot() { { git -C "$REPO" worktree list --porcelain; git -C "$REPO" for-each-ref; } | cksum; }

echo "CASE 1: --plan changes nothing"
before=$(snapshot)
out=$(run_prune --plan)
after=$(snapshot)
expect "1: snapshot identical" "$out" test "$before" = "$after"
expect "1: plan lists the T3 merged tree" "$out" has "$out" "would prune feat/t3-merged"
expect "1: plan notes the stale-lock unlock" "$out" has "$out" "would prune feat/lock-a ($W_LOCK_A) after unlocking"
expect "1: nothing removed" "$out" is_dir "$W_T3_MERGED"
expect "1: lock still held" "$out" locked_in_list "$W_LOCK_A"
expect "1: remote-orphan dump skipped by default" "$out" hasnt "$out" "full accounting — remote orphans"
expect "1: skip notice" "$out" has "$out" "remote-orphan accounting skipped"

echo "CASE 2: --apply and --plan conflict"
out=$(run_prune --apply --plan)
expect "2: rc 2" "$out" has "$out" "rc=2"

echo "CASE 3: --apply"
out=$(run_prune --apply)
expect "3: merged T3 tree pruned" "$out" is_gone "$W_T3_MERGED"
expect "3: himmel_tmp tree with node_modules symlink pruned" "$out" is_gone "$W_TMPDIR"
expect "3: T3 tree with node_modules symlink pruned" "$out" is_gone "$W_T3_NM"
expect "3: T3 open PR kept" "$out" is_dir "$W_T3_OPEN"
expect "3: open PR reason line" "$out" has "$out" "KEEP clean-garden: feat/t3-open"
expect "3: T3 live process kept" "$out" is_dir "$W_T3_PID"
expect "3: live process reason line" "$out" has "$out" "likely in use by a live process"
expect "3: T3 FRESH lock kept" "$out" is_dir "$W_T3_FRESH"
expect "3: FRESH lock reason line" "$out" has "$out" "FRESH queue lock"
expect "3: T3 tracked edit kept" "$out" is_dir "$W_T3_DIRTY"
expect "3: tracked edit still there" "$out" grep -q edit "$W_T3_DIRTY/README"
expect "3: untracked source file kept" "$out" is_dir "$W_T3_SRC"
expect "3: Tier A stale lock released and pruned" "$out" is_gone "$W_LOCK_A"
expect "3: lock with a different PR head kept" "$out" is_dir "$W_LOCK_MISMATCH"
expect "3: lock with an open PR kept" "$out" is_dir "$W_LOCK_OPEN"
expect "3: lock without a PR kept" "$out" is_dir "$W_LOCK_NOPR"
expect "3: lock carrying a reason kept despite an exact merged head" "$out" is_dir "$W_LOCK_REASON"
expect "3: lock naming a dead agent pid released and pruned" "$out" is_gone "$W_LOCK_DEAD"
expect "3: lock naming a live agent pid kept" "$out" is_dir "$W_LOCK_LIVE"
expect "3: dead-pid lock with ignored user data kept" "$out" is_dir "$W_IGN_DEAD"
expect "3: reasonless lock with ignored user data kept" "$out" is_dir "$W_IGN_BARE"
expect "3: ignored user file survives" "$out" grep -q keep "$W_IGN_DEAD/ign.local"
expect "3: merged tree with a hand-written log kept" "$out" is_dir "$W_MERGED_LOG"
expect "3: mismatch lock is still locked" "$out" locked_in_list "$W_LOCK_MISMATCH"
expect "3: no remote-orphan dump" "$out" hasnt "$out" "full accounting — remote orphans"

echo "CASE 4: --report opts in to the remote-orphan accounting"
out=$(run_prune --plan --report)
expect "4: dump present" "$out" has "$out" "full accounting — remote orphans"

echo "CASE 5: Tier B (--include-landed) writes a backup ref first"
seq 1 20 | sed 's/^/line /' > "$REPO/app.txt"
git -C "$REPO" add app.txt && git -C "$REPO" commit -q -m "main gets app.txt"
git -C "$REPO" update-ref refs/remotes/origin/main main
W_LANDED="$TMP_ROOT/wt-landed"; mk_wt "$W_LANDED" feat/landed
git -C "$W_LANDED" reset -q --hard "$(git -C "$REPO" rev-parse main~1)"
seq 1 20 | sed 's/^/line /' > "$W_LANDED/app.txt"; commit_in "$W_LANDED" "same lines, different commit"
W_UNLANDED="$TMP_ROOT/wt-unlanded"; mk_wt "$W_UNLANDED" feat/unlanded
git -C "$W_UNLANDED" reset -q --hard "$(git -C "$REPO" rev-parse main~1)"
seq 1 20 | sed 's/^/other /' > "$W_UNLANDED/other.txt"; commit_in "$W_UNLANDED" "unlanded work"
W_LANDLOG="$TMP_ROOT/wt-landlog"; mk_wt "$W_LANDLOG" feat/landlog
git -C "$W_LANDLOG" reset -q --hard "$(git -C "$REPO" rev-parse main~1)"
seq 1 20 | sed 's/^/line /' > "$W_LANDLOG/app.txt"; commit_in "$W_LANDLOG" "landed lines"
printf 'my notes\n' > "$W_LANDLOG/investigation.log"
W_EMPTY="$TMP_ROOT/wt-empty"; mk_wt "$W_EMPTY" feat/just-created
W_NONL="$TMP_ROOT/wt-nonl"; mk_wt "$W_NONL" feat/nonl
git -C "$W_NONL" reset -q --hard "$(git -C "$REPO" rev-parse main~1)"
seq 1 20 | sed 's/^/line /' > "$W_NONL/app.txt"
{ echo x; seq 1 30 | sed 's/^/mine /'; } > "$W_NONL/nonl.txt"; commit_in "$W_NONL" "landed file plus unlanded lines"
printf 'x' > "$REPO/nonl.txt"
git -C "$REPO" add nonl.txt && git -C "$REPO" commit -q -m "main gets nonl.txt without a trailing newline"
git -C "$REPO" update-ref refs/remotes/origin/main main
out=$(run_prune --apply)
expect "5: landed tree kept without the flag" "$out" is_dir "$W_LANDED"
out=$(PRUNE_IDLE_HOURS=0 run_prune --plan --include-landed)
expect "5: plan names the backup ref" "$out" has "$out" "refs/himmel-prune-backup/"
expect "5: plan wrote no backup ref" "$out" test -z "$(git -C "$REPO" for-each-ref refs/himmel-prune-backup)"
landed_tip=$(git -C "$REPO" rev-parse feat/landed)
out=$(run_prune --apply --include-landed)
expect "5: a recently active landed tree is kept" "$out" is_dir "$W_LANDED"
out=$(PRUNE_IDLE_HOURS=0 run_prune --apply --include-landed)
expect "5: landed tree removed" "$out" is_gone "$W_LANDED"
expect "5: backup ref holds the old tip" "$out" test "$(git -C "$REPO" for-each-ref --format='%(objectname)' 'refs/himmel-prune-backup/*/feat/landed')" = "$landed_tip"
expect "5: unlanded tree kept" "$out" is_dir "$W_UNLANDED"
expect "5: a landed tree holding an untracked log is kept" "$out" is_dir "$W_LANDLOG"
expect "5: a just-created empty branch is not taken as landed" "$out" is_dir "$W_EMPTY"
expect "5: a landed file missing its trailing newline does not hide unlanded lines" "$out" is_dir "$W_NONL"

echo "CASE 7: a prune started inside a merged tree keeps that tree"
W_SELF="$T3/t3-self"; mk_wt "$W_SELF" feat/t3-self
printf 'x\n' > "$W_SELF/work.txt"; commit_in "$W_SELF" "work in t3-self"
printf 'feat/t3-self merged\n' >> "$STATES"
out=$(PRUNE_CWD="$W_SELF" run_prune --apply)
expect "7: the caller's own tree is kept" "$out" is_dir "$W_SELF"
expect "7: the reason names the caller's directory" "$out" has "$out" "caller's own working directory"
out=$(cd "$W_SELF" && run_prune --apply)
expect "7: a parent process sitting in the tree keeps it" "$out" is_dir "$W_SELF"
out=$(run_prune --apply)
expect "7: the same tree is pruned from the primary checkout" "$out" is_gone "$W_SELF"

echo "CASE 6: --max caps removals"
for n in 1 2 3; do
    mk_wt "$TMP_ROOT/wt-cap$n" "feat/cap$n"
    printf 'c\n' > "$TMP_ROOT/wt-cap$n/c.txt"; commit_in "$TMP_ROOT/wt-cap$n" "cap$n"
    printf 'feat/cap%s merged\n' "$n" >> "$STATES"
done
out=$(run_prune --apply --max 2)
left=0; for n in 1 2 3; do [ ! -d "$TMP_ROOT/wt-cap$n" ] || left=$((left+1)); done
expect "6: exactly one left over" "$out" test "$left" -eq 1
out=$(run_prune --apply --max 2)
left=0; for n in 1 2 3; do [ ! -d "$TMP_ROOT/wt-cap$n" ] || left=$((left+1)); done
expect "6: the next run finishes" "$out" test "$left" -eq 0

echo "CASE 8: a close sweep (--only --only-allow-unmerged) reclaims a merged T3 tree and keeps a closed one"
W_SW_OK="$T3/t3-sweep-ok"; mk_wt "$W_SW_OK" feat/t3-sweep-ok
W_SW_CL="$T3/t3-sweep-closed"; mk_wt "$W_SW_CL" feat/t3-sweep-closed
for w in "$W_SW_OK" "$W_SW_CL"; do printf 'x\n' > "$w/work.txt"; commit_in "$w" "work in $(basename "$w")"; done
printf 'feat/t3-sweep-ok merged\nfeat/t3-sweep-closed closed\n' >> "$STATES"
out=$(run_prune --only "$W_SW_CL" --only-allow-unmerged)
expect "8: a closed-PR T3 tree is kept" "$out" is_dir "$W_SW_CL"
out=$(run_prune --only "$W_SW_OK" --only-allow-unmerged)
expect "8: a T3 tree merged at the exact head is pruned" "$out" is_gone "$W_SW_OK"

echo "CASE 9: Tier B counts each line on main once"
W_REP="$TMP_ROOT/wt-rep"; mk_wt "$W_REP" feat/rep
for _ in $(seq 1 40); do echo 'repeated line'; done > "$W_REP/rep.txt"; commit_in "$W_REP" "forty copies of one line"
W_SECOND="$TMP_ROOT/wt-second"; mk_wt "$W_SECOND" feat/second
printf 'base\nbase\n' > "$W_SECOND/README"; commit_in "$W_SECOND" "a second copy of a line main already had"
W_BOTH="$TMP_ROOT/wt-both"; mk_wt "$W_BOTH" feat/both
printf '/ign.local\n/ign.local\n' > "$W_BOTH/.gitignore"; commit_in "$W_BOTH" "a second copy that main also gets"
printf 'repeated line\n' > "$REPO/rep.txt"
printf '/ign.local\n/ign.local\n' > "$REPO/.gitignore"
commit_in "$REPO" "main gets one repeated line and the second ignore copy"
git -C "$REPO" update-ref refs/remotes/origin/main main
out=$(PRUNE_IDLE_HOURS=0 run_prune --apply --include-landed)
expect "9: 40 added copies against 1 on main are not landed" "$out" is_dir "$W_REP"
expect "9: a second copy of a line the base already held is not landed" "$out" is_dir "$W_SECOND"
expect "9: a second copy that main also has is landed" "$out" is_gone "$W_BOTH"

echo "CASE 10: another process acts between the last check and the removal"
RACE_BIN="$TMP_ROOT/race-bin"; mkdir -p "$RACE_BIN"
REAL_GIT=$(command -v git) || bad "git"
export REAL_GIT REPO
REAL_MV=$(command -v mv) || bad "mv"
export REAL_MV
cat > "$RACE_BIN/relock" <<'SHIM'
#!/usr/bin/env bash
"$REAL_GIT" -C "$REPO" worktree unlock "$RACE_WT" 2>/dev/null
"$REAL_GIT" -C "$REPO" worktree lock --reason "live holder" "$RACE_WT"
SHIM
cat > "$RACE_BIN/mv" <<'SHIM'
#!/usr/bin/env bash
case "$RACE:$1" in claim:*/locked) relock ;; esac
exec "$REAL_MV" "$@"
SHIM
cat > "$RACE_BIN/git" <<'SHIM'
#!/usr/bin/env bash
race_br="feat/${RACE_WT##*/wt-}"
case "$RACE:$*" in
    commit:*"worktree remove"*"$RACE_WT")
        echo late > "$RACE_WT/late.txt"
        "$REAL_GIT" -C "$RACE_WT" add late.txt && "$REAL_GIT" -C "$RACE_WT" commit -q -m late ;;
    swap:*"worktree unlock $RACE_WT"|swap:"-C $RACE_WT rev-parse --absolute-git-dir") relock ;;
    relock:*"worktree remove"*"$RACE_WT") relock ;;
    checkout*:*"update-ref"*" -d refs/heads/$race_br "*) "$REAL_GIT" -C "$REPO" worktree add -q "$RACE_WT-other" "$race_br" ;;
    checkout-stuck:*"update-ref refs/heads/$race_br "*) exit 1 ;;
esac
exec "$REAL_GIT" "$@"
SHIM
chmod +x "$RACE_BIN/git" "$RACE_BIN/mv" "$RACE_BIN/relock"
run_race() { ( export RACE="$1" RACE_WT="$2"; shift 2; STUB_DIR="$RACE_BIN:$STUB_DIR" run_prune --apply "$@" ); }
lock_reason() { git -C "$REPO" worktree list --porcelain | awk -v p="$1" '$0 == "worktree " p { f = 1; next } /^$/ { f = 0 } f && /^locked/ { print }'; }

W_LATE="$TMP_ROOT/wt-late"; mk_wt "$W_LATE" feat/late
seq 1 20 | sed 's/^/late line /' > "$W_LATE/late-app.txt"; commit_in "$W_LATE" "landed lines"
seq 1 20 | sed 's/^/late line /' > "$REPO/late-app.txt"; commit_in "$REPO" "main gets the late-app lines"
git -C "$REPO" update-ref refs/remotes/origin/main main
out=$(PRUNE_IDLE_HOURS=0 run_race commit "$W_LATE" --include-landed)
expect "10: the race ran (Tier B backup written)" "$out" has "$out" "backed up feat/late"
expect "10: a commit made after the Tier B backup keeps its branch" "$out" test "$(git -C "$REPO" log -1 --format=%s feat/late 2>/dev/null)" = late

W_LATE_A="$TMP_ROOT/wt-late-a"; mk_wt "$W_LATE_A" feat/late-a
printf 'x\n' > "$W_LATE_A/work.txt"; commit_in "$W_LATE_A" "work"
printf 'feat/late-a merged\n' >> "$STATES"
out=$(run_race commit "$W_LATE_A")
expect "10: a late commit on a merged branch keeps its branch" "$out" test "$(git -C "$REPO" log -1 --format=%s feat/late-a 2>/dev/null)" = late

W_CHECKOUT="$TMP_ROOT/wt-checkout"; mk_wt "$W_CHECKOUT" feat/checkout
printf 'x\n' > "$W_CHECKOUT/work.txt"; commit_in "$W_CHECKOUT" "work"
checkout_tip=$(git -C "$REPO" rev-parse feat/checkout)
printf 'feat/checkout merged\n' >> "$STATES"
out=$(run_race checkout "$W_CHECKOUT")
expect "10: a branch another tree checked out during the prune is kept" "$out" test "$(git -C "$W_CHECKOUT-other" rev-parse -q --verify HEAD)" = "$checkout_tip"
W_STUCK="$TMP_ROOT/wt-stuck"; mk_wt "$W_STUCK" feat/stuck
printf 'x\n' > "$W_STUCK/work.txt"; commit_in "$W_STUCK" "work"
stuck_tip=$(git -C "$REPO" rev-parse feat/stuck)
printf 'feat/stuck merged\n' >> "$STATES"
out=$(run_race checkout-stuck "$W_STUCK")
expect "10: a branch that cannot be put back prints its recovery command" "$out" has "$out" "update-ref refs/heads/feat/stuck $stuck_tip"

for kind in swap claim relock; do
    w="$TMP_ROOT/wt-$kind"; mk_wt "$w" "feat/$kind"
    printf 'x\n' > "$w/work.txt"; commit_in "$w" "work"
    printf 'feat/%s merged\n' "$kind" >> "$STATES"
    git -C "$REPO" worktree lock "$w"
    out=$(run_race "$kind" "$w")
    expect "10: $kind: a tree whose stale lock became a live one is kept" "$out" is_dir "$w"
    expect "10: $kind: the live lock is still held" "$out" test "$(lock_reason "$w")" = "locked live holder"
done

echo "CASE 11: --no-accounting only cleans, --accounting-only only reports"
mkdir -p "$REPO/scripts" "$REPO/.git/cr-pending"
printf 'printf "STALE\\tfeat/x\\t-\\t-\\t-\\t-\\t\\n"\n' > "$REPO/scripts/unlanded-work.sh"
W_ACC="$TMP_ROOT/wt-acc"; mk_wt "$W_ACC" feat/acc
printf 'x\n' > "$W_ACC/work.txt"; commit_in "$W_ACC" "work"
printf 'feat/acc merged\n' >> "$STATES"
: > "$REPO/.git/cr-pending/feat-gone"
old_commit=$(GIT_COMMITTER_DATE='2000-01-01T00:00:00Z' git -C "$REPO" commit-tree -m old "$(git -C "$REPO" rev-parse 'main^{tree}')")
git -C "$REPO" update-ref refs/checkpoints/old-one "$old_commit"
before=$(snapshot)
out=$(run_prune --accounting-only)
expect "11: accounting-only changes no tree and no ref" "$out" test "$before" = "$(snapshot)"
expect "11: accounting-only keeps the merged tree" "$out" is_dir "$W_ACC"
expect "11: accounting-only keeps the stale marker" "$out" test -f "$REPO/.git/cr-pending/feat-gone"
expect "11: accounting-only prints the kept accounting" "$out" has "$out" "full accounting — kept worktrees"
expect "11: accounting-only prints the unlanded report" "$out" has "$out" "STALE=1"
expect "11: accounting-only runs no prune phase" "$out" hasnt "$out" "prune summary"
full=$(run_prune --plan)
expect "11: without the option both reports still print" "$full" has "$full" "full accounting — kept worktrees"
expect "11: without the option the unlanded report still prints" "$full" has "$full" "STALE=1"
out=$(run_prune --no-accounting)
expect "11: no-accounting prunes the merged tree" "$out" is_gone "$W_ACC"
expect "11: no-accounting sweeps the stale marker" "$out" test ! -e "$REPO/.git/cr-pending/feat-gone"
expect "11: no-accounting deletes the old checkpoint ref" "$out" test -z "$(git -C "$REPO" for-each-ref refs/checkpoints/old-one)"
expect "11: no-accounting prints the cleanup summary" "$out" has "$out" "prune summary"
expect "11: no-accounting prints no accounting" "$out" hasnt "$out" "accounting"
expect "11: no-accounting prints no unlanded report" "$out" hasnt "$out" "unlanded"
for bad_args in "--no-accounting --accounting-only" "--no-accounting --report" "--accounting-only --apply" "--accounting-only --report" "--accounting-only --max 1"; do
    # shellcheck disable=SC2086
    out=$(run_prune $bad_args)
    expect "11: $bad_args is refused" "$out" has "$out" "rc=2"
done

echo
echo "worktree-prune-unified: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
