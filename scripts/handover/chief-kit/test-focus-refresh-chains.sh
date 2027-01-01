#!/usr/bin/env bash
# shellcheck disable=SC2059
# shellcheck disable=SC2015  # A && B || C is intentional in check(), as in test-status-drift.sh
# scripts/handover/chief-kit/test-focus-refresh-chains.sh - the chains stage of focus-refresh.sh:
# every refresh regenerates focus-chains.json from the chain registry, publishes it only on success, and keeps the
# last good file when the registry, the graph or the render fails. The Jira CLI, the sweep, the tracker, the drift
# pass, the graph read and the dispositions read are stubs; the registry reader and chain-render.py are real.
#
# Platform guard: the chief kit is Linux-only; this suite exercises a kit script.
KP=HIMMEL
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
FOCUS="$HERE/focus-refresh.sh"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/focus-refresh-chains-test.XXXXXX")" || { echo "FAIL: mktemp -d failed" >&2; exit 1; }
trap 'rm -rf "$tmp"' EXIT
fails=0
touch_ago() { local s="$1"; shift; touch "$@" && python3 -c 'import os,sys,time; t=time.time()-int(sys.argv[1]); [os.utime(f,(t,t)) for f in sys.argv[2:]]' "$s" "$@"; }
check()    { [ "$2" = "$3" ] && echo "ok - $1" || { echo "FAIL - $1: [$2]!=[$3]"; fails=$((fails + 1)); }; }
contains() { case "$2" in *"$3"*) echo "ok - $1" ;; *) echo "FAIL - $1: [$2] lacks [$3]"; fails=$((fails + 1)) ;; esac; }
lacks()    { case "$2" in *"$3"*) echo "FAIL - $1: [$2] has [$3]"; fails=$((fails + 1)) ;; *) echo "ok - $1" ;; esac; }
if ! command -v node >/dev/null 2>&1; then echo "SKIP - test-focus-refresh-chains.sh (node not installed)"; exit 0; fi

unset GH_REPO HIMMEL_CONSOLE_DOC HANDOVER_DIR HIMMEL_CONFIG_DIR
export HOME="$tmp/home"; mkdir -p "$HOME"
export FX="$tmp/fx" TICKET_STATUS_STATE_DIR="$tmp/state" JIRA_PROJECT_KEY=HIMMEL USER_SLUG=fxuser
export HANDOVER_DIR="$tmp/handover"
export HIMMEL_CORE_CHECK_BATCH=off
export FOCUS_REFRESH_BUDGET=60
mkdir -p "$tmp/bin" "$FX" "$tmp/state"

