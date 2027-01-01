#!/usr/bin/env bash
# instabox-money.sh — says in plain words what is left of the money at InstaBox this month.
# standalone-cli: operator — read it in place of `instabox usage --json`
# Usage: instabox-money.sh [<workspace ID>]   without an ID: the org of the instabox entry in vm.places, or the workspace you are signed in to | exit 0 said, 1 the answer of InstaBox cannot be read, 2 usage
set -uo pipefail

HERE="$(cd "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)" || exit 1
case "$#:${1:-}" in
    0: | 1:[A-Za-z0-9]*) ;;
    *) echo "usage: instabox-money.sh [<workspace ID>]" >&2; exit 2 ;;
esac
org=${1:-}
if [ -z "$org" ]; then
    entry=$(bash "$HERE/../../lib/vm-places.sh" entry instabox)
    case "$?" in
        0) org=$(jq -r .org <<<"$entry") ;;
        1 | 3) ;;
        *) exit 1 ;;
    esac
fi
said=$(instabox usage ${org:+--org "$org"} --json </dev/null | jq -L "$HERE/../../evidence" -ers 'include "instabox-usage";
    def usd: (. * 100 | round) as $n | "$\($n / 100 | floor).\($n % 100 + 100 | tostring | .[1:])";
    def day: strings | capture("^(?<d>[0-9]{4}-[0-9]{2}-[0-9]{2})T").d;
    select(length == 1) | .[0] | figures as $f | .cost as $c
    | (.org.id | strings) as $id | ($c.periodStart | day) as $from | ($c.periodEnd | day) as $to
    | "workspace:          \($id)",
      "left of the plan:   \($f.allowance | usd) of \($c.allowanceUSD | usd), from \($from), renews on \($to)",
      "bought credit left: \([$f.credit, 0] | max | usd)",
      "used past the plan: \([$f.past_plan, 0] | max | usd)",
      "Whether InstaBox tops up by itself stands on its billing page only."') || {
    echo "instabox-money: what is left at InstaBox cannot be read" >&2
    exit 1
}
printf '%s\n' "$said"
