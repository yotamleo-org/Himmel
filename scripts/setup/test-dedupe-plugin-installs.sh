#!/usr/bin/env bash
# test-dedupe-plugin-installs.sh — a stub claude holds a plugin list
# and records every uninstall (args + cwd). Dry-run lists and removes nothing;
# --apply removes only the target plugin's local/project entries, from each
# entry's projectPath, and leaves the user-scope entry and other plugins alone.
# An entry whose projectPath no longer exists is reported STALE and skipped:
# the script never creates a directory and never calls uninstall for it.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DEDUPE="$SCRIPT_DIR/dedupe-plugin-installs.sh"
ATL='atlassian@claude-plugins-official'

PASS=0
FAIL=0
_pass() { printf 'PASS  %s\n' "$1"; PASS=$(( PASS + 1 )); }
_fail() { printf 'FAIL  %s\n  -> %s\n' "$1" "$2"; FAIL=$(( FAIL + 1 )); }

T="${TMPDIR:-${HOME:-.}/himmel_tmp}"; mkdir -p "$T"; T="${T%/}/test-dpi-$$"
mkdir -p "$T/wt-a" "$T/wt-b"
# shellcheck disable=SC2064
trap "rm -rf '$T'" EXIT

cat > "$T/list.json" <<EOF
[
 {"id":"$ATL","scope":"user","enabled":false},
 {"id":"$ATL","scope":"local","enabled":true,"projectPath":"$T/wt-a"},
 {"id":"$ATL","scope":"local","enabled":true,"projectPath":"$T/wt-b"},
 {"id":"$ATL","scope":"project","enabled":true,"projectPath":"$T/gone/a/b"},
 {"id":"other@himmel","scope":"local","enabled":true,"projectPath":"$T/wt-a"}
]
EOF
cat > "$T/claude" <<'EOF'
#!/usr/bin/env bash
case "$1 $2" in
    "plugin list") [ "$3" = "--json" ] || exit 2; cat "$STUB_LIST" ;;
    "plugin uninstall") printf '%s|%s\n' "$PWD" "$*" >> "$STUB_LOG" ;;
esac
EOF
chmod +x "$T/claude"
export HIMMEL_CLAUDE_BIN="$T/claude" STUB_LIST="$T/list.json" STUB_LOG="$T/log"
export HIMMEL_INSTALLED_PLUGINS_JSON="$T/absent/installed_plugins.json"
: > "$T/log"

out="$(bash "$DEDUPE" 2>&1)"; rc=$?
NAME="dry-run counts the 3 local/project installs of 4 total and removes nothing"
if [ "$rc" -eq 0 ] && [[ "$out" == *"dry-run: 3 local/project install(s) of $ATL of 4 total"* ]] && [ ! -s "$T/log" ]; then _pass "$NAME"; else _fail "$NAME" "out=[$out] log=[$(cat "$T/log")]"; fi

NAME="dry-run lists every install path"
if [[ "$out" == *"$T/wt-a"* && "$out" == *"$T/wt-b"* && "$out" == *"$T/gone/a/b"* ]]; then _pass "$NAME"; else _fail "$NAME" "out=[$out]"; fi

NAME="dry-run marks the vanished projectPath as would-skip (stale), the others as would-remove"
if [[ "$out" == *"would skip (stale)  project $T/gone/a/b"* && "$out" == *"would remove  local   $T/wt-a"* ]]; then _pass "$NAME"; else _fail "$NAME" "out=[$out]"; fi

NAME="dry-run creates no directory for the vanished projectPath"
if [ ! -e "$T/gone" ]; then _pass "$NAME"; else _fail "$NAME" "$T/gone exists"; fi

out="$(bash "$DEDUPE" --apply 2>&1)"; rc=$?
NAME="--apply uninstalls only the 2 existing entries, each from its own projectPath and scope"
log="$(cat "$T/log")"
if [ "$(wc -l < "$T/log" | tr -d ' ')" = 2 ] \
   && [[ "$log" == *"$T/wt-a|plugin uninstall $ATL --scope local"* ]] \
   && [[ "$log" == *"$T/wt-b|plugin uninstall $ATL --scope local"* ]] \
   && [[ "$log" != *"$T/gone"* ]]; then _pass "$NAME"; else _fail "$NAME" "log=[$log] out=[$out]"; fi

NAME="--apply reports the vanished projectPath as STALE with the manual remedy, and counts it"
if [[ "$out" == *"STALE  project $T/gone/a/b"* && "$out" == *"installed_plugins.json"* \
   && "$out" == *"applied: removed 2, failed 0, stale 1 of 3 local/project install(s)"* ]]; then _pass "$NAME"; else _fail "$NAME" "out=[$out]"; fi

NAME="--apply exits 0 when the only problem is a stale entry"
if [ "$rc" -eq 0 ]; then _pass "$NAME"; else _fail "$NAME" "rc=$rc out=[$out]"; fi

NAME="--apply passes --keep-data on every uninstall, so the plugin's data directory survives"
if [ "$(grep -c -- ' --keep-data' "$T/log")" = 2 ]; then _pass "$NAME"; else _fail "$NAME" "log=[$log]"; fi

NAME="--apply never uninstalls the user-scope entry or another plugin"
if [[ "$log" != *"--scope user"* && "$log" != *other@himmel* ]]; then _pass "$NAME"; else _fail "$NAME" "log=[$log]"; fi

NAME="--apply never creates a directory for a vanished projectPath (no leftover parents)"
if [ ! -e "$T/gone" ]; then _pass "$NAME"; else _fail "$NAME" "$T/gone still exists"; fi