cat >"$tmp/bin/gh" <<'EOS'
#!/usr/bin/env bash
[ "$1 $2" = "pr list" ] && echo '[]'
exit 0
EOS
cat >"$tmp/bin/jira" <<'EOS'
#!/usr/bin/env bash
[ "$1" = versions ] && printf 'v1.1.3\tfalse\t-\n'
exit 0
EOS
cat >"$tmp/bin/sweep" <<'EOS'
#!/usr/bin/env bash
echo "status-sweep: keys=2 served=2 moved=0 miss=0 funnel=1 sig=abc wake=1"
EOS
cat >"$tmp/bin/tracker" <<'EOS'
#!/usr/bin/env bash
echo tracker >> "$FX/log"
out=""; chains=""; prev=""
for a in "$@"; do [ "$prev" = --out ] && out="$a"; [ "$prev" = --chains-file ] && chains="$a"; prev="$a"; done
printf 'page\n<meta name="himmel-focus" content="v1.1.3 vfp%s">\n' "$(cat "$FX/vfp" 2>/dev/null)" > "$out"
echo "vfp$(cat "$FX/vfp" 2>/dev/null)" > "$out.vfp"
echo "$chains" > "$FX/tracker-chains-path"
echo "$*" > "$FX/tracker-args"
[ -z "$chains" ] || cp "$chains" "$FX/tracker-chains.json"
EOS
cat >"$tmp/bin/drift" <<'EOS'
#!/usr/bin/env bash
echo "sdrift=0:00000000"
EOS
cat >"$tmp/bin/ksync" <<'EOS'
#!/usr/bin/env bash
exit 0
EOS
cat >"$tmp/bin/graph" <<'EOS'
#!/usr/bin/env bash
echo "graph $*" >> "$FX/log"
[ -e "$FX/graph.fail" ] && { echo "graph: boom" >&2; exit 2; }
[ -e "$FX/graph.bad" ] && { echo 'not json'; exit 0; }
echo '{"nodes":[],"edges":[]}'
EOS
cat >"$tmp/bin/dispo" <<'EOS'
#!/usr/bin/env bash
echo "dispo $*" >> "$FX/log"
[ ! -e "$FX/dispo.fail" ] || exit 1
[ -e "$FX/dispo.pause" ] && { cat "$FX/dispo.pause"; exit 0; }
printf '# disposition @@KP@@-9101 listed LOCAL\n# disposition @@KP@@-9102 collision scripts/x.sh held by open PR 5\n'
[ ! -e "$FX/dispo.queue" ] || cat "$FX/dispo.queue"
EOS
sed -i.kpbak "s/@@KP@@/$KP/g" "$tmp/bin/dispo"; rm -f "$tmp/bin/dispo".kpbak  # prim-ok: test fixture placeholder fill
chmod +x "$tmp"/bin/*
export PATH="$tmp/bin:$PATH"
export FR_JIRA="$tmp/bin/jira" FR_SWEEP="$tmp/bin/sweep" FR_TRACKER="$tmp/bin/tracker" FR_DRIFT="$tmp/bin/drift" FR_KNOWN_SYNC="$tmp/bin/ksync"
export FR_CHAIN_GRAPH="$tmp/bin/graph" FR_DISPOSITIONS="$tmp/bin/dispo"
export TICK_TRACKER_MIRROR_DIR="$tmp/mir/HIMMEL"

DOC="$tmp/doc/chief.md"
REGISTRY="$HANDOVER_DIR/fxuser/himmel/chains.json"
mir() {
    local n="$1" labels="$2" blocked_by="${3:-[]}"
    printf -- '---\nkey: "HIMMEL-%s"\ntype: "Task"\nstatus: "To Do"\nstatusCategory: "To Do"\nlabels: %s\nfixVersions: ["v1.1.3"]\nresolution: null\nblocked_by: %s\n---\n\n# HIMMEL-%s: t\n' "$n" "$labels" "$blocked_by" "$n" > "$tmp/mir/HIMMEL/HIMMEL-$n.md"
}
reset() {
    rm -rf "$tmp/doc" "$tmp/mir" "$HANDOVER_DIR" "${FX:?}"/*
    mkdir -p "$tmp/doc" "$tmp/mir/HIMMEL" "$HANDOVER_DIR/fxuser/himmel"
    printf '# chief\n\n## Live state\nfocus-version: v1.1.3\n' > "$DOC"
    mir 9101 '[]'; mir 9102 '[]'; mir 9103 '["standalone"]'
    printf '{"schema":"himmel.chain-registry/1","chains":[{"id":"stage-test","goal":"The stage test chain","members":["'"$KP"'-9101"]}]}\n' > "$REGISTRY"
}
refresh() { bash "$FOCUS" --doc "$DOC" --repo example-org/example-repo "$@" >"$tmp/out" 2>"$tmp/err"; echo $? >"$tmp/rc"; }
out() { cat "$tmp/out"; }
st() { sed -n "s/^$1=//p" "$tmp/doc/focus-state" | head -n 1; }
CH="$tmp/doc/focus-chains.json"
drain_of() { python3 -I -c 'import json, sys
print(" ".join(c["drain"] for c in json.load(open(sys.argv[1])) if "drain" in c))' "$1"; }

reset
refresh
check "a refresh with a registry prints ok" "$(out)" "focus=ok"
check "and exits 0" "$(cat "$tmp/rc")" 0
check "focus-chains.json is written beside the chief doc" "$([ -f "$CH" ] && echo yes)" yes
contains "it holds the registry's chain, named by its goal" "$(cat "$CH" 2>/dev/null)" '"name": "The stage test chain"'
check "the graph is read for the registry's members only" "$(grep '^graph' "$FX/log" | head -n 1)" "graph --keys $KP-9101 --json"
check "the tracker read the regenerated file, with its drain row" "$(drain_of "$FX/tracker-chains.json")" \
    "v1.1.3 drain: open 3 · in-chain 1 · standalone 1 · unchained 1 $KP-9102 · dispatchable 1 · dropped {collision 1}"
check "the published file is the one the tracker read" "$(cmp -s "$CH" "$FX/tracker-chains.json" && echo same)" same
contains "the tracker is handed the bucket and the chief doc its Waiting on you reads" "$(cat "$FX/tracker-args")" "--owed-dir $tmp/doc --chief-doc $DOC"
check "the state shows drain-unchained=1" "$(st drain-unchained)" 1
contains "the unchained count is a WARN on stderr" "$(cat "$tmp/err")" "WARN drain-unchained=1"
stage_left=""
for f in "$tmp"/doc/.focus-stage.*; do [ -e "$f" ] && stage_left=yes; done
check "the stage left no staged file behind" "$stage_left" ""

if command -v flock >/dev/null 2>&1; then
    reset
    exec 7>>"$tmp/mir/HIMMEL.lock"; flock -n 7
    refresh 7>&-
    exec 7>&-
    check "a held lock prints busy and exits 0" "$(cat "$tmp/rc") $(out)" "0 focus=busy"
    mkdir -p "$tmp/badlock"; printf '#!/bin/sh\nexit 65\n' > "$tmp/badlock/flock"; chmod +x "$tmp/badlock/flock"
    PATH="$tmp/badlock:$PATH" refresh
    check "a lock call that fails is a failed refresh, not busy" "$(cat "$tmp/rc") $(out)" "1 focus=FAILED:lock"
    contains "and stderr names the lock and the exit code" "$(cat "$tmp/err")" "cannot take $tmp/mir/HIMMEL.lock (lock call exit 65)"
    check "and --status keeps showing it" "$(bash "$FOCUS" --doc "$DOC" --status)" "focus=FAILED:lock"
fi

reset
mv "$REGISTRY" "$tmp/doc/chains.json"
refresh
check "a registry beside the doc but not in the bucket is not read" "$(out)" "focus=ok"
check "so no focus-chains.json is written" "$([ -e "$CH" ] && echo yes || echo no)" no
graph_calls="$(grep -c '^graph' "$FX/log" 2>/dev/null)"
check "and the graph is not read" "${graph_calls:-0}" 0

reset
rm -f "$REGISTRY"
printf '[{"name":"hand kept","steps":[]}]\n' > "$CH"
cp "$CH" "$tmp/hand.json"
refresh
check "no registry prints ok" "$(out)" "focus=ok"
check "a hand-kept focus-chains.json is left as it is" "$(cmp -s "$CH" "$tmp/hand.json" && echo same)" same

reset
refresh
cp "$CH" "$tmp/good.json"
printf '{"schema":"himmel.chain-registry/1","chains":[{"id":"x","goal":"bad","members":["nope"]}]}\n' > "$REGISTRY"
echo 2 > "$FX/vfp"
refresh
contains "a malformed registry prints focus=WARN:chains with the reason" "$(out)" "focus=WARN:chains registry"
check "and exits 0" "$(cat "$tmp/rc")" 0
check "the last good focus-chains.json is byte-identical" "$(cmp -s "$CH" "$tmp/good.json" && echo same)" same
check "the tracker read the last good file" "$(cat "$FX/tracker-chains-path")" "$CH"
check "the page was still published" "$(grep -c 'vfp2' "$tmp/doc/roadmap-tracker.html")" 1
check "the state is ok with the warning recorded" "$(st status):$(st warn)" "ok:chains registry"
refresh --status
contains "--status reports the warning" "$(out)" "focus=WARN:chains registry"

reset
refresh
cp "$CH" "$tmp/good.json"
touch "$FX/graph.fail"
refresh
contains "a failed graph read prints focus=WARN:chains graph" "$(out)" "focus=WARN:chains graph"
check "and the last good focus-chains.json is byte-identical" "$(cmp -s "$CH" "$tmp/good.json" && echo same)" same
rm -f "$FX/graph.fail"
refresh
check "the next refresh recovers" "$(out)" "focus=ok"
check "and clears the warning" "$(st warn)" ""

reset
refresh
printf '{"schema":"himmel.chain-registry/1","chains":[]}\n' > "$REGISTRY"
refresh
check "an empty registry prints ok" "$(out)" "focus=ok"
check "and the file holds no chain row" "$(python3 -I -c 'import json, sys
print(sum(1 for c in json.load(open(sys.argv[1])) if "steps" in c))' "$CH")" 0
contains "and the drain row stays" "$(drain_of "$CH")" "drain: open 3"

reset
refresh
cp "$CH" "$tmp/good.json"
touch "$FX/graph.bad"
refresh
contains "an unreadable graph prints focus=WARN:chains render" "$(out)" "focus=WARN:chains render"
check "and the last good focus-chains.json is byte-identical" "$(cmp -s "$CH" "$tmp/good.json" && echo same)" same
rm -f "$FX/graph.bad"

for pause in '# quota-pause QUOTA-PAUSE github graphql token=main remaining=0 floor=500 reset=unknown caller=next-dispatchable nothing-was-judged' \
    '# gh-stall GH-STALL github read timed out after 400s token=main caller=next-dispatchable nothing-was-judged'; do
    pw="${pause#\# }"; pw="${pw%% *}"
    reset
    refresh
    cp "$CH" "$tmp/good.json"
    printf '%s\n' "$pause" > "$FX/dispo.pause"
    refresh
    check "a paused dispositions read ($pw) still prints ok, no new token" "$(out)" "focus=ok"
    check "and the last good focus-chains.json is byte-identical ($pw)" "$(cmp -s "$CH" "$tmp/good.json" && echo same)" same
    check "the tracker read the last good file ($pw)" "$(cat "$FX/tracker-chains-path")" "$CH"
    contains "stderr names the pause ($pw)" "$(cat "$tmp/err")" "${pause#\# }; focus-chains.json is as it was"
    rm -f "$FX/dispo.pause"
done

reset
refresh
cp "$CH" "$tmp/good.json"
{ printf '# gh-stall GH-STALL github read timed out after 80s token=main caller=next-dispatchable nothing-was-judged\n# stale-gh rows=1 skipped=open-prs,merged-prs,merge-rows,classify,resume,live-blockers prs=none\n'
    printf 'LOCAL?\t'"$KP"'-1\tMedium\tv1\tstale\tfiles=a.sh\tstale-gh\n'; } > "$FX/dispo.pause"
refresh
check "stale-focus: stale rows leave the last good focus-chains.json byte for byte" "$(cmp -s "$CH" "$tmp/good.json" && echo same)" same
contains "stale-focus: stderr names the pause" "$(cat "$tmp/err")" "gh-stall GH-STALL"
rm -f "$FX/dispo.pause"

reset
printf 'focus-plan: %s/plan.md\n' "$tmp/doc" >> "$DOC"
printf 'priority: 9101 | rest of v1.1.3 | 9999\n' > "$tmp/doc/plan.md"
refresh
contains "a set focus-plan prints WARN priority-source plan-differs" "$(cat "$tmp/err")" "WARN priority-source plan-differs"
reset
refresh
lacks "no focus-plan, no priority-source warning" "$(cat "$tmp/err")" "priority-source"

SRC="${FR_FIXTURE_SCRIPTS:-$(cd "$HERE/../.." && pwd)}"
FXR="$tmp/fxrepo"; CFG="$tmp/cfgroot"
rm -rf "$FXR" "$CFG" "${tmp:?}/home"
mkdir -p "$tmp/home" "$FXR/scripts/handover" "$FXR/handovers" "$CFG/fxuser/himmel"
git -C "$FXR" init -q -b main
cp -R "$SRC/lib" "$FXR/scripts/lib"; cp -R "$SRC/handover/chief-kit" "$FXR/scripts/handover/chief-kit"
printf 'HANDOVER_DIR=%s\n' "$CFG" > "$FXR/.env"
reset
cp "$REGISTRY" "$CFG/fxuser/himmel/chains.json"
rm -rf "$HANDOVER_DIR"
fx_refresh() { (cd "$FXR" && env -u HANDOVER_DIR HOME="$tmp/home" "$@" bash "$FXR/scripts/handover/chief-kit/focus-refresh.sh" --doc "$DOC" --repo example-org/example-repo >"$tmp/out" 2>"$tmp/err"); }
fx_refresh
check "no HANDOVER_DIR: the refresh prints ok" "$(out)" "focus=ok"
check "no HANDOVER_DIR: focus-chains.json is regenerated from the configured root's registry" "$([ -f "$CH" ] && echo yes)" yes
contains "no HANDOVER_DIR: it holds the registry's chain" "$(cat "$CH" 2>/dev/null)" '"name": "The stage test chain"'
rm -f "$CH"
mkdir -p "$tmp/wrongroot"
fx_refresh HANDOVER_DIR="$tmp/wrongroot"
contains "a wrong root: the skip is a WARN on stdout" "$(out)" "focus=WARN:chains root"
contains "a wrong root: the skip is named on stderr" "$(cat "$tmp/err")" "chains root"
(cd "$FXR" && env -u HANDOVER_DIR -u JUDGE_LADDER_STATE HOME="$tmp/home" JUDGE_LADDER_NOW=1000 bash "$FXR/scripts/handover/chief-kit/judge-ladder.sh" convene seat1 opus >/dev/null 2>&1)
check "no HANDOVER_DIR: the judge ladder is written under the configured root" "$([ -f "$CFG/.judge-ladder" ] && echo yes)" yes
check "no HANDOVER_DIR: nothing is written under the stub folder" "$([ -e "$FXR/handovers/.judge-ladder" ] && echo yes || echo no)" no

PRIM="$tmp/primrepo"; WTR="$tmp/primwt"
rm -rf "$PRIM" "$WTR"
mkdir -p "$PRIM/scripts/handover" "$PRIM/handovers" "$CFG/fxuser/himmel"
git -C "$PRIM" init -q -b main
cp -R "$SRC/lib" "$PRIM/scripts/lib"; cp -R "$SRC/handover/chief-kit" "$PRIM/scripts/handover/chief-kit"
printf 'HANDOVER_DIR=%s\n' "$CFG" > "$PRIM/.env"
printf '.env\n' > "$PRIM/.gitignore"
git -C "$PRIM" add -A
git -C "$PRIM" -c user.email=t@test.local -c user.name=t -c commit.gpgsign=false commit -q -m fixture
git -C "$PRIM" worktree add -q "$WTR" -b wtbranch
reset
cp "$REGISTRY" "$CFG/fxuser/himmel/chains.json"
rm -f "$CFG/.judge-ladder"
frrc=0; (cd "$WTR" && env -u HANDOVER_DIR -u HIMMEL_CONFIG_DIR HOME="$tmp/home" bash "$WTR/scripts/handover/chief-kit/focus-refresh.sh" --doc "$DOC" --repo example-org/example-repo >"$tmp/out" 2>"$tmp/err") || frrc=$?
check "a linked worktree: focus-refresh succeeds with the primary env's root" "$frrc $(out)" "0 focus=ok"
lacks "a linked worktree: focus-refresh prints no load-dotenv advisory" "$(cat "$tmp/err")" "load-dotenv: .env absent under worktree"
jlrc=0; (cd "$WTR" && env -u HANDOVER_DIR -u HIMMEL_CONFIG_DIR -u JUDGE_LADDER_STATE HOME="$tmp/home" JUDGE_LADDER_NOW=1000 bash "$WTR/scripts/handover/chief-kit/judge-ladder.sh" convene seat1 opus >/dev/null 2>"$tmp/err") || jlrc=$?
check "a linked worktree: judge-ladder writes under the primary env's root" "$jlrc $([ -f "$CFG/.judge-ladder" ] && echo yes)" "0 yes"
lacks "a linked worktree: judge-ladder prints no load-dotenv advisory" "$(cat "$tmp/err")" "load-dotenv: .env absent under worktree"

CGR="$tmp/cgrrepo"; ELSE="$tmp/elsewhere"
rm -rf "$CGR" "$ELSE"
mkdir -p "$CGR/scripts/handover" "$CGR/scripts/ci" "$ELSE"
git -C "$CGR" init -q -b main
cp -R "$SRC/lib" "$CGR/scripts/lib"; cp -R "$SRC/handover/chief-kit" "$CGR/scripts/handover/chief-kit"
cp "$SRC/ci/ci-trust-paths.txt" "$CGR/scripts/ci/ci-trust-paths.txt"
git -C "$CGR" add -A
git -C "$CGR" -c user.email=t@test.local -c user.name=t -c commit.gpgsign=false commit -q -m fixture
git -C "$CGR" update-ref refs/remotes/origin/main HEAD
reset
cgrrc=0; (cd "$ELSE" && env -u FR_CHAIN_GRAPH CHAIN_GRAPH_JIRA="$tmp/bin/jira" bash "$CGR/scripts/handover/chief-kit/focus-refresh.sh" --doc "$DOC" --repo example-org/example-repo >"$tmp/out" 2>"$tmp/err") || cgrrc=$?
check "outside the checkout: the real chains graph is read, the refresh prints ok" "$cgrrc $(out)" "0 focus=ok"
check "outside the checkout: focus-chains.json is regenerated" "$([ -f "$CH" ] && echo yes)" yes

stages_left() { local f n=0; for f in "$tmp"/doc/.focus-stage.*; do [ -e "$f" ] && n=$((n + 1)); done; echo "$n"; }
cat >"$tmp/bin/sweep-fail" <<'EOS'
#!/usr/bin/env bash
prev=""; for a in "$@"; do [ "$prev" = --snapshot-out ] && mkdir "$a" && echo '{}' > "$a/graphql.json"; prev="$a"; done
echo "status-sweep: boom" >&2
exit 3
EOS
cat >"$tmp/bin/sweep-hang" <<'EOS'
#!/usr/bin/env bash
trap '' TERM
prev=""; for a in "$@"; do [ "$prev" = --snapshot-out ] && mkdir "$a" && echo '{}' > "$a/graphql.json"; prev="$a"; done
sleep 20
EOS
cat >"$tmp/bin/sweep-kill" <<'EOS'
#!/usr/bin/env bash
p=$PPID refresh=""
while [ "${p:-1}" -gt 1 ]; do
    case "$(ps -o args= -p "$p")" in
        *timeout*) [ -z "$refresh" ] || break ;;
        *focus-refresh.sh*) refresh=$p ;;
    esac
    p=$(ps -o ppid= -p "$p" | tr -d ' ')
done
kill -KILL "$refresh"
EOS
chmod +x "$tmp"/bin/sweep-fail "$tmp"/bin/sweep-hang "$tmp"/bin/sweep-kill
reset
FR_SWEEP="$tmp/bin/sweep-fail" refresh
check "a sweep that fails after the stage holds a snapshot ends the run FAILED" "$(out)" "focus=FAILED:sweep:rc3"
check "and no stage folder is left" "$(stages_left)" 0
reset
FR_SWEEP="$tmp/bin/sweep-hang" FOCUS_REFRESH_BUDGET=3 refresh
check "a refresh killed on its budget ends FAILED:timeout" "$(out)" "focus=FAILED:timeout"
check "and no stage folder is left (SIGTERM runs the EXIT trap)" "$(stages_left)" 0
reset
FR_SWEEP="$tmp/bin/sweep-kill" refresh
check "a refresh that is killed before its own cleanup ends FAILED:timeout" "$(out)" "focus=FAILED:timeout"
check "and no stage folder is left then either" "$(stages_left)" 0
reset
mkdir "$tmp/doc/.focus-stage.late"; rm -f "$tmp/prs.fifo"; mkfifo "$tmp/prs.fifo"
{ rm -rf "$tmp/doc/.focus-stage.late"; echo '[]'; } >"$tmp/prs.fifo" &
late_rc=0
python3 -I "$HERE/tracker.py" --version v1.1.3 --out "$tmp/doc/.focus-stage.late/page.html" --mirror-dir "$tmp/mir/HIMMEL" \
    --prs-file "$tmp/prs.fifo" --repo example-org/example-repo >"$tmp/out" 2>"$tmp/err" || late_rc=$?
wait
check "a page render that outlives its stage folder fails" "$late_rc" 1
contains "and names the missing page file" "$(cat "$tmp/err")" ".focus-stage.late/page.html"
check "and does not bring the folder back" "$(stages_left)" 0
good_fields() { echo "$(st sha8)|$(st sdrift)|$(st stale)|$(st delivered)|$(st ver)|$(st warn)"; }
reset
printf 'status=ok\nstage=\ngen=5890\ndirty=\nsha8=f2a8da7f\nsdrift=unknown\nstale=partial:0:\ndelivered=partial:0:\nver=v1.1.3\nwarn=chains graph, drift gh\ndrain-unchained=\nts=1796173394\n' > "$tmp/doc/focus-state"
FR_SWEEP="$tmp/bin/sweep-hang" FOCUS_REFRESH_BUDGET=3 refresh
check "a timeout over a good state still reads FAILED:timeout" "$(out)" "focus=FAILED:timeout"
check "and keeps the last good fields" "$(good_fields)" "f2a8da7f|unknown|partial:0:|partial:0:|v1.1.3|chains graph, drift gh"
check "and marks them stale" "$(st fields-stale)" 1
reset
refresh
check "a good pass leaves no stale marker" "$(st fields-stale)" ""
good_ts="$(st last-good)"
case "$good_ts" in '' | *[!0-9]*) good_ts="" ;; esac
check "and stamps the time of the good pass" "$([ -n "$good_ts" ] && echo stamped)" stamped
good_before="$(good_fields)"
FR_SWEEP="$tmp/bin/sweep-hang" FOCUS_REFRESH_BUDGET=3 refresh
check "a later timeout keeps that pass's fields" "$(good_fields)" "$good_before"
check "keeps the time of the last good pass" "$(st last-good)" "$good_ts"
check "and marks the fields stale" "$(st fields-stale)" 1
rm -f "$tmp/mir/HIMMEL.lock"
refresh
check "the next good pass clears the marker" "$(st fields-stale)" ""
reset
mkdir -p "$tmp/doc/.focus-stage.dead" "$tmp/doc/.focus-stage.live"
touch_ago 7200 "$tmp/doc/.focus-stage.dead"
refresh
check "a refresh sweeps a stage folder left by a killed run" "$([ -e "$tmp/doc/.focus-stage.dead" ] && echo left || echo gone)" gone
check "and leaves a recent stage folder alone (it may belong to a live run)" "$([ -e "$tmp/doc/.focus-stage.live" ] && echo kept || echo gone)" kept
check "and leaves nothing of its own behind" "$(stages_left)" 1

cat >"$tmp/bin/drift-budget" <<'EOS'
#!/usr/bin/env bash
echo "HEALTH - drift: the pass was cut off after 90s | writer=- | fix=bash scripts/handover/chief-kit/status-drift.sh"
echo "sdrift=unknown"
EOS
cat >"$tmp/bin/drift-rc3" <<'EOS'
#!/usr/bin/env bash
echo "boom" >&2
exit 3
EOS
cat >"$tmp/bin/drift-timeout" <<'EOS'
#!/usr/bin/env bash
exit 124
EOS
cat >"$tmp/bin/drift-silent" <<'EOS'
#!/usr/bin/env bash
echo "HEALTH - nothing useful"
EOS
cat >"$tmp/bin/drift-gh" <<'EOS'
#!/usr/bin/env bash
echo "HEALTH - gh: the PR read failed | writer=- | fix=x"
echo "sdrift=unknown"
EOS
chmod +x "$tmp"/bin/drift-*
drift_case() {
    reset
    echo "$1" > "$FX/vfp"
    FR_DRIFT="$tmp/bin/$2" refresh
    check "drift $2: the run ends focus=WARN:drift $3" "$(out)" "focus=WARN:drift $3"
    check "drift $2: and exits 0" "$(cat "$tmp/rc")" 0
    check "drift $2: the page was published" "$(grep -c "vfp$1" "$tmp/doc/roadmap-tracker.html" 2>/dev/null)" 1
    check "drift $2: the state is ok with the warning and sdrift recorded" "$(st status):$(st warn):$(st sdrift)" "ok:drift $3:$4"
    refresh --status
    check "drift $2: --status reports the warning, not FAILED" "$(out)" "focus=WARN:drift $3"
}
drift_case d1 drift-budget budget unknown
drift_case d2 drift-rc3 rc3 unknown
drift_case d3 drift-timeout timeout unknown
drift_case d4 drift-silent no-sdrift unknown
reset
FR_DRIFT="$tmp/bin/drift-budget" refresh
check "a drift that reports its own HEALTH row publishes the file" "$(grep -c '^HEALTH - drift:' "$tmp/doc/focus-drift.txt")" 1
FR_DRIFT="$tmp/bin/drift-timeout" refresh
check "a later drift failure with no report leaves the last drift file as it was" "$(grep -c '^HEALTH - drift:' "$tmp/doc/focus-drift.txt")" 1
refresh
check "the next refresh with a working drift pass recovers" "$(out)" "focus=ok"
check "and clears the warning" "$(st warn)" ""

reset
printf 'sdrift=0\n' > "$tmp/doc/focus-drift.txt"
FR_DRIFT="$tmp/bin/drift-budget" refresh
check "a budget cut-off over a recent good drift file still ends focus=WARN:drift budget" "$(out)" "focus=WARN:drift budget"
check "and keeps that good drift file as it was" "$(cat "$tmp/doc/focus-drift.txt")" "sdrift=0"
reset
printf 'sdrift=0\n' > "$tmp/doc/focus-drift.txt"
touch_ago 90000 "$tmp/doc/focus-drift.txt"
FR_DRIFT="$tmp/bin/drift-budget" refresh
check "a budget cut-off over an old good drift file publishes the cut-off row" "$(grep -c '^HEALTH - drift:' "$tmp/doc/focus-drift.txt")" 1
reset
printf 'sdrift=unknown\n' > "$tmp/doc/focus-drift.txt"
FR_DRIFT="$tmp/bin/drift-budget" refresh
check "a budget cut-off over an unknown drift file publishes the cut-off row" "$(grep -c '^HEALTH - drift:' "$tmp/doc/focus-drift.txt")" 1
reset
printf 'sdrift=0\n' > "$tmp/doc/focus-drift.txt"
FR_DRIFT="$tmp/bin/drift-gh" refresh
check "a gh health row is still published over a good file" "$(grep -c '^HEALTH - gh:' "$tmp/doc/focus-drift.txt")" 1

cat >"$tmp/bin/drift-bound" <<'EOS'
#!/usr/bin/env bash
ps -ww -o args= -p "$PPID" |
    awk '{for (i = 1; i + 2 <= NF; i++) if ($i == "-k" && $(i+1) == 2) {print $(i+2); exit}}' > "$DRIFT_BOUND_OUT"
echo "sdrift=0"
EOS
chmod +x "$tmp/bin/drift-bound"
# shellcheck disable=SC2016
drift_default="$(sed -n 's/^BUDGET="${TICKET_STATUS_DRIFT_BUDGET:-\([0-9][0-9]*\)}"$/\1/p' "$HERE/status-drift.sh")"
reset
DRIFT_BOUND_OUT="$tmp/drift-bound.out" FR_DRIFT="$tmp/bin/drift-bound" refresh
check "the drift stage's outer bound is the pass's own default budget plus 30 s" "$(cat "$tmp/drift-bound.out")" "$((drift_default + 30))"
check "and that default budget is above the old 90 s cut-off" "$([ "$drift_default" -gt 90 ] && echo yes || echo no)" yes
reset
DRIFT_BOUND_OUT="$tmp/drift-bound.out" TICKET_STATUS_DRIFT_BUDGET=40 FR_DRIFT="$tmp/bin/drift-bound" refresh
check "a set TICKET_STATUS_DRIFT_BUDGET moves the outer bound with it" "$(cat "$tmp/drift-bound.out")" 70

cat >"$tmp/bin/nd-gh" <<'EOS'
#!/usr/bin/env bash
exit 0
EOS
cat >"$tmp/bin/nd-jira.js" <<'EOS'
const a = process.argv.slice(2);
if (a[0] === 'release' && a[1] === 'core-check') for (const k of a.slice(a.indexOf('--key') + 1)) console.log('NOT-CORE ' + k);
else process.exit(2);
EOS
chmod +x "$tmp/bin/nd-gh"
mkdir -p "$tmp/nd-git"
git -C "$tmp/nd-git" init -q -b main && git -C "$tmp/nd-git" -c user.name=t -c user.email=t@example.com -c commit.gpgsign=false -c core.hooksPath=/dev/null commit -q --allow-empty -m init
eligible() {
    printf -- '---\nkey: "'"$KP"'-9110"\ntype: "Task"\nstatus: "To Do"\nstatusCategory: "To Do"\npriority: "Medium"\nlabels: ["standalone"]\nfixVersions: ["v1.1.3"]\nparent: null\nlinks:\n  blocks: []\n  blocked_by: []\n  relates: []\n---\n\n# '"$KP"'-9110: free\n\n## Description\n\nEdit scripts/lib/alpha.sh only.\n\nDoD\n- the row is green\n\nProof\n- a RED row\n' > "$tmp/mir/HIMMEL/$KP-9110.md"
}
dispatcher() {
    NEXT_DISPATCH_MIRROR="$tmp/mir/HIMMEL" NEXT_DISPATCH_GH_CMD="$tmp/bin/nd-gh" NEXT_DISPATCH_JIRA_CLI="$tmp/bin/nd-jira.js" \
        NEXT_DISPATCH_GIT_DIR="$tmp/nd-git" NEXT_DISPATCH_MAIN_REF=main NEXT_DISPATCH_BODY_CACHE=off HIMMEL_ADMISSIONS_LEDGER="$tmp/ledger-none.jsonl" \
        bash "$HERE/next-dispatchable.sh" --no-classify --mirror "$tmp/mir/HIMMEL" 2>/dev/null
}
reset
mir 9104 '["standalone"]' '["'"$KP"'-9105"]'; mir 9105 '["standalone"]' '["'"$KP"'-9104"]'
eligible
echo c1 > "$FX/vfp"
refresh
check "two standalone tickets blocking each other end the run focus=WARN:cycle naming both" "$(out)" "focus=WARN:cycle $KP-9104,$KP-9105"
check "a loop: exits 0" "$(cat "$tmp/rc")" 0
check "a loop: the page was still published" "$(grep -c 'vfpc1' "$tmp/doc/roadmap-tracker.html" 2>/dev/null)" 1
check "a loop: focus-chains.json is still regenerated" "$(cmp -s "$CH" "$FX/tracker-chains.json" && echo same)" same
check "a loop: the state is ok with the keys recorded" "$(st status):$(st warn)" "ok:cycle $KP-9104,$KP-9105"
contains "a loop: stderr names the keys and the fix" "$(cat "$tmp/err")" "WARN: cycle $KP-9104,$KP-9105"
refresh --status
check "a loop: --status (what the tick prints) carries the keys" "$(out)" "focus=WARN:cycle $KP-9104,$KP-9105"
nd_out="$(dispatcher)"
contains "a loop: the dispatcher still lists an unrelated eligible ticket" "$nd_out" "	$KP-9110	"
lacks "a loop: and lists neither looped ticket" "$nd_out" "$KP-9104	"
FR_SWEEP="$tmp/bin/sweep-fail" refresh
check "a loop: a failed stage still ends FAILED" "$(out)" "focus=FAILED:sweep:rc3"
mir 9105 '["standalone"]'
refresh
check "a loop cut: the next refresh ends focus=ok" "$(out)" "focus=ok"
check "a loop cut: and clears the warning" "$(st warn)" ""

reset
mir 9104 '["standalone"]' '["'"$KP"'-9199"]'
refresh
check "a link whose status cannot be read ends focus=WARN:unknown naming the key" "$(out)" "focus=WARN:unknown $KP-9104,$KP-9199"
refresh --status
check "an unreadable link: --status carries the keys" "$(out)" "focus=WARN:unknown $KP-9104,$KP-9199"

reset
mir 9101 '[]' '["'"$KP"'-9103"]'; mir 9103 '["standalone"]' '["'"$KP"'-9101"]'
mir 9106 '[]' '["'"$KP"'-9108"]'; mir 9107 '[]' '["'"$KP"'-9106"]'; mir 9108 '[]' '["'"$KP"'-9107"]'
mir 9104 '["standalone"]' '["'"$KP"'-9199"]'
refresh
check "a registered-standalone loop, a loop of three and an unreadable link are one sorted set each" "$(out)" \
    "focus=WARN:cycle $KP-9101,$KP-9103,$KP-9106,$KP-9107,$KP-9108, unknown $KP-9104,$KP-9199"

reset
for n in 0 1 2 3 4 5 6 7 8 9; do mir "912$n" '[]' "[\"$KP-912$(( (n + 1) % 10 ))\"]"; done
refresh
check "a long loop names eight keys and counts the rest" "$(out)" \
    "focus=WARN:cycle $KP-9120,$KP-9121,$KP-9122,$KP-9123,$KP-9124,$KP-9125,$KP-9126,$KP-9127,+2"

mkdir -p "$tmp/node-version-fails"
REAL_NODE="$(command -v node)"
cat >"$tmp/node-version-fails/node" <<EOS
#!/usr/bin/env bash
case " \$* " in *chain-state.mjs*" --version "*) echo "chain-state: the version read broke" >&2; exit 2 ;; esac
exec "$REAL_NODE" "\$@"
EOS
chmod +x "$tmp/node-version-fails/node"
reset
mir 9104 '["standalone"]' '["'"$KP"'-9105"]'; mir 9105 '["standalone"]' '["'"$KP"'-9104"]'
echo v9 > "$FX/vfp"
PATH="$tmp/node-version-fails:$PATH" refresh
check "a version read that fails after the member read succeeds ends WARN:chains registry, never ok" "$(out)" "focus=WARN:chains registry"
contains "and stderr names the version read's own error" "$(cat "$tmp/err")" "chain-state: the version read broke"
check "and the page was still published" "$(grep -c 'vfpv9' "$tmp/doc/roadmap-tracker.html" 2>/dev/null)" 1

reset
rm -f "$REGISTRY"
sed "s/@@KP@@/$KP/g" "$HERE/fixtures/queue-lines/expected.txt" > "$FX/dispo.queue"
refresh
contains "F1 RED: with no chains registry the dispositions read still runs, with --queue" "$(grep '^dispo' "$FX/log")" "--dispositions --queue"
check "F1: the dispositions read carries the argument set focus-args.txt records" "$(cat "$(dirname "$FOCUS")/fixtures/queue-lines/focus-args.txt")" \
    "$(grep -m1 '^dispo ' "$FX/log" | sed "s|^dispo ||; s|$tmp/mir/HIMMEL|<mirror>|; s|$DOC|<doc>|")"
check "F1: the tracker gets --queue-file <stage>/dispositions.txt" "$(grep -c -E -- '--queue-file [^ ]*/dispositions\.txt( |$)' "$FX/tracker-args" 2>/dev/null)" 1
reset
: > "$FX/dispo.fail"
refresh
contains "F2: a failed dispositions read hands the tracker --queue-unavailable read-failed" "$(cat "$FX/tracker-args" 2>/dev/null)" "--queue-unavailable read-failed"
lacks "F2: and no --queue-file" "$(cat "$FX/tracker-args" 2>/dev/null)" "--queue-file"
reset
refresh
f3_plain="$(drain_of "$CH" 2>/dev/null)"
contains "F3 control: the run without queue lines wrote a drain row" "$f3_plain" "drain: open 3"
reset
sed "s/@@KP@@/$KP/g" "$HERE/fixtures/queue-lines/expected.txt" > "$FX/dispo.queue"
refresh
check "F3: the drain row is the same with queue lines in the dispositions read" "$(drain_of "$CH" 2>/dev/null)" "$f3_plain"

