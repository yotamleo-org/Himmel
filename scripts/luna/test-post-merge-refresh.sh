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
    sed 's/^  golden:/  himmel:/' "$GOLDEN_INDEX" > "$C/cfg/index.yml"
    : > "$C/cache/index.sqlite"
    printf 'ok' > "$C/qmd.mode"; printf 'ok' > "$C/ast.mode"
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
    cat > "$C/bin/ast" <<'STUB'
#!/bin/sh
c="$PMR_CASE"
echo "ast $* nice=$(nice)" >> "$c/calls.log"
case "$(cat "$c/ast.mode" 2>/dev/null)" in
  skip) exit 4 ;;
  fail) exit 5 ;;
  slow) n=$(cat "$c/now"); echo $((n + 400)) > "$c/now" ;;
  move)
    echo "$$" > "$c/primary/moved.sh"
    git -C "$c/primary" add moved.sh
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
    cat > "$C/bin/cadence" <<'STUB'
#!/usr/bin/env bash
c="$PMR_CASE"
echo "cadence $* ledger=${GRAPH_CADENCE_LEDGER_ROOT:-unset}" >> "$c/calls.log"
case "$(cat "$c/cadence.mode" 2>/dev/null)" in
  fail) echo "graph-cadence: ERR boom"; exit 3 ;;
  locked) echo "graph-cadence: WARN the live graph was NOT published to graph-data"; exit 0 ;;
  nothing) echo "graph-cadence: skipping the rebuild"; exit 0 ;;
  noref) echo "publish-graph-channel: published graph-data 0 (built at 0)"; exit 0 ;;
esac
p="$c/primary"
blob=$(git -C "$p" rev-parse HEAD | git -C "$p" hash-object -w --stdin)
tree=$(printf '100644 blob %s\tbuilt_at_commit\n' "$blob" | git -C "$p" mktree)
tip=$(git -c user.name=t -c user.email=t@t -C "$p" commit-tree "$tree" -m "data $RANDOM")
if git -C "$p" remote get-url origin >/dev/null 2>&1; then
    git -C "$c/origin.git" update-ref -d refs/heads/graph-data
    git -c core.hooksPath=/dev/null -C "$p" push -q origin "$tip:refs/heads/graph-data"
else
    git -C "$p" update-ref refs/remotes/origin/graph-data "$tip"
fi
echo "publish-graph-channel: published graph-data $tip (built at $(git -C "$p" rev-parse HEAD))"
STUB
    cat > "$C/bin/status" <<'STUB'
#!/usr/bin/env bash
echo "graph-data: stub"
exit "$(cat "$PMR_CASE/status.rc" 2>/dev/null || echo 0)"
STUB
    cat > "$C/bin/reindex" <<'STUB'
#!/usr/bin/env bash
echo "reindex $*" >> "$PMR_CASE/calls.log"
exit "$(cat "$PMR_CASE/reindex.rc" 2>/dev/null || echo 0)"
STUB
    chmod +x "$C/bin/qmd" "$C/bin/ast" "$C/bin/alert"
    : > "$C/alerts.log"
    : > "$C/crontab"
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

seed_both() {
    printf '%s\n' "$W0" > "$C/state/qmd_head_sha"
    printf '%s\n' "$W0" > "$C/state/graphify_head_sha"
}

tick() {
    local halves="$1"; shift
    TICK_OUT=$(env HOME="$HOME" PMR_CASE="$C" PMR_BUSY_FIXTURE="$BUSY_FIXTURE" \
        PMR_QMD="$C/bin/qmd" PMR_AST="$C/bin/ast" PMR_PRIMARY="$C/primary" PMR_STATE="$C/state" \
        PMR_NOW="$NOW" PMR_LOAD=0 PMR_ALERT="$C/bin/alert" PMR_REINDEX_LOCK="$C/reindex.lock" \
        PMR_LAG="$C/bin/lag.py" QMD_CONFIG_DIR="$C/cfg" INDEX_PATH="$C/cache/index.sqlite" \
        PMR_REINDEX="$SCRIPT_DIR/qmd-reindex.sh" QMD_REINDEX_BUSY_WAIT_SECS=0 \
        HIMMEL_FLOW_RUNS_LEDGER="$C/flow.jsonl" PMR_CRONTAB="cat $C/crontab" \
        PMR_GRAPH_CADENCE="$C/bin/cadence" PMR_GRAPH_STATUS="$C/bin/status" PMR_PEER_HOOK="$C/bin/peer" "$@" \
        bash -c 'PMR_ARMED_PID=$$; export PMR_ARMED_PID; bash "$@"; rc=$?; exit "$rc"' runner "$TICK_BIN" --halves "$halves" 2>&1)
    TICK_RC=$?
}

ncalls() { local n; n=$(grep -c -- "^$1" "$C/calls.log" 2>/dev/null) || n=0; [ -n "$n" ] || n=0; echo "$n"; }
nalerts() { local n; n=$(grep -c -- "$1" "$C/alerts.log" 2>/dev/null) || n=0; [ -n "$n" ] || n=0; echo "$n"; }
nrows() { local n; n=$(grep -c -- "$1" "$C/flow.jsonl" 2>/dev/null) || n=0; [ -n "$n" ] || n=0; echo "$n"; }
sha_of() { case "$1" in qmd) set -- qmd_head_sha ;; graph) set -- graphify_head_sha ;; esac; cat "$C/state/$1" 2>/dev/null || echo none; }
mtime_of() { stat -c %Y "$1" 2>/dev/null || stat -f %m "$1" 2>/dev/null || echo "?"; }
sum256() {
    if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | cut -d' ' -f1; else shasum -a 256 "$1" | cut -d' ' -f1; fi
}

