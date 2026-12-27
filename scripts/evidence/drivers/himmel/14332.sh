#!/usr/bin/env bash
# verify: feature
# evidence: one merge makes the post-merge tick update the code graph and publish it, and a published graph that stays behind a merge for more than 2 hours raises an alarm
# mutate: scripts/luna/post-merge-refresh.sh::pmr_behind published
# not-shown: the real graph build and publish (stand-ins record the calls), the hook for a second computer, the search index, the ticket copy and their alarms
set -u
umask 077

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

repo=$PWD
unset GIT_DIR GIT_COMMON_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GRAPHIFY_OUT HIMMEL_KEYWORD_LAG_LEDGER
. scripts/lib/prim.sh || { echo "setup: no prim.sh"; exit 2; }
w="$(tmpdir)" || { echo "setup: no scratch directory"; exit 2; }
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/home" "$w/primary" "$w/state" "$w/bin" || { echo "setup: no scratch directories"; exit 2; }
export HOME="$w/home" XDG_CACHE_HOME="$w/cache" XDG_CONFIG_HOME="$w/config" P="$w/primary" W="$w"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t

g() { git -C "$P" -c commit.gpgsign=false -c core.hooksPath=/dev/null "$@"; }
commit() {
    echo "$1" >"$P/$2" && g add "$2" && GIT_AUTHOR_DATE="@$1 +0000" GIT_COMMITTER_DATE="@$1 +0000" g commit -q -m "c$1"
}
base=1800000000
{ g init -q && g symbolic-ref HEAD refs/heads/main && commit "$base" a.sh && g rev-parse HEAD >"$w/state/graphify_head_sha"; } || { echo "setup: no scratch repository"; exit 2; }

cat >"$w/bin/ast" <<'STUB'
#!/bin/sh
echo ran >>"$W/ast.log"
STUB
cat >"$w/bin/publish" <<'STUB'
#!/usr/bin/env bash
set -eu
echo called >>"$W/publish.log"
[ ! -e "$W/publish.broken" ] || { echo 'publish: the branch was refused'; exit 1; }
blob=$(git -C "$P" rev-parse refs/heads/main | git -C "$P" hash-object -w --stdin)
tree=$(printf '100644 blob %s\tbuilt_at_commit\n' "$blob" | git -C "$P" mktree)
tip=$(git -C "$P" commit-tree "$tree" -m graph)
git -C "$P" update-ref refs/remotes/origin/graph-data "$tip"
echo "publish-graph-channel: published graph-data $tip"
STUB
cat >"$w/bin/alert" <<'STUB'
#!/bin/sh
[ "$1" != fail ] || echo "$2: $5" >>"$W/alarms.log"
STUB
chmod +x "$w/bin/ast" "$w/bin/publish" "$w/bin/alert" || { echo "setup: no stand-ins"; exit 2; }
: >"$w/ast.log"
: >"$w/publish.log"
: >"$w/alarms.log"
echo '*/5 * * * * true # HIMMEL-GraphPublish-Himmel' >"$w/crontab"

tick() {
    env PMR_AST="$w/bin/ast" PMR_GRAPH_CADENCE="$w/bin/publish" PMR_ALERT="$w/bin/alert" PMR_PRIMARY="$P" PMR_STATE="$w/state" \
        PMR_NOW="$1" PMR_LOAD=0 PMR_NO_CAP=1 PMR_REINDEX_LOCK="$w/reindex.lock" HIMMEL_FLOW_RUNS_LEDGER="$w/flow.jsonl" PMR_CRONTAB="cat $w/crontab" \
        PMR_ARMED_PID=$$ bash "$repo/scripts/luna/post-merge-refresh.sh" --halves graph >"$w/tick.out" 2>&1 \
        || { tail -n 3 "$w/tick.out"; fail "the tick did not end cleanly"; }
}
published_is_main() { [ "$(g show refs/remotes/origin/graph-data:built_at_commit 2>/dev/null)" = "$(g rev-parse refs/heads/main)" ]; }
count() { local n; n=$(wc -l <"$1") || exit 2; echo "$((n))"; }

merged=$((base + 100))
commit "$merged" b.sh || { echo "setup: no merge"; exit 2; }
tick $((merged + 900))
echo "one merge, one tick: $(count "$w/ast.log") graph update, $(count "$w/publish.log") publish"
published_is_main || fail "the merge did not publish the code graph"
echo "the published graph is built at the merged commit; alarms: $(count "$w/alarms.log")"
[ ! -s "$w/alarms.log" ] || fail "a current graph raised an alarm"

: >"$w/publish.broken"
second=$((base + 2000))
commit "$second" c.sh || { echo "setup: no second merge"; exit 2; }
tick $((second + 900))
echo "second merge, publishing broken, 15 minutes later: alarms: $(count "$w/alarms.log")"
[ ! -s "$w/alarms.log" ] || fail "an alarm came before the graph was 2 hours behind"
tick $((second + 7300))
echo "more than 2 hours later:"
sed 's/^/alarm: /' "$w/alarms.log"
grep -q '^post-merge-stale-published: ' "$w/alarms.log" || fail "a published graph more than 2 hours behind a merge raised no alarm"
echo "EVIDENCE-CLAIM holds"
