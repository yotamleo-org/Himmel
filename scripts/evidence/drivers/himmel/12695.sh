#!/usr/bin/env bash
# evidence: five merges 10 s apart give one coalesced refresh within 180 s of the last, both per-tool watermarks end at main with the five changed paths handed over, and a failing graph half holds graphify_head_sha while qmd_head_sha advances.
# not-shown: a real qmd update, embed or graph build (qmd and graphify are stubs)
# not-shown: the systemd-run memory and CPU cap (PMR_NO_CAP=1) and the armed cron row
set -u
umask 077

r="$PWD"
RUNNER="$r/scripts/luna/post-merge-refresh.sh"
[ -f "$RUNNER" ] || { echo "setup: $RUNNER is absent"; exit 2; }
WORK="$(mktemp -d "${TMPDIR:?}/ev-12695.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
MUTANT="$r/scripts/luna/.pmr-mutant.$$.sh"
trap 'rm -rf "$WORK" "$MUTANT"' EXIT
BASE=1800000000
bad=""
check() {
    if [ "$2" = "$3" ]; then
        printf '  OK   %s (%s)\n' "$1" "$4"
    else
        printf '  FAIL %s (%s)\n' "$1" "$4"
        bad="$bad${bad:+; }$1"
    fi
}
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t
g() { git -c commit.gpgsign=false -c core.hooksPath=/dev/null "$@"; }

