#!/usr/bin/env bash
# evidence: the default GPT model is gpt-6.3-astra: the gpt family default, the old gpt slug fallback and the claudex launcher default all name it, and Sol stays a supported model.
# not-shown: a live Codex or API call on the new default (a paid call needs a key and a network; the lane and resolve suites check the routing picks)
# not-shown: a per-user preferred GPT model setting, which a separate PR adds
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

src="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev-12730.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/home" || fail "no scratch home"

run() { env -i PATH=/usr/bin:/bin HOME="$w/home" "$@" 2>&1; }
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
echo "== 3. the claudex launcher's default model"
# shellcheck disable=SC2016 # the pattern matches a literal ${CODEX_MODEL:-...} default
launcher="$(sed -n 's/^CODEX_MODEL="\${CODEX_MODEL:-\(.*\)}"$/\1/p' "$src/scripts/claude-codex" | head -n 1)"
echo "   CODEX_MODEL default                   : ${launcher:-<none>}"

echo
echo "== 4. Sol stays supported"
sol="$(cd "$src" && run node scripts/lib/supported-models.cjs check --model gpt-6.2-sol)"
sol_rc=$?
if [ "$sol_rc" -eq 0 ] && [ -z "$sol" ]; then
    sol="supported"
else
    sol="$(printf '%s' "$sol" | head -n 1 | cut -c1-120)"
    [ -n "$sol" ] || sol="check exited $sol_rc without output"
fi
echo "   gpt-6.2-sol check                     : $sol"

bad=""
[ "$fam" = gpt-6.3-astra ] || bad="$bad family-default=$fam"
[ "$old" = gpt-6.3-astra ] || bad="$bad fallback=$old"
[ "$launcher" = gpt-6.3-astra ] || bad="$bad launcher=${launcher:-none}"
[ "$sol" = supported ] || bad="$bad sol-unsupported"

echo
if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
