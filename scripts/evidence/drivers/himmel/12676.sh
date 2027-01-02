#!/usr/bin/env bash
# evidence: gpt-6.3-astra is a supported, priced model whose launcher refuses none effort, accepts max effort and keeps refusing minimal.
# not-shown: the request body the launcher sends (a paid call needs a key and a network; the unit suite checks the body against a local stub server)
# not-shown: the codex-t3 lane routing order and the docs page, which the lane list tests and the docs check cover
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

src="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev-12676.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/home" || fail "no scratch home"

node_dir="$(dirname "$(command -v node)")" || fail "no node"
run() { env -i PATH="$node_dir:/usr/bin:/bin" HOME="$w/home" "$@" 2>&1; }
run node --version >/dev/null || fail "node does not start on the restricted PATH"
launcher() { (cd "$src" && run node scripts/api-lane/openai-api.mjs -p hi --model gpt-6.3-astra --max-budget-usd 0.01 "$@") | head -n 1; }

echo "== 1. the model list and the price table"
check="$(cd "$src" && run node scripts/lib/supported-models.cjs check --model gpt-6.3-astra)"
check_rc=$?
if [ "$check_rc" -eq 0 ] && [ -z "$check" ]; then
    check="supported"
else
    check="$(printf '%s' "$check" | head -n 1 | cut -c1-120)"
    [ -n "$check" ] || check="check exited $check_rc without output"
fi
echo "   supported-models check: $check"
price="$(cd "$src" && run node scripts/lanes/model-price.mjs call --model gpt-6.3-astra --input 1000000 --output 1000000 | head -n 1)"
echo "   1M input + 1M output costs: $price"

echo
echo "== 2. the launcher's effort check for gpt-6.3-astra"
max="$(launcher --effort max)"
echo "   --effort max     : $max"
none="$(launcher --effort none)"
echo "   --effort none    : $none"
minimal="$(launcher --effort minimal)"
echo "   --effort minimal : $minimal"

bad=""
[ "$check" = supported ] || bad="$bad not-supported"
[ "$price" = "48.00" ] || bad="$bad not-priced"
case "$max" in *"api lane is OFF"*) ;; *) bad="$bad max-refused" ;; esac
case "$none" in *"--effort none is not supported on gpt-6.3-astra"*) ;; *) bad="$bad none-accepted" ;; esac
case "$minimal" in *"--effort must be one of"*) ;; *) bad="$bad minimal-accepted" ;; esac

echo
if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
