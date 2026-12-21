#!/usr/bin/env bash
# evidence: scripts/t3/keepalive.sh and its test are gone and no live file names either of them
# verify: refactor
# mutate: scripts/evidence/drivers/himmel/13128.sh:19
# not-shown: a run of the deleted script, which no relay or chief contract starts any more (https://github.com/yotamleo-org/Himmel)
set -u
self=scripts/evidence/drivers/himmel/13''128.sh
if [ -z "${EV_INNER:-}" ] && [ -f "$self" ]; then EV_INNER=1 exec bash "$self"; fi

trap 'echo "EVIDENCE-CLAIM fails: driver aborted"' EXIT
fail() { trap - EXIT; echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

src="$PWD"
for f in scripts/t3/keepalive.sh scripts/t3/test-keepalive.sh; do
  [ -e "$src/$f" ] && fail "$f still exists"
  echo "absent: $f"
done
hits="$(git -C "$src" grep --no-index -n -E 't3/keepalive\.sh|test-keepalive\.sh' -- . ':!scripts/ci/fixtures' ':!scripts/evidence/drivers/himmel/13128.sh')"
rc=$?
[ "$rc" -le 1 ] || fail "git grep failed (rc $rc), references not checked"
[ -z "$hits" ] || { echo "$hits"; fail "a live file still names the deleted script"; }
echo "no live reference to the deleted script"
trap - EXIT
echo "EVIDENCE-CLAIM holds"
