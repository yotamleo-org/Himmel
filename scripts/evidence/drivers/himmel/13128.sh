#!/usr/bin/env bash
# evidence: the keepalive script and its test are gone with no live reference, and only its row left the durations list
# verify: fix
# mutate: scripts/ci/suite-durations.tsv::scripts/t3/test-provider-instances.sh
# not-shown: a run of the deleted script, which no relay or chief contract starts any more (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

src="$PWD"
for s in test-chief-threads-check test-provider-instances; do
  grep -q "^scripts/t3/$s.sh[[:space:]]" "$src/scripts/ci/suite-durations.tsv" || fail "a neighbouring suite-durations.tsv row is missing"
done
echo "neighbouring suite-durations.tsv rows kept"
for f in scripts/t3/keepalive.sh scripts/t3/test-keepalive.sh; do
  [ -e "$src/$f" ] && fail "$f still exists"
  echo "absent: $f"
done
hits="$(git -C "$src" grep --no-index -n -E 't3/keepalive\.sh|test-keepalive\.sh' -- . ':!scripts/ci/fixtures' ':!scripts/evidence/drivers/himmel/13128.sh')"
rc=$?
[ "$rc" -le 1 ] || fail "git grep failed (rc $rc), references not checked"
[ -z "$hits" ] || { echo "$hits"; fail "a live file still names the deleted script"; }
echo "no live reference to the deleted script"
echo "EVIDENCE-CLAIM holds"