mk_tick_tree() {
    local d="$1" f
    mkdir -p "$d/scripts/luna" "$d/scripts/lib" "$d/scripts/graphify" "$d/bin"
    cp "$TICK" "$d/scripts/luna/post-merge-refresh.sh" 2>/dev/null || true
    for f in "$REPO_ROOT"/scripts/lib/*; do ln -s "$f" "$d/scripts/lib/$(basename "$f")" 2>/dev/null || true; done
    printf '#!/bin/sh\necho "semantic-update.sh $*" >> "%s/sentinel.log"\nexit 99\n' "$d" > "$d/scripts/graphify/semantic-update.sh"
    printf '#!/bin/sh\necho "claude $*" >> "%s/sentinel.log"\nexit 99\n' "$d" > "$d/bin/claude"
    chmod +x "$d/scripts/graphify/semantic-update.sh" "$d/bin/claude"
    : > "$d/sentinel.log"
}

short_deadline_tick() {
    local tree="$TMP_ROOT/$1-tree"
    mk_tick_tree "$tree"
    sed 's/^REFRESH_DEADLINE_SECS=900$/REFRESH_DEADLINE_SECS=3/' "$TICK" > "$tree/scripts/luna/post-merge-refresh.sh"
    TICK_BIN="$tree/scripts/luna/post-merge-refresh.sh"
    NOW=$((BASE+1000)); tick both QMD_TIMEOUT_SECS=25 QMD_KILL_GRACE_SECS=1
    TICK_BIN="$TICK"
}

row_deadline_kills_the_whole_tree() {
    mkcase tree; seed_both; cm $((BASE+100)) docs/a.md
    printf 'hang' > "$C/qmd.mode"
    short_deadline_tick tree
    sleep 9
    assert_eq "deadline_kills_the_whole_tree: no qmd child outlives the refresh deadline" "dead" "$([ -e "$C/survived" ] && echo alive || echo dead)"
    assert_contains "deadline_kills_the_whole_tree: the run is a deadline failure" "keyword fail rc=124" "$TICK_OUT"
    assert_eq "deadline_kills_the_whole_tree: the watermark holds" "$W0" "$(sha_of qmd)"
}

row_fast_run_under_deadline_is_clean() {
    mkcase fast; seed_both; cm $((BASE+100)) docs/a.md
    short_deadline_tick fast
    assert_contains "fast_run_under_deadline_is_clean: the run is ok" "keyword ok" "$TICK_OUT"
    assert_eq "fast_run_under_deadline_is_clean: the watermark moves" "$(head_sha)" "$(sha_of qmd)"
}

row_index_writer_lock_skips_keyword() {
    if [ ! -r /proc/locks ]; then echo "  SKIP: index_writer_lock_skips_keyword needs /proc/locks"; return 0; fi
    mkcase writer; seed_both; cm $((BASE+100)) docs/a.md
    : > "$C/cache/index.sqlite-shm"
    python3 -I -c 'import fcntl,sys,time
f=open(sys.argv[1],"r+b"); fcntl.lockf(f, fcntl.LOCK_EX, 1, 120); open(sys.argv[2],"w").close(); time.sleep(600)' \
        "$C/cache/index.sqlite-shm" "$C/locked" >/dev/null 2>&1 &
    local holder=$! i=0
    echo "$holder" >> "$TMP_ROOT/bg.pids"
    while [ ! -e "$C/locked" ] && [ "$i" -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
    NOW=$((BASE+1000)); tick both
    assert_eq "index_writer_lock_skips_keyword: no qmd call while another writer holds the lock" 0 "$(ncalls qmd)"
    assert_contains "index_writer_lock_skips_keyword: skip logged" "keyword skip=writer-lock" "$TICK_OUT"
    assert_eq "index_writer_lock_skips_keyword: the watermark holds" "$W0" "$(sha_of qmd)"
    assert_eq "index_writer_lock_skips_keyword: the graph half is unaffected" 1 "$(ncalls ast)"
    kill "$holder" 2>/dev/null; wait "$holder" 2>/dev/null
    NOW=$((BASE+1300)); tick both
    assert_eq "index_writer_lock_skips_keyword: the next tick runs once the lock is free" "$(head_sha)" "$(sha_of qmd)"
}

echo "== post-merge-refresh.sh =="

row_quiet_window_holds() {
    mkcase quiet; seed_both; cm $((BASE+1000)) docs/a.md
    NOW=$((BASE+1060)); tick both
    assert_eq "quiet_window_holds: keyword not run inside the window" 0 "$(ncalls 'qmd update')"
    assert_eq "quiet_window_holds: graph not run inside the window" 0 "$(ncalls ast)"
    assert_contains "quiet_window_holds: keyword hold logged" "keyword hold=" "$TICK_OUT"
    assert_contains "quiet_window_holds: graph hold logged" "graph hold=" "$TICK_OUT"
    assert_eq "quiet_window_holds: keyword watermark stays" "$W0" "$(sha_of qmd)"
    assert_eq "quiet_window_holds: exit 0" 0 "$TICK_RC"
    NOW=$((BASE+1090)); tick both
    assert_eq "quiet_window_holds: keyword fires once the newest is 90 s old" 1 "$(ncalls 'qmd update')"
    assert_eq "quiet_window_holds: graph fires once the newest is 90 s old" 1 "$(ncalls ast)"
}

row_max_wait_fires() {
    mkcase maxwait; seed_both; cm $((BASE+100)) docs/a.md; cm $((BASE+650)) docs/b.md
    NOW=$((BASE+700)); tick both
    assert_eq "max_wait_fires: keyword fires at the oldest's 600 s" 1 "$(ncalls 'qmd update')"
    assert_eq "max_wait_fires: graph fires at the oldest's 600 s" 1 "$(ncalls ast)"
    mkcase maxwait2; seed_both; cm $((BASE+101)) docs/a.md; cm $((BASE+650)) docs/b.md
    NOW=$((BASE+700)); tick both
    assert_eq "max_wait_fires: 599 s old and a fresh newest holds" 0 "$(ncalls 'qmd update')"
}

row_burst_fires_once() {
    mkcase burst; seed_both; cm $((BASE+100)) docs/a.md; cm $((BASE+200)) docs/b.md; cm $((BASE+300)) docs/c.md
    NOW=$((BASE+1000)); tick both
    assert_eq "burst_fires_once: three merges, one keyword run" 1 "$(ncalls 'qmd update')"
    assert_eq "burst_fires_once: three merges, one graph run" 1 "$(ncalls ast)"
    tick both
    assert_eq "burst_fires_once: a second tick runs no keyword" 1 "$(ncalls 'qmd update')"
    assert_eq "burst_fires_once: a second tick runs no graph" 1 "$(ncalls ast)"
}

row_ignored_merges_count_for_neither() {
    mkcase ignored1; seed_both; cm $((BASE+100)) docs/a.md; cm $((BASE+1700)) graphify-out/x.md
    NOW=$((BASE+1750)); tick both
    assert_eq "ignored_merges_count_for_neither: an ignored newest merge does not hold the keyword run" 1 "$(ncalls 'qmd update')"
    mkcase ignored2; seed_both; cm $((BASE+100)) graphify-out/x.md; cm $((BASE+1850)) docs/a.md
    NOW=$((BASE+1900)); tick both
    assert_eq "ignored_merges_count_for_neither: an ignored oldest merge does not start the max wait" 0 "$(ncalls 'qmd update')"
}

row_delayed_pull_fires_once() {
    mkcase delayed; seed_both; cm $((BASE+10)) docs/a.md
    NOW=$((BASE+7200)); tick both
    assert_eq "delayed_pull_fires_once: a merge seen late fires at once" 1 "$(ncalls 'qmd update')"
    assert_eq "delayed_pull_fires_once: graph too" 1 "$(ncalls ast)"
    NOW=$((BASE+7500)); tick both
    assert_eq "delayed_pull_fires_once: not again" 1 "$(ncalls 'qmd update')"
}

row_failed_refresh_keeps_watermark() {
    mkcase failwm; seed_both; cm $((BASE+100)) docs/a.md
    printf 'fail' > "$C/qmd.mode"; printf 'fail' > "$C/ast.mode"
    NOW=$((BASE+1000)); tick both
    assert_contains "failed_refresh_keeps_watermark: keyword fail logged" "keyword fail rc=3" "$TICK_OUT"
    assert_contains "failed_refresh_keeps_watermark: graph fail logged" "graph fail rc=5" "$TICK_OUT"
    assert_eq "failed_refresh_keeps_watermark: keyword watermark stays" "$W0" "$(sha_of qmd)"
    assert_eq "failed_refresh_keeps_watermark: graph watermark stays" "$W0" "$(sha_of graph)"
    assert_eq "failed_refresh_keeps_watermark: a failed run still exits 0" 0 "$TICK_RC"
}

row_tree_moved_during_run() {
    mkcase moved1; seed_both; cm $((BASE+100)) docs/a.md; local m1="$LAST"
    printf 'move' > "$C/qmd.mode"; echo $((BASE+1010)) > "$C/move.epoch"
    NOW=$((BASE+1000)); tick both
    assert_eq "tree_moved_during_run: keyword watermark is the sha read before the run" "$m1" "$(sha_of qmd)"
    if [ "$(head_sha)" != "$m1" ]; then pass "tree_moved_during_run: main moved during the run"; else fail "tree_moved_during_run: main did not move"; fi
    printf 'ok' > "$C/qmd.mode"
    NOW=$((BASE+3000)); tick both
    assert_eq "tree_moved_during_run: the merge made during the run is seen by the next tick" 2 "$(ncalls 'qmd update')"
    assert_eq "tree_moved_during_run: keyword then settles at the new main" "$(head_sha)" "$(sha_of qmd)"
    mkcase moved2; seed_both; cm $((BASE+100)) src/a.sh; m1="$LAST"
    printf 'move' > "$C/ast.mode"; echo $((BASE+1010)) > "$C/move.epoch"
    NOW=$((BASE+1000)); tick both
    assert_eq "tree_moved_during_run: graph watermark is the sha read before the run" "$m1" "$(sha_of graph)"
    printf 'ok' > "$C/ast.mode"
    NOW=$((BASE+3000)); tick both
    assert_eq "tree_moved_during_run: graph sees the merge made during its run" 2 "$(ncalls ast)"
}

row_unchanged_graph_still_settles() {
    mkcase settle; seed_both; cm $((BASE+100)) src/a.sh
    NOW=$((BASE+1000)); tick both
    assert_eq "unchanged_graph_still_settles: the graph ran once" 1 "$(ncalls ast)"
    assert_eq "unchanged_graph_still_settles: graph watermark is main although graph.json never changed" "$(head_sha)" "$(sha_of graph)"
    NOW=$((BASE+1300)); tick both
    NOW=$((BASE+1600)); tick both
    assert_eq "unchanged_graph_still_settles: no refire on later ticks" 1 "$(ncalls ast)"
}

row_range_with_nothing_moves_watermark() {
    mkcase nothing; seed_both; cm $((BASE+100)) graphify-out/x.md
    NOW=$((BASE+1000)); tick both
    assert_eq "range_with_nothing_moves_watermark: keyword watermark moves to main" "$(head_sha)" "$(sha_of qmd)"
    assert_eq "range_with_nothing_moves_watermark: no keyword run" 0 "$(ncalls 'qmd update')"
    assert_contains "range_with_nothing_moves_watermark: the move is logged" "keyword nothing" "$TICK_OUT"
    assert_not_contains "range_with_nothing_moves_watermark: not a hold" "keyword hold=" "$TICK_OUT"
}

row_seeds_without_running() {
    mkcase seeds; cm $((BASE+100)) docs/a.md
    NOW=$((BASE+5000)); tick both
    assert_eq "no_watermark_runs_whole: keyword watermark lands at main" "$(head_sha)" "$(sha_of qmd)"
    assert_eq "no_watermark_runs_whole: graph watermark lands at main" "$(head_sha)" "$(sha_of graph)"
    assert_eq "no_watermark_runs_whole: one keyword run" 1 "$(ncalls 'qmd update')"
    assert_eq "no_watermark_runs_whole: one graph run" 1 "$(ncalls ast)"
    assert_contains "no_watermark_runs_whole: logged" "keyword no watermark; running whole" "$TICK_OUT"
    assert_eq "no_watermark_runs_whole: a whole run leaves no path list" "absent" "$([ -e "$C/state/qmd.paths" ] && echo present || echo absent)"
}

row_non_ancestor_runs_once() {
    mkcase nonanc; cm $((BASE+100)) docs/a.md
    local orphan tree
    tree=$(git -C "$C/primary" write-tree)
    orphan=$(GIT_AUTHOR_DATE="@$BASE +0000" GIT_COMMITTER_DATE="@$BASE +0000" g -C "$C/primary" commit-tree "$tree" -m orphan)
    printf '%s\n' "$orphan" > "$C/state/qmd_head_sha"; printf '%s\n' "$orphan" > "$C/state/graphify_head_sha"
    NOW=$((BASE+120)); tick both
    assert_eq "non_ancestor_runs_once: keyword runs at once" 1 "$(ncalls 'qmd update')"
    assert_eq "non_ancestor_runs_once: graph runs at once" 1 "$(ncalls ast)"
    assert_eq "non_ancestor_runs_once: keyword watermark set to main" "$(head_sha)" "$(sha_of qmd)"
    NOW=$((BASE+500)); tick both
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
    mkcase deadlock; seed_both; cm $((BASE+100)) docs/a.md
    local dp; dp=$(deadpid)
    mk_lock qmd "$dp" $((BASE+50)); mk_lock graph "$dp" $((BASE+50))
    NOW=$((BASE+1000)); tick both
    assert_eq "dead_lock_refuses_loud: no keyword run" 0 "$(ncalls 'qmd update')"
    assert_eq "dead_lock_refuses_loud: no graph run" 0 "$(ncalls ast)"
    if [ -d "$C/state/qmd.lock" ] && [ -d "$C/state/graph.lock" ]; then pass "dead_lock_refuses_loud: a dead holder's lock is never taken over"; else fail "dead_lock_refuses_loud: the lock directory was removed"; fi
    assert_contains "dead_lock_refuses_loud: the refusal names the lock" "ERR" "$TICK_OUT"
    assert_contains "dead_lock_refuses_loud: keyword alert raised" "post-merge-keyword" "$(cat "$C/alerts.log")"
    assert_contains "dead_lock_refuses_loud: graph alert raised" "post-merge-graph" "$(cat "$C/alerts.log")"
}

row_live_lock_skips() {
    mkcase livelock; seed_both; cm $((BASE+100)) docs/a.md
    local lp; lp=$(livepid)
    mk_lock qmd "$lp" $((BASE+900)); mk_lock graph "$lp" $((BASE+900))
    NOW=$((BASE+1000)); tick both
    assert_eq "live_lock_skips: no keyword run" 0 "$(ncalls 'qmd update')"
    assert_eq "live_lock_skips: no graph run" 0 "$(ncalls ast)"
    assert_contains "live_lock_skips: skip logged" "keyword skip=live-lock" "$TICK_OUT"
    assert_eq "live_lock_skips: a fresh holder raises no alert" 0 "$(nalerts 'fail')"
    if [ -d "$C/state/graph.lock" ]; then pass "live_lock_skips: the lock stays"; else fail "live_lock_skips: the lock was removed"; fi
}

row_lock_past_30_min_alerts_once() {
    mkcase longlock; seed_both; cm $((BASE+100)) src/a.sh
    local lp; lp=$(livepid)
    mk_lock graph "$lp" $((BASE+100))
    NOW=$((BASE+2200)); tick graph
    NOW=$((BASE+2500)); tick graph
    assert_eq "lock_past_30_min_alerts_once: one alert across two ticks" 1 "$(nalerts 'fail post-merge-graph')"
    assert_eq "lock_past_30_min_alerts_once: still no run" 0 "$(ncalls ast)"
}

row_lock_alert_names_pid() {
    mkcase lockpid; seed_both; cm $((BASE+100)) src/a.sh
    local lp; lp=$(livepid)
    mk_lock graph "$lp" $((BASE+100))
    NOW=$((BASE+2200)); tick graph
    assert_contains "lock_alert_names_pid: the 30-minute alert names the holder's pid" "live pid $lp" "$(grep 'fail post-merge-graph' "$C/alerts.log")"
}

row_lock_released_when_state_write_dies() {
    if [ "$(id -u)" = 0 ]; then echo "  SKIP: lock_released_when_state_write_dies needs a non-root user"; return 0; fi
    mkcase lockdie; seed_both; cm $((BASE+100)) docs/a.md
    printf 'shadir' > "$C/qmd.mode"
    NOW=$((BASE+1000)); tick both
    assert_eq "lock_released_when_state_write_dies: the failed write stops the tick" 1 "$TICK_RC"
    assert_contains "lock_released_when_state_write_dies: and names what it could not write" "ERR cannot write" "$TICK_OUT"
    assert_eq "lock_released_when_state_write_dies: the keyword lock is gone" "absent" "$([ -e "$C/state/qmd.lock" ] && echo present || echo absent)"
    chmod 755 "$C/state/qmd_head_sha" 2>/dev/null || true
}

row_reindex_lock_live_skips_keyword() {
    mkcase reidxlive; seed_both; cm $((BASE+100)) docs/a.md
    local lp; lp=$(livepid)
    mkdir -p "$C/reindex.lock"; printf '%s\n' "$lp" > "$C/reindex.lock/pid"
    NOW=$((BASE+1000)); tick both
    assert_eq "reindex_lock_live_skips_keyword: no keyword run" 0 "$(ncalls 'qmd update')"
    assert_contains "reindex_lock_live_skips_keyword: skip logged" "keyword skip=reindex-lock" "$TICK_OUT"
    assert_eq "reindex_lock_live_skips_keyword: the graph half is unaffected" 1 "$(ncalls ast)"
}

row_reindex_lock_dead_does_not_skip() {
    mkcase reidxdead; seed_both; cm $((BASE+100)) docs/a.md
    local dp; dp=$(deadpid)
    mkdir -p "$C/reindex.lock"; printf '%s\n' "$dp" > "$C/reindex.lock/pid"
    NOW=$((BASE+1000)); tick both
    assert_eq "reindex_lock_dead_does_not_skip: keyword runs" 1 "$(ncalls 'qmd update')"
}

row_merge_runs_embed_once() {
    mkcase embedonce; seed_both; cm $((BASE+100)) docs/a.md
    NOW=$((BASE+1000)); tick both
    assert_eq "merge_runs_embed_once: one scoped update" 1 "$(ncalls 'qmd update -c himmel ')"
    assert_eq "merge_runs_embed_once: the embed runs bare (work pass, then the verify pass)" 2 "$(grep -c '^qmd embed busy=' "$C/calls.log")"
    assert_contains "merge_runs_embed_once: the run is logged ok" "keyword ok" "$TICK_OUT"
    assert_eq "merge_runs_embed_once: the keyword watermark moves to main" "$(head_sha)" "$(sha_of qmd)"
    NOW=$((BASE+1300)); tick both
    assert_eq "merge_runs_embed_once: a later tick with no new merge embeds nothing more" 2 "$(grep -c '^qmd embed' "$C/calls.log")"
    cm $((BASE+1400)) docs/b.md
    NOW=$((BASE+2100)); tick both
    assert_eq "merge_runs_embed_once: the next merge embeds again" 4 "$(grep -c '^qmd embed' "$C/calls.log")"
}

row_reindex_lock_live_skips_embed() {
    mkcase reidxembed; seed_both; cm $((BASE+100)) docs/a.md
    local lp; lp=$(livepid)
    mkdir -p "$C/reindex.lock"; printf '%s\n' "$lp" > "$C/reindex.lock/pid"
    NOW=$((BASE+1000)); tick both
    assert_eq "reindex_lock_live_skips_embed: no embed while the 05:00 reindex holds its lock" 0 "$(ncalls 'qmd embed')"
    assert_eq "reindex_lock_live_skips_embed: no qmd call at all" 0 "$(ncalls qmd)"
    assert_contains "reindex_lock_live_skips_embed: skip logged" "keyword skip=reindex-lock" "$TICK_OUT"
    assert_eq "reindex_lock_live_skips_embed: the watermark holds for the next tick" "$W0" "$(sha_of qmd)"
}

row_embed_busy_is_skip() {
    mkcase embedbusy; seed_both; cm $((BASE+100)) docs/a.md
    printf 'embedbusy' > "$C/qmd.mode"
    NOW=$((BASE+1000)); tick both
    assert_contains "embed_busy_is_skip: another embed holding its lock reads as a skip" "keyword skip=embed-busy" "$TICK_OUT"
    assert_not_contains "embed_busy_is_skip: not a failure" "keyword fail" "$TICK_OUT"
    assert_eq "embed_busy_is_skip: exit 0" 0 "$TICK_RC"
    assert_eq "embed_busy_is_skip: the watermark holds" "$W0" "$(sha_of qmd)"
    assert_eq "embed_busy_is_skip: no failure counted" "" "$(cat "$C/state/keyword.fails" 2>/dev/null)"
    printf 'ok' > "$C/qmd.mode"
    NOW=$((BASE+1300)); tick both
    assert_eq "embed_busy_is_skip: no backoff, the next tick embeds" "$(head_sha)" "$(sha_of qmd)"
}

row_failed_embed_is_handled() {
    mkcase embedfail; seed_both; cm $((BASE+100)) docs/a.md
    printf 'embedfail' > "$C/qmd.mode"
    NOW=$((BASE+1000)); tick both
    assert_contains "failed_embed_is_handled: the failed embed is a logged failure" "keyword fail rc=4" "$TICK_OUT"
    assert_eq "failed_embed_is_handled: the tick still exits 0" 0 "$TICK_RC"
    assert_eq "failed_embed_is_handled: the watermark holds so the retry embeds the merge" "$W0" "$(sha_of qmd)"
    assert_eq "failed_embed_is_handled: one failure counted" "1" "$(cat "$C/state/keyword.fails" 2>/dev/null)"
    assert_eq "failed_embed_is_handled: a retry is set 5 minutes out" "$((BASE+1000+300))" "$(cat "$C/state/keyword.retry" 2>/dev/null)"
    assert_eq "failed_embed_is_handled: the graph half is unaffected" "$(head_sha)" "$(sha_of graph)"
    NOW=$((BASE+1100)); tick both
    assert_contains "failed_embed_is_handled: inside the backoff the embed is held" "keyword hold=backoff" "$TICK_OUT"
}

row_no_paid_call() {
    mkcase nopaid; seed_both; cm $((BASE+100)) docs/a.md src/a.sh
    local tree="$TMP_ROOT/nopaid-tree"
    mk_tick_tree "$tree"
    TICK_BIN="$tree/scripts/luna/post-merge-refresh.sh"
    NOW=$((BASE+1000)); tick both PATH="$tree/bin:$PATH"
    assert_eq "no_paid_call: the tick ran both halves" 2 "$(( $(ncalls 'qmd update') + $(ncalls ast) ))"
    local verbs; verbs=$(grep '^qmd ' "$C/calls.log" | sed 's/ busy=.*//' | sort -u)
    assert_eq "no_paid_call: the only qmd verbs are update -c himmel and the bare embed" "qmd embed
qmd update -c himmel" "$verbs"
    assert_eq "no_paid_call: semantic-update.sh and claude never ran" "" "$(cat "$tree/sentinel.log")"
    TICK_BIN="$TICK"
}

