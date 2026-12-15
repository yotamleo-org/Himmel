#!/usr/bin/env bash
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REFRESH="$SCRIPT_DIR/refresh-worktree-plugins.sh"

PASS=0
FAIL=0
_pass() { printf 'PASS  %s\n' "$1"; PASS=$(( PASS + 1 )); }
_fail() { printf 'FAIL  %s\n  -> %s\n' "$1" "$2"; FAIL=$(( FAIL + 1 )); }
check() { if [ "$2" = "$3" ]; then _pass "$1"; else _fail "$1" "expected '$3', got '$2'"; fi; }

T="${TMPDIR:-${HOME:-.}/himmel_tmp}"; mkdir -p "$T"; T="$(cd "$T" && pwd -P)/test-rwp-$$"
mkdir -p "$T/bin"
# shellcheck disable=SC2064
trap "rm -rf '$T'" EXIT

PRIMARY="$T/primary"
git init -q -b main "$PRIMARY"
git -C "$PRIMARY" -c user.name=t -c user.email=t@t commit -q --allow-empty -m init
git -C "$PRIMARY" worktree add -q "$T/wt-stale" -b stale
git -C "$PRIMARY" worktree add -q "$T/wt-current" -b current
git -C "$PRIMARY" worktree add -q "$T/wt-other" -b other
git -C "$PRIMARY" worktree add -q "$T/wt-ahead" -b ahead
git -C "$PRIMARY" worktree add -q "$T/wt-nouser" -b nouser
git -C "$PRIMARY" worktree add -q "$T/wt-hash" -b hash
git -C "$PRIMARY" worktree add -q "$T/wt-none" -b none

cat > "$T/bin/claude" <<EOF
#!/usr/bin/env bash
echo "\$*" >> "$T/claude.log"
EOF
chmod +x "$T/bin/claude"
export PATH="$T/bin:$PATH"
export HIMMEL_INSTALLED_PLUGINS_JSON="$T/installed_plugins.json"

fixture() {
    cat > "$HIMMEL_INSTALLED_PLUGINS_JSON" <<EOF
{"version":2,"plugins":{
 "himmel-ops@himmel":[
  {"scope":"user","version":"0.4.280","installPath":"/c/himmel-ops/0.4.280"},
  {"scope":"project","version":"0.4.280","projectPath":"$PRIMARY"},
  {"scope":"project","version":"0.4.240","projectPath":"$T/wt-stale"},
  {"scope":"local","version":"0.4.240","projectPath":"$T/wt-stale"},
  {"scope":"project","version":"0.4.280","projectPath":"$T/wt-current"},
  {"scope":"project","version":"0.4.240","projectPath":"$T/wt-other"},
  {"scope":"project","version":"0.4.300","projectPath":"$T/wt-ahead"}],
 "pstack@himmel":[
  {"scope":"user","version":"0.2.1"},
  {"scope":"project","version":"0.1.9","projectPath":"$T/wt-stale"}],
 "hash@himmel":[
  {"scope":"user","version":"7aa4900cb2ca"},
  {"scope":"project","version":"e4b08eb3168a","projectPath":"$T/wt-hash"}],
 "nouser@himmel":[
  {"scope":"project","version":"1.2.0","projectPath":"$PRIMARY"},
  {"scope":"project","version":"1.0.0","projectPath":"$T/wt-nouser"}],
 "atlassian@claude-plugins-official":[
  {"scope":"user","version":"2.0.0"},
  {"scope":"project","version":"1.0.0","projectPath":"$T/wt-stale"}]
}}
EOF
    rm -f "$T/claude.log" "$HIMMEL_INSTALLED_PLUGINS_JSON".bak-*
}

versions() { jq -r --arg p "$2" --arg id "$3" '.plugins[$id][] | select(.projectPath == $p) | .scope + ":" + .version' "$1" | paste -sd, -; }
baks() { find "$T" -maxdepth 1 -name 'installed_plugins.json.bak-*'; }
now_ms() { date +%s%N | cut -c1-13; }

fixture
before="$(cksum < "$HIMMEL_INSTALLED_PLUGINS_JSON")"
out="$(bash "$REFRESH" --path "$T/wt-current")"; rc=$?
check "current worktree: exit 0" "$rc" 0
check "current worktree: silent" "$out" ""
check "current worktree: record untouched" "$(cksum < "$HIMMEL_INSTALLED_PLUGINS_JSON")" "$before"

s="$(now_ms)"; bash "$REFRESH" --path "$T/wt-current"; e="$(now_ms)"
if [ $((e - s)) -lt 100 ]; then _pass "current worktree: under 100ms ($((e - s))ms)"; else _fail "current worktree: under 100ms" "took $((e - s))ms"; fi
s="$(now_ms)"; bash "$REFRESH" --path "$T/wt-none"; e="$(now_ms)"
if [ $((e - s)) -lt 100 ]; then _pass "worktree with no entry: under 100ms ($((e - s))ms)"; else _fail "worktree with no entry: under 100ms" "took $((e - s))ms"; fi
check "no-op runs never call claude" "$(cat "$T/claude.log" 2>/dev/null)" ""

out="$(bash "$REFRESH" --path "$T/wt-ahead")"
check "entry newer than user scope: untouched" "$(cksum < "$HIMMEL_INSTALLED_PLUGINS_JSON")" "$before"

