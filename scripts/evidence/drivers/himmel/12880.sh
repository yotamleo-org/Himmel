#!/usr/bin/env bash
# evidence: a line of open work that left the memory store fails the lost-line check while its entry names no home or a file that does not exist, and passes with a ticket key
# verify: fix
# mutate: scripts/memory/audit-memory-capture.sh::[ "$home" = "=" ] ||
# not-shown: a real clean-up by a session, which the PR's run D1 shows; the restore, covered by scripts/memory/test-memory-snapshot.sh (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

src="$(cd "${EVIDENCE_REPO:-.}" && pwd)" || fail "no checkout"
audit="$src/scripts/memory/audit-memory-capture.sh"
[ -f "$audit" ] || fail "no audit script at this ref"
: "${TMPDIR:?}"
. "$src/scripts/lib/prim.sh" || fail "no prim.sh at this ref"
w="$(tmpdir)" || fail "no scratch folder"
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/home" "$w/before" "$w/store" || fail "no scratch folder"
printf 'keep\nadd the retry\n' > "$w/before/a.md"
printf 'keep\n' > "$w/store/a.md"

check() {
    printf 'add the retry :: %s\n' "$1" > "$w/explained.txt"
    rc=0
    said="$(HOME="$w/home" MEMDIR="$w/store" bash "$audit" --lost-lines "$w/before" --explained "$w/explained.txt" 2>/dev/null)" || rc=$?
    echo "   exit $rc, printed: ${said:-nothing}"
}

echo "1. open work, no home"
check 'open work'
[ "$rc" -eq 1 ] && [ "$said" = 'add the retry' ] || fail "open work without a home passed"

echo "2. open work, a file that does not exist"
check 'open work -> /no/such/file.md'
[ "$rc" -eq 1 ] && [ "$said" = 'add the retry' ] || fail "a file that does not exist counts as a home"

echo "3. open work, a ticket key"
project=HIMMEL
check "open work -> $project-9001"
[ "$rc" -eq 0 ] && [ -z "$said" ] || fail "a ticket key was refused as a home"

echo "EVIDENCE-CLAIM holds"