row_no_paid_call_real_ast() {
    mkcase realast; seed_both; cm $((BASE+100)) src/a.sh
    local sd="$TMP_ROOT/realast-bin" t
    mkdir -p "$sd"
    printf '#!/bin/sh\necho "$*" >> "%s/graphify.log"\nexit 0\n' "$sd" > "$sd/graphify"
    for t in claude curl wget nc ssh; do printf '#!/bin/sh\necho "%s $*" >> "%s/sentinel.log"\nexit 99\n' "$t" "$sd" > "$sd/$t"; done
    chmod +x "$sd"/*; : > "$sd/graphify.log"; : > "$sd/sentinel.log"
    NOW=$((BASE+1000)); tick graph PMR_AST="$REPO_ROOT/scripts/graphify/ast-update.sh" PATH="$sd:$PATH"
    assert_eq "no_paid_call_real_ast: the only graphify call is update <corpus> --force" "update $C/primary --force" "$(cat "$sd/graphify.log")"
    assert_eq "no_paid_call_real_ast: claude and network tools never ran" "" "$(cat "$sd/sentinel.log")"
    assert_eq "no_paid_call_real_ast: the graph watermark moved on the real wrapper's success" "$(head_sha)" "$(sha_of graph)"
}

row_stamp_untouched() {
    mkcase stamps; seed_both; cm $((BASE+100)) docs/a.md src/a.sh
    printf 'stamp-bytes\n' > "$C/cache/refresh-stamp"; printf 'rc=0\nsummary=x\n' > "$C/cache/reindex-state"
    touch -t 202001010000 "$C/cache/refresh-stamp" "$C/cache/reindex-state"
    local before; before="$(cksum < "$C/cache/refresh-stamp") $(mtime_of "$C/cache/refresh-stamp") $(cksum < "$C/cache/reindex-state") $(mtime_of "$C/cache/reindex-state")"
    NOW=$((BASE+1000)); tick both
    local after; after="$(cksum < "$C/cache/refresh-stamp") $(mtime_of "$C/cache/refresh-stamp") $(cksum < "$C/cache/reindex-state") $(mtime_of "$C/cache/reindex-state")"
    assert_eq "stamp_untouched: both halves ran" 2 "$(( $(ncalls 'qmd update') + $(ncalls ast) ))"
    assert_eq "stamp_untouched: refresh stamp and reindex-state keep their bytes and mtime" "$before" "$after"
}

row_no_merge_path_caller() {
    local allow='^(scripts/luna/(post-merge-refresh\.sh|test-post-merge-refresh\.sh|graphmap-cadence\.sh|test-graphmap-cadence\.sh|keyword-lag\.py|test-keyword-lag\.sh)|scripts/evidence/drivers/himmel/(12695|13781|14332)\.sh$|scripts/lib/(observability-registry|test-observability-registry|test-doctor-luna-checks)\.sh|scripts/observability/(ledgers\.json|registry\.d/40-state\.json)|scripts/ci/suite-durations\.tsv|scripts/station-ops/bypass-flag-tiers\.tsv|scripts/ci/fixtures/ledger-drift-2026-11-25/|scripts/eval/lane-quality/tasks/[^/]+/(fixture/prompt\.md|task\.json)$|scripts/eval/prose-ablation/marks/[^/]+\.tsv$|docs/)'
    local hits
    hits=$(git -C "$REPO_ROOT" grep -l -e 'post-merge-refresh' -e 'PostMergeRefresh' 2>/dev/null | grep -Ev "$allow" || true)
    local doctor='scripts/lib/doctor-luna-checks.sh' rest
    rest=$(sed -E -e 's#state/post-merge-refresh([}"]|$)#\1#g' -e 's#grep -qs -- .--halves search. "[^"]*/graphmap-cadence/post-merge-refresh\.sh"##' "$REPO_ROOT/$doctor" | grep -e 'post-merge-refresh' -e 'PostMergeRefresh' || true)
    hits=$(printf '%s\n' "$hits" | grep -Fvx "$doctor" || true)
    [ -z "$rest" ] || hits="${hits:+$hits
}$doctor: $rest"
    assert_eq "no_merge_path_caller: only the tick, its verb, its tests, its docs, the duration ledger, its dated fixtures, the mined eval task text and the prose-ablation mark tables name it" "" "$hits"
}

row_third_failure_alerts() {
    mkcase third; seed_both; cm $((BASE+100)) docs/a.md
    printf 'fail' > "$C/qmd.mode"
    NOW=$((BASE+1000)); tick both
    NOW=$((BASE+1300)); tick both
    assert_eq "third_failure_alerts: no alert after two failures" 0 "$(nalerts 'fail post-merge-keyword')"
    NOW=$((BASE+1900)); tick both
    assert_eq "third_failure_alerts: the third failure alerts" 1 "$(nalerts 'fail post-merge-keyword')"
}

row_success_clears() {
    mkcase succ; seed_both; cm $((BASE+100)) docs/a.md
    printf 'fail' > "$C/qmd.mode"
    NOW=$((BASE+1000)); tick both
    NOW=$((BASE+1300)); tick both
    NOW=$((BASE+1900)); tick both
    printf 'ok' > "$C/qmd.mode"
    NOW=$((BASE+4000)); tick both
    assert_contains "success_clears: an ok run clears the alert" "clear post-merge-keyword" "$(cat "$C/alerts.log")"
    cm $((BASE+4100)) docs/b.md; printf 'fail' > "$C/qmd.mode"
    NOW=$((BASE+5000)); tick both
    assert_eq "success_clears: the streak restarted, one failure does not alert again" 1 "$(nalerts 'fail post-merge-keyword')"
}

row_hold_neither_alerts_nor_clears() {
    mkcase holdnc; seed_both; cm $((BASE+100)) docs/a.md
    printf 'fail' > "$C/qmd.mode"
    NOW=$((BASE+1000)); tick both
    NOW=$((BASE+1300)); tick both
    NOW=$((BASE+1400)); tick both
    assert_contains "hold_neither_alerts_nor_clears: a backoff tick is a hold" "keyword hold=backoff" "$TICK_OUT"
    assert_eq "hold_neither_alerts_nor_clears: no alert from a hold" 0 "$(nalerts 'fail post-merge-keyword')"
    assert_eq "hold_neither_alerts_nor_clears: no clear from a hold" 0 "$(nalerts 'clear post-merge-keyword')"
    NOW=$((BASE+1900)); tick both
    assert_eq "hold_neither_alerts_nor_clears: the hold kept the streak, so the third failure alerts" 1 "$(nalerts 'fail post-merge-keyword')"
}

