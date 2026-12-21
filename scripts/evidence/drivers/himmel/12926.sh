#!/usr/bin/env bash
# evidence: The macOS terminal recorder writes a transcript and timing log that the evidence renderer reads back to the exact bytes the recorded command printed.
# verify: fix
# mutate: scripts/evidence/pty-record.py::timing.write(('O
# not-shown: sandbox-exec (https://www.manpagez.com/man/1/sandbox-exec/), the Seatbelt profile around a recorded driver, which test-record.sh proves on the Mac
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/evidence/pty-record.py ] || fail "no terminal recorder at this ref"
. scripts/lib/prim.sh || fail "no scratch helper"
w=$(tmpdir) || fail "no scratch directory"
trap 'rm -rf "$w"' EXIT

echo "1. python3 -I scripts/evidence/pty-record.py --log-out raw --log-timing timing -- printf"
python3 -I scripts/evidence/pty-record.py --log-out "$w/raw" --log-timing "$w/timing" -- printf 'alpha\nbeta\n'
rc=$?
echo "   exit $rc"
[ "$rc" -eq 0 ] || fail "the recorder did not pass the command's exit status through"

echo "2. node scripts/evidence/render.mjs --extract-payload"
node scripts/evidence/render.mjs --raw "$w/raw" --timing "$w/timing" --extract-payload "$w/payload" || fail "the renderer refused the recording"
got="$(tr -d '\r' < "$w/payload")"
printf '%s\n' "$got"

[ "$got" = "$(printf 'alpha\nbeta')" ] || fail "the payload is not what the command printed"
echo "EVIDENCE-CLAIM holds"
