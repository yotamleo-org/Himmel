#!/usr/bin/env bash
# evidence: the line check of the proof drivers leaves an unchanged driver of ordinary work to the nightly run when its named line has moved, the nightly run's one list names it as failing, and the check still turns red for a safety driver and for a driver the range changes.
# verify: fix
# mutate: scripts/evidence/proofs-join.sh::"$out-failing.tsv"
# not-shown: the scheduled run on GitHub, which runs only from main (https://github.com/yotamleo-org/Himmel)
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
cd "${EVIDENCE_REPO:?}" || exit 2
check="$PWD/scripts/evidence/test-mutate-targets.sh"

w="$(mktemp -d "${TMPDIR:?}/ev-13832.XXXXXX")" || exit 2 # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

fixture() {
    local t="$w/$1"
    mkdir -p "$t/scripts/evidence/drivers/himmel" "$t/scripts/ci" "$t/scripts/hooks" || return 1
    printf '^scripts/hooks/\n' > "$t/scripts/ci/ci-trust-paths.txt"
    cp scripts/evidence/driver-class.py "$t/scripts/evidence/" || return 1
    printf '#!/usr/bin/env bash\n# evidence: fixture\n# mutate: %s::echo target\n' "$2" > "$t/scripts/evidence/drivers/himmel/1.sh"
    printf 'echo target\n' > "$t/$2"
    git -C "$t" init -q && git -C "$t" add -A &&
        git -C "$t" -c user.name=t -c user.email=fixture commit -qm base &&
        git -C "$t" update-ref refs/remotes/origin/main HEAD || return 1
    printf 'echo moved\n' > "$t/$2" || return 1
}
run() {
    local rc=0
    MUTATE_TARGETS_ROOT="$w/$1" bash "$check" 2>&1 | sed "s|$w|.|g" | tee "$w/check.log" || rc=$?
    echo "rc=$rc"
    return "$rc"
}

echo "1. the nightly run lists an ordinary driver whose line moved"
n="$w/night"
mkdir -p "$n/scripts/evidence/drivers/himmel" "$n/scripts/lib" || exit 2
cp scripts/evidence/rerun-drivers.sh scripts/evidence/mutate-resolve.awk scripts/evidence/proofs-join.sh "$n/scripts/evidence/" ||
    fail "the nightly run's programs are not in this tree"
cp scripts/lib/prim.sh "$n/scripts/lib/" || exit 2
printf '#!/usr/bin/env bash\n# evidence: x\n# mutate: src.sh::echo target\necho "EVIDENCE-CLAIM holds"\n' > "$n/scripts/evidence/drivers/himmel/1.sh"
printf 'echo moved\n' > "$n/src.sh"
git -C "$n" init -q && git -C "$n" add -A &&
    git -C "$n" -c user.name=t -c user.email=fixture commit -qm base || exit 2
(cd "$n" && bash scripts/evidence/rerun-drivers.sh --shard 1/1 --report-only --report proofs-1.tsv &&
    bash scripts/evidence/proofs-join.sh scripts/evidence/drivers/himmel proofs proofs-1.tsv) 2>&1 | sed "s|$w|.|g" ||
    fail "the nightly run did not finish its list"
grep -q $'1\\.sh\tobsolete-target\t' "$n/proofs-failing.tsv" 2>/dev/null || fail "the nightly list does not name the moved driver as failing"

echo "2. the check on an unchanged driver of ordinary work whose line moved"
fixture plain src.sh || exit 2
run plain || fail "a moved line of an old ordinary driver still turns the check red"

echo "3. the same for a safety driver"
fixture safe scripts/hooks/h.sh || exit 2
! run safe || fail "a moved line of a safety driver was let through"
grep -Fq '1.sh -> scripts/hooks/h.sh::echo target (no-match)' "$w/check.log" || fail "missing safety diagnostic"

echo "4. the same when the range changes the driver"
fixture touched src.sh || exit 2
printf ': edited\n' >> "$w/touched/scripts/evidence/drivers/himmel/1.sh"
! run touched || fail "a moved line of a changed driver was let through"
grep -Fq '1.sh -> src.sh::echo target (no-match)' "$w/check.log" || fail "missing changed driver diagnostic"

echo "EVIDENCE-CLAIM holds"