row_twelve_skips_alert() {
    mkcase twelve; seed_both; cm $((BASE+100)) src/a.sh
    printf 'skip' > "$C/ast.mode"
    local i
    for i in 1 2 3 4 5 6 7 8 9 10 11; do NOW=$((BASE+1000+300*i)); tick graph; done
    assert_eq "twelve_skips_alert: no alert after eleven skips" 0 "$(nalerts 'fail post-merge-graph')"
    NOW=$((BASE+1000+300*12)); tick graph
    assert_eq "twelve_skips_alert: the twelfth skip alerts" 1 "$(nalerts 'fail post-merge-graph')"
    assert_contains "twelve_skips_alert: the alert names the reason" "promote-lock" "$(cat "$C/alerts.log")"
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
    mkcase onesend; seed_both; cm $((BASE+100)) src/a.sh
    mk_send_stub
    printf 'skip' > "$C/ast.mode"
    for i in 1 2 3 4 5 6 7 8 9 10 11 12 13; do NOW=$((BASE+1000+300*i)); tick_real_alert graph; done
    sends=$(grep -c . "$C/sends.log" || true)
    assert_eq "alert_once_per_streak: 13 skips in a row send one message" 1 "$sends"
    mkcase onesend2; seed_both; cm $((BASE+100)) src/a.sh
    mk_send_stub
    printf 'fail' > "$C/ast.mode"
    for i in 1000 1300 1900 3100; do NOW=$((BASE+i)); tick_real_alert graph; done
    sends=$(grep -c . "$C/sends.log" || true)
    assert_eq "alert_once_per_streak: 4 failures in a row send one message" 1 "$sends"
}

row_unwritable_state_dies() {
    mkcase nostate; seed_both; cm $((BASE+100)) docs/a.md
    printf 'breakstate' > "$C/qmd.mode"
    NOW=$((BASE+1000)); tick both
    assert_eq "unwritable_state_dies: a state write that fails stops the tick" 1 "$TICK_RC"
    assert_contains "unwritable_state_dies: and says what it could not write" "ERR cannot write" "$TICK_OUT"
    assert_not_contains "unwritable_state_dies: no ok is logged for the run" "keyword ok" "$TICK_OUT"
}

row_clean_exit_clears_tick_alert() {
    mkcase tickalert; seed_both
    NOW=$((BASE+1000)); tick both
    assert_eq "clean_exit_clears_tick_alert: exit 0" 0 "$TICK_RC"
    assert_contains "clean_exit_clears_tick_alert: the tick alert is cleared" "clear post-merge-tick" "$(cat "$C/alerts.log")"
}

row_graph_only_arm_never_runs_qmd() {
    mkcase graphonly; seed_both; cm $((BASE+100)) docs/a.md
    NOW=$((BASE+1000)); tick graph
    assert_eq "graph_only_arm_never_runs_qmd: no qmd call" 0 "$(ncalls qmd)"
    assert_eq "graph_only_arm_never_runs_qmd: the graph half ran" 1 "$(ncalls ast)"
    assert_eq "graph_only_arm_never_runs_qmd: the keyword watermark is untouched" "$W0" "$(sha_of qmd)"
}

row_search_only_arm_builds_no_map() {
    mkcase searchonly; seed_both; cm $((BASE+100)) docs/a.md
    arm HIMMEL-GraphPublish-Himmel
    NOW=$((BASE+1000)); tick search
    assert_eq "search_only_arm_builds_no_map: the tick exits 0" 0 "$TICK_RC"
    assert_eq "search_only_arm_builds_no_map: the himmel pages were updated once" 1 "$(ncalls 'qmd update -c himmel')"
    assert_eq "search_only_arm_builds_no_map: the search watermark moves to main" "$(head_sha)" "$(sha_of qmd)"
    assert_eq "search_only_arm_builds_no_map: no map build and no publishing" 0 "$(( $(ncalls ast) + $(ncalls cadence) ))"
    assert_eq "search_only_arm_builds_no_map: the map watermark is untouched" "$W0" "$(sha_of graph)"
}

row_search_only_arm_keeps_its_alarms() {
    mkcase searchalarm; seed_both; with_origin
    arm HIMMEL-JiraMirror; arm HIMMEL-GraphPublish-Himmel; arm HIMMEL-Qmd-Reindex
    mkdir -p "$C/jira"
    printf '  jira-himmel:\n    path: %s\n' "$C/jira" >> "$C/cfg/index.yml"
    : > "$C/jira/.cursor.json"; mt "$C/jira/.cursor.json" "$BASE"
    : > "$C/state/pages.ok"; mt "$C/state/pages.ok" "$BASE"
    : > "$C/jira/T-1.md"; mt "$C/jira/T-1.md" $((BASE+10))
    local new; new=$(GIT_COMMITTER_DATE="@$((BASE+100)) +0000" g -C "$C/primary" commit-tree "HEAD^{tree}" -p HEAD -m origin)
    g -C "$C/primary" push -q origin "$new:refs/heads/main"
    git -C "$C/primary" update-ref refs/remotes/origin/main "$W0"
    NOW=$((BASE+8000)); tick search
    assert_eq "search_only_alarms: a merge nobody pulled is fetched" "$new" "$(git -C "$C/primary" rev-parse refs/remotes/origin/main)"
    assert_eq "search_only_alarms: the Jira copy" 1 "$(nalerts 'fail post-merge-stale-jira ')"
    assert_eq "search_only_alarms: no alarm about a map" 0 "$(( $(nalerts 'fail post-merge-stale-graph ') + $(nalerts 'fail post-merge-stale-published ') ))"
    assert_eq "search_only_alarms: nothing is published" 0 "$(ncalls cadence)"
    assert_eq "search_only_alarms: a page that waits for the scheduled search job is no alarm" 0 "$(nalerts 'fail post-merge-stale-search ')"
}

row_sampler_runs_with_keyword_off() {
    mkcase samplegraph; seed_both
    NOW=$((BASE+1000)); tick graph
    assert_eq "sampler_runs_with_keyword_off: the sampler ran armed graph" "lag tick --index $C/cache/index.sqlite --state $C/state" "$(grep '^lag ' "$C/calls.log")"
}

row_sampler_index_order_matches_reindex() {
    mkcase sampleorder; seed_both
    : > "$C/cache/other.sqlite"
    NOW=$((BASE+1000)); tick graph QMD_INDEX_PATH="$C/cache/other.sqlite"
    assert_eq "sampler_index_order_matches_reindex: QMD_INDEX_PATH wins over INDEX_PATH, as in qmd-reindex.sh" "lag tick --index $C/cache/other.sqlite --state $C/state" "$(grep '^lag ' "$C/calls.log")"
}

row_no_index_no_sample() {
    mkcase noindex; seed_both; rm -f "$C/cache/index.sqlite"
    NOW=$((BASE+1000)); tick both
    assert_eq "no_index_no_sample: no sampler call" 0 "$(ncalls lag)"
    assert_eq "no_index_no_sample: one log line" 1 "$(grep -c 'no index' <<<"$TICK_OUT")"
}

row_sampler_after_keyword_before_graph() {
    mkcase order; seed_both; cm $((BASE+100)) docs/a.md src/a.sh
    NOW=$((BASE+1000)); tick both
    assert_eq "sampler_after_keyword_before_graph: keyword, then the sampler, then graph" "qmd qmd qmd lag ast" "$(cut -d' ' -f1 "$C/calls.log" | tr '\n' ' ' | sed 's/ $//')"
}

row_missing_lag_script_is_error() {
    mkcase nolag; seed_both; cm $((BASE+100)) docs/a.md
    NOW=$((BASE+1000)); tick both PMR_LAG="$C/bin/absent.py"
    assert_eq "missing_lag_script_is_error: the tick exits 3" 3 "$TICK_RC"
    assert_eq "missing_lag_script_is_error: one error line" 1 "$(grep -c 'ERR keyword-lag.py absent' <<<"$TICK_OUT")"
    assert_eq "missing_lag_script_is_error: the graph step still ran" 1 "$(ncalls ast)"
    assert_eq "missing_lag_script_is_error: the graph watermark moved" "$(head_sha)" "$(sha_of graph)"
    assert_eq "missing_lag_script_is_error: the tick alert is not cleared, so the runner's non-zero exit raises it" 0 "$(nalerts 'clear post-merge-tick')"
}

row_sampler_real_call_line() {
    mkcase realcall; seed_both
    NOW=$((BASE+100)); tick both PMR_LAG="$SCRIPT_DIR/keyword-lag.py"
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
    NOW=$((BASE+300)); tick both PMR_LAG="$SCRIPT_DIR/keyword-lag.py"
    assert_eq "sampler_real_call_line: exit 0" 0 "$TICK_RC"
    assert_contains "sampler_real_call_line: the real script's own line is in the tick's output" "keyword-lag: tick cursor=" "$TICK_OUT"
    assert_eq "sampler_real_call_line: the real script wrote the merge's row" 1 "$(grep -c "\"merge\":\"$m\"" "$C/state/keyword-lag.jsonl" 2>/dev/null)"
}

row_only_real_run_writes_row() {
    mkcase rows; seed_both; cm $((BASE+100)) docs/a.md; local m="$LAST"
    NOW=$((BASE+130)); tick both
    assert_eq "only_real_run_writes_row: a hold writes no row" 0 "$(nrows flow)"
    printf 'skip' > "$C/ast.mode"; printf 'busy' > "$C/qmd.mode"
    NOW=$((BASE+1000)); tick both
    assert_eq "only_real_run_writes_row: a skip writes no row" 0 "$(nrows flow)"
    printf 'ok' > "$C/ast.mode"; printf 'ok' > "$C/qmd.mode"
    NOW=$((BASE+1300)); tick both
    assert_eq "only_real_run_writes_row: a real run writes a start and an end per half" 4 "$(nrows flow)"
    assert_eq "only_real_run_writes_row: the graph end row carries from..to in its note" 1 "$(grep -c "\"flow\":\"post-merge-graph\".*\"ev\":\"end\".*$W0\.\.$m\|\"ev\":\"end\".*\"flow\":\"post-merge-graph\".*$W0\.\.$m" "$C/flow.jsonl")"
    assert_contains "only_real_run_writes_row: the keyword flow is named" '"flow":"post-merge-keyword"' "$(cat "$C/flow.jsonl")"
}

row_db_busy_is_skip() {
    mkcase busy; seed_both; cm $((BASE+100)) docs/a.md
    printf 'busy' > "$C/qmd.mode"
    NOW=$((BASE+1000)); tick both
    assert_contains "db_busy_is_skip: the real busy output reads as a skip" "keyword skip=db-busy" "$TICK_OUT"
    assert_not_contains "db_busy_is_skip: not a failure" "keyword fail" "$TICK_OUT"
    assert_eq "db_busy_is_skip: the watermark holds" "$W0" "$(sha_of qmd)"
    NOW=$((BASE+1300)); tick both
    assert_eq "db_busy_is_skip: no backoff, the next tick tries again" 2 "$(ncalls 'qmd update')"
}

row_promote_lock_is_skip() {
    mkcase promote; seed_both; cm $((BASE+100)) src/a.sh
    printf 'skip' > "$C/ast.mode"
    NOW=$((BASE+1000)); tick graph
    assert_contains "promote_lock_is_skip: exit 4 reads as a skip" "graph skip=promote-lock" "$TICK_OUT"
    assert_eq "promote_lock_is_skip: the watermark holds" "$W0" "$(sha_of graph)"
    NOW=$((BASE+1300)); tick graph
    assert_eq "promote_lock_is_skip: no backoff, the next tick tries again" 2 "$(ncalls ast)"
}

