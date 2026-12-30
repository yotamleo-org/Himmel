#!/usr/bin/env bash
# evidence: The judge-GO capture rows of the clear-review-marker tip tests hold where mktemp -t ignores TMPDIR (macOS): the missing-capture row forces the failure itself instead of a bad TMPDIR, and the open-thread rows require the capture to land in the fixture folder and the folder listing to succeed before an empty listing counts as clean.
# not-shown: a run on a real macOS host under /bin/bash 3.2, which was done by hand on a Mac Mini
# mutate: scripts/cr/test-clear-review-marker-tip-rows.sh::jg_audit_has "8j the audit reason carries the verb's exit 1" "rc=1 reason=review-round: no signed judge GO at $B"::+5
set -uo pipefail
umask 077

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
t=scripts/cr/test-clear-review-marker-tip-rows.sh
[ -f "$t" ] || { echo "setup: $t absent"; exit 2; }
real="$(command -v mktemp)" || { echo "setup: mktemp absent"; exit 2; }

w="$(mktemp -d "${TMPDIR:?}/ev-12199.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: private BSD-style mktemp stub dir
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/bin" "$w/sys" || exit 2

# shellcheck disable=SC2016  # the single-quoted lines are the STUB's source, not this shell's
{
    echo '#!/usr/bin/env bash'
    printf 'real=%q\nsys=%q\n' "$real" "$w/sys"
    echo 'if [ "${1:-}" = -t ] && [ $# -eq 2 ]; then exec "$real" "$sys/$2"; fi'
    echo 'exec "$real" "$@"'
} > "$w/bin/mktemp"
chmod +x "$w/bin/mktemp"
probe="$(PATH="$w/bin:$PATH" mktemp -t probe.XXXXXX)" || { echo "setup: the mktemp stub did not run"; exit 2; }
case $probe in "$w/sys"/*) ;; *) echo "setup: the mktemp stub is not in effect ($probe)"; exit 2 ;; esac

echo "== the tip rows with a mktemp -t that ignores TMPDIR"
out="$(PATH="$w/bin:$PATH" bash "$t" 2>&1)"; rc=$?
printf '%s\n' "$out" | grep -E 'FAIL:|tip rows:' | cut -c1-120 | sed 's/^/  /'

case $out in *"FAIL: 8k"*) fail "row 8k failed under a mktemp -t that ignores TMPDIR" ;; esac
case $out in *"FAIL:"*) fail "a tip row failed under the BSD-style mktemp" ;; esac
[ "$rc" -eq 0 ] || fail "the tip tests exited $rc"
grep -qE 'tip rows: [1-9][0-9]* passed, 0 failed' <<<"$out" || fail "the tip tests reported no executed rows"
[ "$(grep -c '^jg_capture_in "8[bn] ' "$t")" -eq 2 ] || fail "rows 8b and 8n do not assert where the capture landed"
grep -q 'listing=[$](ls -A' "$t" || fail "the folder listing is not required to succeed"

echo 'The judge-GO capture rows 8b, 8k and 8n pass with a mktemp -t that ignores TMPDIR: 8k forces the missing capture itself, 8b and 8n check the capture landed in the fixture folder and the folder listing succeeded.'
echo 'EVIDENCE-CLAIM holds'
