#!/usr/bin/env bash
# shellcheck disable=SC2329,SC2317,SC2016
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TICK="$SCRIPT_DIR/post-merge-refresh.sh"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
BUSY_FIXTURE="$REPO_ROOT/scripts/lib/fixtures/qmd-update-busy-output.txt"
GOLDEN_INDEX="$REPO_ROOT/scripts/lib/fixtures/qmd-collection-golden/index.yml"

PASS=0
FAIL=0
TMP_ROOT=""

cleanup() {
    local p
    if [ -n "$TMP_ROOT" ] && [ -f "$TMP_ROOT/bg.pids" ]; then
        while read -r p; do kill "$p" 2>/dev/null || true; done < "$TMP_ROOT/bg.pids"
    fi
    if [ -n "$TMP_ROOT" ] && [ -d "$TMP_ROOT" ]; then rm -rf "$TMP_ROOT" 2>/dev/null || true; fi
}
trap cleanup EXIT

pass() { echo "  PASS: $1"; PASS=$((PASS+1)); }
fail() { echo "  FAIL: $1"; if [ $# -ge 2 ]; then printf '    %s\n' "$2"; fi; FAIL=$((FAIL+1)); }
assert_eq() {
    if [ "$2" = "$3" ]; then pass "$1"; else fail "$1" "want '$2', got '$3'"; fi
}
assert_contains() {
    if grep -qF -- "$2" <<<"$3"; then pass "$1"; else fail "$1" "missing: $2 in: $(printf '%s' "$3" | head -c 400)"; fi
}
assert_not_contains() {
    if grep -qF -- "$2" <<<"$3"; then fail "$1" "unexpected: $2"; else pass "$1"; fi
}

TMP_ROOT=$(mktemp -d "${TMPDIR:-/tmp}/pmr-test.XXXXXX") || exit 1
export HOME="$TMP_ROOT/home"
mkdir -p "$HOME"
export XDG_CACHE_HOME="$HOME/.cache" XDG_CONFIG_HOME="$HOME/.config"
unset GRAPHIFY_OUT INDEX_PATH QMD_INDEX_PATH QMD_CONFIG_DIR HIMMEL_FLOW_RUNS_LEDGER HIMMEL_KEYWORD_LAG_LEDGER 2>/dev/null || true

BASE=1800000000
NOW=$BASE
TICK_OUT=""
TICK_RC=0
C=""
W0=""
LAST=""
TICK_BIN="$TICK"

g() { git -c user.name=t -c user.email=t@t -c commit.gpgsign=false -c core.hooksPath=/dev/null "$@"; }

livepid() { sleep 600 >/dev/null 2>&1 & echo $! >> "$TMP_ROOT/bg.pids"; echo $!; }
deadpid() { local p; sh -c 'exit 0' & p=$!; wait "$p" 2>/dev/null; echo "$p"; }

mkcase() {
    C="$TMP_ROOT/$1"
    mkdir -p "$C/primary" "$C/state" "$C/bin" "$C/cfg" "$C/cache"
    g init -q "$C/primary" 2>/dev/null
    git -C "$C/primary" symbolic-ref HEAD refs/heads/main
    TICK_BIN="$TICK"
    cm "$BASE" README.md
    W0="$LAST"
    : > "$C/calls.log"
    : > "$C/crontab"
    sed 's/^  golden:/  himmel:/' "$GOLDEN_INDEX" > "$C/cfg/index.yml"
    : > "$C/cache/index.sqlite"
    printf 'ok' > "$C/qmd.mode"
    cat > "$C/bin/qmd" <<'STUB'
#!/bin/sh
c="$PMR_CASE"
echo "qmd $* busy=${QMD_SQLITE_BUSY_TIMEOUT:-unset} nice=$(nice)" >> "$c/calls.log"
echo "${QMD_REINDEX_EMBED_MAX_SECS:-unset}" > "$c/embedmax"
if [ "$1" = embed ]; then
  case "$(cat "$c/qmd.mode" 2>/dev/null)" in
    embedbusy) echo "Another embed process is already running"; exit 1 ;;
    embedfail) echo "qmd: embed boom"; exit 1 ;;
  esac
  n=$(cat "$c/embed.n" 2>/dev/null || echo 0); echo $((n + 1)) > "$c/embed.n"
  if [ "$n" = 0 ]; then echo "Embedded 3 chunks"; else echo "All content hashes already have embeddings"; fi
  exit 0
fi
case "$(cat "$c/qmd.mode" 2>/dev/null)" in
  busy) cat "$PMR_BUSY_FIXTURE"; exit 1 ;;
  fail) echo "qmd: boom"; exit 1 ;;
  timeout) exit 124 ;;
  hang) trap '' TERM; sleep 8; echo alive > "$c/survived"; exit 0 ;;
  breakstate) mv "$c/state" "$c/state.gone" && : > "$c/state" ;;
  shadir) rm -f "$c/state/qmd_head_sha"; mkdir "$c/state/qmd_head_sha"; chmod 555 "$c/state/qmd_head_sha" ;;
  move)
    mkdir -p "$c/primary/docs"; echo "$$" > "$c/primary/docs/moved.md"
    git -C "$c/primary" add docs/moved.md
    GIT_AUTHOR_DATE="@$(cat "$c/move.epoch")" GIT_COMMITTER_DATE="@$(cat "$c/move.epoch")" \
      git -c user.name=t -c user.email=t@t -c commit.gpgsign=false -C "$c/primary" commit -q -m moved
    ;;
esac
exit 0
STUB
    cat > "$C/bin/lag.py" <<'STUB'
import os, sys
open(os.environ["PMR_CASE"] + "/calls.log", "a").write("lag " + " ".join(sys.argv[1:]) + "\n")
STUB
    cat > "$C/bin/alert" <<'STUB'
#!/bin/sh
echo "$*" >> "$PMR_CASE/alerts.log"
STUB
    chmod +x "$C/bin/qmd" "$C/bin/alert"
    : > "$C/alerts.log"
}

cm() {
    local ep="$1" p; shift
    for p in "$@"; do
        mkdir -p "$C/primary/$(dirname "$p")"
        echo "$ep $RANDOM" > "$C/primary/$p"
        git -C "$C/primary" add -- "$p"
    done
    GIT_AUTHOR_DATE="@$ep +0000" GIT_COMMITTER_DATE="@$ep +0000" g -C "$C/primary" commit -q -m "c$ep"
    LAST=$(git -C "$C/primary" rev-parse HEAD)
}

head_sha() { git -C "$C/primary" rev-parse refs/heads/main; }

seed() { printf '%s\n' "$W0" > "$C/state/qmd_head_sha"; }

tick() {
    local halves="$1"; shift
    TICK_OUT=$(env HOME="$HOME" PMR_CASE="$C" PMR_BUSY_FIXTURE="$BUSY_FIXTURE" \
        PMR_QMD="$C/bin/qmd" PMR_PRIMARY="$C/primary" PMR_STATE="$C/state" \
        PMR_NOW="$NOW" PMR_LOAD=0 PMR_ALERT="$C/bin/alert" PMR_REINDEX_LOCK="$C/reindex.lock" \
        PMR_LAG="$C/bin/lag.py" QMD_CONFIG_DIR="$C/cfg" INDEX_PATH="$C/cache/index.sqlite" \
        PMR_REINDEX="$SCRIPT_DIR/qmd-reindex.sh" QMD_REINDEX_BUSY_WAIT_SECS=0 \
        HIMMEL_FLOW_RUNS_LEDGER="$C/flow.jsonl" PMR_CRONTAB="cat $C/crontab" "$@" \
        bash -c 'PMR_ARMED_PID=$$; export PMR_ARMED_PID; bash "$@"; rc=$?; exit "$rc"' runner "$TICK_BIN" --halves "$halves" 2>&1)
    TICK_RC=$?
}

ncalls() { local n; n=$(grep -c -- "^$1" "$C/calls.log" 2>/dev/null) || n=0; [ -n "$n" ] || n=0; echo "$n"; }
nalerts() { local n; n=$(grep -c -- "$1" "$C/alerts.log" 2>/dev/null) || n=0; [ -n "$n" ] || n=0; echo "$n"; }
nrows() { local n; n=$(grep -c -- "$1" "$C/flow.jsonl" 2>/dev/null) || n=0; [ -n "$n" ] || n=0; echo "$n"; }
sha_of_qmd() { cat "$C/state/qmd_head_sha" 2>/dev/null || echo none; }
mtime_of() { stat -c %Y "$1" 2>/dev/null || stat -f %m "$1" 2>/dev/null || echo "?"; }
sum256() {
    if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | cut -d' ' -f1; else shasum -a 256 "$1" | cut -d' ' -f1; fi
}

