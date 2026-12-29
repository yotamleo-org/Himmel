#!/usr/bin/env bash
# evidence: starting a session in a linked worktree whose plugin record exists but cannot be read exits the refresh helper 1 with a diagnostic, leaves the record as it was, and the session reminder names that worktree's own path instead of --path .
# mutate: scripts/hooks/inject-worktree-nudge.sh::_wn_disp="'${_wn_root//$_sq/$_esc}'"
# not-shown: a real claude session printing the reminder, and a registry that is unreadable for a reason other than its mode bits
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_PREFIX GIT_IMPLICIT_WORK_TREE GIT_GRAFT_FILE GIT_REPLACE_REF_BASE GIT_SHALLOW_FILE GIT_CONFIG GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT
[ "$(id -u)" -ne 0 ] || { echo "setup: root reads any file, so a mode-000 record is still readable"; exit 2; }
. scripts/lib/prim.sh || { echo "setup: no prim.sh"; exit 2; }
hook="$PWD/scripts/hooks/inject-worktree-nudge.sh"
helper="$PWD/scripts/setup/refresh-worktree-plugins.sh"
w="$(tmpdir)" || { echo "setup: no scratch directory"; exit 2; }
trap 'chmod 600 "$w/installed_plugins.json" 2>/dev/null; rm -rf "$w"' EXIT
git init -q "$w/primary" || { echo "setup: no repo"; exit 2; }
git -C "$w/primary" -c user.name=evidence -c user.email=evidence commit -q --allow-empty -m init || { echo "setup: no commit"; exit 2; }
git -C "$w/primary" worktree add -q "$w/linked" -b linked || { echo "setup: no worktree"; exit 2; }
linked="$(cd "$w/linked" && pwd -P)" || { echo "setup: no linked"; exit 2; }

export HIMMEL_INSTALLED_PLUGINS_JSON="$w/installed_plugins.json"
cat > "$HIMMEL_INSTALLED_PLUGINS_JSON" <<JSON
{"version":2,"plugins":{"himmel-ops@himmel":[
 {"scope":"user","version":"0.4.280"},
 {"scope":"project","version":"0.4.240","projectPath":"$linked"}]}}
JSON
before="$(cksum < "$HIMMEL_INSTALLED_PLUGINS_JSON")"
chmod 000 "$HIMMEL_INSTALLED_PLUGINS_JSON"

echo "run the refresh helper on the linked worktree with the record unreadable"
err="$(bash "$helper" --path "$linked" 2>&1 >/dev/null)"; rc=$?
echo "  exit: $rc"
echo "  stderr: $(printf '%s' "$err" | sed "s|$w/||g")"
echo "start a session in the linked worktree"
out="$(env HIMMEL_WORKTREE_NUDGE=off CLAUDE_PROJECT_DIR="$linked" bash "$hook" </dev/null 2>&1)"
echo "$out" | sed "s|$w/||g" | sed 's/^/  /'

chmod 600 "$HIMMEL_INSTALLED_PLUGINS_JSON"
after="$(cksum < "$HIMMEL_INSTALLED_PLUGINS_JSON")"
baks=0
for b in "$w"/installed_plugins.json.bak-*; do [ -e "$b" ] && baks=$((baks + 1)); done

[ "$rc" = 1 ] || fail "the helper exited $rc, not 1"
case "$err" in *"cannot read"*) ;; *) fail "the helper printed no diagnostic" ;; esac
[ "$after" = "$before" ] || fail "the record changed"
[ "$baks" = 0 ] || fail "a backup was written"
case "$out" in *"could not refresh"*) ;; *) fail "the session printed no recovery reminder" ;; esac
case "$linked" in *[![:print:]]*|*"'"*|*"<"*|*">"*) echo "setup: scratch path has characters the reminder does not repeat"; exit 2 ;; esac
case "$out" in *"--path '$linked'"*) ;; *) fail "the reminder does not name the linked worktree path" ;; esac
case "$out" in *"--path ."*) fail "the reminder still says --path ." ;; esac
echo "EVIDENCE-CLAIM holds"
exit 0
