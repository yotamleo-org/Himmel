#!/usr/bin/env bash
# evidence: Uninstall removes the folders Himmel made once they are empty, and keeps a folder that holds a file of the user's.
# verify: fix
# mutate: scripts/uninstall.sh::  remove_own_file "$_htmp/locks/tmp-reap-cadence.lock"
# not-shown: the caches under the user's own settings folder, and the full run on a fresh machine (https://github.com/yotamleo-org/Himmel)
set -u

root="${EVIDENCE_REPO:-$(CDPATH='' cd "$(dirname "$0")/../../../.." && pwd)}"
# shellcheck disable=SC1091
. "$root/scripts/tests/testlib-adopt-sequences.sh" || { echo "setup: no fixture library"; exit 2; }

[ -e "$R/.git" ] || git -C "$R" init -q || { echo "setup: no git checkout"; exit 2; }
X="$TMP/ev"
mkdir "$X" || { echo "setup: no scratch directory"; exit 2; }
new_fixture "$X" || { echo "setup: no fixture"; exit 2; }
real_path=$PATH
fixture_env
unset XDG_STATE_HOME
p="$HOME/proj"
git -C "$p" add .claude/settings.json || { echo "setup: git add failed"; exit 2; }
git -C "$p" -c user.email=t -c user.name=t commit -q --no-verify -m settings || { echo "setup: git commit failed"; exit 2; }

( cd "$p" && bash "$R/scripts/adopt.sh" --profile core --scope project --target "$p" </dev/null ) > "$X/adopt.out" 2>&1 \
  || { echo "setup: the install failed"; exit 2; }
[ -d "$p/scripts/afk" ] || { echo "setup: the install made no project folder"; exit 2; }
mkdir -p "$HOME/himmel_tmp" || { echo "setup: mkdir failed"; exit 2; }
reaper_files() { find "$HOME" -type f \( -name 'tmp-reap-last.json' -o -name 'tmp-reap-cadence.lock' -o -name 'tmp-reap.go' -o -name 'tmp-reap.passes' \); }
mkdir "$X/account-standin" || { echo "setup: no stand-in account"; exit 2; }
printf '#!/bin/sh\necho "u:x:0:0::%s:/bin/sh"\n' "$HOME" > "$X/account-standin/getent" || { echo "setup: no stand-in account"; exit 2; }
chmod +x "$X/account-standin/getent" || { echo "setup: no stand-in account"; exit 2; }
export TMP_REAP_MACHINE_ID=test-machine
{ mkdir -p "$HOME/.himmel/state" && echo test-machine > "$HOME/.himmel/state/tmp-reap.go"; } || { echo "setup: no permission mark"; exit 2; }
{ PATH=$real_path mkdir -p "$X/no-tmp/mog-run.old" && PATH=$real_path touch -t 200001010000 "$X/no-tmp/mog-run.old"; } || { echo "setup: no old entry"; exit 2; }
HIMMEL_TMP_ROOT="$HOME/himmel_tmp" TMP_REAP_TMP_ROOT="$X/no-tmp" PATH="$X/account-standin:$real_path" TMP_REAP_SCOPE_REAPER=/bin/true bash "$R/scripts/luna/tmp-reap-cadence.sh" lock -- bash "$R/scripts/tmp-reap.sh" --apply --max-reap 1 > "$X/reap.out" 2>&1 \
  || { tail -n 3 "$X/reap.out"; echo "setup: the temp reaper failed"; exit 2; }
[ "$(reaper_files | wc -l)" -eq 4 ] || { echo "setup: the temp reaper did not leave its four files"; exit 2; }
printf 'mine\n' > "$p/scripts/hooks/mine.sh"
( cd "$p" && bash "$R/scripts/uninstall.sh" --yes --skip-tasks </dev/null ) > "$X/un.out" 2>&1
rc=$?
echo "uninstall exit $rc"

bad=0
gone() { if [ ! -e "$2" ]; then echo "removed: $1"; else echo "still there: $1"; bad=1; fi; }
gone "an empty project folder the install made" "$p/scripts/afk"
gone "the empty scratch folder" "$HOME/himmel_tmp"
if [ -z "$(reaper_files)" ]; then echo "removed: the temp reaper's files"; else echo "still there: a file of the temp reaper"; bad=1; fi
gone "the marker of the uncommitted install" "$p/.git/himmel-install-pending"
if [ -e "$p/scripts/hooks/mine.sh" ]; then echo "kept: the user's own file"; else echo "removed: the user's own file"; bad=1; fi
if grep -q 'uv cache clean' "$X/un.out"; then echo "named: the command that clears the shared uv cache"
else echo "not named: the command that clears the shared uv cache"; bad=1; fi

if [ "$rc" -ne 0 ] || [ "$bad" -ne 0 ]; then echo "EVIDENCE-CLAIM fails: uninstall left something of Himmel's, removed something of the user's, or failed"; exit 1; fi
echo "EVIDENCE-CLAIM holds"
