#!/usr/bin/env bash
# Promise: the clean-up himmel-update runs takes the code map's scheduled jobs off an install and touches nothing else.
# Hermetic: a fake crontab and a throwaway HOME. Bash 3.2 compatible.
# shellcheck disable=SC2012,SC2015  # plain names only; `A && pass || fail`: pass always succeeds
set -uo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
RETIRE="$DIR/retire-map-jobs.sh"
PASSED=0; FAILED=0
pass() { echo "PASS $1"; PASSED=$((PASSED + 1)); }
fail() { echo "FAIL $1"; FAILED=$((FAILED + 1)); }
eq() { [ "$2" = "$3" ] && pass "$1" || fail "$1 (want '$2', got '$3')"; }
has() { case "$3" in *"$2"*) pass "$1" ;; *) fail "$1 (no '$2' in: $3)" ;; esac; }
hasnt() { case "$3" in *"$2"*) fail "$1 ('$2' in: $3)" ;; *) pass "$1" ;; esac; }
same() { cmp -s "$2" "$3" && pass "$1" || fail "$1: $(diff "$2" "$3")"; }
gone() { [ ! -e "$2" ] && pass "$1" || fail "$1 ($2 is there)"; }
kept() { [ -e "$2" ] && pass "$1" || fail "$1 ($2 is gone)"; }

W="$(mktemp -d -t retire-map.XXXXXX)" || exit 1
trap 'rm -rf "$W"' EXIT
mkdir -p "$W/bin"
cat > "$W/bin/crontab" <<'SH'
#!/bin/sh
case "$1" in
    -l) [ ! -e "$TAB.unreadable" ] || { echo "crontab: permission denied" >&2; exit 1; }
        [ -f "$TAB" ] || { echo "no crontab for tester" >&2; exit 1; }
        cat "$TAB" ;;
    -) [ ! -e "$TAB.unwritable" ] || exit 1; echo write >> "$TAB.writes"; cat > "$TAB" ;;
    *) exit 2 ;;
esac
SH
chmod +x "$W/bin/crontab"
export QMD_CADENCE_CRONTAB="$W/bin/crontab"
unset QMD_CADENCE_BAT_DIR GRAPHMAP_BAT_DIR GRAPH_CHOICES_BAT_DIR CADENCE_ALERT_DEDUPE_DIR CADENCE_ALERT_STREAK_DIR

new_home() {
    C="$W/$1"; H="$C/home"; M="$H/.claude/graphmap-cadence"; G="$H/.claude/graph-choices-cadence"; Q="$H/.claude/qmd-cadence"
    mkdir -p "$M" "$G" "$Q" "$H/.himmel"
    export HOME="$H" USERPROFILE="$H" TAB="$C/tab" HIMMEL_CRONTAB_LOCK="$C/lock" HIMMEL_OBSERVABILITY_CONFIG="$C/observability.json"
}
runner() { printf '#!/bin/sh\nexit 0\n' > "$1"; chmod +x "$1"; }
tick_runner() { printf '#!/bin/sh\n# himmel-post-merge-mode: %s\nexit 0\n' "$1" > "$M/post-merge-refresh.sh"; chmod +x "$M/post-merge-refresh.sh"; }
retire() { OUT="$(bash "$RETIRE" "$@" 2>&1)"; RC=$?; }
alarms() { (cd "$H/.himmel/state/cadence-alert-sent" && ls | tr '\n' ' ' | sed 's/ $//'); }
raise_alarms() {
    local worker
    mkdir -p "$H/.himmel/state/cadence-alert-sent"
    for worker in "$@"; do : > "$H/.himmel/state/cadence-alert-sent/$worker.0123456789abcdef"; done
}
snapshot() { (cd "$C" && find . -type f ! -name lock ! -name 'tab.writes' -exec cksum {} + | sort -k3); }

