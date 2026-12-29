#!/usr/bin/env bash
# evidence: starting a session in a linked worktree whose project-scope @himmel entry is behind the user-scope version prunes that entry through the SessionStart hook, with the worktree nudge off; the primary checkout and every other entry stay
# mutate: scripts/setup/refresh-worktree-plugins.sh::printf '%s\n' "$new_json" | atomic_write "$IPJSON" || return 1
# not-shown: a real claude session picking up the pruned record, the no-user-scope STALE report, and hook wiring in plugin hooks.json
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_PREFIX GIT_IMPLICIT_WORK_TREE GIT_GRAFT_FILE GIT_REPLACE_REF_BASE GIT_SHALLOW_FILE GIT_CONFIG GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT
. scripts/lib/prim.sh || { echo "setup: no prim.sh"; exit 2; }
hook="$PWD/scripts/hooks/inject-worktree-nudge.sh"
w="$(tmpdir)" || { echo "setup: no scratch directory"; exit 2; }
trap 'rm -rf "$w"' EXIT
git init -q "$w/primary" || { echo "setup: no repo"; exit 2; }
git -C "$w/primary" -c user.email=fixture -c user.name=FixtureUser commit -q --allow-empty -m init || { echo "setup: no commit"; exit 2; }
git -C "$w/primary" worktree add -q "$w/stale" -b stale || { echo "setup: no worktree"; exit 2; }
git -C "$w/primary" worktree add -q "$w/current" -b current || { echo "setup: no worktree"; exit 2; }
primary="$(cd "$w/primary" && pwd -P)" || { echo "setup: no primary"; exit 2; }
stale="$(cd "$w/stale" && pwd -P)" || { echo "setup: no stale"; exit 2; }
current="$(cd "$w/current" && pwd -P)" || { echo "setup: no current"; exit 2; }

export HIMMEL_INSTALLED_PLUGINS_JSON="$w/installed_plugins.json"
cat > "$HIMMEL_INSTALLED_PLUGINS_JSON" <<JSON
{"version":2,"plugins":{"himmel-ops@himmel":[
 {"scope":"user","version":"0.4.280"},
 {"scope":"project","version":"0.4.240","projectPath":"$stale"},
 {"scope":"project","version":"0.4.280","projectPath":"$current"},
 {"scope":"project","version":"0.4.240","projectPath":"$primary"}]}}
JSON
entries() { jq -r '.plugins["himmel-ops@himmel"][] | (.projectPath // "user") + " " + .version' "$HIMMEL_INSTALLED_PLUGINS_JSON" | sed "s|$w/||"; }
session() { env HIMMEL_WORKTREE_NUDGE=off CLAUDE_PROJECT_DIR="$1" bash "$hook" </dev/null 2>&1; }

echo "record before"
entries | sed 's/^/  /'
echo "start a session in the primary checkout"
pri="$(session "$primary")"
echo "  output: [${pri}]"
echo "start a session in the current worktree"
cur="$(session "$current")"
echo "  output: [${cur}]"
echo "start a session in the stale worktree"
session "$stale" | sed "s|$w/||g" | sed 's/ (backup .*)$//' | sed 's/^/  /'
echo "record after"
entries | sed 's/^/  /'

[ -z "$pri" ] || fail "the primary checkout session printed output"
[ -z "$cur" ] || fail "the current worktree session printed output"
[ "$(entries | grep -c '^stale ')" = 0 ] || fail "the stale worktree entry is still recorded"
[ "$(entries | grep -c '^primary 0.4.240')" = 1 ] || fail "the primary checkout entry was touched"
[ "$(entries | grep -c '^current 0.4.280')" = 1 ] || fail "the current worktree entry was touched"
[ "$(entries | grep -c '^user 0.4.280')" = 1 ] || fail "the user-scope entry was touched"
echo "EVIDENCE-CLAIM holds"
exit 0