mk_tick_tree() {
    local d="$1" f
    mkdir -p "$d/scripts/luna" "$d/scripts/lib" "$d/bin"
    cp "$TICK" "$d/scripts/luna/post-merge-refresh.sh" 2>/dev/null || true
    for f in "$REPO_ROOT"/scripts/lib/*; do ln -s "$f" "$d/scripts/lib/$(basename "$f")" 2>/dev/null || true; done
    printf '#!/bin/sh\necho "claude $*" >> "%s/sentinel.log"\nexit 99\n' "$d" > "$d/bin/claude"
    chmod +x "$d/bin/claude"
    : > "$d/sentinel.log"
}

short_deadline_tick() {
    local tree="$TMP_ROOT/$1-tree"
    mk_tick_tree "$tree"
    sed 's/^REFRESH_DEADLINE_SECS=900$/REFRESH_DEADLINE_SECS=3/' "$TICK" > "$tree/scripts/luna/post-merge-refresh.sh"
    TICK_BIN="$tree/scripts/luna/post-merge-refresh.sh"
    NOW=$((BASE+1000)); tick search QMD_TIMEOUT_SECS=25 QMD_KILL_GRACE_SECS=1
    TICK_BIN="$TICK"
}

row_deadline_kills_the_whole_tree() {
    mkcase tree; seed; cm $((BASE+100)) docs/a.md
    printf 'hang' > "$C/qmd.mode"
    short_deadline_tick tree
    sleep 9
    assert_eq "deadline_kills_the_whole_tree: no qmd child outlives the refresh deadline" "dead" "$([ -e "$C/survived" ] && echo alive || echo dead)"
    assert_contains "deadline_kills_the_whole_tree: the run is a deadline failure" "keyword fail rc=124" "$TICK_OUT"
    assert_eq "deadline_kills_the_whole_tree: the watermark holds" "$W0" "$(sha_of_qmd)"
}

row_fast_run_under_deadline_is_clean() {
    mkcase fast; seed; cm $((BASE+100)) docs/a.md
    short_deadline_tick fast
    assert_contains "fast_run_under_deadline_is_clean: the run is ok" "keyword ok" "$TICK_OUT"
    assert_eq "fast_run_under_deadline_is_clean: the watermark moves" "$(head_sha)" "$(sha_of_qmd)"
}

row_index_writer_lock_skips_keyword() {
    if [ ! -r /proc/locks ]; then echo "  SKIP: index_writer_lock_skips_keyword needs /proc/locks"; return 0; fi
    mkcase writer; seed; cm $((BASE+100)) docs/a.md
    : > "$C/cache/index.sqlite-shm"
    python3 -I -c 'import fcntl,sys,time
f=open(sys.argv[1],"r+b"); fcntl.lockf(f, fcntl.LOCK_EX, 1, 120); open(sys.argv[2],"w").close(); time.sleep(600)' \
        "$C/cache/index.sqlite-shm" "$C/locked" >/dev/null 2>&1 &
    local holder=$! i=0
    echo "$holder" >> "$TMP_ROOT/bg.pids"
    while [ ! -e "$C/locked" ] && [ "$i" -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
    NOW=$((BASE+1000)); tick search
    assert_eq "index_writer_lock_skips_keyword: no qmd call while another writer holds the lock" 0 "$(ncalls qmd)"
    assert_contains "index_writer_lock_skips_keyword: skip logged" "keyword skip=writer-lock" "$TICK_OUT"
    assert_eq "index_writer_lock_skips_keyword: the watermark holds" "$W0" "$(sha_of_qmd)"
    kill "$holder" 2>/dev/null; wait "$holder" 2>/dev/null
    NOW=$((BASE+1300)); tick search
    assert_eq "index_writer_lock_skips_keyword: the next tick runs once the lock is free" "$(head_sha)" "$(sha_of_qmd)"
}

echo "== post-merge-refresh.sh =="

row_quiet_window_holds() {
    mkcase quiet; seed; cm $((BASE+1000)) docs/a.md
    NOW=$((BASE+1060)); tick search
    assert_eq "quiet_window_holds: keyword not run inside the window" 0 "$(ncalls 'qmd update')"
    assert_contains "quiet_window_holds: keyword hold logged" "keyword hold=" "$TICK_OUT"
    assert_eq "quiet_window_holds: keyword watermark stays" "$W0" "$(sha_of_qmd)"
    assert_eq "quiet_window_holds: exit 0" 0 "$TICK_RC"
    NOW=$((BASE+1090)); tick search
    assert_eq "quiet_window_holds: keyword fires once the newest is 90 s old" 1 "$(ncalls 'qmd update')"
}

row_max_wait_fires() {
    mkcase maxwait; seed; cm $((BASE+100)) docs/a.md; cm $((BASE+650)) docs/b.md
    NOW=$((BASE+700)); tick search
    assert_eq "max_wait_fires: keyword fires at the oldest's 600 s" 1 "$(ncalls 'qmd update')"
    mkcase maxwait2; seed; cm $((BASE+101)) docs/a.md; cm $((BASE+650)) docs/b.md
    NOW=$((BASE+700)); tick search
    assert_eq "max_wait_fires: 599 s old and a fresh newest holds" 0 "$(ncalls 'qmd update')"
}

row_burst_fires_once() {
    mkcase burst; seed; cm $((BASE+100)) docs/a.md; cm $((BASE+200)) docs/b.md; cm $((BASE+300)) docs/c.md
    NOW=$((BASE+1000)); tick search
    assert_eq "burst_fires_once: three merges, one keyword run" 1 "$(ncalls 'qmd update')"
    tick search
    assert_eq "burst_fires_once: a second tick runs no keyword" 1 "$(ncalls 'qmd update')"
}

row_ignored_merges_count_for_neither() {
    mkcase ignored1; seed; cm $((BASE+100)) docs/a.md; cm $((BASE+1700)) graphify-out/x.md
    NOW=$((BASE+1750)); tick search
    assert_eq "ignored_merges_count_for_neither: an ignored newest merge does not hold the keyword run" 1 "$(ncalls 'qmd update')"
    mkcase ignored2; seed; cm $((BASE+100)) graphify-out/x.md; cm $((BASE+1850)) docs/a.md
    NOW=$((BASE+1900)); tick search
    assert_eq "ignored_merges_count_for_neither: an ignored oldest merge does not start the max wait" 0 "$(ncalls 'qmd update')"
}

row_delayed_pull_fires_once() {
    mkcase delayed; seed; cm $((BASE+10)) docs/a.md
    NOW=$((BASE+7200)); tick search
    assert_eq "delayed_pull_fires_once: a merge seen late fires at once" 1 "$(ncalls 'qmd update')"
    NOW=$((BASE+7500)); tick search
    assert_eq "delayed_pull_fires_once: not again" 1 "$(ncalls 'qmd update')"
}

row_failed_refresh_keeps_watermark() {
    mkcase failwm; seed; cm $((BASE+100)) docs/a.md
    printf 'fail' > "$C/qmd.mode"
    NOW=$((BASE+1000)); tick search
    assert_contains "failed_refresh_keeps_watermark: keyword fail logged" "keyword fail rc=3" "$TICK_OUT"
    assert_eq "failed_refresh_keeps_watermark: keyword watermark stays" "$W0" "$(sha_of_qmd)"
    assert_eq "failed_refresh_keeps_watermark: a failed run still exits 0" 0 "$TICK_RC"
}

row_tree_moved_during_run() {
    mkcase moved1; seed; cm $((BASE+100)) docs/a.md; local m1="$LAST"
    printf 'move' > "$C/qmd.mode"; echo $((BASE+1010)) > "$C/move.epoch"
    NOW=$((BASE+1000)); tick search
    assert_eq "tree_moved_during_run: keyword watermark is the sha read before the run" "$m1" "$(sha_of_qmd)"
    if [ "$(head_sha)" != "$m1" ]; then pass "tree_moved_during_run: main moved during the run"; else fail "tree_moved_during_run: main did not move"; fi
    printf 'ok' > "$C/qmd.mode"
    NOW=$((BASE+3000)); tick search
    assert_eq "tree_moved_during_run: the merge made during the run is seen by the next tick" 2 "$(ncalls 'qmd update')"
    assert_eq "tree_moved_during_run: keyword then settles at the new main" "$(head_sha)" "$(sha_of_qmd)"
}

row_range_with_nothing_moves_watermark() {
    mkcase nothing; seed; cm $((BASE+100)) graphify-out/x.md
    NOW=$((BASE+1000)); tick search
    assert_eq "range_with_nothing_moves_watermark: keyword watermark moves to main" "$(head_sha)" "$(sha_of_qmd)"
    assert_eq "range_with_nothing_moves_watermark: no keyword run" 0 "$(ncalls 'qmd update')"
    assert_contains "range_with_nothing_moves_watermark: the move is logged" "keyword nothing" "$TICK_OUT"
    assert_not_contains "range_with_nothing_moves_watermark: not a hold" "keyword hold=" "$TICK_OUT"
}

row_seeds_without_running() {
    mkcase seeds; cm $((BASE+100)) docs/a.md
    NOW=$((BASE+5000)); tick search
    assert_eq "no_watermark_runs_whole: keyword watermark lands at main" "$(head_sha)" "$(sha_of_qmd)"
    assert_eq "no_watermark_runs_whole: one keyword run" 1 "$(ncalls 'qmd update')"
    assert_contains "no_watermark_runs_whole: logged" "keyword no watermark; running whole" "$TICK_OUT"
    assert_eq "no_watermark_runs_whole: a whole run leaves no path list" "absent" "$([ -e "$C/state/qmd.paths" ] && echo present || echo absent)"
}

row_non_ancestor_runs_once() {
    mkcase nonanc; cm $((BASE+100)) docs/a.md
    local orphan tree
    tree=$(git -C "$C/primary" write-tree)
    orphan=$(GIT_AUTHOR_DATE="@$BASE +0000" GIT_COMMITTER_DATE="@$BASE +0000" g -C "$C/primary" commit-tree "$tree" -m orphan)
    printf '%s\n' "$orphan" > "$C/state/qmd_head_sha"
    NOW=$((BASE+120)); tick search
    assert_eq "non_ancestor_runs_once: keyword runs at once" 1 "$(ncalls 'qmd update')"
    assert_eq "non_ancestor_runs_once: keyword watermark set to main" "$(head_sha)" "$(sha_of_qmd)"
    NOW=$((BASE+500)); tick search
    assert_eq "non_ancestor_runs_once: and only once" 1 "$(ncalls 'qmd update')"
}

mk_lock() {
    local prefix="$1" pid="$2" acquired="$3"
    mkdir -p "$C/state/$prefix.lock"
    printf '%s\n' "$pid" > "$C/state/$prefix.lock/pid"
    printf 'other-run\n' > "$C/state/$prefix.lock/owner"
    printf '%s\n' "$acquired" > "$C/state/$prefix.lock/acquired"
}

row_dead_lock_refuses_loud() {
    mkcase deadlock; seed; cm $((BASE+100)) docs/a.md
    local dp; dp=$(deadpid)
    mk_lock qmd "$dp" $((BASE+50))
    NOW=$((BASE+1000)); tick search
    assert_eq "dead_lock_refuses_loud: no keyword run" 0 "$(ncalls 'qmd update')"
    if [ -d "$C/state/qmd.lock" ]; then pass "dead_lock_refuses_loud: a dead holder's lock is never taken over"; else fail "dead_lock_refuses_loud: the lock directory was removed"; fi
    assert_contains "dead_lock_refuses_loud: the refusal names the lock" "ERR" "$TICK_OUT"
    assert_contains "dead_lock_refuses_loud: keyword alert raised" "post-merge-keyword" "$(cat "$C/alerts.log")"
}

row_live_lock_skips() {
    mkcase livelock; seed; cm $((BASE+100)) docs/a.md
    local lp; lp=$(livepid)
    mk_lock qmd "$lp" $((BASE+900))
    NOW=$((BASE+1000)); tick search
    assert_eq "live_lock_skips: no keyword run" 0 "$(ncalls 'qmd update')"
    assert_contains "live_lock_skips: skip logged" "keyword skip=live-lock" "$TICK_OUT"
    assert_eq "live_lock_skips: a fresh holder raises no alert" 0 "$(nalerts 'fail')"
    if [ -d "$C/state/qmd.lock" ]; then pass "live_lock_skips: the lock stays"; else fail "live_lock_skips: the lock was removed"; fi
}

row_lock_past_30_min_alerts_once() {
    mkcase longlock; seed; cm $((BASE+100)) docs/a.md
    local lp; lp=$(livepid)
    mk_lock qmd "$lp" $((BASE+100))
    NOW=$((BASE+2200)); tick search
    NOW=$((BASE+2500)); tick search
    assert_eq "lock_past_30_min_alerts_once: one alert across two ticks" 1 "$(nalerts 'fail post-merge-keyword')"
    assert_eq "lock_past_30_min_alerts_once: still no run" 0 "$(ncalls 'qmd update')"
}

row_lock_alert_names_pid() {
    mkcase lockpid; seed; cm $((BASE+100)) docs/a.md
    local lp; lp=$(livepid)
    mk_lock qmd "$lp" $((BASE+100))
    NOW=$((BASE+2200)); tick search
    assert_contains "lock_alert_names_pid: the 30-minute alert names the holder's pid" "live pid $lp" "$(grep 'fail post-merge-keyword' "$C/alerts.log")"
}

row_lock_released_when_state_write_dies() {
    if [ "$(id -u)" = 0 ]; then echo "  SKIP: lock_released_when_state_write_dies needs a non-root user"; return 0; fi
    mkcase lockdie; seed; cm $((BASE+100)) docs/a.md
    printf 'shadir' > "$C/qmd.mode"
    NOW=$((BASE+1000)); tick search
    assert_eq "lock_released_when_state_write_dies: the failed write stops the tick" 1 "$TICK_RC"
    assert_contains "lock_released_when_state_write_dies: and names what it could not write" "ERR cannot write" "$TICK_OUT"
    assert_eq "lock_released_when_state_write_dies: the keyword lock is gone" "absent" "$([ -e "$C/state/qmd.lock" ] && echo present || echo absent)"
    chmod 755 "$C/state/qmd_head_sha" 2>/dev/null || true
}

row_reindex_lock_live_skips_keyword() {
    mkcase reidxlive; seed; cm $((BASE+100)) docs/a.md
    local lp; lp=$(livepid)
    mkdir -p "$C/reindex.lock"; printf '%s\n' "$lp" > "$C/reindex.lock/pid"
    NOW=$((BASE+1000)); tick search
    assert_eq "reindex_lock_live_skips_keyword: no keyword run" 0 "$(ncalls 'qmd update')"
    assert_contains "reindex_lock_live_skips_keyword: skip logged" "keyword skip=reindex-lock" "$TICK_OUT"
}

row_reindex_lock_dead_does_not_skip() {
    mkcase reidxdead; seed; cm $((BASE+100)) docs/a.md
    local dp; dp=$(deadpid)
    mkdir -p "$C/reindex.lock"; printf '%s\n' "$dp" > "$C/reindex.lock/pid"
    NOW=$((BASE+1000)); tick search
    assert_eq "reindex_lock_dead_does_not_skip: keyword runs" 1 "$(ncalls 'qmd update')"
}

row_merge_runs_embed_once() {
    mkcase embedonce; seed; cm $((BASE+100)) docs/a.md
    NOW=$((BASE+1000)); tick search
    assert_eq "merge_runs_embed_once: one scoped update" 1 "$(ncalls 'qmd update -c himmel ')"
    assert_eq "merge_runs_embed_once: the embed runs bare (work pass, then the verify pass)" 2 "$(grep -c '^qmd embed busy=' "$C/calls.log")"
    assert_contains "merge_runs_embed_once: the run is logged ok" "keyword ok" "$TICK_OUT"
    assert_eq "merge_runs_embed_once: the keyword watermark moves to main" "$(head_sha)" "$(sha_of_qmd)"
    NOW=$((BASE+1300)); tick search
    assert_eq "merge_runs_embed_once: a later tick with no new merge embeds nothing more" 2 "$(grep -c '^qmd embed' "$C/calls.log")"
    cm $((BASE+1400)) docs/b.md
    NOW=$((BASE+2100)); tick search
    assert_eq "merge_runs_embed_once: the next merge embeds again" 4 "$(grep -c '^qmd embed' "$C/calls.log")"
}

row_reindex_lock_live_skips_embed() {
    mkcase reidxembed; seed; cm $((BASE+100)) docs/a.md
    local lp; lp=$(livepid)
    mkdir -p "$C/reindex.lock"; printf '%s\n' "$lp" > "$C/reindex.lock/pid"
    NOW=$((BASE+1000)); tick search
    assert_eq "reindex_lock_live_skips_embed: no embed while the 05:00 reindex holds its lock" 0 "$(ncalls 'qmd embed')"
    assert_eq "reindex_lock_live_skips_embed: no qmd call at all" 0 "$(ncalls qmd)"
    assert_contains "reindex_lock_live_skips_embed: skip logged" "keyword skip=reindex-lock" "$TICK_OUT"
    assert_eq "reindex_lock_live_skips_embed: the watermark holds for the next tick" "$W0" "$(sha_of_qmd)"
}

row_embed_busy_is_skip() {
    mkcase embedbusy; seed; cm $((BASE+100)) docs/a.md
    printf 'embedbusy' > "$C/qmd.mode"
    NOW=$((BASE+1000)); tick search
    assert_contains "embed_busy_is_skip: another embed holding its lock reads as a skip" "keyword skip=embed-busy" "$TICK_OUT"
    assert_not_contains "embed_busy_is_skip: not a failure" "keyword fail" "$TICK_OUT"
    assert_eq "embed_busy_is_skip: exit 0" 0 "$TICK_RC"
    assert_eq "embed_busy_is_skip: the watermark holds" "$W0" "$(sha_of_qmd)"
    assert_eq "embed_busy_is_skip: no failure counted" "" "$(cat "$C/state/keyword.fails" 2>/dev/null)"
    printf 'ok' > "$C/qmd.mode"
    NOW=$((BASE+1300)); tick search
    assert_eq "embed_busy_is_skip: no backoff, the next tick embeds" "$(head_sha)" "$(sha_of_qmd)"
}

row_failed_embed_is_handled() {
    mkcase embedfail; seed; cm $((BASE+100)) docs/a.md
    printf 'embedfail' > "$C/qmd.mode"
    NOW=$((BASE+1000)); tick search
    assert_contains "failed_embed_is_handled: the failed embed is a logged failure" "keyword fail rc=4" "$TICK_OUT"
    assert_eq "failed_embed_is_handled: the tick still exits 0" 0 "$TICK_RC"
    assert_eq "failed_embed_is_handled: the watermark holds so the retry embeds the merge" "$W0" "$(sha_of_qmd)"
    assert_eq "failed_embed_is_handled: one failure counted" "1" "$(cat "$C/state/keyword.fails" 2>/dev/null)"
    assert_eq "failed_embed_is_handled: a retry is set 5 minutes out" "$((BASE+1000+300))" "$(cat "$C/state/keyword.retry" 2>/dev/null)"
    NOW=$((BASE+1100)); tick search
    assert_contains "failed_embed_is_handled: inside the backoff the embed is held" "keyword hold=backoff" "$TICK_OUT"
}

row_no_paid_call() {
    mkcase nopaid; seed; cm $((BASE+100)) docs/a.md src/a.sh
    local tree="$TMP_ROOT/nopaid-tree"
    mk_tick_tree "$tree"
    TICK_BIN="$tree/scripts/luna/post-merge-refresh.sh"
    NOW=$((BASE+1000)); tick search PATH="$tree/bin:$PATH"
    assert_eq "no_paid_call: the tick ran" 1 "$(ncalls 'qmd update')"
    local verbs; verbs=$(grep '^qmd ' "$C/calls.log" | sed 's/ busy=.*//' | sort -u)
    assert_eq "no_paid_call: the only qmd verbs are update -c himmel and the bare embed" "qmd embed
qmd update -c himmel" "$verbs"
    assert_eq "no_paid_call: claude never ran" "" "$(cat "$tree/sentinel.log")"
    TICK_BIN="$TICK"
}

