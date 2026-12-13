#!/usr/bin/env bash
# evidence: an implement ask records gpt-6.3-astra at medium as a shadow frontier pick while the table route stays Sonnet, and drops it for content the egress matrix denies to Codex.
# not-shown: any dispatch following the shadow pick, which a later slice of the ticket turns on
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

src="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev-12734.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/home" "$w/bin" || fail "no scratch home"

{
    printf '#!/bin/sh\n'
    for id in haiku sonnet opus fable codex-t3 antigravity-t3; do
        printf "echo '%s funded measured weekly used=1%% free=99%%'\n" "$id"
    done
} > "$w/bin/bun"
printf '#!/bin/sh\nexit 0\n' > "$w/bin/codex"
chmod +x "$w/bin/bun" "$w/bin/codex" || fail "no stubs"

run() { env -i PATH="$w/bin:/usr/bin:/bin" HOME="$w/home" HIMMEL_ROUTE_LEDGER="$w/ledger.jsonl" "$@" 2>&1; }
run node --version >/dev/null || fail "node does not start on the restricted PATH"

ask() { (cd "$src" && run node scripts/lanes/route.mjs ask --kind implement --class "$1"); }
pick() { run node -e 'const a = JSON.parse(process.argv[1]); console.log(a.alias, a.frontier_pick ? a.frontier_pick.model + " " + a.frontier_pick.effort : "none")' "$1"; }

echo "== route.mjs frontier --lint"
lint="$(cd "$src" && run node scripts/lanes/route.mjs frontier --lint)" || fail "frontier --lint failed: $lint"
printf '%s\n' "$lint"

echo "== route.mjs ask --kind implement --class himmel-code"
open="$(pick "$(ask himmel-code)")" || fail "no answer for himmel-code"
echo "   $open"
[ "$open" = "sonnet gpt-6.3-astra medium" ] || fail "expected table route sonnet and pick gpt-6.3-astra medium"

echo "== route.mjs ask --kind implement --class adopter-repo"
denied="$(pick "$(ask adopter-repo)")" || fail "no answer for adopter-repo"
echo "   $denied"
case "$denied" in
    "sonnet gpt-"* | "sonnet gemini-"*) fail "a denied provider was picked" ;;
    "sonnet "*) ;;
    *) fail "the table route moved" ;;
esac

echo "EVIDENCE-CLAIM holds"
exit 0
