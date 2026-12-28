#!/usr/bin/env bash
# evidence: Uninstall removes the folders and caches Himmel made once they are empty, and keeps a folder that holds a file of the user's.
# verify: fix
# mutate: scripts/uninstall.sh::        remove_if_empty "$_proj/$_rel"
# not-shown: the full install, update and uninstall on a fresh machine, which needs a rented machine (https://github.com/yotamleo-org/Himmel)
set -u

root="${EVIDENCE_REPO:-$(CDPATH='' cd "$(dirname "$0")/../../../.." && pwd)}"
# shellcheck disable=SC1091
. "$root/scripts/tests/testlib-adopt-sequences.sh" || { echo "setup: no fixture library"; exit 2; }

X="$TMP/ev"
mkdir "$X" || { echo "setup: no scratch directory"; exit 2; }
new_fixture "$X" || { echo "setup: no fixture"; exit 2; }
git -C "$X/home/proj" add .claude/settings.json || { echo "setup: git add failed"; exit 2; }
git -C "$X/home/proj" -c user.email=t@t -c user.name=t commit -q --no-verify -m settings || { echo "setup: git commit failed"; exit 2; }
fixture_env
unset XDG_STATE_HOME

( cd "$X/home/proj" && bash "$R/scripts/adopt.sh" --profile core --scope project --target "$X/home/proj" </dev/null ) > "$X/adopt.out" 2>&1 \
  || { echo "setup: the install failed"; exit 2; }
[ -d "$X/home/proj/scripts/afk" ] || { echo "setup: the install made no project folder"; exit 2; }
mkdir -p "$HOME/.himmel/cache/agy-skills/pin" "$HOME/himmel_tmp" || { echo "setup: mkdir failed"; exit 2; }
: > "$HOME/.himmel/cache/agy-skills/pin/SKILL.md"
printf 'mine\n' > "$X/home/proj/scripts/hooks/mine.sh"
( cd "$X/home/proj" && env HIMMEL_UNINSTALL_REAL_HOME=1 bash "$R/scripts/uninstall.sh" --yes --skip-tasks </dev/null ) > "$X/un.out" 2>&1
rc=$?
echo "uninstall exit $rc"

bad=0
gone() { if [ ! -e "$2" ]; then echo "removed: $1"; else echo "still there: $1"; bad=1; fi; }
gone "an empty project folder the install made" "$X/home/proj/scripts/afk"
gone "the downloaded skill copies" "$HOME/.himmel/cache/agy-skills"
gone "the empty scratch folder" "$HOME/himmel_tmp"
gone "the marker of the uncommitted install" "$X/home/proj/.git/himmel-install-pending"
if [ -e "$X/home/proj/scripts/hooks/mine.sh" ]; then echo "kept: the user's own file"; else echo "removed: the user's own file"; bad=1; fi
if grep -q 'uv cache clean' "$X/un.out"; then echo "named: the command that clears the shared uv cache"
else echo "not named: the command that clears the shared uv cache"; bad=1; fi

if [ "$rc" -ne 0 ] || [ "$bad" -ne 0 ]; then echo "EVIDENCE-CLAIM fails: uninstall left something of Himmel's, removed something of the user's, or failed"; exit 1; fi
echo "EVIDENCE-CLAIM holds"