row_deadline_without_signature_is_fail() {
    mkcase deadline; seed_both; cm $((BASE+100)) docs/a.md
    printf 'timeout' > "$C/qmd.mode"
    NOW=$((BASE+1000)); tick both
    assert_contains "deadline_without_signature_is_fail: a qmd timeout with no busy signature fails" "keyword fail rc=3" "$TICK_OUT"
    assert_eq "deadline_without_signature_is_fail: the watermark holds" "$W0" "$(sha_of qmd)"
}

row_busy_timeout_and_deadline_passed() {
    mkcase deadl2; seed_both; cm $((BASE+100)) docs/a.md
    NOW=$((BASE+1000)); tick both
    assert_eq "busy_timeout_and_deadline_passed: the embed budget sits inside the 900 s deadline" "840" "$(cat "$C/embedmax" 2>/dev/null)"
    assert_contains "busy_timeout_and_deadline_passed: the busy timeout is 30000" "busy=30000" "$(grep '^qmd ' "$C/calls.log")"
}

row_backoff_after_failure() {
    mkcase backoff; seed_both; cm $((BASE+100)) docs/a.md
    printf 'fail' > "$C/qmd.mode"
    NOW=$((BASE+1000)); tick both
    NOW=$((BASE+1060)); tick both
    assert_eq "backoff_after_failure: no retry inside the 5 minute backoff" 1 "$(ncalls 'qmd update')"
    assert_contains "backoff_after_failure: the hold names the backoff" "keyword hold=backoff" "$TICK_OUT"
    NOW=$((BASE+1300)); tick both
    assert_eq "backoff_after_failure: retry once it passes" 2 "$(ncalls 'qmd update')"
    NOW=$((BASE+1300+599)); tick both
    assert_eq "backoff_after_failure: the second failure waits 10 minutes" 2 "$(ncalls 'qmd update')"
}

row_backoff_caps_at_an_hour() {
    mkcase backcap; seed_both; cm $((BASE+100)) docs/a.md
    printf 'fail' > "$C/qmd.mode"; printf '55\n' > "$C/state/keyword.fails"
    NOW=$((BASE+1000)); tick both
    assert_eq "backoff_caps_at_an_hour: a long streak waits an hour, not a negative time" "$((BASE+1000+3600))" "$(cat "$C/state/keyword.retry" 2>/dev/null)"
}

row_watermark_moved_before_lock_skips() {
    mkcase raced; seed_both; cm $((BASE+100)) src/a.sh
    mkdir -p "$C/fakebin"
    printf '#!/bin/sh\nprintf "%%s\\n" "%s" > "%s/state/graphify_head_sha"\necho 4\n' "$LAST" "$C" > "$C/fakebin/nproc"
    chmod +x "$C/fakebin/nproc"
    NOW=$((BASE+1000)); tick graph PATH="$C/fakebin:$PATH"
    assert_eq "watermark_moved_before_lock_skips: a watermark another tick moved is not run on stale state" 0 "$(ncalls ast)"
    assert_contains "watermark_moved_before_lock_skips: the race is logged" "graph hold=raced" "$TICK_OUT"
    mkcase raced2; seed_both; cm $((BASE+100)) src/a.sh
    mkdir -p "$C/fakebin"
    printf '#!/bin/sh\nprintf "%%s\\n" "%s" > "%s/state/graph.retry"\necho 4\n' "$((BASE+9000))" "$C" > "$C/fakebin/nproc"
    chmod +x "$C/fakebin/nproc"
    NOW=$((BASE+1000)); tick graph PATH="$C/fakebin:$PATH"
    assert_eq "watermark_moved_before_lock_skips: a backoff another tick set meanwhile holds the run" 0 "$(ncalls ast)"
    assert_contains "watermark_moved_before_lock_skips: and is logged as a backoff" "graph hold=backoff" "$TICK_OUT"
}

row_slow_graph_floors_hourly() {
    mkcase slow; seed_both; cm $((BASE+100)) src/a.sh
    printf 'slow' > "$C/ast.mode"; echo $((BASE+1000)) > "$C/now"
    NOW="$C/now"; tick graph
    assert_eq "slow_graph_floors_hourly: the slow run happened" 1 "$(ncalls ast)"
    cm $((BASE+1500)) src/b.sh
    printf 'ok' > "$C/ast.mode"; echo $((BASE+2200)) > "$C/now"
    tick graph
    assert_eq "slow_graph_floors_hourly: inside the half hour the graph does not run" 1 "$(ncalls ast)"
    assert_contains "slow_graph_floors_hourly: the floor is logged" "graph hold=slow-floor" "$TICK_OUT"
    echo $((BASE+1000+1800)) > "$C/now"; tick graph
    assert_eq "slow_graph_floors_hourly: it runs again half an hour on" 2 "$(ncalls ast)"
    cm $((BASE+4700)) src/c.sh
    echo $((BASE+5400)) > "$C/now"; tick graph
    assert_eq "slow_graph_floors_hourly: a fast run lifts the floor" 3 "$(ncalls ast)"
}

row_load_defers_then_runs() {
    mkcase load; seed_both; cm $((BASE+100)) docs/a.md src/a.sh
    NOW=$((BASE+1000)); tick both PMR_LOAD=999
    assert_eq "load_defers_then_runs: load at or above the cores defers keyword" 0 "$(ncalls 'qmd update')"
    assert_contains "load_defers_then_runs: the defer is a skip" "keyword skip=load" "$TICK_OUT"
    NOW=$((BASE+100+1799)); tick both PMR_LOAD=999
    assert_eq "load_defers_then_runs: still deferred under 1800 s after the merge" 0 "$(ncalls 'qmd update')"
    NOW=$((BASE+100+1800)); tick both PMR_LOAD=999
    assert_eq "load_defers_then_runs: runs anyway 1800 s after the merge" 1 "$(ncalls 'qmd update')"
    assert_eq "load_defers_then_runs: graph too" 1 "$(ncalls ast)"
}

row_primary_off_main_skips() {
    mkcase offmain; seed_both; cm $((BASE+100)) docs/a.md
    g -C "$C/primary" checkout -q -b topic
    NOW=$((BASE+1000)); tick both
    assert_contains "primary_off_main_skips: keyword skip" "keyword skip=primary-off-main" "$TICK_OUT"
    assert_contains "primary_off_main_skips: graph skip" "graph skip=primary-off-main" "$TICK_OUT"
    assert_eq "primary_off_main_skips: nothing ran" 0 "$(( $(ncalls 'qmd update') + $(ncalls ast) ))"
    assert_eq "primary_off_main_skips: watermarks hold" "$W0 $W0" "$(sha_of qmd) $(sha_of graph)"
}

row_runs_at_low_priority() {
    mkcase nicety; seed_both; cm $((BASE+100)) docs/a.md src/a.sh
    local want; want=$(nice -n 15 nice)
    NOW=$((BASE+1000)); tick both
    [ "$(grep -c "^qmd .* nice=$want\$" "$C/calls.log")" = 3 ] || sed 's/^/    call: /' "$C/calls.log"
    assert_eq "runs_at_low_priority: every qmd call (update, embed, verify embed) ran niced" "3" "$(grep -c "^qmd .* nice=$want\$" "$C/calls.log")"
    assert_eq "runs_at_low_priority: ast ran niced" "1" "$(grep -c "^ast .* nice=$want\$" "$C/calls.log")"
}

row_code_only_skips_keyword() {
    mkcase codeonly; seed_both; cm $((BASE+100)) src/a.sh lib/b.py
    NOW=$((BASE+1000)); tick both
    assert_eq "code_only_skips_keyword: no keyword run" 0 "$(ncalls 'qmd update')"
    assert_eq "code_only_skips_keyword: watermark moves to main" "$(head_sha)" "$(sha_of qmd)"
    assert_eq "code_only_skips_keyword: the graph half runs" 1 "$(ncalls ast)"
}

row_dot_dir_md_skips_keyword() {
    mkcase dotdir; seed_both; cm $((BASE+100)) .claude/notes.md
    NOW=$((BASE+1000)); tick both
    assert_eq "dot_dir_md_skips_keyword: a dot-directory .md is not indexed" 0 "$(ncalls 'qmd update')"
    assert_eq "dot_dir_md_skips_keyword: watermark moves to main" "$(head_sha)" "$(sha_of qmd)"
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
    mkcase outside; seed_both; cm $((BASE+100)) docs/a.md src/a.sh
    local caller="$C/merge-caller.sh" out rc
    cat > "$caller" <<'CALLER'
#!/bin/sh
name="post-merge-"
name="${name}refresh.sh"
exec_tick() { bash "$TICK_DIR/$name" --halves both; }
exec_tick
rc=$?
exit "$rc"
CALLER
    out=$(env HOME="$HOME" TICK_DIR="$(dirname "$TICK")" PMR_CASE="$C" PMR_BUSY_FIXTURE="$BUSY_FIXTURE" \
        PMR_QMD="$C/bin/qmd" PMR_AST="$C/bin/ast" PMR_PRIMARY="$C/primary" PMR_STATE="$C/state" \
        PMR_NOW="$((BASE+1000))" PMR_LOAD=0 PMR_ALERT="$C/bin/alert" PMR_REINDEX_LOCK="$C/reindex.lock" \
        PMR_LAG="$C/bin/lag.py" QMD_CONFIG_DIR="$C/cfg" INDEX_PATH="$C/cache/index.sqlite" \
        HIMMEL_FLOW_RUNS_LEDGER="$C/flow.jsonl" sh "$caller" 2>&1)
    rc=$?
    assert_eq "refuses_outside_runner: a caller that builds the tick's name at run time exits 2" 2 "$rc"
    assert_eq "refuses_outside_runner: it logs exactly one line" 1 "$(printf '%s\n' "$out" | grep -c .)"
    assert_contains "refuses_outside_runner: the line says the parent is not the armed runner" "not the armed runner" "$out"
    assert_eq "refuses_outside_runner: no keyword refresh ran" 0 "$(ncalls 'qmd update')"
    assert_eq "refuses_outside_runner: no graph refresh ran" 0 "$(ncalls ast)"
    assert_eq "refuses_outside_runner: no sampler ran" 0 "$(ncalls lag)"
    assert_eq "refuses_outside_runner: the keyword watermark stays" "$W0" "$(sha_of qmd)"
    assert_eq "refuses_outside_runner: the graph watermark stays" "$W0" "$(sha_of graph)"
    assert_eq "refuses_outside_runner: no flow row written" 0 "$(nrows .)"
}

row_refuses_stale_marker() {
    mkcase stale; seed_both; cm $((BASE+100)) docs/a.md
    local out rc
    out=$(env HOME="$HOME" PMR_ARMED_PID=1 PMR_CASE="$C" PMR_QMD="$C/bin/qmd" PMR_AST="$C/bin/ast" \
        PMR_PRIMARY="$C/primary" PMR_STATE="$C/state" PMR_NOW="$((BASE+1000))" PMR_LOAD=0 PMR_ALERT="$C/bin/alert" \
        PMR_LAG="$C/bin/lag.py" QMD_CONFIG_DIR="$C/cfg" INDEX_PATH="$C/cache/index.sqlite" \
        bash "$TICK" --halves both 2>&1)
    rc=$?
    assert_eq "refuses_stale_marker: a marker naming another process exits 2" 2 "$rc"
    assert_eq "refuses_stale_marker: nothing ran" 0 "$(( $(ncalls 'qmd update') + $(ncalls ast) ))"
}

row_runner_parent_runs() {
    mkcase runnerok; seed_both; cm $((BASE+100)) docs/a.md
    NOW=$((BASE+1000)); tick both
    assert_eq "runner_parent_runs: a parent that is the marker's process runs the tick" 0 "$TICK_RC"
    assert_eq "runner_parent_runs: both halves ran" 2 "$(( $(ncalls 'qmd update') + $(ncalls ast) ))"
}

row_runner_emits_marker() {
    assert_contains "runner_emits_marker: the generated runner exports its own pid for the tick" \
        'export PMR_ARMED_PID=$$' "$(cat "$SCRIPT_DIR/graphmap-cadence.sh")"
}