cat > "$T/list2.json" <<EOF
[
 {"id":"$ATL","scope":"user","enabled":false},
 {"id":"$ATL","scope":"local","enabled":true,"projectPath":"$T/wt-a"},
 {"id":"$ATL","scope":"project","enabled":true,"projectPath":"$T/gone/a/b"},
 {"id":"$ATL","scope":"project","enabled":true,"projectPath":"$T/gone/c"},
 {"id":"other@himmel","scope":"project","enabled":true,"projectPath":"$T/gone/a/b"}
]
EOF
cat > "$T/ip.json" <<EOF
{"version":2,"plugins":{
 "$ATL":[
  {"scope":"user","installPath":"$T/cache/atl"},
  {"scope":"local","projectPath":"$T/wt-a","installPath":"$T/cache/atl"},
  {"scope":"project","projectPath":"$T/gone/a/b","installPath":"$T/cache/atl"},
  {"scope":"project","projectPath":"$T/gone/c","installPath":"$T/cache/atl"}],
 "other@himmel":[{"scope":"project","projectPath":"$T/gone/a/b","installPath":"$T/cache/o"}]}}
EOF
sum_before="$(cksum < "$T/ip.json")"
: > "$T/log"
out="$(STUB_LIST="$T/list2.json" HIMMEL_INSTALLED_PLUGINS_JSON="$T/ip.json" bash "$DEDUPE" 2>&1)"; rc=$?
NAME="gone-path dry run lists each gone entry as removable (gone path), not skipped"
if [ "$rc" -eq 0 ] && [[ "$out" == *"would remove (gone path)  project $T/gone/a/b"* && "$out" == *"would remove (gone path)  project $T/gone/c"* \
   && "$out" == *"would remove  local   $T/wt-a"* && "$out" != *"would skip (stale)"* ]]; then _pass "$NAME"; else _fail "$NAME" "rc=$rc out=[$out]"; fi

NAME="gone-path dry run changes neither the installed-plugins file nor makes a backup, and runs no uninstall"
if [ "$(cksum < "$T/ip.json")" = "$sum_before" ] && ! ls "$T"/ip.json.bak-* >/dev/null 2>&1 && [ ! -s "$T/log" ]; then _pass "$NAME"; else _fail "$NAME" "log=[$(cat "$T/log")]"; fi

out="$(STUB_LIST="$T/list2.json" HIMMEL_INSTALLED_PLUGINS_JSON="$T/ip.json" bash "$DEDUPE" --apply 2>&1)"; rc=$?
NAME="gone-path --apply removes both gone entries of the plugin from the installed-plugins file"
if [ "$rc" -eq 0 ] && [ "$(jq --arg id "$ATL" '[.plugins[$id][] | select(.projectPath // "" | test("/gone/"))] | length' "$T/ip.json")" = 0 ]; then _pass "$NAME"; else _fail "$NAME" "rc=$rc out=[$out] file=[$(cat "$T/ip.json")]"; fi

NAME="gone-path --apply keeps the user-scope entry, the existing-path entry and another plugin's gone entry"
if [ "$(jq --arg id "$ATL" '[.plugins[$id][] | .scope] | sort | join(",")' "$T/ip.json")" = '"local,user"' ] \
   && [ "$(jq '.plugins["other@himmel"] | length' "$T/ip.json")" = 1 ]; then _pass "$NAME"; else _fail "$NAME" "file=[$(cat "$T/ip.json")]"; fi

NAME="gone-path --apply leaves a backup of the file as it was, and a stale entry no longer counts as stale"
baks=("$T"/ip.json.bak-*)
if [ "${#baks[@]}" = 1 ] && [ -f "${baks[0]}" ] && [ "$(cksum < "${baks[0]}")" = "$sum_before" ] \
   && [[ "$out" == *"applied: removed 1, failed 0, stale 0 of 3 local/project install(s)"* && "$out" == *"pruned"* ]]; then _pass "$NAME"; else _fail "$NAME" "out=[$out]"; fi

NAME="gone-path --apply still uninstalls the existing-path entry through claude from its own path"
if [ "$(cat "$T/log")" = "$T/wt-a|plugin uninstall $ATL --scope local --keep-data" ]; then _pass "$NAME"; else _fail "$NAME" "log=[$(cat "$T/log")]"; fi

mkdir -p "$T/locked/inner" || exit 2
ln -s "$T/locked/inner" "$T/lnk" || exit 2
chmod 000 "$T/locked" || exit 2
cat > "$T/list3.json" <<EOF
[
 {"id":"$ATL","scope":"project","enabled":true,"projectPath":"$T/locked/proj"},
 {"id":"$ATL","scope":"project","enabled":true,"projectPath":"$T/lnk/proj"}
]
EOF
cat > "$T/ip3.json" <<EOF
{"version":2,"plugins":{"$ATL":[
 {"scope":"project","projectPath":"$T/locked/proj","installPath":"$T/cache/atl"},
 {"scope":"project","projectPath":"$T/lnk/proj","installPath":"$T/cache/atl"}]}}
EOF
sum3="$(cksum < "$T/ip3.json")"
if [ -x "$T/locked" ]; then
    echo "SKIP  an unreachable projectPath is never pruned (this user can search a mode-000 directory)"
else
    out="$(STUB_LIST="$T/list3.json" HIMMEL_INSTALLED_PLUGINS_JSON="$T/ip3.json" bash "$DEDUPE" 2>&1)"
    NAME="dry run does not list an unreachable projectPath as removable"
    if [[ "$out" == *"would skip (unreachable)  project $T/locked/proj"* && "$out" == *"would skip (unreachable)  project $T/lnk/proj"* \
       && "$out" != *"would remove"* ]]; then _pass "$NAME"; else _fail "$NAME" "out=[$out]"; fi
    out="$(STUB_LIST="$T/list3.json" HIMMEL_INSTALLED_PLUGINS_JSON="$T/ip3.json" bash "$DEDUPE" --apply 2>&1)"; rc=$?
    NAME="--apply never prunes an entry under a directory it cannot search, directly or through a symlink, and exits 1 for each"
    if [ "$(cksum < "$T/ip3.json")" = "$sum3" ] && [[ "$out" != *pruned* ]] && [ "$rc" -eq 1 ] \
       && [[ "$out" == *"FAIL  project $T/locked/proj"* && "$out" == *"FAIL  project $T/lnk/proj"* ]]; then _pass "$NAME"; else _fail "$NAME" "rc=$rc out=[$out] file=[$(cat "$T/ip3.json")]"; fi
fi
chmod 700 "$T/locked"

