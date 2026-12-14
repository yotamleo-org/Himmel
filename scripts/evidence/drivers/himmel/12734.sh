#!/usr/bin/env bash
# evidence: a higher model needs a reason, records one deviation with that reason, and still cannot cross a denied egress boundary.
# not-shown: live bank balances, guard changes and any model dispatch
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

verify() { (cd "$src" && run node scripts/lanes/route.mjs verify --helper --route-line 'ROUTE: research' --effort high "$@"); }
why="the review spans two different provider implementations"
echo "== research on Fable high without a reason"
rc=0
verify --model claude-fable-5-2 > "$w/no" || rc=$?
[ "$rc" = 1 ] || fail "expected an off-route refusal"
echo "== same call with a reason"
rc=0
verify --model claude-fable-5-2 "--reason=$why" > "$w/yes" || rc=$?
[ "$rc" = 0 ] || fail "the reason did not allow the deviation"
echo "== Codex on adopter-repo with the same reason"
rc=0
verify --model gpt-6.3-astra --class adopter-repo "--reason=$why" > "$w/deny" || rc=$?
[ "$rc" = 1 ] || fail "expected an egress refusal"
run node -e '
  const rows = require("node:fs").readFileSync(process.argv[1], "utf8").trim().split("\n").map(line => JSON.parse(line));
  for (const r of rows) console.log(r.event, r.refusal || r.direction, r.reason || "");
  const [a,b,c] = rows;
  if (rows.length !== 3 || a.refusal !== "no-reason" || b.event !== "deviation" || b.reason !== process.argv[2] ||
      b.direction !== "up" || c.refusal !== "egress") process.exit(1);
' "$w/ledger.jsonl" "$why" || fail "wrong ledger events"

echo "EVIDENCE-CLAIM holds"
exit 0