row_graph_fail_holds_only_graph() {
    mkcase gfail; seed_both; cm $((BASE+100)) docs/a.md
    printf 'fail' > "$C/ast.mode"
    NOW=$((BASE+1000)); tick both
    assert_eq "graph_fail_holds_only_graph: qmd_head_sha advances to main" "$(head_sha)" "$(sha_of qmd)"
    assert_eq "graph_fail_holds_only_graph: graphify_head_sha holds" "$W0" "$(sha_of graph)"
    assert_eq "graph_fail_holds_only_graph: graph.fails counts one" 1 "$(cat "$C/state/graph.fails" 2>/dev/null || echo none)"
    assert_eq "graph_fail_holds_only_graph: keyword.fails absent" "absent" "$([ -e "$C/state/keyword.fails" ] && echo present || echo absent)"
    assert_eq "graph_fail_holds_only_graph: the watermark file is one bare sha" "$(head_sha)" "$(cat "$C/state/qmd_head_sha")"
}

row_diff_scopes_the_paths() {
    mkcase scope; seed_both; cm $((BASE+100)) docs/a.md; cm $((BASE+110)) src/b.sh
    git -C "$C/primary" rm -q README.md; g -C "$C/primary" commit -q -m del
    NOW=$((BASE+1000)); tick both
    local paths; paths=$(cat "$C/state/qmd.paths" 2>/dev/null)
    assert_contains "diff_scopes_the_paths: an added path is listed" "A	docs/a.md" "$paths"
    assert_contains "diff_scopes_the_paths: another added path" "A	src/b.sh" "$paths"
    assert_contains "diff_scopes_the_paths: a deleted path is listed" "D	README.md" "$paths"
    assert_eq "diff_scopes_the_paths: nothing else is listed" 3 "$(printf '%s\n' "$paths" | grep -c .)"
    assert_contains "diff_scopes_the_paths: the run is told the list" "changed paths=3" "$TICK_OUT"
}

row_missing_or_foreign_watermark_runs_whole() {
    mkcase foreign; seed_both; cm $((BASE+100)) docs/a.md
    printf '%s\n' "0123456789012345678901234567890123456789" > "$C/state/graphify_head_sha"
    NOW=$((BASE+1000)); tick both
    assert_eq "foreign_watermark_runs_whole: graph ran once" 1 "$(ncalls ast)"
    assert_eq "foreign_watermark_runs_whole: it settles at main" "$(head_sha)" "$(sha_of graph)"
    assert_eq "foreign_watermark_runs_whole: no path list for a whole run" "absent" "$([ -e "$C/state/graph.paths" ] && echo present || echo absent)"
    assert_contains "foreign_watermark_runs_whole: the qmd half was scoped" "keyword changed paths=1" "$TICK_OUT"
}

row_legacy_watermark_is_read() {
    mkcase legacy; cm $((BASE+100)) docs/a.md
    printf '%s\n' "$W0" > "$C/state/qmd.sha"; printf '%s\n' "$W0" > "$C/state/graph.sha"
    NOW=$((BASE+1000)); tick both
    assert_contains "legacy_watermark_is_read: the old qmd.sha seeds the diff" "keyword changed paths=1" "$TICK_OUT"
    assert_eq "legacy_watermark_is_read: the new file is written" "$(head_sha)" "$(sha_of qmd)"
}

row_cap_wraps_each_half() {
    mkcase cap; seed_both; cm $((BASE+100)) docs/a.md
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
    NOW=$((BASE+1000)); tick both PATH="$C/fakebin:$PATH"
    assert_eq "cap_wraps_each_half: both halves ran" 2 "$(( $(ncalls 'qmd update') + $(ncalls ast) ))"
    assert_eq "cap_wraps_each_half: two capped runs (plus one probe each)" 4 "$(grep -c -- '--scope' "$C/cap.log")"
    assert_contains "cap_wraps_each_half: memory cap" "MemoryMax=4G" "$(cat "$C/cap.log")"
    assert_contains "cap_wraps_each_half: cpu cap" "CPUQuota=150%" "$(cat "$C/cap.log")"
    mkcase nocap; seed_both; cm $((BASE+100)) docs/a.md
    NOW=$((BASE+1000)); tick both PMR_NO_CAP=1
    assert_eq "cap_wraps_each_half: PMR_NO_CAP runs plain" 2 "$(( $(ncalls 'qmd update') + $(ncalls ast) ))"
}

row_flock_held_skips() {
    command -v flock >/dev/null 2>&1 || { echo "  SKIP: flock_held_skips needs flock(1)"; return 0; }
    mkcase flk; seed_both; cm $((BASE+100)) docs/a.md
    mkdir -p "$C/state"
    flock -n "$C/state/graph.flock" sleep 30 &
    local holder=$!
    echo "$holder" >> "$TMP_ROOT/bg.pids"
    sleep 1
    printf 'A\told.md\n' > "$C/state/graph.paths"
    NOW=$((BASE+1000)); tick both
    assert_eq "flock_held_skips: the previous path list is left alone" "A	old.md" "$(cat "$C/state/graph.paths")"
    assert_eq "flock_held_skips: graph did not run under a held flock" 0 "$(ncalls ast)"
    assert_eq "flock_held_skips: graphify_head_sha holds" "$W0" "$(sha_of graph)"
    assert_eq "flock_held_skips: qmd is unaffected" "$(head_sha)" "$(sha_of qmd)"
    assert_eq "flock_held_skips: the tick exits 0" 0 "$TICK_RC"
    kill "$holder" 2>/dev/null; wait "$holder" 2>/dev/null
}

row_failed_lock_call_is_error() {
    mkcase flkbad; seed_both; cm $((BASE+100)) docs/a.md
    printf '#!/bin/sh\nexit 65\n' > "$C/bin/flock"; chmod +x "$C/bin/flock"
    NOW=$((BASE+1000)); tick graph "PATH=$C/bin:$PATH"
    assert_eq "failed_lock_call_is_error: the tick exits 1" 1 "$TICK_RC"
    assert_contains "failed_lock_call_is_error: the lock and the exit code are named" "ERR graph cannot take $C/state/graph.flock (lock call exit 65)" "$TICK_OUT"
    assert_not_contains "failed_lock_call_is_error: it is not read as a live lock" "skip=live-lock" "$TICK_OUT"
    assert_eq "failed_lock_call_is_error: graph did not run" 0 "$(ncalls ast)"
    assert_eq "failed_lock_call_is_error: graphify_head_sha holds" "$W0" "$(sha_of graph)"
    assert_eq "failed_lock_call_is_error: the half's lock directory is released" no "$([ -d "$C/state/graph.lock" ] && echo yes || echo no)"
}

row_red_control_watermark_advances_on_failure() {
    mkcase red; seed_both; cm $((BASE+100)) docs/a.md
    sed 's/^    if \[ "\$rc" = 0 \]; then$/    if true; then/' "$TICK" > "$C/mutant.sh"
    if cmp -s "$TICK" "$C/mutant.sh"; then fail "red_control: the mutation did not apply"; return 0; fi
    TICK_BIN="$C/mutant.sh"
    printf 'fail' > "$C/ast.mode"
    NOW=$((BASE+1000)); tick both
    TICK_BIN="$TICK"
    if [ "$(sha_of graph)" != "$W0" ]; then pass "red_control: the broken script moves graphify_head_sha on failure (the check can fail)"
    else fail "red_control: the mutant held the watermark, so the hold check proves nothing"; fi
}

arm() { printf '%s\n' "* * * * * /x/job.sh # $1" >> "$C/crontab"; }
mt() { python3 -I -c 'import os,sys; os.utime(sys.argv[1], (int(sys.argv[2]),) * 2)' "$1" "$2"; }
mk_peer() {
    cat > "$C/bin/peer" <<'STUB'
#!/usr/bin/env bash
echo "peer $*" >> "$PMR_CASE/calls.log"
exit "$(cat "$PMR_CASE/peer.rc" 2>/dev/null || echo 0)"
STUB
    chmod +x "$C/bin/peer"
}
origin_merge() {
    local c
    c=$(GIT_AUTHOR_DATE="@$1 +0000" GIT_COMMITTER_DATE="@$1 +0000" g -C "$C/primary" commit-tree "HEAD^{tree}" -p HEAD -m origin)
    git -C "$C/primary" update-ref refs/remotes/origin/main "$c"
}

mk_tip() {
    local blob tree
    blob=$(printf '%s\n' "$1" | git -C "$C/primary" hash-object -w --stdin)
    tree=$(printf '100644 blob %s\tbuilt_at_commit\n' "$blob" | git -C "$C/primary" mktree)
    g -C "$C/primary" commit-tree "$tree" -m data
}

row_merge_publishes_graph() {
    mkcase publish; seed_both; cm $((BASE+100)) src/a.sh
    printf '#off# * * * * * /x/job.sh # HIMMEL-GraphPublish-Himmel\n' > "$C/crontab"
    NOW=$((BASE+1000)); tick graph
    assert_eq "merge_publishes_graph: a commented publish row publishes nothing" 0 "$(ncalls cadence)"
    arm HIMMEL-GraphPublish-Himmel
    NOW=$((BASE+1300)); tick graph
    assert_eq "merge_publishes_graph: the merge's graph is published once, with no semantic flag" \
        "cadence --flow-name post-merge-publish ledger=$C/state" "$(grep '^cadence' "$C/calls.log")"
    NOW=$((BASE+1600)); tick graph
    assert_eq "merge_publishes_graph: not again without a merge" 1 "$(ncalls cadence)"
    g -C "$C/primary" update-ref refs/remotes/origin/graph-data "$(g -C "$C/primary" commit-tree 'HEAD^{tree}' -m other)"
    NOW=$((BASE+1900)); tick graph
    assert_eq "merge_publishes_graph: another publisher's tip is judged again" 2 "$(ncalls cadence)"
    cm $((BASE+2000)) src/b.sh
    NOW=$((BASE+3000)); tick graph
    assert_eq "merge_publishes_graph: the next merge is published" 3 "$(ncalls cadence)"
}

row_publish_failure_holds_nothing_else() {
    mkcase pubfail; seed_both; cm $((BASE+100)) docs/a.md
    arm HIMMEL-GraphPublish-Himmel; printf 'fail' > "$C/cadence.mode"
    NOW=$((BASE+1000)); tick both
    assert_contains "publish_failure_holds_nothing_else: the failure is logged" "publish fail rc=3" "$TICK_OUT"
    assert_eq "publish_failure_holds_nothing_else: the search and graph halves still ran" "$(head_sha) $(head_sha)" "$(sha_of qmd) $(sha_of graph)"
    NOW=$((BASE+1060)); tick both
    assert_eq "publish_failure_holds_nothing_else: no retry inside the backoff" 1 "$(ncalls cadence)"
    NOW=$((BASE+1300)); tick both
    NOW=$((BASE+1900)); tick both
    assert_eq "publish_failure_holds_nothing_else: the third failure alerts" 1 "$(nalerts 'fail post-merge-publish')"
    printf 'ok' > "$C/cadence.mode"
    NOW=$((BASE+3200)); tick both
    assert_contains "publish_failure_holds_nothing_else: a success clears it" "clear post-merge-publish" "$(cat "$C/alerts.log")"
}

row_publish_nothing_sent_is_judged() {
    mkcase pubnone; seed_both; cm $((BASE+100)) src/a.sh
    arm HIMMEL-GraphPublish-Himmel; printf 'locked' > "$C/cadence.mode"
    NOW=$((BASE+1000)); tick graph
    NOW=$((BASE+1060)); tick graph
    assert_eq "publish_nothing_sent_is_judged: a held promote lock is tried again on the next tick" 2 "$(ncalls cadence)"
    printf 'nothing' > "$C/cadence.mode"; printf '4' > "$C/status.rc"
    NOW=$((BASE+1100)); tick graph
    assert_contains "publish_nothing_sent_is_judged: nothing sent while the branch is behind is a failure" "publish fail rc=4" "$TICK_OUT"
    printf '0' > "$C/status.rc"
    git -C "$C/primary" update-ref refs/remotes/origin/graph-data "$(mk_tip "$LAST")"
    NOW=$((BASE+1500)); tick graph
    assert_contains "publish_nothing_sent_is_judged: nothing sent to a current branch is done" "publish ok" "$TICK_OUT"
}