cat > "$T/claude-dirty" <<'EOF3'
#!/usr/bin/env bash
case "$1 $2" in
    "plugin list") [ "$3" = "--json" ] || exit 2; cat "$STUB_LIST" ;;
    "plugin uninstall")
        printf '%s|%s\n' "$PWD" "$*" >> "$STUB_LOG"
        [ ! -f "$PWD/.claude/settings.json" ] || printf '{"rewritten":true}\n' > "$PWD/.claude/settings.json" ;;
esac
EOF3
chmod +x "$T/claude-dirty"
PRIM="$T/primary"; mkdir -p "$PRIM/.claude" "$T/plain/.claude" || exit 2
printf '{"enabledPlugins":{"%s":true}}\n' "$ATL" > "$PRIM/.claude/settings.json"
printf '{"enabledPlugins":{"%s":true}}\n' "$ATL" > "$T/plain/.claude/settings.json"
G=(git -C "$PRIM" -c user.email=t@t -c user.name=t -c commit.gpgsign=false -c core.hooksPath=/dev/null)
"${G[@]}" init -q -b main && "${G[@]}" add .claude/settings.json && "${G[@]}" commit -q -m base \
    && "${G[@]}" worktree add -q "$T/wt-tracked" -b wt-tracked >/dev/null 2>&1 || exit 2
cat > "$T/list4.json" <<EOF
[
 {"id":"$ATL","scope":"user","enabled":false},
 {"id":"$ATL","scope":"project","enabled":true,"projectPath":"$PRIM"},
 {"id":"$ATL","scope":"local","enabled":true,"projectPath":"$T/wt-tracked"},
 {"id":"$ATL","scope":"project","enabled":true,"projectPath":"$T/plain"},
 {"id":"$ATL","scope":"project","enabled":true,"projectPath":"$T/gone/z"}
]
EOF
cat > "$T/ip4.json" <<EOF
{"version":2,"plugins":{"$ATL":[
 {"scope":"user","installPath":"$T/cache/atl"},
 {"scope":"project","projectPath":"$PRIM","installPath":"$T/cache/atl"},
 {"scope":"local","projectPath":"$T/wt-tracked","installPath":"$T/cache/atl"},
 {"scope":"project","projectPath":"$T/plain","installPath":"$T/cache/atl"},
 {"scope":"project","projectPath":"$T/gone/z","installPath":"$T/cache/atl"}]}}
EOF
prim_sum="$(cksum < "$PRIM/.claude/settings.json")"; wt_sum="$(cksum < "$T/wt-tracked/.claude/settings.json")"
: > "$T/log"
out="$(HIMMEL_CLAUDE_BIN="$T/claude-dirty" STUB_LIST="$T/list4.json" HIMMEL_INSTALLED_PLUGINS_JSON="$T/ip4.json" bash "$DEDUPE" 2>&1)"; rc=$?
NAME="tracked-settings dry run names the primary checkout and the tracked worktree as edited in the file, not uninstalled"
if [ "$rc" -eq 0 ] && [[ "$out" == *"would remove (primary checkout)  project $PRIM"* && "$out" == *"would remove (tracked settings)  local   $T/wt-tracked"* \
   && "$out" == *"would remove  project $T/plain"* ]]; then _pass "$NAME"; else _fail "$NAME" "rc=$rc out=[$out]"; fi

out="$(HIMMEL_CLAUDE_BIN="$T/claude-dirty" STUB_LIST="$T/list4.json" HIMMEL_INSTALLED_PLUGINS_JSON="$T/ip4.json" bash "$DEDUPE" --apply 2>&1)"; rc=$?
NAME="--apply leaves the primary checkout's settings file and a tracked worktree's byte-identical"
if [ "$rc" -eq 0 ] && [ "$(cksum < "$PRIM/.claude/settings.json")" = "$prim_sum" ] && [ "$(cksum < "$T/wt-tracked/.claude/settings.json")" = "$wt_sum" ]; then _pass "$NAME"; else _fail "$NAME" "rc=$rc primary=[$(cat "$PRIM/.claude/settings.json")] out=[$out]"; fi

NAME="--apply runs the CLI uninstall only for the path whose settings file git does not track"
if [ "$(cat "$T/log")" = "$T/plain|plugin uninstall $ATL --scope project --keep-data" ]; then _pass "$NAME"; else _fail "$NAME" "log=[$(cat "$T/log")]"; fi

NAME="--apply drops the primary, tracked-worktree and gone entries from the file and keeps the user entry"
if [ "$(jq --arg id "$ATL" '[.plugins[$id][] | .projectPath // "user"] | sort | join(",")' "$T/ip4.json")" = "\"$T/plain,user\"" ]; then _pass "$NAME"; else _fail "$NAME" "file=[$(cat "$T/ip4.json")] out=[$out]"; fi

mkdir -p "$T/nogit"
"${G[@]}" worktree add -q "$T/wt-localtracked" -b wt-localtracked >/dev/null 2>&1 || exit 2
git -C "$T/wt-localtracked" rm -q --cached -- .claude/settings.json && printf '{}\n' > "$T/wt-localtracked/.claude/settings.local.json" \
    && git -C "$T/wt-localtracked" add -f .claude/settings.local.json || exit 2
mkdir -p "$T/gitfail"; printf '#!/usr/bin/env bash\nexit 128\n' > "$T/gitfail/git"; chmod +x "$T/gitfail/git"
cat > "$T/list5.json" <<EOF
[
 {"id":"$ATL","scope":"local","enabled":true,"projectPath":"$T/wt-localtracked"},
 {"id":"$ATL","scope":"local","enabled":true,"projectPath":"$T/wt-tracked"},
 {"id":"$ATL","scope":"local","enabled":true,"projectPath":"$T/wt-tracked/sub"},
 {"id":"$ATL","scope":"local","enabled":true,"projectPath":"$T/nogit"},
 {"id":"$ATL","scope":"local","enabled":true,"projectPath":"$T/sublink"}
]
EOF
mkdir -p "$T/wt-tracked/sub"; ln -s "$T/wt-tracked/sub" "$T/sublink" || exit 2
printf '{"version":2,"plugins":{"%s":[]}}\n' "$ATL" > "$T/ip5.json"
out="$(PATH="$T/gitfail:$PATH" STUB_LIST="$T/list5.json" HIMMEL_INSTALLED_PLUGINS_JSON="$T/ip5.json" bash "$DEDUPE" 2>&1)"; rc=$?
NAME="a git that cannot read a linked worktree or a folder inside a checkout fails closed (file edit), a folder with no .git still goes to the CLI"
if [ "$rc" -eq 0 ] && [[ "$out" == *"would remove (git unreadable)  local   $T/wt-localtracked"* && "$out" == *"would remove (git unreadable)  local   $T/wt-tracked"$'\n'* \
   && "$out" == *"would remove (git unreadable)  local   $T/wt-tracked/sub"* && "$out" == *"would remove (git unreadable)  local   $T/sublink"* \
   && "$out" == *"would remove  local   $T/nogit"* ]]; then _pass "$NAME"; else _fail "$NAME" "rc=$rc out=[$out]"; fi