old_install() {
    new_home "$1"
    local n
    for n in luna himmel ast-luna ast-himmel publish-himmel semantic-luna; do runner "$M/graphmap-$n.sh"; done
    runner "$G/graph-choices.sh"
    tick_runner "$2"
    echo "an old run" > "$M/graphmap-luna.log"
    mkdir -p "$H/repo/graphify-out"; echo '{}' > "$H/repo/graphify-out/graph.json"
    cat > "$TAB" <<TAB_EOF
# my own table
MAILTO=me
5 4 * * * /usr/bin/true # mine

0 13 * * 0 $M/graphmap-luna.sh # HIMMEL-GraphMap-Luna
20 13 * * * $M/graphmap-himmel.sh # HIMMEL-GraphMap-Himmel
0 5 * * * $H/.claude/qmd-cadence/qmd-reindex.sh # HIMMEL-Qmd-Reindex
30 6 * * * $M/graphmap-ast-luna.sh # HIMMEL-GraphMapAst-Luna
15 * * * * $M/graphmap-ast-himmel.sh # HIMMEL-GraphMapAst-Himmel
40 */3 * * * $M/graphmap-publish-himmel.sh # HIMMEL-GraphPublish-Himmel
50 */6 * * * $M/graphmap-semantic-luna.sh # HIMMEL-GraphSemantic-Luna
10 7 * * * $G/graph-choices.sh # HIMMEL-GraphChoices
* * * * * $M/post-merge-refresh.sh # HIMMEL-PostMergeRefresh
# 15 * * * * $M/graphmap-ast-himmel.sh # HIMMEL-GraphMapAst-Himmel
1 1 * * * /opt/other/map.sh # HIMMEL-GraphMap-Custom
2 2 * * * /opt/other/graphmap-luna.sh # HIMMEL-GraphMap-Luna
0 9 * * 1   /usr/bin/env  echo 50\% # last, two  spaces
TAB_EOF
    cat > "$HIMMEL_OBSERVABILITY_CONFIG" <<'JSON'
{"flows":[{"name":"graphmap-luna","cadence_seconds":604800},{"name":"graphmap-himmel","cadence_seconds":86400},
{"name":"graphmap-ast-luna","cadence_seconds":86400},{"name":"graphmap-ast-himmel","cadence_seconds":3600},
{"name":"graph-publish-repo","cadence_seconds":10800},{"name":"graphmap-semantic-luna","cadence_seconds":21600},
{"name":"post-merge-graph","cadence_seconds":604800},{"name":"qmd-reindex","cadence_seconds":86400}],
"expected_tasks":["HIMMEL-GraphMap-Luna","HIMMEL-GraphMap-Himmel","HIMMEL-GraphMapAst-Luna","HIMMEL-GraphMapAst-Himmel",
"HIMMEL-GraphPublish-Himmel","HIMMEL-GraphSemantic-Luna","HIMMEL-PostMergeRefresh","HIMMEL-Qmd-Reindex"]}
JSON
}
expected_tab() {
    awk -v m="$M" -v g="$G" -v q="$Q" -v mode="$1" '
        /^#/ || index($0, m) + index($0, g) == 0 { print; next }
        /PostMergeRefresh$/ && mode != "graph" { sub(m, q); print }' "$TAB"
}

for mode in both search graph; do
    echo "== an install with every old job, the refresh in mode $mode"
    old_install "$mode" "$mode"
    expected_tab "$mode" > "$C/want"
    cp "$TAB" "$C/before"; snapshot > "$W/snap"
    retire --check
    eq "$mode: --check exits 0" 0 "$RC"
    has "$mode: --check names a row" "would remove the crontab row: 0 13 * * 0" "$OUT"
    hasnt "$mode: --check claims no removal" "    removed " "$OUT"
    snapshot > "$W/snap2"
    same "$mode: --check changes no file" "$W/snap" "$W/snap2"
    retire
    eq "$mode: exits 0" 0 "$RC"
    same "$mode: exactly the right rows are left, the others byte for byte" "$C/want" "$TAB"
    gone "$mode: the choices folder is gone" "$G"
    eq "$mode: only the log is left in the map's folder" "graphmap-luna.log" "$(ls "$M" | tr '\n' ' ' | sed 's/ $//')"
    kept "$mode: a map stays" "$H/repo/graphify-out/graph.json"
    want_flows="qmd-reindex"; want_tasks="HIMMEL-Qmd-Reindex"
    if [ "$mode" = graph ]; then
        gone "$mode: no search runner" "$Q/post-merge-refresh.sh"
    else
        want_flows="post-merge-keyword $want_flows"; want_tasks="HIMMEL-PostMergeRefresh $want_tasks"
        has "$mode: the runner runs the search step" "--halves search" "$(cat "$Q/post-merge-refresh.sh" 2>/dev/null)"
    fi
    eq "$mode: the registry keeps the other flows" "$want_flows" "$(jq -r '.flows[].name' "$HIMMEL_OBSERVABILITY_CONFIG" | sort | tr '\n' ' ' | sed 's/ $//')"
    eq "$mode: the registry keeps the other tasks" "$want_tasks" "$(jq -r '.expected_tasks[]' "$HIMMEL_OBSERVABILITY_CONFIG" | sort | tr '\n' ' ' | sed 's/ $//')"
    snapshot > "$W/snap"; rm -f "$TAB.writes"
    retire
    eq "$mode: a second run exits 0" 0 "$RC"
    has "$mode: a second run finds nothing" "none left from an earlier version" "$OUT"
    snapshot > "$W/snap2"
    same "$mode: a second run changes no file" "$W/snap" "$W/snap2"
    gone "$mode: a second run writes no crontab" "$TAB.writes"
