#!/usr/bin/env bash
# evidence: asked for the Gemini model on the same tier as claude-opus-5-5, the router answers gemini-4-carbon from the ladder data.
# not-shown: any dispatch using that answer, which later slices of the ticket add
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

src="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev-12734.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/home" || fail "no scratch home"

run() { env -i PATH=/usr/bin:/bin HOME="$w/home" "$@" 2>&1; }
run node --version >/dev/null || fail "node does not start on the restricted PATH"

echo "== route.mjs ladder same claude-opus-5-5 --family gemini"
answer="$(cd "$src" && run node scripts/lanes/route.mjs ladder same claude-opus-5-5 --family gemini)"
rc=$?
echo "   exit $rc"
printf '%s\n' "$answer" | head -n 12

if [ "$rc" -eq 0 ] && printf '%s' "$answer" | grep -q '"model": *"gemini-4-carbon"'; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails: no gemini-4-carbon answer"
exit 1
