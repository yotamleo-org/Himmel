#!/usr/bin/env bash
# evidence: resuming a linked worktree whose project-scope @himmel entry is behind the user-scope version prunes that entry, leaves every other entry alone, and an already-current worktree is a silent no-op
# not-shown: the SessionStart hook wiring, a real claude session picking up the pruned record, and the no-user-scope STALE report
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
. scripts/lib/prim.sh || { echo "setup: no prim.sh"; exit 2; }
helper="$PWD/scripts/setup/refresh-worktree-plugins.sh"
w="$(tmpdir)" || { echo "setup: no scratch directory"; exit 2; }
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/stale" "$w/current" || { echo "setup: no scratch directories"; exit 2; }
echo "gitdir: $w/none" > "$w/stale/.git"
echo "gitdir: $w/none" > "$w/current/.git"

export HIMMEL_INSTALLED_PLUGINS_JSON="$w/installed_plugins.json"
cat > "$HIMMEL_INSTALLED_PLUGINS_JSON" <<JSON
{"version":2,"plugins":{"himmel-ops@himmel":[
 {"scope":"user","version":"0.4.280"},
 {"scope":"project","version":"0.4.240","projectPath":"$w/stale"},
 {"scope":"project","version":"0.4.280","projectPath":"$w/current"}]}}
JSON
entries() { jq -r '.plugins["himmel-ops@himmel"][] | (.projectPath // "user") + " " + .version' "$HIMMEL_INSTALLED_PLUGINS_JSON" | sed "s|$w/||"; }

echo "record before"
entries | sed 's/^/  /'
echo "resume the current worktree"
cur="$(bash "$helper" --path "$w/current" 2>&1)"
echo "  output: [${cur}]"
echo "resume the stale worktree"
bash "$helper" --path "$w/stale" 2>&1 | sed "s|$w/||g" | sed 's/ (backup .*)$//' | sed 's/^/  /'
echo "record after"
entries | sed 's/^/  /'

[ -z "$cur" ] || fail "the current worktree printed output"
[ "$(entries | grep -c '^stale ')" = 0 ] || fail "the stale worktree entry is still recorded"
[ "$(entries | grep -c '^current 0.4.280')" = 1 ] || fail "the current worktree entry was touched"
[ "$(entries | grep -c '^user 0.4.280')" = 1 ] || fail "the user-scope entry was touched"
echo "EVIDENCE-CLAIM holds"
exit 0
