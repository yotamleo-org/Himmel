#!/usr/bin/env bash
# evidence: the live-caller check accepts a registered evidence driver and a registered proof check as wired, and still refuses an unregistered or oddly named one.
# not-shown: the ship-loop pre-push run of check-added-unwired.sh over a real branch, which reaches the same function through its own entry
# not-shown: the real scripts/proof/run.sh and scripts/evidence/record.sh; the fixture carries only their registration lines
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

w="$(mktemp -d "${HOME:?}/ev-12727.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, and the checkout guard exempts temp paths
trap 'rm -rf "$w"' EXIT

export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t
repo="$w/repo"
mkdir -p "$repo/scripts/testing" "$repo/scripts/lint" "$repo/scripts/proof/checks/ab" "$repo/scripts/evidence/drivers/himmel" || fail "fixture folders"
cp scripts/testing/check-live-caller.sh "$repo/scripts/testing/" || fail "fixture entrypoint"
cp scripts/lint/ticket-ref-allow.tsv "$repo/scripts/lint/" || fail "fixture allow table"
printf 'CHECKS=scripts/proof/checks\n' >"$repo/scripts/proof/run.sh"
printf 'DRIVERS=scripts/evidence/drivers\n' >"$repo/scripts/evidence/record.sh"
for f in scripts/evidence/drivers/himmel/12.sh scripts/evidence/drivers/himmel/foo.sh scripts/proof/checks/ab/1.sh; do
    printf '#!/usr/bin/env bash\n:\n' >"$repo/$f"
done
{ git init -q -b main "$repo" && git -C "$repo" add -A && git -C "$repo" commit -q -m base; } || fail "fixture repo"

check() {
    local out rc=0
    out="$(cd "$repo" && bash scripts/testing/check-live-caller.sh HEAD "$1" 2>&1)" || rc=$?
    printf '%s\n' "$out" | sed 's/^/> /'
    echo "> exit $rc"
    check_rc=$rc
}

bad=""
echo "registered evidence driver (expected: wired)"
check scripts/evidence/drivers/himmel/12.sh
[ "$check_rc" -eq 0 ] || bad="$bad [registered driver reported unwired]"

echo "registered proof check (expected: wired)"
check scripts/proof/checks/ab/1.sh
[ "$check_rc" -eq 0 ] || bad="$bad [registered proof check reported unwired]"

echo "driver whose name is not a number (expected: unwired)"
check scripts/evidence/drivers/himmel/foo.sh
[ "$check_rc" -eq 1 ] || bad="$bad [oddly named driver accepted]"

echo "control: the registration line removed (expected: unwired)"
printf 'x\n' >"$repo/scripts/evidence/record.sh"
{ git -C "$repo" add -A && git -C "$repo" commit -q -m unregister; } || fail "fixture unregister"
check scripts/evidence/drivers/himmel/12.sh
[ "$check_rc" -eq 1 ] || bad="$bad [unregistered driver accepted]"

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
