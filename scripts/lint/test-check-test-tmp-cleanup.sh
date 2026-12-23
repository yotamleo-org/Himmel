#!/usr/bin/env bash
# Promise: a test that makes a temp dir and never removes it fails this check.
# Platform guard (posix-bash): POSIX bash 3.2+.

set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)" || exit 2
lint="$here/check-test-tmp-cleanup.sh"
repo="$(cd "$here/../.." && pwd)" || exit 2

. "$repo/scripts/lib/prim.sh" || exit 2
W="$(tmpdir)" || exit 2
trap 'rm -rf "$W"' EXIT

fails=0
row() {
    local name="$1" want="$2" rc; shift 2
    bash "$lint" "$@" >"$W/out" 2>&1; rc=$?
    if [ "$rc" = "$want" ]; then echo "ok - $name"; else echo "FAIL - $name (rc $rc, want $want)"; cat "$W/out"; fails=$((fails + 1)); fi
}

# shellcheck disable=SC2016
{
    printf '%s\n' "root = mkdtempSync(join(tmpdir(), 'x-'));" "rmSync(other, { recursive: true });" >"$W/leak.test.ts"
    printf '%s\n' "root = mkdtempSync(join(tmpdir(), 'x-'));" "afterEach(() => rmSync(root, { recursive: true }));" >"$W/clean.test.ts"
    printf '%s\n' "const f = join(mkdtempSync(join(tmpdir(), 'x-')), 'a');" "rmSync(f, {});" >"$W/inline.test.ts"
    printf '%s\n' 'd="$(mktemp -d "${TMPDIR:?}/x.XXXXXX")"' 'echo "$d"' >"$W/test-leak.sh"
    printf '%s\n' 'd="$(mktemp -d "${TMPDIR:?}/x.XXXXXX")"' "trap 'rm -rf \"\$d\"' EXIT" >"$W/test-clean.sh"
    two=('a="$(mktemp -d "${TMPDIR:?}/a.XXXXXX")"' 'b="$(mktemp -d "${TMPDIR:?}/b.XXXXXX")"')
    printf '%s\n' "${two[@]}" "trap 'rm -rf \"\$a\"' EXIT" >"$W/test-half.sh"
    printf '%s\n' "${two[@]}" "trap 'rm -rf \"\$a\" \"\${b}\"' EXIT" >"$W/test-both.sh"
    printf '%s\n' "${two[@]}" 'cleanup() {' '    rm -rf "$a" "$b"' '}' 'trap cleanup EXIT' >"$W/test-func.sh"
}
row "an EXIT trap that removes one of two shell dirs fails" 1 "$W/test-half.sh"
row "an EXIT trap that removes both shell dirs passes" 0 "$W/test-both.sh"
row "an EXIT trap calling a function that removes both passes" 0 "$W/test-func.sh"

row "a TS temp root with no rmSync fails" 1 "$W/leak.test.ts"
row "a TS temp root removed by rmSync passes" 0 "$W/clean.test.ts"
row "an unassigned TS temp dir fails" 1 "$W/inline.test.ts"
row "a shell mktemp -d with no EXIT trap fails" 1 "$W/test-leak.sh"
row "a shell mktemp -d with an EXIT trap passes" 0 "$W/test-clean.sh"
row "a leak beside a clean file still fails" 1 "$W/clean.test.ts" "$W/leak.test.ts"
row "a missing file cannot be evaluated" 2 "$W/nope.test.ts"

cd "$repo" || exit 2
suites=()
while IFS= read -r f; do suites+=("$f"); done < <(git grep -lE "mkdtempSync\(join\(tmpdir\(\), '(release-engine|release-cli|repair-command)-" -- scripts/jira/src)
if [ "${#suites[@]}" -lt 9 ]; then
    echo "FAIL - found ${#suites[@]} release suites, want at least 9"; fails=$((fails + 1))
else
    row "the release and repair suites remove their temp dirs" 0 "${suites[@]}"
fi

[ "$fails" -eq 0 ] || { echo "$fails FAILURE(S)"; exit 1; }
echo "ALL PASS"
