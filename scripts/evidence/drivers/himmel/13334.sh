#!/usr/bin/env bash
# evidence: On a machine where every loop round takes two extra seconds, the resume-stale suite still passes its two slow-GitHub-read rows.
# not-shown: the hung-read and longer-budget faults and a real CI runner; see https://github.com/yotamleo-org/Himmel/pulls
# verify: bash scripts/evidence/drivers/himmel/13334.sh
# mutate: scripts/handover/chief-kit/chief-wait.sh::saved_sig="$(sed -n 1p "$underfill_file"::+3
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
suite=scripts/handover/chief-kit/test-chief-wait-resume-stale.sh
[ -f "$suite" ] || fail "no resume-stale suite at this ref"

d="$(mktemp -d "${TMPDIR:?}/13334.XXXXXX")" || fail "no scratch" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$d"' EXIT
# shellcheck disable=SC2016  # the variables expand in the written script, not here
printf '#!/usr/bin/env bash\nsleep 2\nexec bash "$SLOWED_TICK" "$@"\n' > "$d/tick.sh"
# shellcheck disable=SC2016  # as above
printf '#!/usr/bin/env bash\nexport SLOWED_TICK="$CHIEF_WAIT_TICK" CHIEF_WAIT_TICK=%q\nexec bash %q "$@"\n' \
    "$d/tick.sh" "$PWD/scripts/handover/chief-kit/chief-wait.sh" > "$d/chief-wait-slow.sh"

echo "1. run the resume-stale suite with every loop round slowed by 2 s"
out="$(CHIEF_WAIT="$d/chief-wait-slow.sh" bash "$suite" 2>&1)"
rows="$(printf '%s\n' "$out" | grep -E '^(PASS|FAIL): 6[ab] ')"
printf '%s\n' "$rows"

[ "$(printf '%s\n' "$rows" | grep -c '^PASS: ')" -eq 2 ] || fail "a slow-read row failed on the slowed machine"
echo "EVIDENCE-CLAIM holds"