out="$(bash "$REFRESH" --path "$PRIMARY")"
check "primary checkout: untouched" "$(cksum < "$HIMMEL_INSTALLED_PLUGINS_JSON")" "$before"

out="$(bash "$REFRESH" --check --path "$T/wt-stale")"; rc=$?
check "--check: exit 0" "$rc" 0
case "$out" in *"would prune"*"himmel-ops@himmel"*"pstack@himmel"*) _pass "--check: names the entries it would prune" ;; *) _fail "--check: names the entries it would prune" "$out" ;; esac
check "--check: writes nothing" "$(cksum < "$HIMMEL_INSTALLED_PLUGINS_JSON")" "$before"

out="$(bash "$REFRESH" --path "$T/wt-stale")"; rc=$?
check "stale worktree: exit 0" "$rc" 0
case "$out" in *"pruned stale project-scope entries"*"himmel-ops@himmel"*) _pass "stale worktree: reports the prune" ;; *) _fail "stale worktree: reports the prune" "$out" ;; esac
check "stale worktree: himmel-ops entries gone" "$(versions "$HIMMEL_INSTALLED_PLUGINS_JSON" "$T/wt-stale" himmel-ops@himmel)" ""
check "stale worktree: pstack entry gone" "$(versions "$HIMMEL_INSTALLED_PLUGINS_JSON" "$T/wt-stale" pstack@himmel)" ""
check "stale worktree: non-himmel plugin entry kept" "$(versions "$HIMMEL_INSTALLED_PLUGINS_JSON" "$T/wt-stale" atlassian@claude-plugins-official)" "project:1.0.0"
check "stale worktree: user-scope entry kept" "$(jq -r '.plugins["himmel-ops@himmel"][] | select(.scope == "user") | .version' "$HIMMEL_INSTALLED_PLUGINS_JSON")" "0.4.280"
check "stale worktree: primary entry kept" "$(versions "$HIMMEL_INSTALLED_PLUGINS_JSON" "$PRIMARY" himmel-ops@himmel)" "project:0.4.280"
check "stale worktree: another worktree's stale entry kept" "$(versions "$HIMMEL_INSTALLED_PLUGINS_JSON" "$T/wt-other" himmel-ops@himmel)" "project:0.4.240"
check "stale worktree: current worktree's entry kept" "$(versions "$HIMMEL_INSTALLED_PLUGINS_JSON" "$T/wt-current" himmel-ops@himmel)" "project:0.4.280"
check "stale worktree: record is valid JSON" "$(jq -e '.plugins | type' "$HIMMEL_INSTALLED_PLUGINS_JSON")" '"object"'
check "stale worktree: one backup beside the record" "$(baks | wc -l | tr -d ' ')" 1
check "stale worktree: backup holds the old record" "$(cksum < "$(baks)")" "$before"
check "stale worktree: no temp file left" "$(find "$T" -maxdepth 1 -name '.prim-write.*' | wc -l | tr -d ' ')" 0
out="$(bash "$REFRESH" --path "$T/wt-stale")"
check "stale worktree: second run is a silent no-op" "$out" ""
check "stale worktree: claude never called" "$(cat "$T/claude.log" 2>/dev/null)" ""

fixture
out="$(bash "$REFRESH" --path "$T/wt-hash")"
check "hash version behind user scope: pruned" "$(versions "$HIMMEL_INSTALLED_PLUGINS_JSON" "$T/wt-hash" hash@himmel)" ""

fixture
before="$(cksum < "$HIMMEL_INSTALLED_PLUGINS_JSON")"
out="$(bash "$REFRESH" --path "$T/wt-nouser")"; rc=$?
check "no user scope: exit 0" "$rc" 0
case "$out" in *"STALE nouser@himmel 1.0.0 is behind 1.2.0"*"claude plugin update nouser@himmel --scope project"*) _pass "no user scope: flags the entry with the update command" ;; *) _fail "no user scope: flags the entry with the update command" "$out" ;; esac
check "no user scope: record untouched" "$(cksum < "$HIMMEL_INSTALLED_PLUGINS_JSON")" "$before"
check "no user scope: claude never called" "$(cat "$T/claude.log" 2>/dev/null)" ""

fixture
bash "$REFRESH" --path "$T/wt-stale" >/dev/null & p1=$!
bash "$REFRESH" --path "$T/wt-stale" >/dev/null & p2=$!
wait "$p1"; r1=$?
wait "$p2"; r2=$?
check "two concurrent runs: both exit 0" "$r1$r2" 00
check "two concurrent runs: entries gone" "$(versions "$HIMMEL_INSTALLED_PLUGINS_JSON" "$T/wt-stale" himmel-ops@himmel)" ""
check "two concurrent runs: record is valid JSON" "$(jq -e '.plugins | type' "$HIMMEL_INSTALLED_PLUGINS_JSON")" '"object"'
check "two concurrent runs: one prune, one backup" "$(baks | wc -l | tr -d ' ')" 1

rm -f "$HIMMEL_INSTALLED_PLUGINS_JSON"
out="$(bash "$REFRESH" --path "$T/wt-stale")"; rc=$?
check "no record: silent exit 0" "$rc:$out" "0:"

out="$(bash "$REFRESH" --bogus 2>&1)"; rc=$?
check "unknown argument: exit 2" "$rc" 2

printf '\n%s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
