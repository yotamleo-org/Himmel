#!/usr/bin/env bash
# Promise: a scheduled code map job of an older install that still fires ends 0, raises no alarm,
# takes its own crontab row off and leaves every map alone.
# Until it has fired, the doctor names no dead path for it.
# shellcheck disable=SC2015,SC2016  # `A && pass || fail`: pass always succeeds; single quotes hold text a runner expands later
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
PASSED=0; FAILED=0
pass() { echo "PASS $1"; PASSED=$((PASSED + 1)); }
fail() { echo "FAIL $1"; FAILED=$((FAILED + 1)); }

W="$(mktemp -d -t old-map-runners.XXXXXX)" || exit 1
trap 'rm -rf "$W"' EXIT
mkdir -p "$W/bin"
cat > "$W/bin/crontab" <<'SH'
#!/bin/sh
case "$1" in
    -l) cat "$TAB" ;;
    -) cat > "$TAB" ;;
    *) exit 2 ;;
esac
SH
printf '#!/bin/sh\necho "$*" >> "$ALARMS"\n' > "$W/bin/alarm"
chmod +x "$W/bin/crontab" "$W/bin/alarm"
export QMD_CADENCE_CRONTAB="$W/bin/crontab"
unset QMD_CADENCE_BAT_DIR GRAPHMAP_BAT_DIR GRAPH_CHOICES_BAT_DIR

fire() {
    local kind="$1" dir="$2" runner tab="$3" payload="${4/#bash /bash $ROOT/}" c="$W/$1" out rc map
    export HOME="$c/home" USERPROFILE="$c/home" TAB="$c/tab" ALARMS="$c/alarms"
    export HIMMEL_CRONTAB_LOCK="$c/lock" HIMMEL_OBSERVABILITY_CONFIG="$c/observability.json"
    runner="$HOME/.claude/$dir"; map="$HOME/repo/graphify-out/graph.json"
    mkdir -p "$(dirname "$runner")" "$(dirname "$map")"; echo '{}' > "$map"
    cat > "$runner" <<RUNNER
#!/usr/bin/env bash
{ echo "[fired]"; cd "$ROOT" || exit 1; _rc=0
$payload || _rc=\$?
[ "\$_rc" -eq 0 ] || alarm "$kind" "\$_rc"; } >> "$c/log" 2>&1
exit "\$_rc"
RUNNER
    chmod +x "$runner"
    printf '5 4 * * * /usr/bin/true # mine\n1 * * * * %s # %s\n' "$runner" "$tab" > "$TAB"
    out="$(PATH="$W/bin:$PATH" CLAUDE_DIR="$HOME/.claude" bash "$ROOT/scripts/himmel-doctor.sh" --only C24 --no-color 2>&1)"
    grep -q 'OK   C24-cadence-registry' <<<"$out" && ! grep -q 'does not exist' <<<"$out" && pass "$kind: the doctor finds every path" || fail "$kind: doctor $out"
    out="$(PATH="$W/bin:$PATH" "$runner" 2>&1)"; rc=$?
    [ "$rc" -eq 0 ] && pass "$kind: the runner ends 0" || fail "$kind: rc=$rc $out $(cat "$c/log")"
    [ ! -e "$ALARMS" ] && pass "$kind: no alarm" || fail "$kind: alarm $(cat "$ALARMS")"
    [ "$(cat "$TAB")" = "5 4 * * * /usr/bin/true # mine" ] && pass "$kind: only its row is gone" || fail "$kind: $(cat "$TAB")"
    [ ! -e "$runner" ] && pass "$kind: its runner is gone" || fail "$kind: the runner is there"
    [ "$(cat "$map" 2>/dev/null)" = '{}' ] && pass "$kind: the map stays" || fail "$kind: the map changed"
}

fire map-luna graphmap-cadence/graphmap-luna.sh HIMMEL-GraphMap-Luna \
    'bash scripts/graphify/refresh-graph-map.sh --name luna --corpus-root "$HOME/repo" --maps-dir "$HOME/maps" --title Luna --slug luna --backend claude --corpus-tag luna-personal'
fire map-himmel graphmap-cadence/graphmap-himmel.sh HIMMEL-GraphMap-Himmel \
    'bash scripts/graphify/refresh-graph-map.sh --name himmel --corpus-root "$HOME/repo" --maps-dir "$HOME/maps" --title Himmel --slug himmel --backend claude --corpus-tag himmel-code'
fire structure graphmap-cadence/graphmap-ast-himmel.sh HIMMEL-GraphMapAst-Himmel \
    'bash scripts/graphify/ast-update.sh "$HOME/repo"'
fire publish graphmap-cadence/graphmap-publish-himmel.sh HIMMEL-GraphPublish-Himmel \
    'bash scripts/graphify/graph-cadence.sh --corpus-root "$HOME/repo" --flow-name graph-publish-repo --semantic'
fire semantic graphmap-cadence/graphmap-semantic-luna.sh HIMMEL-GraphSemantic-Luna \
    'bash scripts/graphify/semantic-update.sh --name luna --corpus-root "$HOME/repo" --max-files 40 --max-run-usd 1'
fire choices graph-choices-cadence/graph-choices.sh HIMMEL-GraphChoices \
    'bash scripts/graphify/graph-choices-pass.sh'

echo "$PASSED passed, $FAILED failed"
[ "$FAILED" -eq 0 ]