done

for what in unreadable unwritable; do
    echo "== an $what crontab"
    old_install "$what" both
    : > "$TAB.$what"; snapshot > "$W/snap"
    retire
    eq "$what: exits 0, so the update goes on" 0 "$RC"
    has "$what: says so" "WARNING: the crontab cannot be" "$OUT"
    snapshot > "$W/snap2"
    same "$what: changes nothing" "$W/snap" "$W/snap2"
done

echo "== a write of the new table that fails for one row"
old_install fullwrite both
snapshot > "$W/snap"
# shellcheck disable=SC2329  # the program under test calls it
printf() {
    # shellcheck disable=SC2059  # the caller's own format
    case "$*" in *"/usr/bin/true # mine"*) return 1 ;; *) builtin printf "$@" ;; esac
}
export -f printf
retire
unset -f printf
eq "fullwrite: exits 0, so the update goes on" 0 "$RC"
has "fullwrite: says so" "WARNING: the crontab cannot be written" "$OUT"
snapshot > "$W/snap2"
same "fullwrite: the crontab and the runners stay as they were" "$W/snap" "$W/snap2"
gone "fullwrite: no crontab was written" "$TAB.writes"

echo "== rows of the user's own that call a runner"
old_install callers both
cat >> "$TAB" <<TAB_EOF
3 3 * * * sh "$M/graphmap-luna.sh"
4 4 * * * $M/graphmap-himmel.sh; echo done
5 5 * * * cd / && ~/.claude/graphmap-cadence/graphmap-ast-luna.sh
6 6 * * * sh '$M/post-merge-refresh.sh' >/dev/null
#7 7 * * * sh "$M/graphmap-semantic-luna.sh"
TAB_EOF
tail -n 5 "$TAB" > "$C/want"
retire
tail -n 5 "$TAB" > "$C/got"
same "callers: the rows stay" "$C/want" "$C/got"
for n in graphmap-luna graphmap-himmel graphmap-ast-luna post-merge-refresh; do
    kept "callers: $n.sh is not taken from under its row" "$M/$n.sh"
done
for n in graphmap-ast-himmel graphmap-publish-himmel graphmap-semantic-luna; do
    gone "callers: $n.sh, which no live row calls, goes" "$M/$n.sh"
done

echo "== a full disk, on which bash cannot hand the table to a loop"
old_install fulldisk both
printf '#%070000d\n' 0 >> "$TAB"
OUT="$(trap '' XFSZ; ulimit -f 0; bash "$RETIRE" --check 2>&1)"
has "fulldisk: the clean-up ran" "scheduled jobs of the code map" "$OUT"
hasnt "fulldisk: no runner is called unused" "would remove the runner" "$OUT"

echo "== a refresh whose mode cannot be read"
old_install nomode bogus
expected_tab both | sed "s#$Q/post-merge#$M/post-merge#" > "$C/want"
retire
eq "nomode: exits 0" 0 "$RC"
has "nomode: names the command that puts it right" "post-merge-cadence.sh on" "$OUT"
same "nomode: its row stays as it was" "$C/want" "$TAB"
kept "nomode: and so does its runner" "$M/post-merge-refresh.sh"