: > "$T/log"
out="$(PATH="$T/gitfail:$PATH" STUB_LIST="$T/list5.json" HIMMEL_INSTALLED_PLUGINS_JSON="$T/ip5.json" bash "$DEDUPE" --apply 2>&1)"; rc=$?
NAME="--apply with a git that cannot be read runs the CLI uninstall only for the folder with no .git"
if [ "$rc" -eq 0 ] && [ "$(cat "$T/log")" = "$T/nogit|plugin uninstall $ATL --scope local --keep-data" ]; then _pass "$NAME"; else _fail "$NAME" "rc=$rc log=[$(cat "$T/log")] out=[$out]"; fi
out="$(STUB_LIST="$T/list5.json" HIMMEL_INSTALLED_PLUGINS_JSON="$T/ip5.json" bash "$DEDUPE" 2>&1)"; rc=$?
NAME="a worktree whose local settings file is tracked is edited in the file, not uninstalled"
if [ "$rc" -eq 0 ] && [[ "$out" == *"would remove (tracked settings)  local   $T/wt-localtracked"* ]]; then _pass "$NAME"; else _fail "$NAME" "rc=$rc out=[$out]"; fi
: > "$T/log"
out="$(STUB_LIST="$T/list5.json" HIMMEL_INSTALLED_PLUGINS_JSON="$T/ip5.json" bash "$DEDUPE" --apply 2>&1)"; rc=$?
NAME="--apply never runs the CLI uninstall for the worktree whose local settings file is tracked"
if [ "$rc" -eq 0 ] && [[ "$(cat "$T/log")" != *"$T/wt-localtracked"* ]] && [[ "$(cat "$T/log")" == *"$T/nogit|"* ]]; then _pass "$NAME"; else _fail "$NAME" "rc=$rc log=[$(cat "$T/log")] out=[$out]"; fi

cat > "$T/ip6.json" <<EOF
{"version":2,"plugins":{
 "a@himmel":[
  {"scope":"user","installPath":"$T/cache/a"},
  {"scope":"project","projectPath":"$T/wt-a","installPath":"$T/cache/a"},
  {"scope":"project","projectPath":"$PRIM","installPath":"$T/cache/a"},
  {"scope":"project","projectPath":"$T/gone/1","installPath":"$T/cache/a"},
  {"scope":"local","projectPath":"$T/gone/2","installPath":"$T/cache/a"}],
 "b@himmel":[
  {"scope":"user","installPath":"$T/cache/b"},
  {"scope":"project","projectPath":"$T/wt-b","installPath":"$T/cache/b"},
  {"scope":"project","projectPath":"$T/gone/1","installPath":"$T/cache/b"},
  {"scope":"project","projectPath":"rel/dir","installPath":"$T/cache/b"}]}}
EOF
sum6="$(cksum < "$T/ip6.json")"; prim_sum6="$(cksum < "$PRIM/.claude/settings.json")"
: > "$T/log"
out="$(HIMMEL_CLAUDE_BIN="$T/no-such-claude" HIMMEL_INSTALLED_PLUGINS_JSON="$T/ip6.json" bash "$DEDUPE" --prune-gone --list-file "$T/gone.list" 2>&1)"; rc=$?
NAME="--prune-gone dry run counts the gone entries per plugin, needs no claude, and changes nothing"
if [ "$rc" -eq 0 ] && [[ "$out" == *"a@himmel"*"gone 2 of 4"* && "$out" == *"b@himmel"*"gone 1 of 3"* && "$out" == *"dry-run"* ]] \
   && [ "$(cksum < "$T/ip6.json")" = "$sum6" ] && ! ls "$T"/ip6.json.bak-* >/dev/null 2>&1; then _pass "$NAME"; else _fail "$NAME" "rc=$rc out=[$out]"; fi

NAME="--prune-gone --list-file writes one line per gone entry and none for a live path or the primary checkout"
if [ "$(wc -l < "$T/gone.list" | tr -d ' ')" = 3 ] && grep -qF "$T/gone/2" "$T/gone.list" \
   && ! grep -qF "$T/wt-a" "$T/gone.list" && ! grep -qF "$T/wt-b" "$T/gone.list" && ! grep -qF "$PRIM" "$T/gone.list"; then _pass "$NAME"; else _fail "$NAME" "list=[$(cat "$T/gone.list" 2>&1)]"; fi

out="$(HIMMEL_CLAUDE_BIN="$T/claude-dirty" STUB_LOG="$T/log" HIMMEL_INSTALLED_PLUGINS_JSON="$T/ip6.json" bash "$DEDUPE" --prune-gone --apply 2>&1)"; rc=$?
NAME="--prune-gone --apply drops every gone entry and keeps the user, live-path and primary-checkout entries"
if [ "$rc" -eq 0 ] \
   && [ "$(jq -r '[.plugins[][] | .projectPath // "user"] | map(sub("^'"$T"'/"; "")) | sort | join(",")' "$T/ip6.json")" = "primary,rel/dir,user,user,wt-a,wt-b" ] \
   ; then _pass "$NAME"; else _fail "$NAME" "rc=$rc out=[$out] file=[$(cat "$T/ip6.json")]"; fi