WB="$tmp/wallet"; FRTOK=ghp_FRREADTOKEN0123456789; FRTOK2=ghp_FRREADTOKEN2_0123456789
mkdir -p "$WB/bin" "$WB/root"; git init -q "$WB/root"
cat >"$WB/bin/busctl" <<'EOS'
#!/usr/bin/env bash
echo busctl >> "$WALLET_LOG"; echo "b false"
EOS
cat >"$WB/bin/secret-tool" <<'EOS'
#!/usr/bin/env bash
echo secret-tool >> "$WALLET_LOG"
case "$*" in
    "lookup service himmel key himmel_github_token_vm2 scope user") printf '%s' "$WALLET_TOK_vm2" ;;
    "lookup service himmel key himmel_github_token_vm scope user") printf '%s' "$WALLET_TOK_vm" ;;
    *) exit 1 ;;
esac
EOS
cat >"$WB/bin/gh" <<'EOS'
#!/usr/bin/env bash
echo "tok=${GH_TOKEN:-main} $*" >> "$WGH_LOG"
[ "$1 $2" = "pr list" ] || exit 0
case "${WGH_MODE:-}:${GH_TOKEN:+read}" in
    rl:read) echo "gh: HTTP 403: API rate limit exceeded for user" >&2; exit 1 ;;
    stall:read) exit 124 ;;