row_peer_gets_the_published_graph() {
    mkcase peer; seed_both; cm $((BASE+100)) src/a.sh
    arm HIMMEL-GraphPublish-Himmel; mk_peer; printf '1' > "$C/peer.rc"
    local first="$LAST"
    NOW=$((BASE+1000)); tick graph
    assert_eq "peer_gets_the_published_graph: the hook is handed the published build commit" "peer $LAST" "$(grep '^peer' "$C/calls.log")"
    assert_contains "peer_gets_the_published_graph: its failure is logged" "peer fail rc=1" "$TICK_OUT"
    printf '0' > "$C/peer.rc"
    NOW=$((BASE+1300)); tick graph
    assert_eq "peer_gets_the_published_graph: a failed fetch is retried" 2 "$(ncalls peer)"
    NOW=$((BASE+1600)); tick graph
    assert_eq "peer_gets_the_published_graph: a delivered graph is not fetched again" 2 "$(ncalls peer)"
    cm $((BASE+1700)) src/b.sh; printf 'fail' > "$C/cadence.mode"
    rm -f "$C/state/peer.done"
    NOW=$((BASE+2000)); tick graph
    assert_contains "peer_gets_the_published_graph: the second publish did fail" "publish fail rc=3" "$TICK_OUT"
    assert_eq "peer_gets_the_published_graph: a failed publish does not hold the earlier graph back" 3 "$(ncalls peer)"
    assert_eq "peer_gets_the_published_graph: it is the earlier build that is handed over" "peer $first" "$(grep '^peer' "$C/calls.log" | tail -n 1)"
}

row_changed_pages_reach_the_index() {
    mkcase pages; seed_both
    mkdir -p "$C/vault/.git" "$C/jira"
    printf '  luna:\n    path: %s\n  jira-himmel:\n    path: %s\n' "$C/vault" "$C/jira" >> "$C/cfg/index.yml"
    : > "$C/vault/note.md"; : > "$C/cache/refresh-stamp"; mt "$C/cache/refresh-stamp" 2000000000
    NOW=$((BASE+1000)); tick both PMR_REINDEX="$C/bin/reindex"
    assert_eq "changed_pages_reach_the_index: nothing runs unless the search refresh is armed" 0 "$(ncalls reindex)"
    arm HIMMEL-Qmd-Reindex
    mt "$C/cache/refresh-stamp" 1000000000
    NOW=$((BASE+1300)); tick both PMR_REINDEX="$C/bin/reindex"
    assert_eq "changed_pages_reach_the_index: a page newer than the index is taken in" "reindex --qmd-bin $C/bin/qmd --no-cleanup" "$(grep '^reindex' "$C/calls.log")"
    assert_eq "changed_pages_reach_the_index: the refresh lock is given back" absent "$([ -e "$C/reindex.lock" ] && echo present || echo absent)"
    NOW=$((BASE+1600)); tick both PMR_REINDEX="$C/bin/reindex"
    assert_eq "changed_pages_reach_the_index: not again while nothing changes" 1 "$(ncalls reindex)"
    sleep 1; : > "$C/vault/.git/x.md"
    NOW=$((BASE+1900)); tick both PMR_REINDEX="$C/bin/reindex"
    assert_eq "changed_pages_reach_the_index: a hidden folder starts nothing" 1 "$(ncalls reindex)"
    : > "$C/jira/T-1.md"
    NOW=$((BASE+2200)); tick both PMR_REINDEX="$C/bin/reindex"
    assert_eq "changed_pages_reach_the_index: a new ticket page is taken in" 2 "$(ncalls reindex)"
}

row_stale_graph_alarms() {
    mkcase stalegraph; seed_both; mk_peer; arm HIMMEL-GraphPublish-Himmel
    local tip; tip=$(mk_tip "$W0")
    git -C "$C/primary" update-ref refs/remotes/origin/graph-data "$tip"
    printf '%s %s %s\n' "$W0" "$tip" "$W0" > "$C/state/publish.done"; cp "$C/state/publish.done" "$C/state/peer.done"
    origin_merge $((BASE+100))
    printf '99999999999' > "$C/state/publish.retry"; printf '99999999999' > "$C/state/peer.retry"
    NOW=$((BASE+3000)); tick graph
    assert_eq "stale_graph_alarms: a young merge is not stale" 0 "$(nalerts 'fail post-merge-stale')"
    NOW=$((BASE+7400)); tick graph
    assert_eq "stale_graph_alarms: the local graph" 1 "$(nalerts 'fail post-merge-stale-graph ')"
    assert_eq "stale_graph_alarms: the published graph" 1 "$(nalerts 'fail post-merge-stale-published ')"
    assert_eq "stale_graph_alarms: the other computer's graph" 1 "$(nalerts 'fail post-merge-stale-peer ')"
    git -C "$C/primary" update-ref refs/remotes/origin/main "$W0"
    : > "$C/alerts.log"
    NOW=$((BASE+7700)); tick graph
    assert_contains "stale_graph_alarms: cleared once nothing is owed" "clear post-merge-stale-published" "$(cat "$C/alerts.log")"
}

row_stale_pages_alarm() {
    mkcase stalepages; seed_both
    mkdir -p "$C/jira"
    printf '  jira-himmel:\n    path: %s\n' "$C/jira" >> "$C/cfg/index.yml"
    arm HIMMEL-Qmd-Reindex; arm 'HIMMEL-JiraMirror (note)'
    : > "$C/state/pages.ok"; mt "$C/state/pages.ok" "$BASE"
    : > "$C/jira/T-1.md"; mt "$C/jira/T-1.md" $((BASE+10))
    : > "$C/jira/.cursor.json"; mt "$C/jira/.cursor.json" "$BASE"
    printf '1' > "$C/reindex.rc"
    NOW=$((BASE+7000)); tick both PMR_REINDEX="$C/bin/reindex"
    assert_eq "stale_pages_alarm: nothing is stale under two hours" 0 "$(nalerts 'fail post-merge-stale')"
    NOW=$((BASE+7300)); tick both PMR_REINDEX="$C/bin/reindex"
    assert_eq "stale_pages_alarm: the search index" 1 "$(nalerts 'fail post-merge-stale-search ')"
    assert_eq "stale_pages_alarm: the Jira copy" 1 "$(nalerts 'fail post-merge-stale-jira ')"
}

row_failed_step_is_not_done() {
    mkcase faildone; seed_both; mkdir -p "$C/jira"
    printf '  jira-himmel:\n    path: %s\n' "$C/jira" >> "$C/cfg/index.yml"
    : > "$C/jira/T-1.md"; arm HIMMEL-Qmd-Reindex; printf '1' > "$C/reindex.rc"
    NOW=$((BASE+1000)); tick both PMR_REINDEX="$C/bin/reindex"
    assert_eq "failed_step_is_not_done: a failed first refresh leaves no done mark" absent "$([ -e "$C/state/pages.ok" ] && echo present || echo absent)"
    NOW=$((BASE+1300)); tick both PMR_REINDEX="$C/bin/reindex"
    assert_eq "failed_step_is_not_done: and it is tried again" 2 "$(ncalls reindex)"
    arm HIMMEL-GraphPublish-Himmel; printf 'noref' > "$C/cadence.mode"
    NOW=$((BASE+1400)); tick graph
    assert_contains "failed_step_is_not_done: a publish that leaves no readable graph fails" "publish fail rc=1" "$TICK_OUT"
    assert_eq "failed_step_is_not_done: and records nothing" absent "$([ -e "$C/state/publish.done" ] && echo present || echo absent)"
    mk_peer; printf '%s %s %s\n' "$W0" "$(mk_tip '')" "$W0" > "$C/state/publish.done"
    NOW=$((BASE+1500)); tick graph
    assert_eq "failed_step_is_not_done: the hook is not run without a build commit" 0 "$(ncalls peer)"
    assert_contains "failed_step_is_not_done: the peer step did run and failed" "peer fail rc=1" "$TICK_OUT"
    assert_eq "failed_step_is_not_done: and nothing counts as delivered" absent "$([ -e "$C/state/peer.done" ] && echo present || echo absent)"
}

row_failed_read_is_not_empty() {
    mkcase failread; seed_both
    printf '#!/bin/sh\necho "crontab: permission denied" >&2\nexit 1\n' > "$C/bin/crontab-broken"
    chmod +x "$C/bin/crontab-broken"
    NOW=$((BASE+1000)); tick graph PMR_CRONTAB="$C/bin/crontab-broken"
    assert_eq "failed_read_is_not_empty: an unreadable crontab fails the tick" 1 "$TICK_RC"
    assert_eq "failed_read_is_not_empty: so the runner's tick alert is not cleared" 0 "$(nalerts 'clear post-merge-tick')"
    arm HIMMEL-Qmd-Reindex
    : > "$C/state/pages.ok"; mt "$C/state/pages.ok" "$BASE"
    rm "$C/cfg/index.yml"
    NOW=$((BASE+1300)); tick both PMR_REINDEX="$C/bin/reindex"
    assert_contains "failed_read_is_not_empty: an unreadable collection list is not 'no pages'" "pages fail" "$TICK_OUT"
    NOW=$((BASE+9000)); tick both PMR_REINDEX="$C/bin/reindex"
    assert_eq "failed_read_is_not_empty: the search alarm is raised after two hours" 1 "$(nalerts 'fail post-merge-stale-search ')"
    arm HIMMEL-GraphPublish-Himmel; printf 'fail' > "$C/cadence.mode"
    NOW=$((BASE+10000)); tick graph
    assert_eq "failed_read_is_not_empty: a graph never published is not called current" 0 "$(nalerts 'clear post-merge-stale-published')"
    NOW=$((BASE+17300)); tick graph
    assert_eq "failed_read_is_not_empty: and alarms after two hours" 1 "$(nalerts 'fail post-merge-stale-published ')"
}

row_one_lock_after_the_graph() {
    mkcase afterlock; seed_both; cm $((BASE+100)) src/a.sh
    arm HIMMEL-GraphPublish-Himmel
    mkdir -p "$C/state/after.lock"
    printf '%s\n' "$(livepid)" > "$C/state/after.lock/pid"; printf '%s\n' "$BASE" > "$C/state/after.lock/acquired"
    NOW=$((BASE+1000)); tick graph
    assert_eq "one_lock_after_the_graph: another tick's lock keeps the publish out" 0 "$(ncalls cadence)"
    assert_eq "one_lock_after_the_graph: the graph half still ran" "$(head_sha)" "$(sha_of graph)"
    NOW=$((BASE+1900)); tick graph
    assert_eq "one_lock_after_the_graph: a lock held over 30 minutes alerts" 1 "$(nalerts 'fail post-merge-after')"
    printf '%s\n' "$(deadpid)" > "$C/state/after.lock/pid"
    NOW=$((BASE+2200)); tick graph
    NOW=$((BASE+2500)); tick graph
    assert_eq "one_lock_after_the_graph: a gone tick's lock is removed and the next tick publishes" 1 "$(ncalls cadence)"
    assert_eq "one_lock_after_the_graph: the lock is given back" absent "$([ -e "$C/state/after.lock" ] && echo present || echo absent)"
}