cat > "$WORK/reindex-stub.sh" <<'STUB'
#!/usr/bin/env bash
echo "reindex $*" >> "$DEMO_CASE/qmd.runs"
[ -z "${PMR_CHANGED_PATHS:-}" ] || cp "$PMR_CHANGED_PATHS" "$DEMO_CASE/qmd.handed"
exit 0
STUB
cat > "$WORK/ast-stub.sh" <<'STUB'
#!/usr/bin/env bash
echo "ast $*" >> "$DEMO_CASE/graph.runs"
[ -z "${PMR_CHANGED_PATHS:-}" ] || cp "$PMR_CHANGED_PATHS" "$DEMO_CASE/graph.handed"
[ "$(cat "$DEMO_CASE/ast.mode")" != fail ] || exit 5
exit 0
STUB
printf '#!/bin/sh\nexit 0\n' > "$WORK/alert-stub.sh"
printf '#!/bin/sh\nexit 0\n' > "$WORK/qmd-stub"
printf '#!/usr/bin/env python3\n' > "$WORK/lag-stub.py"
chmod +x "$WORK"/*.sh "$WORK/qmd-stub"
mkdir -p "$WORK/cfg" "$WORK/cache"
sed 's/^  golden:/  himmel:/' "$r/scripts/lib/fixtures/qmd-collection-golden/index.yml" > "$WORK/cfg/index.yml" || { echo "setup: no qmd config fixture"; exit 2; }
: > "$WORK/cache/index.sqlite"

commit_at() {
    mkdir -p "$C/primary/$(dirname "$2")"
    echo "$1 $2" > "$C/primary/$2"
    g -C "$C/primary" add -A
    GIT_AUTHOR_DATE="@$1 +0000" GIT_COMMITTER_DATE="@$1 +0000" g -C "$C/primary" commit -q -m "c$1" || { echo "setup: commit failed"; exit 2; }
}
new_case() {
    local f
    C="$WORK/$1"
    mkdir -p "$C/primary" "$C/state"
    g init -q "$C/primary" || { echo "setup: no fixture repository"; exit 2; }
    g -C "$C/primary" symbolic-ref HEAD refs/heads/main
    commit_at "$BASE" README.md
    W0=$(g -C "$C/primary" rev-parse HEAD)
    for f in qmd.sha graph.sha qmd_head_sha graphify_head_sha; do printf '%s\n' "$W0" > "$C/state/$f"; done
    : > "$C/qmd.runs"; : > "$C/graph.runs"
    printf ok > "$C/ast.mode"
}
# shellcheck disable=SC2016
tick() {
    env DEMO_CASE="$C" PMR_QMD="$WORK/qmd-stub" PMR_AST="$WORK/ast-stub.sh" PMR_REINDEX="$WORK/reindex-stub.sh" \
        PMR_PRIMARY="$C/primary" PMR_STATE="$C/state" PMR_NOW="$2" PMR_LOAD=0 PMR_NO_CAP=1 \
        PMR_ALERT="$WORK/alert-stub.sh" PMR_REINDEX_LOCK="$C/reindex.lock" PMR_LAG="$WORK/lag-stub.py" \
        QMD_CONFIG_DIR="$WORK/cfg" INDEX_PATH="$WORK/cache/index.sqlite" HOME="$WORK" \
        HIMMEL_FLOW_RUNS_LEDGER="$C/flow.jsonl" PMR_CRONTAB=true \
        bash -c 'PMR_ARMED_PID=$$; export PMR_ARMED_PID; bash "$@"; rc=$?; exit "$rc"' runner "$1" --halves both > "$C/last.out" 2>&1
}
nruns() { grep -c . "$C/$1.runs"; }
short() {
    case "$1" in
        "$WORK"/*) head -n 1 "$1" 2>/dev/null | cut -c1-12 ;;
    esac
}

echo "== five merges, 10 s apart, one tick a minute"
new_case burst
for t in 1000 1010 1020 1030 1040; do commit_at $((BASE + t)) "docs/m$t.md"; done
MAIN=$(g -C "$C/primary" rev-parse HEAD)
first=never
for t in 1060 1120 1180 1240 1300 1360 1420 1480 1540 1600 1660; do
    tick "$RUNNER" $((BASE + t))
    if [ "$first" = never ] && [ "$(nruns qmd)" -gt 0 ] && [ "$(nruns graph)" -gt 0 ]; then first=$((t - 1040)); fi
done
within=no
[ "$first" != never ] && [ "$first" -le 180 ] && within=yes
check "both halves ran within 180 s of the last merge" yes "$within" "$first s"
check "one coalesced qmd run" 1 "$(nruns qmd)" "$(nruns qmd) runs"
check "one coalesced graph run" 1 "$(nruns graph)" "$(nruns graph) runs"
check "qmd_head_sha equals main" "${MAIN:0:12}" "$(short "$C/state/qmd_head_sha")" "main ${MAIN:0:12}, file $(short "$C/state/qmd_head_sha")"
check "graphify_head_sha equals main" "${MAIN:0:12}" "$(short "$C/state/graphify_head_sha")" "main ${MAIN:0:12}, file $(short "$C/state/graphify_head_sha")"
for half in qmd graph; do
    handed=none
    [ ! -f "$C/$half.handed" ] || handed=$(cat "$C/$half.handed")
    printf 'changed paths handed to the %s run:\n%s\n' "$half" "$handed"
    check "exactly the five added paths handed to the $half run" "$(printf 'A\tdocs/m%s.md\n' 1000 1010 1020 1030 1040)" "$handed" "see the list above"
done

echo "== a failing graph half"
new_case failing
commit_at $((BASE + 2000)) docs/late.md
MAIN=$(g -C "$C/primary" rev-parse HEAD)
printf fail > "$C/ast.mode"
tick "$RUNNER" $((BASE + 2700))
check "qmd_head_sha advances past a failed graph half" "${MAIN:0:12}" "$(short "$C/state/qmd_head_sha")" "file $(short "$C/state/qmd_head_sha")"
check "graphify_head_sha holds on failure" "${W0:0:12}" "$(short "$C/state/graphify_head_sha")" "old ${W0:0:12}, file $(short "$C/state/graphify_head_sha")"
check "graph.fails counts one" 1 "$(cat "$C/state/graph.fails" 2>/dev/null || echo none)" "$(cat "$C/state/graph.fails" 2>/dev/null || echo none)"

echo "== RED control: a mutant runner that moves the watermark whatever the exit code"
# shellcheck disable=SC2016
sed 's/^    if \[ "\$rc" = 0 \]; then$/    if true; then/' "$RUNNER" > "$MUTANT"
new_case red
commit_at $((BASE + 2000)) docs/late.md
MAIN=$(g -C "$C/primary" rev-parse HEAD)
printf fail > "$C/ast.mode"
tick "$MUTANT" $((BASE + 2700))
check "the hold check goes red on the mutant" "${MAIN:0:12}" "$(short "$C/state/graphify_head_sha")" "file $(short "$C/state/graphify_head_sha")"

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails: $bad"
exit 1
