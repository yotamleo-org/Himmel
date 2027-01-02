#!/usr/bin/env bash
# evidence: the default GPT model is gpt-6.2-sol: the gpt family default and the old gpt slug fallback both name it, and Astra stays a supported model.
# not-shown: a live Codex or API call on the new default (a paid call needs a key and a network; the lane and resolve suites check the routing picks)
# not-shown: a per-user preferred GPT model setting, which a separate PR adds
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

src="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev-12730.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/home" || fail "no scratch home"

node_dir="$(dirname "$(command -v node)")" || fail "no node"
run() { env -i PATH="$node_dir:/usr/bin:/bin" HOME="$w/home" "$@" 2>&1; }
run node --version >/dev/null || fail "node does not start on the restricted PATH"
sm() { (cd "$src" && run node scripts/lib/supported-models.cjs "$@") | head -n 1; }

echo "== 1. the gpt family default"
fam="$(sm nearest --model gpt)"
echo "   nearest supported model for 'gpt'     : $fam"

echo
echo "== 2. an old gpt slug falls back to the default"
old="$(sm nearest --model gpt-5.5)"
echo "   nearest supported model for 'gpt-5.5' : $old"

echo
echo "== 3. Astra stays supported"
astra="$(cd "$src" && run node scripts/lib/supported-models.cjs check --model gpt-6.3-astra)"
astra_rc=$?
if [ "$astra_rc" -eq 0 ] && [ -z "$astra" ]; then
    astra="supported"
else
    astra="$(printf '%s' "$astra" | head -n 1 | cut -c1-120)"
    [ -n "$astra" ] || astra="check exited $astra_rc without output"
fi
echo "   gpt-6.3-astra check                   : $astra"

bad=""
[ "$fam" = gpt-6.2-sol ] || bad="$bad family-default=$fam"
[ "$old" = gpt-6.2-sol ] || bad="$bad fallback=$old"
[ "$astra" = supported ] || bad="$bad astra-unsupported"

echo
if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