echo "== a schedule the user set on the refresh"
new_home sched; tick_runner both
printf '*/9 * * * * %s # HIMMEL-PostMergeRefresh\n' "$M/post-merge-refresh.sh" > "$TAB"
retire
eq "sched: is kept" "*/9 * * * * $Q/post-merge-refresh.sh # HIMMEL-PostMergeRefresh" "$(cat "$TAB")"

OLD_ALARMS="graph-channel-publish graph-choices-notes graph-config-unreadable graph-data-repo graph-publish-repo graph-semantic-repo graph-semantic-repo-backoff graph-semantic-repo-held graph-semantic-repo-over-cap graph-subscription-notes graphmap-ast-himmel post-merge-after post-merge-graph post-merge-pages post-merge-peer post-merge-publish post-merge-stale-graph post-merge-stale-peer post-merge-stale-published post-merge-stale-search"
TICK_ALARMS="post-merge-fetch post-merge-keyword post-merge-stale-jira post-merge-tick"
words() { tr ' ' '\n' <<<"$1" | LC_ALL=C sort | tr '\n' ' ' | sed 's/ $//'; }
for mode in both graph; do
    echo "== open alarms, the refresh in mode $mode"
    old_install "alarms-$mode" "$mode"
    # shellcheck disable=SC2086  # lists of names
    raise_alarms $OLD_ALARMS $TICK_ALARMS qmd-reindex graph-key-A
    : > "$H/.himmel/state/cadence-alert-sent/post-merge-graph.fedcba9876543210"
    want_cleared="$OLD_ALARMS"; want_open="$TICK_ALARMS qmd-reindex graph-key-A"
    if [ "$mode" = graph ]; then want_cleared="$OLD_ALARMS $TICK_ALARMS"; want_open="qmd-reindex graph-key-A"; fi
    before="$(alarms)"
    retire --check
    line="$(grep 'the alarms: ' <<<"$OUT")"
    eq "alarms $mode: --check names each once, in one line" "$(words "$want_cleared")" "$(words "${line#*would clear the alarms: }")"
    eq "alarms $mode: --check clears none" "$before" "$(alarms)"
    retire
    line="$(grep 'the alarms: ' <<<"$OUT")"
    eq "alarms $mode: the run names them" "$(words "$want_cleared")" "$(words "${line#*cleared the alarms: }")"
    eq "alarms $mode: those another program still clears stay open" "$(words "$want_open")" "$(words "$(alarms | sed 's/\.[0-9a-f]*//g')")"
    retire
    has "alarms $mode: a second run finds nothing" "none left from an earlier version" "$OUT"
done

echo "== a refresh the user commented out"
new_home paused; tick_runner both
printf '#* * * * * %s # HIMMEL-PostMergeRefresh\n' "$M/post-merge-refresh.sh" > "$TAB"
snapshot > "$W/snap"
retire
eq "paused: exits 0" 0 "$RC"
snapshot > "$W/snap2"
same "paused: its row stays as it was" "$W/snap" "$W/snap2"
kept "paused: and so does the runner it names" "$M/post-merge-refresh.sh"

echo "== the old names, which an older updater still calls"
old_install names both
snapshot > "$W/snap"
for script in luna/graphmap-cadence.sh graphify/graph-choices-cadence.sh; do
    for args in "arm --rewrite-armed" "arm --force" ""; do
        # shellcheck disable=SC2086  # a list of arguments
        OUT="$(PATH="$W/bin:$PATH" bash "$DIR/../$script" $args 2>&1)"; RC=$?
        eq "names: $script ${args:-(no argument)} exits 0" 0 "$RC"
        eq "names: $script ${args:-(no argument)} says that there is nothing to do" "The scheduled jobs of the code map are retired; the next update removes them. There is nothing to do." "$OUT"
    done
done
snapshot > "$W/snap2"
same "names: crontab, runners and folders stay as they were" "$W/snap" "$W/snap2"
gone "names: no crontab was written" "$TAB.writes"

echo "== an install that never had the jobs"
new_home clean; rmdir "$M" "$G"
retire
eq "clean: exits 0 with no crontab" 0 "$RC"
has "clean: says there is nothing" "none left from an earlier version" "$OUT"
gone "clean: writes no crontab" "$TAB"

retire --bogus
eq "an unknown option exits 1" 1 "$RC"

echo "$PASSED passed, $FAILED failed"
[ "$FAILED" -eq 0 ]