NAME="--prune-gone --apply leaves a byte-identical backup, never calls the claude CLI and leaves the primary's settings byte-identical"
baks=("$T"/ip6.json.bak-*)
if [ "${#baks[@]}" = 1 ] && [ "$(cksum < "${baks[0]}")" = "$sum6" ] && [ ! -s "$T/log" ] \
   && [ "$(cksum < "$PRIM/.claude/settings.json")" = "$prim_sum6" ]; then _pass "$NAME"; else _fail "$NAME" "baks=[${baks[*]}] log=[$(cat "$T/log")]"; fi

out="$(HIMMEL_INSTALLED_PLUGINS_JSON="$T/ip6.json" bash "$DEDUPE" --prune-gone --apply 2>&1)"; rc=$?
NAME="a second --prune-gone --apply finds nothing and writes no second backup"
baks=("$T"/ip6.json.bak-*)
if [ "$rc" -eq 0 ] && [[ "$out" == *"nothing to prune"* ]] && [ "${#baks[@]}" = 1 ]; then _pass "$NAME"; else _fail "$NAME" "rc=$rc out=[$out] baks=${#baks[@]}"; fi

NAME="--prune-gone with a plugin id, or with no plugin record file, is refused or a no-op, never a write"
out1="$(bash "$DEDUPE" --prune-gone --plugin a@himmel 2>&1)"; rc1=$?
out2="$(HIMMEL_INSTALLED_PLUGINS_JSON="$T/absent/ip.json" bash "$DEDUPE" --prune-gone --apply 2>&1)"; rc2=$?
if [ "$rc1" -eq 2 ] && [ "$rc2" -eq 0 ] && [ ! -e "$T/absent" ]; then _pass "$NAME"; else _fail "$NAME" "rc1=$rc1 [$out1] rc2=$rc2 [$out2]"; fi

cp "$T/ip6.json" "$T/ip6b.json"; sumb="$(cksum < "$T/ip6b.json")"
ln -s "$T/ip6b.json" "$T/ip6b.link"
out1="$(HIMMEL_INSTALLED_PLUGINS_JSON="$T/ip6b.json" bash "$DEDUPE" --prune-gone --list-file "$T/ip6b.json" 2>&1)"; rc1=$?
out2="$(HIMMEL_INSTALLED_PLUGINS_JSON="$T/ip6b.json" bash "$DEDUPE" --prune-gone --list-file "$T/ip6b.link" 2>&1)"; rc2=$?
NAME="--prune-gone refuses a --list-file that is the plugin record itself or a link to it, and leaves the record intact"
if [ "$rc1" -eq 2 ] && [ "$rc2" -eq 2 ] && [ "$(cksum < "$T/ip6b.json")" = "$sumb" ]; then _pass "$NAME"; else _fail "$NAME" "rc1=$rc1 [$out1] rc2=$rc2 [$out2]"; fi

jq -n --arg t "$T" '{version:2,plugins:{"big@himmel":([range(3000) | {scope:"project",projectPath:($t+"/gone7/"+(.|tostring)+"/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"),installPath:"x"}] + [{scope:"user",installPath:"x"}])}}' > "$T/ip7.json"
out="$(HIMMEL_INSTALLED_PLUGINS_JSON="$T/ip7.json" bash "$DEDUPE" --prune-gone --apply 2>&1)"; rc=$?
NAME="--prune-gone --apply prunes 3000 gone entries in one run (the deletion list is larger than one argument can be)"
if [ "$rc" -eq 0 ] && [ "$(jq '.plugins["big@himmel"] | length' "$T/ip7.json")" = 1 ]; then _pass "$NAME"; else _fail "$NAME" "rc=$rc out=[${out:0:300}]"; fi

REALJQ="$(command -v jq)"
# shellcheck disable=SC2016
mkdir -p "$T/jqfail" && printf '#!/usr/bin/env bash\nfor a in "$@"; do [ "$a" != "-R" ] || exit 5; done\nexec "%s" "$@"\n' "$REALJQ" > "$T/jqfail/jq" && chmod +x "$T/jqfail/jq" || exit 2
jq -n --arg p "$T/gone/c9" '{version:2,plugins:{"c@himmel":[{scope:"project",projectPath:$p,installPath:"x"}]}}' > "$T/ip9.json"; sum9="$(cksum < "$T/ip9.json")"
out="$(PATH="$T/jqfail:$PATH" HIMMEL_INSTALLED_PLUGINS_JSON="$T/ip9.json" bash "$DEDUPE" --prune-gone --apply 2>&1)"; rc=$?
NAME="--prune-gone --apply stops with exit 1 and no write when the deletion list cannot be built"
if [ "$rc" -eq 1 ] && [ "$(cksum < "$T/ip9.json")" = "$sum9" ] && [[ "$out" != *"applied:"* ]] && ! ls "$T"/ip9.json.bak-* >/dev/null 2>&1; then _pass "$NAME"; else _fail "$NAME" "rc=$rc out=[$out]"; fi

REALCKSUM="$(command -v cksum)"
# shellcheck disable=SC2016
mkdir -p "$T/cksumshim" && printf '#!/usr/bin/env bash\nn=0; [ ! -f "%s/n" ] || n="$(cat "%s/n")"\necho $((n + 1)) > "%s/n"\nif [ "$n" -ge 1 ]; then echo "1 1"; else exec "%s" "$@"; fi\n' "$T/cksumshim" "$T/cksumshim" "$T/cksumshim" "$REALCKSUM" > "$T/cksumshim/cksum" && chmod +x "$T/cksumshim/cksum" || exit 2
jq -n --arg p "$T/gone/c10" '{version:2,plugins:{"d@himmel":[{scope:"project",projectPath:$p,installPath:"x"}]}}' > "$T/ip10.json"; sum10="$(cksum < "$T/ip10.json")"
out="$(PATH="$T/cksumshim:$PATH" HIMMEL_INSTALLED_PLUGINS_JSON="$T/ip10.json" bash "$DEDUPE" --prune-gone --apply 2>&1)"; rc=$?
NAME="--prune-gone --apply exits 1 and leaves the record unchanged when it changed between the scan and the write"
if [ "$rc" -eq 1 ] && [ "$(cksum < "$T/ip10.json")" = "$sum10" ] && [[ "$out" == *"may have changed while it was read"* && "$out" != *"applied:"* ]]; then _pass "$NAME"; else _fail "$NAME" "rc=$rc out=[$out]"; fi