row_stamp_untouched() {
    mkcase stamps; seed; cm $((BASE+100)) docs/a.md src/a.sh
    printf 'stamp-bytes\n' > "$C/cache/refresh-stamp"; printf 'rc=0\nsummary=x\n' > "$C/cache/reindex-state"
    touch -t 202001010000 "$C/cache/refresh-stamp" "$C/cache/reindex-state"
    local before; before="$(cksum < "$C/cache/refresh-stamp") $(mtime_of "$C/cache/refresh-stamp") $(cksum < "$C/cache/reindex-state") $(mtime_of "$C/cache/reindex-state")"
    NOW=$((BASE+1000)); tick search
    local after; after="$(cksum < "$C/cache/refresh-stamp") $(mtime_of "$C/cache/refresh-stamp") $(cksum < "$C/cache/reindex-state") $(mtime_of "$C/cache/reindex-state")"
    assert_eq "stamp_untouched: the refresh ran" 1 "$(ncalls 'qmd update')"
    assert_eq "stamp_untouched: refresh stamp and reindex-state keep their bytes and mtime" "$before" "$after"
}

row_no_merge_path_caller() {
    local allow='^(scripts/luna/(post-merge-refresh\.sh|test-post-merge-refresh\.sh|post-merge-cadence\.sh|test-post-merge-cadence\.sh|keyword-lag\.py|test-keyword-lag\.sh)|scripts/cleanup/(test-)?retire-map-jobs\.sh|scripts/evidence/drivers/himmel/14584\.sh$|scripts/himmelctl/test/test-config-feed\.sh$|scripts/lib/(observability-registry|test-observability-registry)\.sh|scripts/test-himmel-doctor\.sh$|scripts/observability/(ledgers\.json|registry\.d/40-state\.json)|scripts/ci/suite-durations\.tsv|scripts/station-ops/bypass-flag-tiers\.tsv|scripts/ci/fixtures/ledger-drift-2026-11-25/|scripts/eval/lane-quality/tasks/[^/]+/(fixture/prompt\.md|task\.json)$|scripts/eval/prose-ablation/marks/[^/]+\.tsv$|docs/)'
    local hits
    hits=$(git -C "$REPO_ROOT" grep -l -e 'post-merge-refresh' -e 'PostMergeRefresh' 2>/dev/null | grep -Ev "$allow" || true)
    local doctor='scripts/lib/doctor-luna-checks.sh' rest
    rest=$(sed -E 's#state/post-merge-refresh([}"]|$)#\1#g' "$REPO_ROOT/$doctor" | grep -e 'post-merge-refresh' -e 'PostMergeRefresh' || true)
    hits=$(printf '%s\n' "$hits" | grep -Fvx "$doctor" || true)
    [ -z "$rest" ] || hits="${hits:+$hits
}$doctor: $rest"
    assert_eq "no_merge_path_caller: only the tick, its verb, its tests, its docs, the duration ledger, its dated fixtures, the update driver, the config feed test, the mined eval task text and the prose-ablation mark tables name it" "" "$hits"
}

