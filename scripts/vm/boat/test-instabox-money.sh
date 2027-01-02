#!/usr/bin/env bash
# Promise: instabox-money.sh says what is left at InstaBox in plain words, never names the top-up field, and never turns an unread figure into a zero.
set -uo pipefail
HERE="$(cd "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
T=$(mktemp -d "${TMPDIR:-$HOME}/instabox-money.XXXXXX") || exit 1
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/home/.himmel"
chmod 700 "$T/home/.himmel"
fails=0
ok() {
    local name="$1"
    shift
    if "$@"; then echo "PASS $name"; else echo "FAIL $name: $(cat "$T/out" "$T/err")"; fails=$((fails + 1)); fi
}
cat >"$T/bin/instabox" <<'FAKE'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$HOME/../asked"
cat "$HOME/../usage"
FAKE
chmod +x "$T/bin/instabox"
usage() {
    jq -n '{org: {id: "org_demo"}, cost: {autoTopUp: true, allowanceUSD: 100, creditsUSD: 0, costUSD: 3.469, overageUSD: 0, remainingUSD: null, starts: {extraMonthUSD: 0},
        periodStart: "2027-01-01T00:00:00.000Z", periodEnd: "2027-02-01T00:00:00.000Z"}} | '"$1" >"$T/usage"
}
money() {
    HOME="$T/home" PATH="$T/bin:$PATH" bash "$HERE/instabox-money.sh" "$@" >"$T/out" 2>"$T/err"
    rc=$?
}
says() { grep -qxF -- "$1" "$T/out"; }
silent() { ! grep -qi -- "$1" "$T/out" "$T/err"; }

usage .
money
ok "it is said" test "$rc" = 0
ok "the workspace" says "workspace:          org_demo"
ok "the plan" says "left of the plan:   \$96.53 of \$100.00, from 2027-01-01, renews on 2027-02-01"
ok "no bought credit" says "bought credit left: \$0.00"
ok "nothing past the plan" says "used past the plan: \$0.00"
ok "the top-up field is not named" silent autoTopUp
ok "the billing page decides" grep -q "billing page" "$T/out"
ok "without an entry the signed-in workspace is asked" grep -qx "usage --json" "$T/asked"

usage '.cost.costUSD = 104.05 | .cost.creditsUSD = 20 | .cost.extraStartsUSD = 0 | .cost.starts.extraMonthUSD = 2'
money org_named
ok "past the plan: nothing is left" says "left of the plan:   \$0.00 of \$100.00, from 2027-01-01, renews on 2027-02-01"
ok "past the plan: starts that are not in the cost yet come off the credit" says "bought credit left: \$18.00"
ok "past the plan: how much" says "used past the plan: \$6.05"
ok "a named workspace is asked" grep -qx "usage --org org_named --json" "$T/asked"

usage '.cost.costUSD = 104.05 | .cost.creditsUSD = 1 | .cost.extraStartsUSD = 0 | .cost.starts.extraMonthUSD = 2.5'
money
ok "more used than there is credit: none is left" says "bought credit left: \$0.00"

echo '{"vm":{"places":[{"kind":"instabox","org":"org_entry","repository":"https://github.com/example/project","policyDir":"/policy","atOnce":2,"startsPerDay":20}]}}' >"$T/home/.himmel/config.json"
chmod 600 "$T/home/.himmel/config.json"
money
ok "the entry names the workspace" grep -qx "usage --org org_entry --json" "$T/asked"

for broken in '.cost.costUSD = null' 'del(.cost.allowanceUSD)' '.cost.periodEnd = null' 'del(.org.id)' '{error: {code: "internal"}}'; do
    usage "$broken"
    money
    ok "not read: $broken" test "$rc" = 1
    ok "not read, no figure: $broken" test ! -s "$T/out"
    ok "not read, it is said: $broken" grep -q "cannot be read" "$T/err"
done
money one two
ok "two names are refused" test "$rc" = 2
[ "$fails" = 0 ]