row_age_is_of_the_published_graph() {
    mkcase ofpub; seed_both
    g init -q --bare "$C/origin.git"
    git -C "$C/primary" remote add origin "$C/origin.git"
    cm $((BASE+100)) src/a.sh
    g -C "$C/primary" push -q origin main
    mkdir -p "$C/primary/graphify-out"
    printf '{"nodes":[],"built_at_commit":"%s"}\n' "$LAST" > "$C/primary/graphify-out/graph.json"
    local tip; tip=$(mk_tip "$W0")
    g -C "$C/primary" push -q origin "$tip:refs/heads/graph-data"
    git -C "$C/primary" update-ref -d refs/remotes/origin/graph-data
    arm HIMMEL-GraphPublish-Himmel; printf 'nothing' > "$C/cadence.mode"
    NOW=$((BASE+1000)); tick graph
    assert_eq "age_is_of_the_published_graph: the published branch is fetched" "$tip" "$(git -C "$C/primary" rev-parse -q --verify refs/remotes/origin/graph-data || echo none)"
    NOW=$((BASE+1300)); tick graph
    NOW=$((BASE+7400)); tick graph
    assert_eq "age_is_of_the_published_graph: an older published build is stale although the local graph is current" 1 "$(nalerts 'fail post-merge-stale-published ')"
}

row_crontab_not_read_fails_the_tick() {
    mkcase cronread; seed_both
    NOW=$((BASE+1000)); tick graph PMR_CRONTAB="$C/bin/no-such-crontab -l"
    assert_eq "crontab_not_read: a missing crontab program fails the tick" 1 "$TICK_RC"
    printf '#!/bin/sh\nexit 1\n' > "$C/bin/crontab-mute"; chmod +x "$C/bin/crontab-mute"
    NOW=$((BASE+1300)); tick graph PMR_CRONTAB="$C/bin/crontab-mute"
    assert_eq "crontab_not_read: exit 1 without a word fails the tick" 1 "$TICK_RC"
    printf '#!/bin/sh\necho "no crontab for x" >&2\nexit 1\n' > "$C/bin/crontab-none"; chmod +x "$C/bin/crontab-none"
    NOW=$((BASE+1600)); tick graph PMR_CRONTAB="$C/bin/crontab-none"
    assert_eq "crontab_not_read: an empty table is read" 0 "$TICK_RC"
}

with_origin() {
    g init -q --bare "$C/origin.git"
    git -C "$C/primary" remote add origin "$C/origin.git"
    g -C "$C/primary" push -q origin main
}

row_deleted_published_branch_is_published_again() {
    mkcase delpub; seed_both; with_origin; arm HIMMEL-GraphPublish-Himmel
    local tip; tip=$(mk_tip "$W0")
    git -C "$C/primary" update-ref refs/remotes/origin/graph-data "$tip"
    printf '%s %s %s\n' "$W0" "$tip" "$W0" > "$C/state/publish.done"
    NOW=$((BASE+2000)); tick graph
    NOW=$((BASE+2300)); tick graph
    assert_eq "deleted_published_branch: the graph is published again" 1 "$(ncalls cadence)"
}

row_publish_reads_the_new_tip() {
    mkcase newtip; seed_both; with_origin; arm HIMMEL-GraphPublish-Himmel
    git -C "$C/primary" config remote.origin.fetch +refs/heads/main:refs/remotes/origin/main
    local old; old=$(mk_tip "$W0")
    g -C "$C/primary" push -q origin "$old:refs/heads/graph-data"
    git -C "$C/primary" update-ref refs/remotes/origin/graph-data "$old"
    printf '%s\n' "$((BASE+1000))" > "$C/state/watch.fetch"
    cm $((BASE+100)) src/a.sh
    NOW=$((BASE+1000)); tick graph
    local sent; sent=$(git -C "$C/origin.git" rev-parse refs/heads/graph-data)
    assert_contains "publish_reads_the_new_tip: the record names what was just sent" " $sent " "$(cat "$C/state/publish.done" 2>/dev/null)"
}

row_moving_build_name_is_not_current() {
    mkcase movingbac; seed_both; arm HIMMEL-GraphPublish-Himmel; printf 'fail' > "$C/cadence.mode"
    git -C "$C/primary" update-ref refs/remotes/origin/graph-data "$(mk_tip HEAD)"
    NOW=$((BASE+1000)); tick graph
    NOW=$((BASE+8300)); tick graph
    assert_eq "moving_build_name: a build named HEAD is unreadable, not current" 1 "$(nalerts 'fail post-merge-stale-published ')"
}

row_lost_origin_is_a_failed_fetch() {
    mkcase noorigin; seed_both
    printf '%s\n' "$BASE" > "$C/state/watch.fetch"
    local t
    for t in 2000 2400 3100; do NOW=$((BASE+t)); tick graph; done
    assert_eq "lost_origin: three failed fetches alert" 1 "$(nalerts 'fail post-merge-fetch')"
}

row_cut_off_collection_list_is_unreadable() {
    mkcase cutlist; seed_both; arm HIMMEL-Qmd-Reindex; arm HIMMEL-JiraMirror
    printf 'collections:\n  him' > "$C/cfg/index.yml"
    : > "$C/state/pages.ok"; mt "$C/state/pages.ok" 2000000000
    NOW=$((BASE+1000)); tick graph
    assert_eq "cut_off_list: no alarm is cleared" 0 "$(( $(nalerts 'clear post-merge-stale-search') + $(nalerts 'clear post-merge-stale-jira') ))"
    NOW=$((BASE+8300)); tick graph
    assert_eq "cut_off_list: the search alarm" 1 "$(nalerts 'fail post-merge-stale-search ')"
    assert_eq "cut_off_list: the Jira alarm" 1 "$(nalerts 'fail post-merge-stale-jira ')"
}

row_readable_list_clears_the_pages_alarm() {
    mkcase pagesback; seed_both; arm HIMMEL-Qmd-Reindex
    : > "$C/state/pages.ok"; mt "$C/state/pages.ok" 2000000000
    mv "$C/cfg/index.yml" "$C/cfg/index.saved"
    local t
    for t in 1000 1300 1900; do NOW=$((BASE+t)); tick both PMR_REINDEX="$C/bin/reindex"; done
    assert_eq "pages_back: an unreadable list alerts" 1 "$(nalerts 'fail post-merge-pages')"
    mv "$C/cfg/index.saved" "$C/cfg/index.yml"
    NOW=$((BASE+3200)); tick both PMR_REINDEX="$C/bin/reindex"
    assert_eq "pages_back: read again with nothing owed clears it" 1 "$(nalerts 'clear post-merge-pages')"
}

dead_after_lock() {
    mkdir -p "$C/state/after.lock"
    printf '%s\n' "$(deadpid)" > "$C/state/after.lock/pid"; printf '%s\n' "$BASE" > "$C/state/after.lock/acquired"
}

row_one_cleaner_takes_a_dead_lock() {
    mkcase takeover; seed_both; dead_after_lock
    mkdir "$C/state/after.lock.takeover"; mt "$C/state/after.lock.takeover" $((BASE+990))
    NOW=$((BASE+1000)); tick graph
    assert_eq "one_cleaner: another cleaner's dead lock is left to it" present "$([ -e "$C/state/after.lock" ] && echo present || echo absent)"
    NOW=$((BASE+3000)); tick graph
    assert_eq "one_cleaner: a takeover left behind alerts" 1 "$(nalerts 'fail post-merge-after')"
    mkcase unstamped; seed_both; mkdir -p "$C/state/after.lock"; mt "$C/state/after.lock" $((BASE+990))
    NOW=$((BASE+1000)); tick graph
    assert_eq "one_cleaner: a lock that names no pid yet is left" present "$([ -e "$C/state/after.lock" ] && echo present || echo absent)"
}

row_dead_lock_that_stays_is_a_failure() {
    mkcase stuck; seed_both; dead_after_lock
    : > "$C/state/after.lock/extra"
    NOW=$((BASE+1000)); tick graph
    assert_eq "dead_lock_stays: the tick fails" 1 "$TICK_RC"
    assert_eq "dead_lock_stays: it alerts" 1 "$(nalerts 'fail post-merge-after')"
    assert_not_contains "dead_lock_stays: nothing is reported removed" "removed the lock" "$TICK_OUT"
}

row_vanished_lock_raises_no_alarm() {
    mkcase vanished; seed_both; dead_after_lock
    mkdir -p "$C/fakebin"
    cat > "$C/fakebin/mkdir" <<'STUB'
#!/usr/bin/env bash
for a in "$@"; do
    case "$a" in */after.lock.takeover) rm -rf "${a%.takeover}" ;; esac
done
PATH="${PATH#*:}" exec mkdir "$@"
STUB
    chmod +x "$C/fakebin/mkdir"
    NOW=$((BASE+1000)); tick graph PATH="$C/fakebin:$PATH"
    assert_contains "vanished_lock: the lock went away under the takeover" "skip=unstamped-lock" "$TICK_OUT"
    assert_eq "vanished_lock: a lock that is gone raises no alarm" 0 "$(nalerts 'fail post-merge-after')"
}

row_never_published_remote_fetches_clean() {
    mkcase neverpub; seed_both; with_origin
    NOW=$((BASE+2000)); tick graph
    assert_contains "never_published: the fetch is clean" "fetch ok" "$TICK_OUT"
    assert_eq "never_published: no fetch failure is counted" absent "$([ -e "$C/state/fetch.fails" ] && echo present || echo absent)"
}

for row in crontab_not_read_fails_the_tick deleted_published_branch_is_published_again publish_reads_the_new_tip \
    moving_build_name_is_not_current lost_origin_is_a_failed_fetch cut_off_collection_list_is_unreadable \
    readable_list_clears_the_pages_alarm one_cleaner_takes_a_dead_lock dead_lock_that_stays_is_a_failure \
    vanished_lock_raises_no_alarm never_published_remote_fetches_clean \
    merge_publishes_graph publish_failure_holds_nothing_else publish_nothing_sent_is_judged \
    peer_gets_the_published_graph changed_pages_reach_the_index stale_graph_alarms stale_pages_alarm \
    failed_step_is_not_done failed_read_is_not_empty one_lock_after_the_graph age_is_of_the_published_graph \
    quiet_window_holds max_wait_fires burst_fires_once ignored_merges_count_for_neither \
    delayed_pull_fires_once failed_refresh_keeps_watermark tree_moved_during_run \
    unchanged_graph_still_settles range_with_nothing_moves_watermark seeds_without_running \
    non_ancestor_runs_once dead_lock_refuses_loud live_lock_skips lock_past_30_min_alerts_once \
    lock_alert_names_pid lock_released_when_state_write_dies sampler_index_order_matches_reindex \
    reindex_lock_live_skips_keyword reindex_lock_dead_does_not_skip merge_runs_embed_once \
    reindex_lock_live_skips_embed embed_busy_is_skip failed_embed_is_handled no_paid_call \
    no_paid_call_real_ast stamp_untouched no_merge_path_caller third_failure_alerts success_clears \
    hold_neither_alerts_nor_clears twelve_skips_alert alert_once_per_streak unwritable_state_dies clean_exit_clears_tick_alert \
    graph_only_arm_never_runs_qmd search_only_arm_builds_no_map search_only_arm_keeps_its_alarms sampler_runs_with_keyword_off no_index_no_sample \
    sampler_after_keyword_before_graph missing_lag_script_is_error sampler_real_call_line only_real_run_writes_row db_busy_is_skip \
    promote_lock_is_skip deadline_without_signature_is_fail busy_timeout_and_deadline_passed \
    backoff_after_failure backoff_caps_at_an_hour watermark_moved_before_lock_skips slow_graph_floors_hourly load_defers_then_runs primary_off_main_skips \
    runs_at_low_priority code_only_skips_keyword dot_dir_md_skips_keyword usage decide \
    refuses_outside_runner refuses_stale_marker runner_parent_runs runner_emits_marker \
    deadline_kills_the_whole_tree fast_run_under_deadline_is_clean index_writer_lock_skips_keyword \
    graph_fail_holds_only_graph diff_scopes_the_paths missing_or_foreign_watermark_runs_whole legacy_watermark_is_read \
    cap_wraps_each_half flock_held_skips failed_lock_call_is_error red_control_watermark_advances_on_failure; do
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