row_third_failure_alerts() {
    mkcase third; seed; cm $((BASE+100)) docs/a.md
    printf 'fail' > "$C/qmd.mode"
    NOW=$((BASE+1000)); tick search
    NOW=$((BASE+1300)); tick search
    assert_eq "third_failure_alerts: no alert after two failures" 0 "$(nalerts 'fail post-merge-keyword')"
    NOW=$((BASE+1900)); tick search
    assert_eq "third_failure_alerts: the third failure alerts" 1 "$(nalerts 'fail post-merge-keyword')"
}

row_success_clears() {
    mkcase succ; seed; cm $((BASE+100)) docs/a.md
    printf 'fail' > "$C/qmd.mode"
    NOW=$((BASE+1000)); tick search
    NOW=$((BASE+1300)); tick search
    NOW=$((BASE+1900)); tick search
    printf 'ok' > "$C/qmd.mode"
    NOW=$((BASE+4000)); tick search
    assert_contains "success_clears: an ok run clears the alert" "clear post-merge-keyword" "$(cat "$C/alerts.log")"
    cm $((BASE+4100)) docs/b.md; printf 'fail' > "$C/qmd.mode"
    NOW=$((BASE+5000)); tick search
    assert_eq "success_clears: the streak restarted, one failure does not alert again" 1 "$(nalerts 'fail post-merge-keyword')"
}

row_hold_neither_alerts_nor_clears() {
    mkcase holdnc; seed; cm $((BASE+100)) docs/a.md
    printf 'fail' > "$C/qmd.mode"
    NOW=$((BASE+1000)); tick search
    NOW=$((BASE+1300)); tick search
    NOW=$((BASE+1400)); tick search
    assert_contains "hold_neither_alerts_nor_clears: a backoff tick is a hold" "keyword hold=backoff" "$TICK_OUT"
    assert_eq "hold_neither_alerts_nor_clears: no alert from a hold" 0 "$(nalerts 'fail post-merge-keyword')"
    assert_eq "hold_neither_alerts_nor_clears: no clear from a hold" 0 "$(nalerts 'clear post-merge-keyword')"
    NOW=$((BASE+1900)); tick search
    assert_eq "hold_neither_alerts_nor_clears: the hold kept the streak, so the third failure alerts" 1 "$(nalerts 'fail post-merge-keyword')"
}

row_twelve_skips_alert() {
    mkcase twelve; seed; cm $((BASE+100)) docs/a.md
    printf 'busy' > "$C/qmd.mode"
    local i
    for i in 1 2 3 4 5 6 7 8 9 10 11; do NOW=$((BASE+1000+300*i)); tick search; done
    assert_eq "twelve_skips_alert: no alert after eleven skips" 0 "$(nalerts 'fail post-merge-keyword')"
    NOW=$((BASE+1000+300*12)); tick search
    assert_eq "twelve_skips_alert: the twelfth skip alerts" 1 "$(nalerts 'fail post-merge-keyword')"
    assert_contains "twelve_skips_alert: the alert names the reason" "db-busy" "$(cat "$C/alerts.log")"
}

tick_real_alert() {
    tick "$1" PMR_ALERT="$REPO_ROOT/scripts/luna/cadence-alert.sh" CADENCE_ALERT_SEND_CMD="$C/bin/send" \
        CADENCE_ALERT_FILE="$C/alert-file" CADENCE_ALERT_DEDUPE_DIR="$C/dedupe"
}

mk_send_stub() {
    cat > "$C/bin/send" <<'STUB'
#!/bin/sh
echo "$1" >> "$PMR_CASE/sends.log"
STUB
    chmod +x "$C/bin/send"
    : > "$C/sends.log"
}

