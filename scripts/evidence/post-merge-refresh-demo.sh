#!/usr/bin/env bash
# Before/after demo: five rapid merges, one coalesced run, scoped paths, watermarks, a failing graph half, a RED control.
# standalone-cli: operator — run by hand to re-capture the before/after evidence; usage: post-merge-refresh-demo.sh [--before-ref <git-ref>]
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
BEFORE_REF=""
if [ "${1:-}" = --before-ref ] && [ $# -eq 2 ]; then BEFORE_REF="$2"; fi
[ -n "$BEFORE_REF" ] || BEFORE_REF="$(git -C "$REPO" merge-base HEAD origin/main 2>/dev/null || git -C "$REPO" rev-parse HEAD)"

WORK="${DEMO_TMP:-$HOME/himmel_tmp/pmr-demo}/demo.$$"
mkdir -p "$WORK" || exit 1
trap 'rm -rf "$WORK"' EXIT
BASE=1800000000
FAILS=0
ok() { printf '  OK   %s\n' "$1"; }
no() { printf '  FAIL %s\n' "$1"; FAILS=$((FAILS + 1)); }
check() { if [ "$2" = "$3" ]; then ok "$1 ($3)"; else no "$1: want '$2', got '$3'"; fi; }

g() { git -c user.name=t -c user.email=t@t -c commit.gpgsign=false -c core.hooksPath=/dev/null "$@"; }

cat > "$WORK/reindex-stub.sh" <<'STUB'
#!/usr/bin/env bash
echo "reindex $*" >> "$DEMO_CASE/qmd.runs"
[ -z "${PMR_CHANGED_PATHS:-}" ] || cp "$PMR_CHANGED_PATHS" "$DEMO_CASE/qmd.handed" 2>/dev/null
exit 0
STUB
cat > "$WORK/ast-stub.sh" <<'STUB'
#!/usr/bin/env bash
echo "ast $*" >> "$DEMO_CASE/graph.runs"
[ -z "${PMR_CHANGED_PATHS:-}" ] || cp "$PMR_CHANGED_PATHS" "$DEMO_CASE/graph.handed" 2>/dev/null
[ "$(cat "$DEMO_CASE/ast.mode" 2>/dev/null)" != fail ] || exit 5
exit 0
STUB
printf '#!/bin/sh\nexit 0\n' > "$WORK/alert-stub.sh"
printf '#!/bin/sh\nexit 0\n' > "$WORK/qmd-stub"
printf '#!/usr/bin/env python3\n' > "$WORK/lag-stub.py"
chmod +x "$WORK"/*.sh "$WORK/qmd-stub"
mkdir -p "$WORK/cfg" "$WORK/cache"
sed 's/^  golden:/  himmel:/' "$REPO/scripts/lib/fixtures/qmd-collection-golden/index.yml" > "$WORK/cfg/index.yml"
: > "$WORK/cache/index.sqlite"

commit_at() {
    mkdir -p "$C/primary/$(dirname "$2")"
    echo "$1 $2" > "$C/primary/$2"
    git -C "$C/primary" add -A
    GIT_AUTHOR_DATE="@$1 +0000" GIT_COMMITTER_DATE="@$1 +0000" g -C "$C/primary" commit -q -m "c$1"
}
new_case() {
    C="$WORK/$1"
    mkdir -p "$C/primary" "$C/state"
    g init -q "$C/primary" 2>/dev/null
    git -C "$C/primary" symbolic-ref HEAD refs/heads/main
    commit_at "$BASE" README.md
    W0=$(git -C "$C/primary" rev-parse HEAD)
    : > "$C/qmd.runs"; : > "$C/graph.runs"
    printf ok > "$C/ast.mode"
}
# shellcheck disable=SC2016
tick() {
    env DEMO_CASE="$C" PMR_QMD="$WORK/qmd-stub" PMR_AST="$WORK/ast-stub.sh" PMR_REINDEX="$WORK/reindex-stub.sh" \
        PMR_PRIMARY="$C/primary" PMR_STATE="$C/state" PMR_NOW="$2" PMR_LOAD=0 PMR_NO_CAP=1 \
        PMR_ALERT="$WORK/alert-stub.sh" PMR_REINDEX_LOCK="$C/reindex.lock" PMR_LAG="$WORK/lag-stub.py" \
        QMD_CONFIG_DIR="$WORK/cfg" INDEX_PATH="$WORK/cache/index.sqlite" HOME="$WORK" \
        HIMMEL_FLOW_RUNS_LEDGER="$C/flow.jsonl" \
        bash -c 'PMR_ARMED_PID=$$; export PMR_ARMED_PID; bash "$@"; rc=$?; exit "$rc"' runner "$1" --halves "$3" > "$C/last.out" 2>&1; [ -z "${DEMO_DEBUG:-}" ] || sed "s/^/    tick: /" "$C/last.out"
}
nruns() { local n; n=$(grep -c . "$C/$1.runs" 2>/dev/null); echo "${n:-0}"; }

burst() {
    local t first=""
    for t in 1000 1010 1020 1030 1040; do commit_at $((BASE + t)) "docs/m$t.md"; done
    MAIN=$(git -C "$C/primary" rev-parse HEAD)
    printf '%s\n' "$W0" > "$C/state/$2"; printf '%s\n' "$W0" > "$C/state/$3"
    for t in 1060 1120 1180 1240 1300 1360 1420 1480 1540 1600 1660; do
        tick "$1" $((BASE + t)) both
        if [ -z "$first" ] && [ "$(nruns qmd)" -gt 0 ]; then first=$((t - 1040)); fi
    done
    FIRST_RUN_AFTER_LAST_MERGE="${first:-never}"
}

printf 'BEFORE (%s)\n' "$(git -C "$REPO" rev-parse --short "$BEFORE_REF")"
mkdir -p "$WORK/b/scripts/luna" "$WORK/b/scripts/lib"
git -C "$REPO" show "$BEFORE_REF:scripts/luna/post-merge-refresh.sh" > "$WORK/b/scripts/luna/post-merge-refresh.sh" || { echo "demo: no runner at $BEFORE_REF" >&2; exit 2; }
for f in "$REPO"/scripts/lib/*.sh "$REPO"/scripts/lib/*.py; do [ -e "$f" ] && cp "$f" "$WORK/b/scripts/lib/"; done
new_case before
burst "$WORK/b/scripts/luna/post-merge-refresh.sh" qmd.sha graph.sha
printf '  five merges at +0..+40 s; first run %s s after the last merge; qmd runs=%s graph runs=%s\n' \
    "$FIRST_RUN_AFTER_LAST_MERGE" "$(nruns qmd)" "$(nruns graph)"
printf '  state files: %s\n' "$(cd "$C/state" && echo *)"
printf '  path list handed to the run: %s\n' "$([ -s "$C/qmd.handed" ] && echo yes || echo none)"
if [ "$FIRST_RUN_AFTER_LAST_MERGE" = never ] || [ "$FIRST_RUN_AFTER_LAST_MERGE" -gt 180 ]; then
    ok "before: slower than 3 minutes (the gap this ticket closes)"
else
    no "before: already inside 3 minutes"
fi

printf '\nAFTER (%s)\n' "$(git -C "$REPO" rev-parse --short HEAD)"
AFTER_SCRIPT="$REPO/scripts/luna/post-merge-refresh.sh"
new_case after
burst "$AFTER_SCRIPT" qmd_head_sha graphify_head_sha
printf '  five merges at +0..+40 s; first run %s s after the last merge\n' "$FIRST_RUN_AFTER_LAST_MERGE"
check "one coalesced qmd run" 1 "$(nruns qmd)"
check "one coalesced graph run" 1 "$(nruns graph)"
check "run landed within 180 s of the last merge" yes "$([ "$FIRST_RUN_AFTER_LAST_MERGE" != never ] && [ "$FIRST_RUN_AFTER_LAST_MERGE" -le 180 ] && echo yes || echo no)"
check "qmd_head_sha == main" "$MAIN" "$(cat "$C/state/qmd_head_sha")"
check "graphify_head_sha == main" "$MAIN" "$(cat "$C/state/graphify_head_sha")"
printf '  changed paths handed to the qmd run (git diff --name-status):\n'
sed 's/^/    /' "$C/qmd.handed"
check "exactly the five added paths" "$(printf 'A\tdocs/m%s.md\n' 1000 1010 1020 1030 1040)" "$(cat "$C/qmd.handed")"
printf '  state dir:\n'
for f in qmd_head_sha graphify_head_sha qmd.paths graph.paths; do printf '    %-18s %s\n' "$f" "$(head -1 "$C/state/$f" 2>/dev/null | cut -c1-40)"; done

fail_case() {
    new_case "$2"
    printf '%s\n' "$W0" > "$C/state/qmd_head_sha"; printf '%s\n' "$W0" > "$C/state/graphify_head_sha"
    commit_at $((BASE + 2000)) docs/late.md
    MAIN=$(git -C "$C/primary" rev-parse HEAD)
    printf fail > "$C/ast.mode"
    tick "$1" $((BASE + 2200)) both
}
printf '\nFAILING GRAPH HALF\n'
fail_case "$AFTER_SCRIPT" failing
check "qmd_head_sha advances" "$MAIN" "$(cat "$C/state/qmd_head_sha")"
check "graphify_head_sha holds" "$W0" "$(cat "$C/state/graphify_head_sha")"
check "graph.fails counts one" 1 "$(cat "$C/state/graph.fails" 2>/dev/null || echo none)"

printf '\nRED CONTROL (mutant advances the watermark whatever the exit code)\n'
MUTANT="$REPO/scripts/luna/.pmr-mutant.$$.sh"
trap 'rm -rf "$WORK" "$MUTANT"' EXIT
# shellcheck disable=SC2016
sed 's/^    if \[ "\$rc" = 0 \]; then$/    if true; then/' "$AFTER_SCRIPT" > "$MUTANT"
fail_case "$MUTANT" red
rm -f "$MUTANT"
if [ "$(cat "$C/state/graphify_head_sha")" = "$MAIN" ]; then
    ok "the failure-hold check goes red on the mutant (graphify_head_sha moved to main despite exit 5)"
else
    no "mutant did not move the watermark; the check proves nothing"
fi

printf '\n%s\n' "$([ "$FAILS" = 0 ] && echo 'DEMO OK' || echo "DEMO FAILED: $FAILS")"
[ "$FAILS" = 0 ]
