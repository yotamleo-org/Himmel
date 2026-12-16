#!/usr/bin/env bash
set -uo pipefail
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_PREFIX GIT_IMPLICIT_WORK_TREE GIT_GRAFT_FILE GIT_REPLACE_REF_BASE GIT_SHALLOW_FILE GIT_CONFIG GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT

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
under_100ms() {
    local label="$1" dir="$2" ms
    ms="$(node -e '
        const { spawnSync } = require("node:child_process");
        const { performance } = require("node:perf_hooks");
        const t0 = performance.now();
        const r = spawnSync("bash", [process.argv[1], "--path", process.argv[2]], { stdio: "ignore" });
        if (r.status !== 0) process.exit(r.status || 1);
        console.log(Math.round(performance.now() - t0));
    ' "$REFRESH" "$dir")" || { _fail "$label: under 100ms" "refresh failed"; return; }
    case "$ms" in ''|*[!0-9]*) _fail "$label: under 100ms" "clock gave '$ms'"; return ;; esac
    if [ "$ms" -lt 100 ]; then _pass "$label: under 100ms (${ms}ms)"; else _fail "$label: under 100ms" "took ${ms}ms"; fi
}

fixture
before="$(cksum < "$HIMMEL_INSTALLED_PLUGINS_JSON")"
out="$(bash "$REFRESH" --path "$T/wt-current")"; rc=$?
check "current worktree: exit 0" "$rc" 0
check "current worktree: silent" "$out" ""
check "current worktree: record untouched" "$(cksum < "$HIMMEL_INSTALLED_PLUGINS_JSON")" "$before"

under_100ms "current worktree" "$T/wt-current"
under_100ms "worktree with no entry" "$T/wt-none"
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

if [ "$(id -u)" -ne 0 ]; then
    fixture
    chmod 000 "$HIMMEL_INSTALLED_PLUGINS_JSON"
    out="$(bash "$REFRESH" --path "$T/wt-stale" 2>&1 >/dev/null)"; rc=$?
    check "unreadable record: exits 1" "$rc" 1
    case "$out" in *"cannot read"*"$HIMMEL_INSTALLED_PLUGINS_JSON"*) _pass "unreadable record: stderr names the record" ;; *) _fail "unreadable record: stderr names the record" "$out" ;; esac
    out="$(bash "$REFRESH" --status-only --path "$T/wt-stale" 2>/dev/null)"
    check "unreadable record: --status-only prints no token" "$out" ""
    check "unreadable record, primary checkout: still silent exit 0" "$(bash "$REFRESH" --path "$PRIMARY" 2>&1; echo "rc=$?")" "rc=0"
    chmod 600 "$HIMMEL_INSTALLED_PLUGINS_JSON"
    mkdir "$T/noaccess"; fixture; cp "$HIMMEL_INSTALLED_PLUGINS_JSON" "$T/noaccess/ipj.json"; chmod 000 "$T/noaccess"
    out="$(HIMMEL_INSTALLED_PLUGINS_JSON="$T/noaccess/ipj.json" bash "$REFRESH" --path "$T/wt-stale" 2>&1)"; rc=$?
    chmod 700 "$T/noaccess"
    check "record in a directory the user cannot search: exits 1" "$rc" 1
    case "$out" in *"cannot read"*) _pass "record in a directory the user cannot search: says so" ;; *) _fail "record in a directory the user cannot search: says so" "$out" ;; esac
    out="$(HIMMEL_INSTALLED_PLUGINS_JSON="$T/missing-dir/ipj.json" bash "$REFRESH" --path "$T/wt-stale" 2>&1)"; rc=$?
    check "record whose directory does not exist: silent exit 0" "$rc:$out" "0:"
    if mkfifo "$T/ipj.fifo" 2>/dev/null && [ -p "$T/ipj.fifo" ]; then
        HIMMEL_INSTALLED_PLUGINS_JSON="$T/ipj.fifo" bash "$REFRESH" --path "$T/wt-stale" >/dev/null 2>&1 & fp=$!
        for _ in 1 2 3 4 5 6 7 8 9 10; do kill -0 "$fp" 2>/dev/null || break; sleep 0.2; done
        if kill -0 "$fp" 2>/dev/null; then
            exec 9<>"$T/ipj.fifo"; exec 9>&-
            kill "$fp" 2>/dev/null; wait "$fp" 2>/dev/null
            _fail "record that is a FIFO: returns without blocking" "still running after 2s"
        else wait "$fp"; check "record that is a FIFO: returns without blocking, exit 1" "$?" 1; fi
    fi
    check "unreadable record: nothing was backed up" "$(baks | wc -l | tr -d ' ')" 0
    check "unreadable record: record untouched" "$(versions "$HIMMEL_INSTALLED_PLUGINS_JSON" "$T/wt-stale" himmel-ops@himmel)" "project:0.4.240,local:0.4.240"