row_alert_once_per_streak() {
    local i sends
    mkcase onesend; seed; cm $((BASE+100)) docs/a.md
    mk_send_stub
    printf 'busy' > "$C/qmd.mode"
    for i in 1 2 3 4 5 6 7 8 9 10 11 12 13; do NOW=$((BASE+1000+300*i)); tick_real_alert search; done
    sends=$(grep -c . "$C/sends.log" || true)
    assert_eq "alert_once_per_streak: 13 skips in a row send one message" 1 "$sends"
    mkcase onesend2; seed; cm $((BASE+100)) docs/a.md
    mk_send_stub
    printf 'fail' > "$C/qmd.mode"
    for i in 1000 1300 1900 3100; do NOW=$((BASE+i)); tick_real_alert search; done
    sends=$(grep -c . "$C/sends.log" || true)
    assert_eq "alert_once_per_streak: 4 failures in a row send one message" 1 "$sends"
}

row_unwritable_state_dies() {
    mkcase nostate; seed; cm $((BASE+100)) docs/a.md
    printf 'breakstate' > "$C/qmd.mode"
    NOW=$((BASE+1000)); tick search
    assert_eq "unwritable_state_dies: a state write that fails stops the tick" 1 "$TICK_RC"
    assert_contains "unwritable_state_dies: and says what it could not write" "ERR cannot write" "$TICK_OUT"
    assert_not_contains "unwritable_state_dies: no ok is logged for the run" "keyword ok" "$TICK_OUT"
}

row_clean_exit_clears_tick_alert() {
    mkcase tickalert; seed
    NOW=$((BASE+1000)); tick search
    assert_eq "clean_exit_clears_tick_alert: exit 0" 0 "$TICK_RC"
    assert_contains "clean_exit_clears_tick_alert: the tick alert is cleared" "clear post-merge-tick" "$(cat "$C/alerts.log")"
}

row_old_runner_modes() {
    mkcase oldboth; seed; cm $((BASE+100)) docs/a.md
    NOW=$((BASE+1000)); tick both
    assert_eq "old_runner_modes: a runner that still passes both refreshes the search index" "$(head_sha)" "$(sha_of_qmd)"
    mkcase oldgraph; seed; cm $((BASE+100)) docs/a.md
    NOW=$((BASE+1000)); tick graph
    assert_eq "old_runner_modes: a runner that still passes graph exits 0" 0 "$TICK_RC"
    assert_eq "old_runner_modes: and does nothing" "" "$(cat "$C/calls.log" "$C/alerts.log")"
    assert_eq "old_runner_modes: its watermark is untouched" "$W0" "$(sha_of_qmd)"
}

arm() { printf '%s\n' "* * * * * /x/job.sh # $1" >> "$C/crontab"; }
mt() { python3 -I -c 'import os,sys; os.utime(sys.argv[1], (int(sys.argv[2]),) * 2)' "$1" "$2"; }
with_origin() {
    g init -q --bare "$C/origin.git"
    git -C "$C/primary" remote add origin "$C/origin.git"
    g -C "$C/primary" push -q origin main
}
origin_main() { git -C "$C/primary" rev-parse refs/remotes/origin/main; }
merge_elsewhere() {
    LAST=$(GIT_AUTHOR_DATE="@$1 +0000" GIT_COMMITTER_DATE="@$1 +0000" g -C "$C/primary" commit-tree "HEAD^{tree}" -p "$LAST" -m "origin $1")
    g -C "$C/primary" push -q "$C/origin.git" "$LAST:refs/heads/main"
}

row_fetches_origin_every_30_minutes() {
    mkcase fetch30; seed; with_origin
    git -C "$C/origin.git" branch graph-data main
    merge_elsewhere $((BASE+100)); local first="$LAST"
    NOW=$((BASE+1000)); tick search
    assert_eq "fetches_origin: a merge nobody pulled is seen" "$first" "$(origin_main)"
    assert_eq "fetches_origin: the branch of the code map is not fetched" none "$(git -C "$C/primary" rev-parse -q --verify refs/remotes/origin/graph-data || echo none)"
    merge_elsewhere $((BASE+1100))
    NOW=$((BASE+2799)); tick search
    assert_eq "fetches_origin: not again within 30 minutes" "$first" "$(origin_main)"
    NOW=$((BASE+2800)); tick search
    assert_eq "fetches_origin: again after 30 minutes" "$LAST" "$(origin_main)"
}

row_lost_origin_is_a_failed_fetch() {
    mkcase noorigin; seed
    printf '%s\n' "$BASE" > "$C/state/watch.fetch"
    NOW=$((BASE+2000)); tick search
    NOW=$((BASE+2100)); tick search
    assert_contains "lost_origin: a failed fetch backs off" "fetch hold=backoff" "$TICK_OUT"
    NOW=$((BASE+2400)); tick search
    assert_eq "lost_origin: two failed fetches do not alert" 0 "$(nalerts 'fail post-merge-fetch')"
    NOW=$((BASE+3100)); tick search
    assert_eq "lost_origin: three failed fetches alert" 1 "$(nalerts 'fail post-merge-fetch')"
    with_origin
    NOW=$((BASE+5000)); tick search
    assert_eq "lost_origin: a fetch that works clears it" 1 "$(nalerts 'clear post-merge-fetch')"
}

row_stale_jira_alarm() {
    mkcase stalejira; seed
    mkdir -p "$C/jira"
    printf '  jira-himmel:\n    path: %s\n' "$C/jira" >> "$C/cfg/index.yml"
    : > "$C/jira/.cursor.json"; mt "$C/jira/.cursor.json" "$BASE"
    NOW=$((BASE+7300)); tick search
    assert_eq "stale_jira_alarm: no alarm about a job that is not scheduled" 0 "$(nalerts 'post-merge-stale')"
    arm 'HIMMEL-JiraMirror (note)'
    NOW=$((BASE+7000)); tick search
    assert_eq "stale_jira_alarm: nothing is stale under two hours" 0 "$(nalerts 'fail post-merge-stale')"
    NOW=$((BASE+7300)); tick search
    assert_eq "stale_jira_alarm: the Jira copy" 1 "$(nalerts 'fail post-merge-stale-jira ')"
    mt "$C/jira/.cursor.json" $((BASE+7300))
    NOW=$((BASE+7400)); tick search
    assert_contains "stale_jira_alarm: cleared once synced" "clear post-merge-stale-jira" "$(tail -n 2 "$C/alerts.log")"
}

row_waiting_page_is_no_alarm() {
    mkcase waiting; seed; arm HIMMEL-Qmd-Reindex; arm HIMMEL-JiraMirror
    mkdir -p "$C/jira"
    printf '  jira-himmel:\n    path: %s\n' "$C/jira" >> "$C/cfg/index.yml"
    : > "$C/state/pages.ok"; mt "$C/state/pages.ok" "$BASE"
    : > "$C/cache/refresh-stamp"; mt "$C/cache/refresh-stamp" "$BASE"
    : > "$C/jira/T-1.md"; mt "$C/jira/T-1.md" $((BASE+10))
    : > "$C/jira/.cursor.json"; mt "$C/jira/.cursor.json" $((BASE+8000))
    NOW=$((BASE+8000)); tick search
    assert_eq "waiting_page_is_no_alarm: the ages were checked" 1 "$(nalerts 'clear post-merge-stale-jira')"
    assert_eq "waiting_page_is_no_alarm: a page that waits for the scheduled search job raises none" 0 "$(nalerts '^fail ')"
}

row_cut_off_collection_list_is_unreadable() {
    mkcase cutlist; seed; arm HIMMEL-JiraMirror
    printf 'collections:\n  him' > "$C/cfg/index.yml"
    NOW=$((BASE+1000)); tick search
    assert_eq "cut_off_list: no alarm is cleared" 0 "$(nalerts 'clear post-merge-stale-jira')"
    NOW=$((BASE+8300)); tick search
    assert_eq "cut_off_list: the Jira alarm" 1 "$(nalerts 'fail post-merge-stale-jira ')"
}

row_crontab_not_read_fails_the_tick() {
    mkcase cronread; seed
    printf '#!/bin/sh\necho "crontab: permission denied" >&2\nexit 1\n' > "$C/bin/crontab-broken"; chmod +x "$C/bin/crontab-broken"
    NOW=$((BASE+1000)); tick search PMR_CRONTAB="$C/bin/crontab-broken"
    assert_eq "crontab_not_read: an unreadable crontab fails the tick" 1 "$TICK_RC"
    assert_eq "crontab_not_read: so the runner's tick alert is not cleared" 0 "$(nalerts 'clear post-merge-tick')"
    NOW=$((BASE+1100)); tick search PMR_CRONTAB="$C/bin/no-such-crontab -l"
    assert_eq "crontab_not_read: a missing crontab program fails the tick" 1 "$TICK_RC"
    printf '#!/bin/sh\nexit 1\n' > "$C/bin/crontab-mute"; chmod +x "$C/bin/crontab-mute"
    NOW=$((BASE+1300)); tick search PMR_CRONTAB="$C/bin/crontab-mute"
    assert_eq "crontab_not_read: exit 1 without a word fails the tick" 1 "$TICK_RC"
    printf '#!/bin/sh\necho "no crontab for x" >&2\nexit 1\n' > "$C/bin/crontab-none"; chmod +x "$C/bin/crontab-none"
    NOW=$((BASE+1600)); tick search PMR_CRONTAB="$C/bin/crontab-none"
    assert_eq "crontab_not_read: an empty table is read" 0 "$TICK_RC"
}