mkdir -p "$T/bs\\live" || exit 2
jq -n --arg live "$T/bs\\live" --arg gone "$T/bs\\gone" '{version:2,plugins:{"bs@himmel":[{scope:"project",projectPath:$live,installPath:"x"},{scope:"project",projectPath:$gone,installPath:"x"}]}}' > "$T/ip8.json"
out="$(HIMMEL_INSTALLED_PLUGINS_JSON="$T/ip8.json" bash "$DEDUPE" --prune-gone 2>&1)"
NAME="a project path holding a backslash is read as written: the live one is kept, only the gone one is counted"
if [[ "$out" == *"gone 1 of 2"* ]]; then _pass "$NAME"; else _fail "$NAME" "out=[$out]"; fi
HIMMEL_INSTALLED_PLUGINS_JSON="$T/ip8.json" bash "$DEDUPE" --prune-gone --apply >/dev/null 2>&1; rc8=$?
NAME="--prune-gone --apply removes the gone backslash path, keeps the live one and exits 0"
if [ "$rc8" -eq 0 ] && [ "$(jq -r '[.plugins["bs@himmel"][].projectPath] | join(",")' "$T/ip8.json")" = "$T/bs\\live" ]; then _pass "$NAME"; else _fail "$NAME" "file=[$(cat "$T/ip8.json")]"; fi

PRIMW="$T/primw"; mkdir -p "$PRIMW/.git/worktrees/wt-1" "$PRIMW/.git/worktrees/wt-2" "$T/wts/wt-1" "$T/wts/wt-2" "$T/plainproj" "$T/lonely/.git/worktrees/x" "$T/wts/lone" "$T/wts/rel" "$T/wts/subm" "$T/wts/bare" "$T/wts/vend" "$PRIMW/.git/modules/worktrees/vendor" "$T/bare.git/worktrees/x" || exit 2
printf '%s\n' "$T/wts/wt-1/.git" > "$PRIMW/.git/worktrees/wt-1/gitdir"
printf '%s\n' "$T/wts/wt-2/.git" > "$PRIMW/.git/worktrees/wt-2/gitdir"
printf '%s\n' "$T/wts/lone/.git" > "$T/lonely/.git/worktrees/x/gitdir"
printf '%s\n' "$T/wts/bare/.git" > "$T/bare.git/worktrees/x/gitdir"
printf 'gitdir: %s\n' "$PRIMW/.git/modules/worktrees/vendor" > "$T/wts/vend/.git"
mkdir -p "$T/sepgit/work" "$T/sepgit/admin" || exit 2
printf 'gitdir: ../admin\n' > "$T/sepgit/work/.git"
printf '%s\n' "$T/sepgit/work/.git" > "$T/sepgit/admin/gitdir"
printf '../..\n' > "$T/sepgit/admin/commondir"
mkdir -p "$T/sepgit/worktrees" "$T/sepgit/aliaswork" || exit 2
ln -s "$T/sepgit/admin" "$T/sepgit/worktrees/alias" || exit 2
printf 'gitdir: %s\n' "$T/sepgit/worktrees/alias" > "$T/sepgit/aliaswork/.git"
for d in "$PRIMW/.git/worktrees/wt-1" "$PRIMW/.git/worktrees/wt-2" "$T/lonely/.git/worktrees/x" "$T/bare.git/worktrees/x"; do printf '../..\n' > "$d/commondir"; done
mkdir -p "$PRIMW/.git/worktrees/rel" "$PRIMW/.git/worktrees/mism" "$T/wts/copy" "$T/wts/mism" "$T/wts/symg" "$T/elsewhere" || exit 2
printf '../../../../wts/rel/.git\n' > "$PRIMW/.git/worktrees/rel/gitdir"
printf '%s\n' "$T/elsewhere/.git" > "$PRIMW/.git/worktrees/mism/gitdir"
for d in "$PRIMW/.git/worktrees/rel" "$PRIMW/.git/worktrees/mism"; do printf '../..\n' > "$d/commondir"; done
printf 'gitdir: ../../primw/.git/worktrees/rel\n' > "$T/wts/rel/.git"
printf 'gitdir: %s\n' "$PRIMW/.git/worktrees/wt-1" > "$T/wts/copy/.git"
printf 'gitdir: %s\n' "$PRIMW/.git/worktrees/mism" > "$T/wts/mism/.git"
printf 'gitdir: %s\n' "$PRIMW/.git/worktrees/wt-1" > "$T/wts/wt-1/.git"
ln -s "$T/wts/wt-1/.git" "$T/wts/symg/.git" || exit 2
mkdir -p "$PRIMW/.git/worktrees/garb" "$T/wts/garb" || exit 2
printf '%s\n' "$T/wts/garb/.git" > "$PRIMW/.git/worktrees/garb/gitdir"
printf '../..\n' > "$PRIMW/.git/worktrees/garb/commondir"
printf 'not a gitfile line\ngitdir: %s\n' "$PRIMW/.git/worktrees/garb" > "$T/wts/garb/.git"
mkdir -p "$PRIMW/.git/worktrees/nul" "$T/wts/nul" || exit 2
printf '%s\n' "$T/wts/nul/.git" > "$PRIMW/.git/worktrees/nul/gitdir"
printf '../..\n' > "$PRIMW/.git/worktrees/nul/commondir"
printf 'gitdi\0r: %s\n' "$PRIMW/.git/worktrees/nul" > "$T/wts/nul/.git" 2>/dev/null
printf 'gitdir: %s\n' "$PRIMW/.git/worktrees/wt-1/modules/sub" > "$T/wts/subm/.git"
printf 'gitdir: %s\n' "$T/bare.git/worktrees/x" > "$T/wts/bare/.git"
printf 'gitdir: %s\n' "$PRIMW/.git/worktrees/wt-1" > "$T/wts/wt-1/.git"
printf 'gitdir: %s\n' "$PRIMW/.git/worktrees/wt-2" > "$T/wts/wt-2/.git"
printf 'gitdir: %s\n' "$T/lonely/.git/worktrees/x" > "$T/wts/lone/.git"
jq -n --arg w1 "$T/wts/wt-1" --arg w2 "$T/wts/wt-2" --arg lone "$T/wts/lone" --arg prim "$PRIMW" --arg plain "$T/plainproj" --arg gone "$T/gone/w" --arg rel "$T/wts/rel" --arg subm "$T/wts/subm" --arg bare "$T/wts/bare" --arg vend "$T/wts/vend" --arg sep "$T/sepgit/work" --arg alias "$T/sepgit/aliaswork" --arg copy "$T/wts/copy" --arg mism "$T/wts/mism" --arg symg "$T/wts/symg" --arg garb "$T/wts/garb" --arg nul "$T/wts/nul" '{version:2,plugins:{
  "a@himmel":[{scope:"user",installPath:"x"},{scope:"project",projectPath:$prim,installPath:"x"},{scope:"project",projectPath:$w1,installPath:"x"},{scope:"project",projectPath:$w2,installPath:"x"},{scope:"project",projectPath:$plain,installPath:"x"},{scope:"project",projectPath:$gone,installPath:"x"},{scope:"project",projectPath:$rel,installPath:"x"},{scope:"project",projectPath:$subm,installPath:"x"},{scope:"project",projectPath:$bare,installPath:"x"},{scope:"project",projectPath:$vend,installPath:"x"},{scope:"project",projectPath:$sep,installPath:"x"},{scope:"project",projectPath:$alias,installPath:"x"},{scope:"project",projectPath:$copy,installPath:"x"},{scope:"project",projectPath:$mism,installPath:"x"},{scope:"project",projectPath:$symg,installPath:"x"},{scope:"project",projectPath:$garb,installPath:"x"},{scope:"project",projectPath:$nul,installPath:"x"}],
  "b@himmel":[{scope:"project",projectPath:$w1,installPath:"x"},{scope:"project",projectPath:$lone,installPath:"x"}],
  "c@himmel":[{scope:"project",projectPath:$prim,installPath:"x"},{scope:"project",projectPath:$w2,installPath:"x"}],
  "d@himmel":[{scope:"local",projectPath:$prim,installPath:"x"},{scope:"project",projectPath:$w1,installPath:"x"}]}}' > "$T/ipw.json"