fi

fixture
mkdir "$T/ipj-dir"
out="$(HIMMEL_INSTALLED_PLUGINS_JSON="$T/ipj-dir" bash "$REFRESH" --path "$T/wt-stale" 2>&1)"; rc=$?
check "record that is a directory: exits 1" "$rc" 1
case "$out" in *"not a regular file"*) _pass "record that is a directory: says it is not a regular file" ;; *) _fail "record that is a directory: says it is not a regular file" "$out" ;; esac
ln -s "$T/ipj-loop" "$T/ipj-loop"
out="$(HIMMEL_INSTALLED_PLUGINS_JSON="$T/ipj-loop" bash "$REFRESH" --path "$T/wt-stale" 2>&1)"; rc=$?
check "record that is a symlink loop: exits 1" "$rc" 1
ln -s "$T/ipj-missing-target" "$T/ipj-dangling"
out="$(HIMMEL_INSTALLED_PLUGINS_JSON="$T/ipj-dangling" bash "$REFRESH" --path "$T/wt-stale" 2>&1)"; rc=$?
check "record that is a dangling symlink: exits 1" "$rc" 1


out="$(bash "$REFRESH" --bogus 2>&1)"; rc=$?
check "unknown argument: exit 2" "$rc" 2

entries_json() {
    jq -n --arg p "$1" --arg u "$2" '{"version":2,"plugins":{"himmel-ops@himmel":[
        {"scope":"user","version":"0.4.280"},
        {"scope":$u,"version":"0.4.240","projectPath":$p}]}}' > "$HIMMEL_INSTALLED_PLUGINS_JSON"
}
left() { jq -r --arg p "$1" '[.plugins["himmel-ops@himmel"][] | select(.projectPath == $p)] | length' "$HIMMEL_INSTALLED_PLUGINS_JSON"; }
mkdir -p "$T/optdir"
git -C "$PRIMARY" worktree add -q "$T/optdir/--check" -b optcheck
entries_json "$T/optdir/--check" project
out="$(cd "$T/optdir" && bash "$REFRESH" --path --check 2>&1)"; rc=$?
check "--path --check: exit 2, never taken as a path" "$rc" 2
check "--path --check: the entry was not pruned" "$(left "$T/optdir/--check")" 1
out="$(cd "$T/optdir" && bash "$REFRESH" --path --status-only 2>&1)"; rc=$?
check "--path --status-only: exit 2" "$rc" 2
out="$(bash "$REFRESH" --path 2>&1)"; rc=$?
check "--path with no value: exit 2" "$rc" 2
git -C "$PRIMARY" worktree add -q "$T/optdir/--chek" -b optchek
entries_json "$T/optdir/--chek" project
out="$(cd "$T/optdir" && bash "$REFRESH" --path --chek 2>&1)"; rc=$?
check "--path --chek (a mistyped option): exit 2, never taken as a path" "$rc" 2
check "--path --chek: the entry was not pruned" "$(left "$T/optdir/--chek")" 1
fixture
ln -s "$T/ipj-loopdir" "$T/ipj-loopdir"
out="$(HIMMEL_INSTALLED_PLUGINS_JSON="$T/ipj-loopdir/installed_plugins.json" bash "$REFRESH" --path "$T/wt-stale" 2>&1)"; rc=$?
check "record under a looping directory symlink: exits 1" "$rc" 1
case "$out" in *"not a directory"*) _pass "record under a looping directory symlink: says so" ;; *) _fail "record under a looping directory symlink: says so" "$out" ;; esac
: > "$T/ipj-notdir"
out="$(HIMMEL_INSTALLED_PLUGINS_JSON="$T/ipj-notdir/installed_plugins.json" bash "$REFRESH" --path "$T/wt-stale" 2>&1)"; rc=$?
check "record under a regular file used as a directory: exits 1" "$rc" 1