row_sampler_runs_with_nothing_due() {
    mkcase sampleidle; seed
    NOW=$((BASE+1000)); tick search
    assert_eq "sampler_runs_with_nothing_due: the sampler ran although no merge was due" "lag tick --index $C/cache/index.sqlite --state $C/state" "$(grep '^lag ' "$C/calls.log")"
}

row_sampler_index_order_matches_reindex() {
    mkcase sampleorder; seed
    : > "$C/cache/other.sqlite"
    NOW=$((BASE+1000)); tick search QMD_INDEX_PATH="$C/cache/other.sqlite"
    assert_eq "sampler_index_order_matches_reindex: QMD_INDEX_PATH wins over INDEX_PATH, as in qmd-reindex.sh" "lag tick --index $C/cache/other.sqlite --state $C/state" "$(grep '^lag ' "$C/calls.log")"
}

row_no_index_no_sample() {
    mkcase noindex; seed; rm -f "$C/cache/index.sqlite"
    NOW=$((BASE+1000)); tick search
    assert_eq "no_index_no_sample: no sampler call" 0 "$(ncalls lag)"
    assert_eq "no_index_no_sample: one log line" 1 "$(grep -c 'no index' <<<"$TICK_OUT")"
}

row_sampler_after_keyword() {
    mkcase order; seed; cm $((BASE+100)) docs/a.md
    NOW=$((BASE+1000)); tick search
    assert_eq "sampler_after_keyword: keyword, then the sampler" "qmd qmd qmd lag" "$(cut -d' ' -f1 "$C/calls.log" | tr '\n' ' ' | sed 's/ $//')"
}

row_missing_lag_script_is_error() {
    mkcase nolag; seed; cm $((BASE+100)) docs/a.md
    NOW=$((BASE+1000)); tick search PMR_LAG="$C/bin/absent.py"
    assert_eq "missing_lag_script_is_error: the tick exits 3" 3 "$TICK_RC"
    assert_eq "missing_lag_script_is_error: one error line" 1 "$(grep -c 'ERR keyword-lag.py absent' <<<"$TICK_OUT")"
    assert_eq "missing_lag_script_is_error: the keyword step still ran" 1 "$(ncalls 'qmd update')"
    assert_eq "missing_lag_script_is_error: the watermark moved" "$(head_sha)" "$(sha_of_qmd)"
    assert_eq "missing_lag_script_is_error: the tick alert is not cleared, so the runner's non-zero exit raises it" 0 "$(nalerts 'clear post-merge-tick')"
}

row_sampler_real_call_line() {
    mkcase realcall; seed
    NOW=$((BASE+100)); tick search PMR_LAG="$SCRIPT_DIR/keyword-lag.py"
    assert_eq "sampler_real_call_line: the first real call seeds its cursor and exits 0" 0 "$TICK_RC"
    cm $((BASE+200)) docs/a.md; local m="$LAST"
    python3 -I - "$C/cache/index.sqlite" "$(sum256 "$C/primary/docs/a.md")" <<'PY'
import sqlite3, sys
con = sqlite3.connect(sys.argv[1])
con.execute("CREATE TABLE documents (id INTEGER PRIMARY KEY AUTOINCREMENT, collection TEXT NOT NULL, path TEXT NOT NULL, "
            "title TEXT NOT NULL, hash TEXT NOT NULL, created_at TEXT NOT NULL, modified_at TEXT NOT NULL, "
            "active INTEGER NOT NULL DEFAULT 1, UNIQUE(collection, path))")
con.execute("INSERT INTO documents (collection, path, title, hash, created_at, modified_at, active) "
            "VALUES ('himmel', 'docs/a.md', 't', ?, 't', 't', 1)", (sys.argv[2],))
con.commit()
PY
    NOW=$((BASE+300)); tick search PMR_LAG="$SCRIPT_DIR/keyword-lag.py"
    assert_eq "sampler_real_call_line: exit 0" 0 "$TICK_RC"
    assert_contains "sampler_real_call_line: the real script's own line is in the tick's output" "keyword-lag: tick cursor=" "$TICK_OUT"
    assert_eq "sampler_real_call_line: the real script wrote the merge's row" 1 "$(grep -c "\"merge\":\"$m\"" "$C/state/keyword-lag.jsonl" 2>/dev/null)"
}

row_only_real_run_writes_row() {
    mkcase rows; seed; cm $((BASE+100)) docs/a.md; local m="$LAST"
    NOW=$((BASE+130)); tick search
    assert_eq "only_real_run_writes_row: a hold writes no row" 0 "$(nrows flow)"
    printf 'busy' > "$C/qmd.mode"
    NOW=$((BASE+1000)); tick search
    assert_eq "only_real_run_writes_row: a skip writes no row" 0 "$(nrows flow)"
    printf 'ok' > "$C/qmd.mode"
    NOW=$((BASE+1300)); tick search
    assert_eq "only_real_run_writes_row: a real run writes a start and an end" 2 "$(nrows flow)"
    assert_eq "only_real_run_writes_row: the end row carries from..to in its note" 1 "$(grep -c "\"flow\":\"post-merge-keyword\".*\"ev\":\"end\".*$W0\.\.$m\|\"ev\":\"end\".*\"flow\":\"post-merge-keyword\".*$W0\.\.$m" "$C/flow.jsonl")"
    assert_contains "only_real_run_writes_row: the keyword flow is named" '"flow":"post-merge-keyword"' "$(cat "$C/flow.jsonl")"
}

row_db_busy_is_skip() {
    mkcase busy; seed; cm $((BASE+100)) docs/a.md
    printf 'busy' > "$C/qmd.mode"
    NOW=$((BASE+1000)); tick search
    assert_contains "db_busy_is_skip: the real busy output reads as a skip" "keyword skip=db-busy" "$TICK_OUT"
    assert_not_contains "db_busy_is_skip: not a failure" "keyword fail" "$TICK_OUT"
    assert_eq "db_busy_is_skip: the watermark holds" "$W0" "$(sha_of_qmd)"
    NOW=$((BASE+1300)); tick search
    assert_eq "db_busy_is_skip: no backoff, the next tick tries again" 2 "$(ncalls 'qmd update')"
}

row_deadline_without_signature_is_fail() {
    mkcase deadline; seed; cm $((BASE+100)) docs/a.md
    printf 'timeout' > "$C/qmd.mode"
    NOW=$((BASE+1000)); tick search
    assert_contains "deadline_without_signature_is_fail: a qmd timeout with no busy signature fails" "keyword fail rc=3" "$TICK_OUT"
    assert_eq "deadline_without_signature_is_fail: the watermark holds" "$W0" "$(sha_of_qmd)"
}

row_busy_timeout_and_deadline_passed() {
    mkcase deadl2; seed; cm $((BASE+100)) docs/a.md
    NOW=$((BASE+1000)); tick search
    assert_eq "busy_timeout_and_deadline_passed: the embed budget sits inside the 900 s deadline" "840" "$(cat "$C/embedmax" 2>/dev/null)"
    assert_contains "busy_timeout_and_deadline_passed: the busy timeout is 30000" "busy=30000" "$(grep '^qmd ' "$C/calls.log")"
}

row_backoff_after_failure() {
    mkcase backoff; seed; cm $((BASE+100)) docs/a.md
    printf 'fail' > "$C/qmd.mode"
    NOW=$((BASE+1000)); tick search
    NOW=$((BASE+1060)); tick search
    assert_eq "backoff_after_failure: no retry inside the 5 minute backoff" 1 "$(ncalls 'qmd update')"
    assert_contains "backoff_after_failure: the hold names the backoff" "keyword hold=backoff" "$TICK_OUT"
    NOW=$((BASE+1300)); tick search
    assert_eq "backoff_after_failure: retry once it passes" 2 "$(ncalls 'qmd update')"
    NOW=$((BASE+1300+599)); tick search
    assert_eq "backoff_after_failure: the second failure waits 10 minutes" 2 "$(ncalls 'qmd update')"
}

row_backoff_caps_at_an_hour() {
    mkcase backcap; seed; cm $((BASE+100)) docs/a.md
    printf 'fail' > "$C/qmd.mode"; printf '55\n' > "$C/state/keyword.fails"
    NOW=$((BASE+1000)); tick search
    assert_eq "backoff_caps_at_an_hour: a long streak waits an hour, not a negative time" "$((BASE+1000+3600))" "$(cat "$C/state/keyword.retry" 2>/dev/null)"
}

