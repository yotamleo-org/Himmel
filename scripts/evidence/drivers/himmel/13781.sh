#!/usr/bin/env bash
# evidence: on a busy machine the post-merge tick runs the code graph update 30 minutes after the oldest uncovered merge, not 30 minutes after the first tick that found the load high.
# verify: fix
# mutate: scripts/luna/post-merge-refresh.sh::for t in ${times:-}; do
# not-shown: the real rebuild and its repair, carried on a fork of https://github.com/Graphify-Labs/graphify in its pull request 27, named in scripts/upstreams.json (a stub records the call), and the keyword, arm, status and run-list changes
set -uo pipefail
umask 077

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || exit 2
repo=$(pwd) || exit 2
unset GIT_DIR GIT_COMMON_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GRAPHIFY_OUT HIMMEL_FLOW_RUNS_LEDGER HIMMEL_KEYWORD_LAG_LEDGER
w=$(mktemp -d "${TMPDIR:?}/tick13781.XXXXXX") || exit 2 # prim-ok: scratch home and repository for one run
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/home" "$w/primary" "$w/state" "$w/bin" || exit 2
export HOME="$w/home" XDG_CACHE_HOME="$w/cache" XDG_CONFIG_HOME="$w/config"

g() { git -C "$w/primary" -c user.name=t -c user.email=t -c commit.gpgsign=false -c core.hooksPath=/dev/null "$@"; }
base=1800000000
commit() {
    echo "$1" > "$w/primary/$2" || exit 2
    g add "$2" || exit 2
    GIT_AUTHOR_DATE="@$1 +0000" GIT_COMMITTER_DATE="@$1 +0000" g commit -q -m "c$1" || exit 2
}
g init -q || exit 2
g symbolic-ref HEAD refs/heads/main || exit 2
commit "$base" a.sh
g rev-parse HEAD > "$w/state/graphify_head_sha" || exit 2
merged=$((base + 100))
commit "$merged" b.sh
commit $((merged + 600)) c.sh

printf '#!/bin/sh\necho ran >> "%s/ast.log"\n' "$w" > "$w/bin/ast" || exit 2
printf '#!/bin/sh\nexit 0\n' > "$w/bin/alert" || exit 2
: > "$w/ast.log"
chmod +x "$w/bin/ast" "$w/bin/alert" || exit 2

# shellcheck disable=SC2016
tick() {
    env PMR_AST="$w/bin/ast" PMR_PRIMARY="$w/primary" PMR_STATE="$w/state" PMR_NOW="$1" PMR_LOAD=999 \
        PMR_ALERT="$w/bin/alert" PMR_REINDEX_LOCK="$w/reindex.lock" HIMMEL_FLOW_RUNS_LEDGER="$w/flow.jsonl" PMR_CRONTAB=true \
        bash -c 'PMR_ARMED_PID=$$; export PMR_ARMED_PID; bash "$@"; rc=$?; exit "$rc"' runner \
        "$repo/scripts/luna/post-merge-refresh.sh" --halves graph > "$w/tick.out" 2>&1 || { tail -n 3 "$w/tick.out"; fail "the tick did not end cleanly"; }
}

tick $((merged + 900))
[ ! -s "$w/ast.log" ] || fail "the update ran 900 s after the merge although the load is high"
echo 'load high, 900 s after the merge: the update waits'

tick $((merged + 1800))
runs=$(wc -l < "$w/ast.log") || exit 2
printf 'load still high, 1800 s after the merge: %s update run(s)\n' "$((runs))"
[ "$runs" -eq 1 ] || fail "the update is still deferred 30 minutes after the merge"
echo 'EVIDENCE-CLAIM holds'