mkdir -p "$PRIMARY/.git/modules/sub" "$T/sub"
echo "gitdir: $PRIMARY/.git/modules/sub" > "$T/sub/.git"
git init -q --separate-git-dir "$T/sep.git" "$T/sepwt"
for d in sub sepwt; do
    entries_json "$T/$d" project
    out="$(bash "$REFRESH" --path "$T/$d")"; rc=$?
    check "$d is not a linked worktree: entry kept" "$rc:$out:$(left "$T/$d")" "0::1"
done

git -C "$PRIMARY" worktree add -q "$T/wt-rel" -b rel
echo "gitdir: ../primary/.git/worktrees/wt-rel" > "$T/wt-rel/.git"
entries_json "$T/wt-rel" project
bash "$REFRESH" --path "$T/wt-rel" >/dev/null
check "relative gitdir worktree: pruned" "$(left "$T/wt-rel")" 0

entries_json "$T/wt-stale" project
out="$(bash "$REFRESH" --path "" 2>&1)"; rc=$?
check "empty --path: exit 2" "$rc" 2

mkdir -p "$T/dash" "$T/empty"
git -C "$PRIMARY" worktree add -q "$T/dash/-P" -b dashp
entries_json "$T/dash/-P" project
(cd "$T/dash" && bash "$REFRESH" --path -P >/dev/null 2>&1); rc=$?
check "--path -P is an option-like value: exit 2, entry kept" "$rc:$(left "$T/dash/-P")" "2:1"
(cd "$T/dash" && bash "$REFRESH" --path ./-P >/dev/null)
check "--path ./-P is a directory, not a cd option: pruned" "$(left "$T/dash/-P")" 0

entries_json "$T/wt-stale" project
out="$(cd "$T/empty" && CDPATH="$T" bash "$REFRESH" --path wt-stale)"; rc=$?
check "CDPATH does not resolve a relative --path: silent, entry kept" "$rc:$out:$(left "$T/wt-stale")" "0::1"

mkdir -p "$T/ipj"
git -C "$PRIMARY" worktree add -q "$T/wt-ipj" -b ipj
entries_json "$T/wt-ipj" project
cp "$HIMMEL_INSTALLED_PLUGINS_JSON" "$T/ipj/-dash.json"
(cd "$T/ipj" && HIMMEL_INSTALLED_PLUGINS_JSON=-dash.json bash "$REFRESH" --path "$T/wt-ipj" >/dev/null)
check "record named -dash.json: pruned" "$(jq -r --arg p "$T/wt-ipj" '[.plugins["himmel-ops@himmel"][] | select(.projectPath == $p)] | length' "$T/ipj/-dash.json")" 0

for name in 'wt"q' 'wt\b'; do
    git -C "$PRIMARY" worktree add -q "$T/$name" -b "br$RANDOM"
    entries_json "$T/$name" project
    bash "$REFRESH" --path "$T/$name" >/dev/null
    check "worktree path $name needs JSON escaping: pruned" "$(left "$T/$name")" 0
done

git -C "$PRIMARY" worktree add -q "$T/wt-local" -b localscope
jq -n --arg p "$T/wt-local" --arg q "$PRIMARY" '{"version":2,"plugins":{"nouser@himmel":[
    {"scope":"project","version":"1.2.0","projectPath":$q},
    {"scope":"local","version":"1.0.0","projectPath":$p}]}}' > "$HIMMEL_INSTALLED_PLUGINS_JSON"
out="$(bash "$REFRESH" --path "$T/wt-local")"
case "$out" in *"claude plugin update nouser@himmel --scope local"*) _pass "local-scope entry: update command names scope local" ;; *) _fail "local-scope entry: update command names scope local" "$out" ;; esac

mkdir "$T/copied"
cp "$T/wt-stale/.git" "$T/copied/.git"
entries_json "$T/copied" project
out="$(bash "$REFRESH" --path "$T/copied")"; rc=$?
check "copied .git file without a backlink: entry kept" "$rc:$out:$(left "$T/copied")" "0::1"

tabname="$T/wt"$'\t'"tab"
git -C "$PRIMARY" worktree add -q "$tabname" -b tabbed
entries_json "$tabname" project
bash "$REFRESH" --path "$tabname" >/dev/null
check "worktree path with a tab needs JSON escaping: pruned" "$(left "$tabname")" 0