row_watermark_moved_before_lock_skips() {
    mkcase raced; seed; cm $((BASE+100)) docs/a.md
    mkdir -p "$C/fakebin"
    printf '#!/bin/sh\nprintf "%%s\\n" "%s" > "%s/state/qmd_head_sha"\necho 4\n' "$LAST" "$C" > "$C/fakebin/nproc"
    chmod +x "$C/fakebin/nproc"
    NOW=$((BASE+1000)); tick search PATH="$C/fakebin:$PATH"
    assert_eq "watermark_moved_before_lock_skips: a watermark another tick moved is not run on stale state" 0 "$(ncalls 'qmd update')"
    assert_contains "watermark_moved_before_lock_skips: the race is logged" "keyword hold=raced" "$TICK_OUT"
    mkcase raced2; seed; cm $((BASE+100)) docs/a.md
    mkdir -p "$C/fakebin"
    printf '#!/bin/sh\nprintf "%%s\\n" "%s" > "%s/state/keyword.retry"\necho 4\n' "$((BASE+9000))" "$C" > "$C/fakebin/nproc"
    chmod +x "$C/fakebin/nproc"
    NOW=$((BASE+1000)); tick search PATH="$C/fakebin:$PATH"
    assert_eq "watermark_moved_before_lock_skips: a backoff another tick set meanwhile holds the run" 0 "$(ncalls 'qmd update')"
    assert_contains "watermark_moved_before_lock_skips: and is logged as a backoff" "keyword hold=backoff" "$TICK_OUT"
}

row_load_defers_then_runs() {
    mkcase load; seed; cm $((BASE+100)) docs/a.md src/a.sh
    NOW=$((BASE+1000)); tick search PMR_LOAD=999
    assert_eq "load_defers_then_runs: load at or above the cores defers keyword" 0 "$(ncalls 'qmd update')"
    assert_contains "load_defers_then_runs: the defer is a skip" "keyword skip=load" "$TICK_OUT"
    NOW=$((BASE+100+1799)); tick search PMR_LOAD=999
    assert_eq "load_defers_then_runs: still deferred under 1800 s after the merge" 0 "$(ncalls 'qmd update')"
    NOW=$((BASE+100+1800)); tick search PMR_LOAD=999
    assert_eq "load_defers_then_runs: runs anyway 1800 s after the merge" 1 "$(ncalls 'qmd update')"
}

row_primary_off_main_skips() {
    mkcase offmain; seed; cm $((BASE+100)) docs/a.md
    g -C "$C/primary" checkout -q -b topic
    NOW=$((BASE+1000)); tick search
    assert_contains "primary_off_main_skips: keyword skip" "keyword skip=primary-off-main" "$TICK_OUT"
    assert_eq "primary_off_main_skips: nothing ran" 0 "$(ncalls 'qmd update')"
    assert_eq "primary_off_main_skips: the watermark holds" "$W0" "$(sha_of_qmd)"
}

row_runs_at_low_priority() {
    mkcase nicety; seed; cm $((BASE+100)) docs/a.md src/a.sh
    local want; want=$(nice -n 15 nice)
    NOW=$((BASE+1000)); tick search
    [ "$(grep -c "^qmd .* nice=$want\$" "$C/calls.log")" = 3 ] || sed 's/^/    call: /' "$C/calls.log"
    assert_eq "runs_at_low_priority: every qmd call (update, embed, verify embed) ran niced" "3" "$(grep -c "^qmd .* nice=$want\$" "$C/calls.log")"
}

row_code_only_skips_keyword() {
    mkcase codeonly; seed; cm $((BASE+100)) src/a.sh lib/b.py
    NOW=$((BASE+1000)); tick search
    assert_eq "code_only_skips_keyword: no keyword run" 0 "$(ncalls 'qmd update')"
    assert_eq "code_only_skips_keyword: watermark moves to main" "$(head_sha)" "$(sha_of_qmd)"
}

row_dot_dir_md_skips_keyword() {
    mkcase dotdir; seed; cm $((BASE+100)) .claude/notes.md
    NOW=$((BASE+1000)); tick search
    assert_eq "dot_dir_md_skips_keyword: a dot-directory .md is not indexed" 0 "$(ncalls 'qmd update')"
    assert_eq "dot_dir_md_skips_keyword: watermark moves to main" "$(head_sha)" "$(sha_of_qmd)"
}

row_usage() {
    mkcase usage
    TICK_OUT=$(bash "$TICK" 2>&1); TICK_RC=$?
    assert_eq "usage: no arguments exits 2" 2 "$TICK_RC"
    TICK_OUT=$(bash "$TICK" --halves keyword 2>&1); TICK_RC=$?
    assert_eq "usage: an unknown arm exits 2" 2 "$TICK_RC"
}

row_decide() {
    mkcase decide
    local o
    o=$(printf '%s\n' $((BASE-100)) | bash "$TICK" --decide "$BASE" 600 1800 2>&1)
    assert_eq "decide: a merge inside the quiet window holds" hold "$o"
    o=$(printf '%s\n' $((BASE-600)) | bash "$TICK" --decide "$BASE" 600 1800 2>&1)
    assert_eq "decide: a newest merge 600 s old fires" fire "$o"
    o=$(printf '%s\n' $((BASE-1800)) $((BASE-10)) | bash "$TICK" --decide "$BASE" 600 1800 2>&1)
    assert_eq "decide: an oldest merge 1800 s old fires" fire "$o"
    o=$(printf '' | bash "$TICK" --decide "$BASE" 600 1800 2>&1)
    assert_eq "decide: no merges holds" hold "$o"
    bash "$TICK" --decide notanumber 600 1800 </dev/null >/dev/null 2>&1; TICK_RC=$?
    assert_eq "decide: a bad number exits 2" 2 "$TICK_RC"
}

row_refuses_outside_runner() {
    mkcase outside; seed; cm $((BASE+100)) docs/a.md src/a.sh
    local caller="$C/merge-caller.sh" out rc
    cat > "$caller" <<'CALLER'
#!/bin/sh
name="post-merge-"
name="${name}refresh.sh"
exec_tick() { bash "$TICK_DIR/$name" --halves search; }
exec_tick
rc=$?
exit "$rc"
CALLER
    out=$(env HOME="$HOME" TICK_DIR="$(dirname "$TICK")" PMR_CASE="$C" PMR_BUSY_FIXTURE="$BUSY_FIXTURE" \
        PMR_QMD="$C/bin/qmd" PMR_PRIMARY="$C/primary" PMR_STATE="$C/state" \
        PMR_NOW="$((BASE+1000))" PMR_LOAD=0 PMR_ALERT="$C/bin/alert" PMR_REINDEX_LOCK="$C/reindex.lock" \
        PMR_LAG="$C/bin/lag.py" QMD_CONFIG_DIR="$C/cfg" INDEX_PATH="$C/cache/index.sqlite" \
        HIMMEL_FLOW_RUNS_LEDGER="$C/flow.jsonl" sh "$caller" 2>&1)
    rc=$?
    assert_eq "refuses_outside_runner: a caller that builds the tick's name at run time exits 2" 2 "$rc"
    assert_eq "refuses_outside_runner: it logs exactly one line" 1 "$(printf '%s\n' "$out" | grep -c .)"
    assert_contains "refuses_outside_runner: the line says the parent is not the armed runner" "not the armed runner" "$out"
    assert_eq "refuses_outside_runner: no keyword refresh ran" 0 "$(ncalls 'qmd update')"
    assert_eq "refuses_outside_runner: no sampler ran" 0 "$(ncalls lag)"
    assert_eq "refuses_outside_runner: the keyword watermark stays" "$W0" "$(sha_of_qmd)"
    assert_eq "refuses_outside_runner: no flow row written" 0 "$(nrows .)"
}

row_refuses_stale_marker() {
    mkcase stale; seed; cm $((BASE+100)) docs/a.md
    local out rc
    out=$(env HOME="$HOME" PMR_ARMED_PID=1 PMR_CASE="$C" PMR_QMD="$C/bin/qmd" \
        PMR_PRIMARY="$C/primary" PMR_STATE="$C/state" PMR_NOW="$((BASE+1000))" PMR_LOAD=0 PMR_ALERT="$C/bin/alert" \
        PMR_LAG="$C/bin/lag.py" QMD_CONFIG_DIR="$C/cfg" INDEX_PATH="$C/cache/index.sqlite" \
        bash "$TICK" --halves search 2>&1)
    rc=$?
    assert_eq "refuses_stale_marker: a marker naming another process exits 2" 2 "$rc"
    assert_eq "refuses_stale_marker: nothing ran" 0 "$(ncalls 'qmd update')"
}

row_runner_parent_runs() {
    mkcase runnerok; seed; cm $((BASE+100)) docs/a.md
    NOW=$((BASE+1000)); tick search
    assert_eq "runner_parent_runs: a parent that is the marker's process runs the tick" 0 "$TICK_RC"
    assert_eq "runner_parent_runs: the refresh ran" 1 "$(ncalls 'qmd update')"
}

row_runner_emits_marker() {
    assert_contains "runner_emits_marker: the generated runner exports its own pid for the tick" \
        'export PMR_ARMED_PID=$$' "$(cat "$SCRIPT_DIR/post-merge-cadence.sh")"
}