esac
echo '[]'
EOS
if [ "$(uname -s)" = Darwin ]; then
    mkdir -p "$HOME/Library/Keychains"; : >"$HOME/Library/Keychains/login.keychain-db"
    cat >"$WB/bin/security" <<'EOS'
#!/usr/bin/env bash
verb="${1:-}"; shift
case "$verb" in
    show-keychain-info) [ "$(busctl --user get-property org.freedesktop.secrets /org/freedesktop/secrets/aliases/default org.freedesktop.Secret.Collection Locked)" != "b true" ] || exit 36 ;;
    find-generic-password)
        while [ $# -gt 0 ]; do case "$1" in -s) svc="$2"; shift ;; -a) key="$2"; shift ;; esac; shift; done
        case "$svc" in himmel:project:*) exec secret-tool lookup service himmel key "$key" project "${svc#himmel:project:}" ;; esac
        exec secret-tool lookup service himmel key "$key" scope user ;;
    *) exit 1 ;;
esac
EOS
fi
chmod +x "$WB"/bin/*
[ "$(uname -s)" != Darwin ] || [ "$(PATH="$WB/bin:$PATH" command -v security)" = "$WB/bin/security" ] || { echo "FAIL the security stand-in does not resolve first"; exit 1; }
wrun() {
    reset; : > "$WB/wallet.log"; : > "$WB/gh.log"
    WGH_MODE="$1" WALLET_LOG="$WB/wallet.log" WGH_LOG="$WB/gh.log" WALLET_TOK_vm2="$FRTOK" WALLET_TOK_vm="$FRTOK2" \
        GH_READ_ENV_ROOT="$WB/root" GH_READ_ENV_KEYRING=on DBUS_SESSION_BUS_ADDRESS="unix:path=$WB/no-bus" PATH="$WB/bin:$PATH" refresh
}
prs_reads() { grep -c "pr list --state open --limit 300" "$WB/gh.log"; }
wrun ok
check "W1 a refresh starts 2 busctl and 8 secret-tool: the PR list reloads no token the refresh holds" \
    "$(out) $(grep -c '^busctl' "$WB/wallet.log") $(grep -c '^secret-tool' "$WB/wallet.log")" "focus=ok 2 8"
check "W2 control: the PR list is one read on the first read token" \
    "$(prs_reads) $(grep -c "^tok=$FRTOK pr list --state open --limit 300" "$WB/gh.log")" "1 1"
wrun rl
check "W3 control: both read tokens rate-limited, the PR list is never retried on main and the stage fails" \
    "$(out) $(prs_reads) $(grep -c '^tok=main pr list --state open --limit 300' "$WB/gh.log")" "focus=FAILED:prs 2 0"
wrun stall
check "W4 control: a read that exits 124 is not retried and the stage fails" "$(out) $(prs_reads)" "focus=FAILED:prs 1"

printf '%d failure(s)\n' "$fails"
[ "$fails" -eq 0 ]
