#!/usr/bin/env bash
# evidence: Uninstall removes the folders Himmel made once they are empty, and keeps a folder that holds a file of the user's.
# verify: fix
# mutate: scripts/uninstall.sh::        remove_if_empty "$_proj/$_rel"
# not-shown: the caches under the user's own settings folder, and the full run on a fresh machine (https://github.com/yotamleo-org/Himmel)
set -u

root="${EVIDENCE_REPO:-$(CDPATH='' cd "$(dirname "$0")/../../../.." && pwd)}"
# shellcheck disable=SC1091
. "$root/scripts/tests/testlib-adopt-sequences.sh" || { echo "setup: no fixture library"; exit 2; }

[ -e "$R/.git" ] || git -C "$R" init -q || { echo "setup: no git checkout"; exit 2; }
X="$TMP/ev"
mkdir "$X" || { echo "setup: no scratch directory"; exit 2; }
new_fixture "$X" || { echo "setup: no fixture"; exit 2; }
fixture_env
unset XDG_STATE_HOME
p="$HOME/proj"
git -C "$p" add .claude/settings.json || { echo "setup: git add failed"; exit 2; }
git -C "$p" -c user.email=t -c user.name=t commit -q --no-verify -m settings || { echo "setup: git commit failed"; exit 2; }

( cd "$p" && bash "$R/scripts/adopt.sh" --profile core --scope project --target "$p" </dev/null ) > "$X/adopt.out" 2>&1 \
  || { echo "setup: the install failed"; exit 2; }
[ -d "$p/scripts/afk" ] || { echo "setup: the install made no project folder"; exit 2; }
mkdir -p "$HOME/himmel_tmp/locks" "$HOME/.himmel/state" || { echo "setup: mkdir failed"; exit 2; }
: > "$HOME/.himmel/tmp-reap.log"
: > "$HOME/.himmel/state/tmp-reap-last.json"
: > "$HOME/himmel_tmp/locks/tmp-reap-cadence.lock"
printf 'mine\n' > "$p/scripts/hooks/mine.sh"
( cd "$p" && bash "$R/scripts/uninstall.sh" --yes --skip-tasks </dev/null ) > "$X/un.out" 2>&1
rc=$?
echo "uninstall exit $rc"

bad=0
gone() { if [ ! -e "$2" ]; then echo "removed: $1"; else echo "still there: $1"; bad=1; fi; }
gone "an empty project folder the install made" "$p/scripts/afk"
gone "the empty scratch folder" "$HOME/himmel_tmp"
gone "the temp reaper's log" "$HOME/.himmel/tmp-reap.log"
gone "the temp reaper's last-run stamp" "$HOME/.himmel/state/tmp-reap-last.json"
gone "the marker of the uncommitted install" "$p/.git/himmel-install-pending"
if [ -e "$p/scripts/hooks/mine.sh" ]; then echo "kept: the user's own file"; else echo "removed: the user's own file"; bad=1; fi
if grep -q 'uv cache clean' "$X/un.out"; then echo "named: the command that clears the shared uv cache"
else echo "not named: the command that clears the shared uv cache"; bad=1; fi

if [ "$rc" -ne 0 ] || [ "$bad" -ne 0 ]; then echo "EVIDENCE-CLAIM fails: uninstall left something of Himmel's, removed something of the user's, or failed"; exit 1; fi
echo "EVIDENCE-CLAIM holds"