sumw="$(cksum < "$T/ipw.json")"
gitfile_sum="$(cksum < "$T/wts/wt-1/.git")"
out="$(HIMMEL_CLAUDE_BIN="$T/no-such-claude" HIMMEL_INSTALLED_PLUGINS_JSON="$T/ipw.json" bash "$DEDUPE" --prune-worktrees --list-file "$T/wk.list" 2>&1)"; rc=$?
NAME="--prune-worktrees dry run counts a user-covered worktree entry and a gone path, leaves the file alone"
if [ "$rc" -eq 0 ] && [[ "$out" == *"a@himmel"*"prunable 5 of 16"* && "$out" != *"c@himmel"* && "$out" != *"d@himmel"* && "$out" == *"redundant-worktree"* ]] && [ "$(cksum < "$T/ipw.json")" = "$sumw" ]; then _pass "$NAME"; else _fail "$NAME" "rc=$rc out=[$out]"; fi
NAME="--prune-worktrees --list-file marks each line gone or linked-worktree in its fourth field"
if [ "$(cut -f4 "$T/wk.list" | sort -u | tr '\n' ' ')" = "gone linked-worktree " ]; then _pass "$NAME"; else _fail "$NAME" "list=[$(cat "$T/wk.list")]"; fi


out="$(HIMMEL_INSTALLED_PLUGINS_JSON="$T/ipw.json" bash "$DEDUPE" --prune-gone 2>&1)"
NAME="plain --prune-gone still counts only the gone path, not the live worktree entries"
if [[ "$out" == *"a@himmel"*"gone 1 of 16"* ]]; then _pass "$NAME"; else _fail "$NAME" "out=[$out]"; fi

out="$(HIMMEL_INSTALLED_PLUGINS_JSON="$T/ipw.json" bash "$DEDUPE" --prune-worktrees --apply 2>&1)"; rc=$?
NAME="--prune-worktrees --apply drops linked-worktree and gone entries, keeps user, primary, plain-project, submodule and every worktree entry of a plugin with no user-scope install"
if [ "$rc" -eq 0 ] \
   && [ "$(jq -r '[.plugins["a@himmel"][] | .projectPath // "user"] | map(sub("^'"$T"'/"; "")) | sort | join(",")' "$T/ipw.json")" = "plainproj,primw,sepgit/aliaswork,sepgit/work,user,wts/copy,wts/garb,wts/mism,wts/nul,wts/subm,wts/symg,wts/vend" ] \
   && [ "$(jq -r '[.plugins["b@himmel"][] | .projectPath] | map(sub("^'"$T"'/"; "")) | sort | join(",")' "$T/ipw.json")" = "wts/lone,wts/wt-1" ] \
   && [ "$(jq -r '[.plugins["c@himmel"][] | .projectPath] | map(sub("^'"$T"'/"; "")) | sort | join(",")' "$T/ipw.json")" = "primw,wts/wt-2" ] \
   && [ "$(jq -r '[.plugins["d@himmel"][] | .projectPath] | map(sub("^'"$T"'/"; "")) | sort | join(",")' "$T/ipw.json")" = "primw,wts/wt-1" ]; then _pass "$NAME"; else _fail "$NAME" "rc=$rc out=[$out] file=[$(cat "$T/ipw.json")]"; fi

NAME="--prune-worktrees --apply leaves a backup, never touches a worktree's .git file, and a rerun finds nothing"
baksw=("$T"/ipw.json.bak-*)
out="$(HIMMEL_INSTALLED_PLUGINS_JSON="$T/ipw.json" bash "$DEDUPE" --prune-worktrees --apply 2>&1)"; rc=$?
if [ "${#baksw[@]}" = 1 ] && [ "$(cksum < "${baksw[0]}")" = "$sumw" ] && [ "$(cksum < "$T/wts/wt-1/.git")" = "$gitfile_sum" ] && [ "$rc" -eq 0 ] && [[ "$out" == *"nothing to prune"* ]]; then _pass "$NAME"; else _fail "$NAME" "baks=${#baksw[@]} rc=$rc out=[$out]"; fi