row_diff_scopes_the_paths() {
    mkcase scope; seed; cm $((BASE+100)) docs/a.md; cm $((BASE+110)) src/b.sh
    git -C "$C/primary" rm -q README.md; g -C "$C/primary" commit -q -m del
    NOW=$((BASE+1000)); tick search
    local paths; paths=$(cat "$C/state/qmd.paths" 2>/dev/null)
    assert_contains "diff_scopes_the_paths: an added path is listed" "A	docs/a.md" "$paths"
    assert_contains "diff_scopes_the_paths: another added path" "A	src/b.sh" "$paths"
    assert_contains "diff_scopes_the_paths: a deleted path is listed" "D	README.md" "$paths"
    assert_eq "diff_scopes_the_paths: nothing else is listed" 3 "$(printf '%s\n' "$paths" | grep -c .)"
    assert_contains "diff_scopes_the_paths: the run is told the list" "changed paths=3" "$TICK_OUT"
}

row_missing_or_foreign_watermark_runs_whole() {
    mkcase foreign; seed; cm $((BASE+100)) docs/a.md
    printf '%s\n' "0123456789012345678901234567890123456789" > "$C/state/qmd_head_sha"
    NOW=$((BASE+1000)); tick search
    assert_eq "foreign_watermark_runs_whole: keyword ran once" 1 "$(ncalls 'qmd update')"
    assert_eq "foreign_watermark_runs_whole: it settles at main" "$(head_sha)" "$(sha_of_qmd)"
    assert_eq "foreign_watermark_runs_whole: no path list for a whole run" "absent" "$([ -e "$C/state/qmd.paths" ] && echo present || echo absent)"
    assert_contains "foreign_watermark_runs_whole: logged" "is not an ancestor of main; running whole once" "$TICK_OUT"
}

row_legacy_watermark_is_read() {
    mkcase legacy; cm $((BASE+100)) docs/a.md
    printf '%s\n' "$W0" > "$C/state/qmd.sha"
    NOW=$((BASE+1000)); tick search
    assert_contains "legacy_watermark_is_read: the old qmd.sha seeds the diff" "keyword changed paths=1" "$TICK_OUT"
    assert_eq "legacy_watermark_is_read: the new file is written" "$(head_sha)" "$(sha_of_qmd)"
}

row_cap_wraps_the_run() {
    mkcase cap; seed; cm $((BASE+100)) docs/a.md
    mkdir -p "$C/fakebin"
    cat > "$C/fakebin/systemd-run" <<'STUB'
#!/bin/sh
echo "$*" >> "$PMR_CASE/cap.log"
while [ $# -gt 0 ]; do
  case "$1" in -p) shift 2 ;; -*) shift ;; *) break ;; esac
done
[ "$1" = true ] && exit 0
exec "$@"
STUB
    chmod +x "$C/fakebin/systemd-run"
    NOW=$((BASE+1000)); tick search PATH="$C/fakebin:$PATH"
    assert_eq "cap_wraps_the_run: the run happened" 1 "$(ncalls 'qmd update')"
    assert_eq "cap_wraps_the_run: one capped run (plus its probe)" 2 "$(grep -c -- '--scope' "$C/cap.log")"
    assert_contains "cap_wraps_the_run: memory cap" "MemoryMax=4G" "$(cat "$C/cap.log")"
    assert_contains "cap_wraps_the_run: cpu cap" "CPUQuota=150%" "$(cat "$C/cap.log")"
    mkcase nocap; seed; cm $((BASE+100)) docs/a.md
    NOW=$((BASE+1000)); tick search PMR_NO_CAP=1
    assert_eq "cap_wraps_the_run: PMR_NO_CAP runs plain" 1 "$(ncalls 'qmd update')"
}

row_flock_held_skips() {
    command -v flock >/dev/null 2>&1 || { echo "  SKIP: flock_held_skips needs flock(1)"; return 0; }
    mkcase flk; seed; cm $((BASE+100)) docs/a.md
    mkdir -p "$C/state"
    flock -n "$C/state/qmd.flock" sleep 30 &
    local holder=$!
    echo "$holder" >> "$TMP_ROOT/bg.pids"
    sleep 1
    printf 'A\told.md\n' > "$C/state/qmd.paths"
    NOW=$((BASE+1000)); tick search
    assert_eq "flock_held_skips: the previous path list is left alone" "A	old.md" "$(cat "$C/state/qmd.paths")"
    assert_eq "flock_held_skips: keyword did not run under a held flock" 0 "$(ncalls 'qmd update')"
    assert_eq "flock_held_skips: qmd_head_sha holds" "$W0" "$(sha_of_qmd)"
    assert_eq "flock_held_skips: the tick exits 0" 0 "$TICK_RC"
    kill "$holder" 2>/dev/null; wait "$holder" 2>/dev/null
}

row_failed_lock_call_is_error() {
    mkcase flkbad; seed; cm $((BASE+100)) docs/a.md
    printf '#!/bin/sh\nexit 65\n' > "$C/bin/flock"; chmod +x "$C/bin/flock"
    NOW=$((BASE+1000)); tick search "PATH=$C/bin:$PATH"
    assert_eq "failed_lock_call_is_error: the tick exits 1" 1 "$TICK_RC"
    assert_contains "failed_lock_call_is_error: the lock and the exit code are named" "ERR keyword cannot take $C/state/qmd.flock (lock call exit 65)" "$TICK_OUT"
    assert_not_contains "failed_lock_call_is_error: it is not read as a live lock" "skip=live-lock" "$TICK_OUT"
    assert_eq "failed_lock_call_is_error: keyword did not run" 0 "$(ncalls 'qmd update')"
    assert_eq "failed_lock_call_is_error: qmd_head_sha holds" "$W0" "$(sha_of_qmd)"
    assert_eq "failed_lock_call_is_error: the lock directory is released" no "$([ -d "$C/state/qmd.lock" ] && echo yes || echo no)"
}

row_red_control_watermark_advances_on_failure() {
    mkcase red; seed; cm $((BASE+100)) docs/a.md
    local tree="$TMP_ROOT/red-tree"
    mk_tick_tree "$tree"
    TICK_BIN="$tree/scripts/luna/post-merge-refresh.sh"
    sed 's/^    if \[ "\$rc" = 0 \]; then$/    if true; then/' "$TICK" > "$TICK_BIN"
    if cmp -s "$TICK" "$TICK_BIN"; then fail "red_control: the mutation did not apply"; TICK_BIN="$TICK"; return 0; fi
    printf 'fail' > "$C/qmd.mode"
    NOW=$((BASE+1000)); tick search
    TICK_BIN="$TICK"
    if [ "$(sha_of_qmd)" != "$W0" ]; then pass "red_control: the broken script moves qmd_head_sha on failure (the check can fail)"
    else fail "red_control: the mutant held the watermark, so the hold check proves nothing"; fi
}

for row in quiet_window_holds max_wait_fires burst_fires_once ignored_merges_count_for_neither delayed_pull_fires_once \
    failed_refresh_keeps_watermark tree_moved_during_run range_with_nothing_moves_watermark seeds_without_running \
    non_ancestor_runs_once dead_lock_refuses_loud live_lock_skips lock_past_30_min_alerts_once lock_alert_names_pid \
    lock_released_when_state_write_dies sampler_index_order_matches_reindex reindex_lock_live_skips_keyword \
    reindex_lock_dead_does_not_skip merge_runs_embed_once reindex_lock_live_skips_embed embed_busy_is_skip \
    failed_embed_is_handled no_paid_call stamp_untouched no_merge_path_caller third_failure_alerts success_clears \
    hold_neither_alerts_nor_clears twelve_skips_alert alert_once_per_streak unwritable_state_dies \
    clean_exit_clears_tick_alert old_runner_modes fetches_origin_every_30_minutes lost_origin_is_a_failed_fetch \
    stale_jira_alarm waiting_page_is_no_alarm cut_off_collection_list_is_unreadable crontab_not_read_fails_the_tick sampler_runs_with_nothing_due no_index_no_sample sampler_after_keyword \
    missing_lag_script_is_error sampler_real_call_line only_real_run_writes_row db_busy_is_skip \
    deadline_without_signature_is_fail busy_timeout_and_deadline_passed backoff_after_failure backoff_caps_at_an_hour \
    watermark_moved_before_lock_skips load_defers_then_runs primary_off_main_skips runs_at_low_priority \
    code_only_skips_keyword dot_dir_md_skips_keyword usage decide refuses_outside_runner refuses_stale_marker \
    runner_parent_runs runner_emits_marker deadline_kills_the_whole_tree fast_run_under_deadline_is_clean \
    index_writer_lock_skips_keyword diff_scopes_the_paths missing_or_foreign_watermark_runs_whole \
    legacy_watermark_is_read cap_wraps_the_run flock_held_skips failed_lock_call_is_error \
    red_control_watermark_advances_on_failure; do
    echo "-- $row"
    declare -F "row_$row" >/dev/null || { fail "no such row: $row"; continue; }
    "row_$row"
done

echo
echo "===================================="
echo "test summary: $PASS passed, $FAIL failed"
echo "===================================="
[ "$FAIL" -gt 0 ] && exit 1
exit 0