git -C "$PRIMARY" worktree add -q "$T/wt-nl" -b nl1
nlname="$T/wt-nl"$'\n'
git -C "$PRIMARY" worktree add -q "$nlname" -b nl2
jq -n --arg a "$T/wt-nl" --arg b "$nlname" '{"version":2,"plugins":{"himmel-ops@himmel":[
    {"scope":"user","version":"0.4.280"},
    {"scope":"project","version":"0.4.240","projectPath":$a},
    {"scope":"project","version":"0.4.240","projectPath":$b}]}}' > "$HIMMEL_INSTALLED_PLUGINS_JSON"
bash "$REFRESH" --path "$nlname" >/dev/null
check "path ending in a newline: sibling kept" "$(left "$T/wt-nl")" 1
check "path ending in a newline: its own entry pruned" "$(left "$nlname")" 0

mkdir "$T/linked-sym" "$T/linked-hard"
ln -s "$T/wt-stale/.git" "$T/linked-sym/.git"
ln "$T/wt-stale/.git" "$T/linked-hard/.git"
for d in linked-sym linked-hard; do
    entries_json "$T/$d" project
    out="$(bash "$REFRESH" --path "$T/$d")"; rc=$?
    check "$d: a link to a registered .git file is not a worktree: entry kept" "$rc:$out:$(left "$T/$d")" "0::1"
done

err="$(bash "$REFRESH" --path "$T/does-not-exist" 2>&1)"; rc=$?
check "nonexistent --path: silent exit 0" "$rc:$err" "0:"

git -C "$PRIMARY" worktree add -q "$T/wt-race" -b race
entries_json "$T/wt-race" project
out="$(bash "$REFRESH" --path "$T/wt-race")"
case "$out" in *"from the next session"*) _pass "prune notice says the user-scope install applies from the next session" ;; *) _fail "prune notice says the user-scope install applies from the next session" "$out" ;; esac

entries_json "$T/wt-race" project
mkdir -p "$T/shim"
REAL_JQ="$(command -v jq)"
cat > "$T/shim/jq" <<EOF
#!/usr/bin/env bash
"$REAL_JQ" "\$@"; rc=\$?
case "\$*" in *with_entries*) echo " " >> "$HIMMEL_INSTALLED_PLUGINS_JSON" ;; esac
exit \$rc
EOF
chmod +x "$T/shim/jq"
out="$(PATH="$T/shim:$PATH" bash "$REFRESH" --path "$T/wt-race" 2>&1)"; rc=$?
check "record changed during the prune: exit 1" "$rc" 1
check "record changed during the prune: nothing written over it" "$(left "$T/wt-race")" 1
case "$out" in *"the record was not replaced"*) _pass "record changed during the prune: says the record was not replaced" ;; *) _fail "record changed during the prune: says the record was not replaced" "$out" ;; esac

entries_json "$T/wt-race" project
out="$(bash "$REFRESH" --status-only --path "$T/wt-race")"
check "--status-only prune: stdout is the single token PRUNED" "$out" "PRUNED"
check "--status-only prune: the entry is gone" "$(left "$T/wt-race")" 0
entries_json "$T/wt-race" project
out="$(bash "$REFRESH" --status-only --check --path "$T/wt-race")"
check "--status-only --check: silent and nothing written" "$out:$(left "$T/wt-race")" ":1"
out="$(bash "$REFRESH" --status-only --path "$T/wt-race")"
check "--status-only on a current worktree: silent" "$(bash "$REFRESH" --status-only --path "$T/wt-race")" ""
jq -n --arg p "$T/wt-local" --arg q "$PRIMARY" '{"version":2,"plugins":{"nouser@himmel":[
    {"scope":"project","version":"1.2.0","projectPath":$q},
    {"scope":"project","version":"1.0.0","projectPath":$p}]}}' > "$HIMMEL_INSTALLED_PLUGINS_JSON"
out="$(bash "$REFRESH" --status-only --path "$T/wt-local")"
check "--status-only stale: stdout is the single token STALE" "$out" "STALE"
out="$(bash "$REFRESH" --status-only --check --path "$T/wt-local")"; rc=$?
check "--status-only --check on a primary-only stale entry: silent exit 0" "$rc:$out" "0:"

printf '\n%s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