NAME="--prune-worktrees with a plugin id is refused"
bash "$DEDUPE" --prune-worktrees --plugin a@himmel >/dev/null 2>&1; rc=$?
if [ "$rc" -eq 2 ]; then _pass "$NAME"; else _fail "$NAME" "rc=$rc"; fi

cat > "$T/claude-fail" <<'EOF2'
#!/usr/bin/env bash
case "$1 $2" in
    "plugin list") [ "$3" = "--json" ] || exit 2; cat "$STUB_LIST" ;;
    "plugin uninstall") exit 1 ;;
esac
EOF2
chmod +x "$T/claude-fail"
out="$(HIMMEL_CLAUDE_BIN="$T/claude-fail" bash "$DEDUPE" --apply 2>&1)"; rc=$?
NAME="--apply exits 1 when an uninstall on an existing projectPath fails"
if [ "$rc" -eq 1 ] && [[ "$out" == *"FAIL  local"* && "$out" == *"failed 2, stale 1"* ]]; then _pass "$NAME"; else _fail "$NAME" "rc=$rc out=[$out]"; fi

NAME="an unknown argument is refused"
if ! bash "$DEDUPE" --nope >/dev/null 2>&1; then _pass "$NAME"; else _fail "$NAME" "rc=0"; fi

cat > "$T/ipo.json" <<EOF
{"version":2,"plugins":{
 "keep@himmel":[{"scope":"user","installPath":"x"},{"scope":"project","projectPath":"$T/gone/o1","installPath":"x"}],
 "lone@himmel":[{"scope":"project","projectPath":"$T/gone/o2","installPath":"x"}],
 "empty@himmel":[],
 "other@elsewhere":[{"scope":"project","projectPath":"$T/gone/o3","installPath":"x"}],
 "none@elsewhere":[]}}
EOF
NAME="--marketplace himmel limits the prune to @himmel keys (dry run counts only them)"
out="$(HIMMEL_INSTALLED_PLUGINS_JSON="$T/ipo.json" bash "$DEDUPE" --prune-gone --marketplace himmel --list-file "$T/o.list" 2>&1)"; rc=$?
if [ "$rc" -eq 0 ] && [ "$(wc -l < "$T/o.list" | tr -d ' ')" = 2 ] && ! grep -q 'other@elsewhere' "$T/o.list" && [[ "$out" == *"2 gone-path"* ]]; then _pass "$NAME"; else _fail "$NAME" "rc=$rc out=[$out] list=[$(cat "$T/o.list" 2>&1)]"; fi

NAME="--list-file lines carry the kind as a fourth field (gone)"
if [ "$(cut -f4 "$T/o.list" | sort -u)" = "gone" ]; then _pass "$NAME"; else _fail "$NAME" "list=[$(cat "$T/o.list")]"; fi

NAME="--marketplace without a prune mode is refused"
bash "$DEDUPE" --marketplace himmel >/dev/null 2>&1; rc=$?
if [ "$rc" -eq 2 ]; then _pass "$NAME"; else _fail "$NAME" "rc=$rc"; fi

NAME="--marketplace himmel --apply leaves other@elsewhere, drops a key it emptied and keeps an already-empty key"
out="$(HIMMEL_INSTALLED_PLUGINS_JSON="$T/ipo.json" bash "$DEDUPE" --prune-gone --marketplace himmel --apply 2>&1)"; rc=$?
if [ "$rc" -eq 0 ] \
   && [ "$(jq -c '.plugins["other@elsewhere"] | length' "$T/ipo.json")" = 1 ] \
   && [ "$(jq -c '.plugins | has("lone@himmel")' "$T/ipo.json")" = false ] \
   && [ "$(jq -c '.plugins["empty@himmel"]' "$T/ipo.json")" = "[]" ] \
   && [ "$(jq -c '.plugins["none@elsewhere"]' "$T/ipo.json")" = "[]" ] \
   && [ "$(jq -c '.plugins["keep@himmel"] | length' "$T/ipo.json")" = 1 ]; then _pass "$NAME"; else _fail "$NAME" "rc=$rc out=[$out] file=[$(cat "$T/ipo.json")]"; fi

NAME="an apply keeps the newest 10 helper-format backups and deletes the older ones"
mkdir -p "$T/bk"
for i in $(seq 1 12); do
    f="$(printf '%s/bk/ip.json.bak-20260101-0000%02d-%d' "$T" "$i" "$i")"
    printf 'old %s\n' "$i" > "$f"
done
printf 'keepme\n' > "$T/bk/ip.json.bak-notmine"
printf '%s\n' "{\"version\":2,\"plugins\":{\"z@himmel\":[{\"scope\":\"user\",\"installPath\":\"x\"},{\"scope\":\"project\",\"projectPath\":\"$T/gone/q1\",\"installPath\":\"x\"}]}}" > "$T/bk/ip.json"
out="$(HIMMEL_INSTALLED_PLUGINS_JSON="$T/bk/ip.json" bash "$DEDUPE" --prune-gone --marketplace himmel --apply 2>&1)"; rc=$?
nbak="$(find "$T/bk" -name 'ip.json.bak-[0-9]*-[0-9]*-*' | wc -l | tr -d ' ')"
if [ "$rc" -eq 0 ] && [ "$nbak" = 10 ] && [ ! -e "$T/bk/ip.json.bak-20260101-000001-1" ] && [ ! -e "$T/bk/ip.json.bak-20260101-000003-3" ] \
   && [ -e "$T/bk/ip.json.bak-20260101-000012-12" ] && [ -e "$T/bk/ip.json.bak-notmine" ]; then _pass "$NAME"; else _fail "$NAME" "rc=$rc nbak=$nbak out=[$out] ls=[$(ls "$T/bk")]"; fi

echo ""
printf 'Results: %d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
