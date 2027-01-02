#!/usr/bin/env bash
# test-vm-places.sh — offline suite for vm-places.sh and the same rules in luna-config.js.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
W="$(mktemp -d "${TMPDIR:-$HOME}/vm-places.XXXXXX")" || exit 1
trap 'rm -rf "$W"' EXIT
H="$W/home"
CFG="$H/.himmel/config.json"
mkdir -p "$H/.himmel" && chmod 700 "$H/.himmel"
fails=0

check() {
    if [ "$2" = "$3" ]; then printf 'PASS %s\n' "$1"; else printf 'FAIL %s: want %q got %q\n' "$1" "$2" "$3"; fails=$((fails + 1)); fi
}
places() {
    local out rc
    out=$(HOME="$H" bash "$HERE/vm-places.sh" "$@" 2>"$W/err")
    rc=$?
    printf '%s:%s' "$rc" "$(tr '\n' ' ' <<<"$out" | sed 's/ *$//')"
}
put() { rm -f "$CFG"; printf '%s' "$1" >"$CFG" && chmod 600 "$CFG"; }
js() {
    node -e 'const c = require(process.argv[1]); const d = JSON.parse(process.argv[2]); process.stdout.write(c.validateVm(d.vm).length ? "bad" : "good")' \
        "$HERE/../himmelctl/lib/luna-config.js" "$1"
}

check "no file: not set" "3:" "$(places list)"
put '{"vm":{"mode":"local"}}'
check "no key: not set" "3:" "$(places list)"
put '{"vm":{"places":[]}}'
check "empty list: set, and nothing in it" "0:" "$(places list)"
check "empty list: no entry" "1:" "$(places entry boat)"

box='{"kind":"instabox","atOnce":2,"startsPerDay":9,"org":"o1","snapshot":"s1","repository":"https://github.com/o/r","policyDir":"/p","never":["unpublished"]}'
good="{\"vm\":{\"places\":[{\"kind\":\"ssh\",\"ssh\":\"u@host\",\"port\":22},{\"kind\":\"boat\"},$box]}}"
put "$good"
check "the order is the file's" "0:ssh boat instabox" "$(places list)"
check "one entry" "0:{\"kind\":\"boat\"}" "$(places entry boat)"
check "a kind that is not listed" "1:" "$(places entry google)"
check "both rule sets accept it" good "$(js "$good")"

while IFS= read -r bad; do
    put "{\"vm\":{\"places\":$bad}}"
    check "refused: $bad" "2:" "$(places list)"
    check "refused by himmelctl too: $bad" bad "$(js "{\"vm\":{\"places\":$bad}}")"
done <<'BAD'
{}
["boat"]
[{"kind":"azure"}]
[{"kind":"boat","extra":1}]
[{"kind":"boat","atOnce":0}]
[{"kind":"boat","startsPerDay":1.5}]
[{"kind":"boat","never":["everything"]}]
[{"kind":"boat"},{"kind":"boat"}]
[{"kind":"ssh"}]
[{"kind":"ssh","ssh":"-oProxyCommand=x"}]
[{"kind":"ssh","ssh":"a b"}]
[{"kind":"ssh","ssh":"h","port":70000}]
[{"kind":"ssh","ssh":"h","t3EnvironmentId":"nope"}]
[{"kind":"instabox"}]
[{"kind":"boat","org":"o1"}]
[{"kind":"google","never":["unpublished"]}]
[{"kind":"ssh","ssh":"h","never":["internal"]}]
[{"kind":"local-vm","never":[]}]
BAD

put '{"vm":{"places":[{"kind":"google","never":["unpublished"]}]}}'
places list >/dev/null
check "the never refusal names the kind" yes "$(grep -q 'google: unknown field never' "$W/err" && echo yes)"

for order in instabox 'instabox boat' 'boat instabox'; do
    list=""
    for k in $order; do
        if [ "$k" = instabox ]; then list="$list,$box"; else list="$list,{\"kind\":\"$k\"}"; fi
    done
    put "{\"vm\":{\"places\":[${list#,}]}}"
    check "accepted in this order: $order" "0:$order" "$(places list)"
done

bare="{\"vm\":{\"places\":[{\"kind\":\"boat\",\"snapshot\":\"mine\"},${box/\"snapshot\":\"s1\",/}]}}"
put "$bare"
check "instabox needs no snapshot, boat may name one" "0:boat instabox" "$(places list)"
check "himmelctl agrees" good "$(js "$bare")"

with_credit() {
    local add="maxCredit\":$1,\"atOnce"
    printf '{"vm":{"places":[%s]}}' "${box/atOnce/$add}"
}
put "$(with_credit 12.5)"
check "maxCredit is taken" "0:instabox" "$(places list)"
check "himmelctl takes maxCredit too" good "$(js "$(with_credit 12.5)")"
for bad in 0 -1 '"9"'; do
    put "$(with_credit "$bad")"
    check "maxCredit $bad is refused" "2:" "$(places list)"
    check "himmelctl refuses maxCredit $bad" bad "$(js "$(with_credit "$bad")")"
done

with_mac() { printf '{"vm":{"places":[%s]}}' "${box/\"atOnce\"/$1,\"atOnce\"}"; }
put "$(with_mac '"macSnapshot":"mac-1","macMinutesPerDay":50')"
check "a Mac image and its minutes are taken" "0:instabox" "$(places list)"
check "himmelctl takes them too" good "$(js "$(with_mac '"macSnapshot":"mac-1","macMinutesPerDay":50')")"
for bad in '"macSnapshot":"a b"' '"macMinutesPerDay":0' '"macMinutesPerDay":1.5'; do
    put "$(with_mac "$bad")"
    check "$bad is refused" "2:" "$(places list)"
    check "himmelctl refuses $bad" bad "$(js "$(with_mac "$bad")")"
done

put 'not json'
check "a broken file is not 'not set'" "2:" "$(places list)"
put "$good"
chmod 620 "$CFG"
check "a file others can write is refused" "2:" "$(places list)"
rm -f "$CFG"
printf '%s' "$good" >"$W/elsewhere" && ln -s "$W/elsewhere" "$CFG"
check "a link is refused" "2:" "$(places list)"
rm -f "$CFG"
ln -s /dev/null "$CFG"
places list >/dev/null
check "a link to a device is not read" yes "$(grep -q 'not a regular file' "$W/err" && echo yes)"
rm -f "$CFG"
check "usage" "2:" "$(places)"
dotgit=[${box/github.com\/o\/r/github.com\/o\/r.git}]
put "{\"vm\":{\"places\":$dotgit}}"
check "a .git repository is refused" "2:" "$(places list)"
check "himmelctl refuses .git too" bad "$(js "{\"vm\":{\"places\":$dotgit}}")"
put '{"vm":{"mode":"local"}}'
chmod 620 "$CFG"
check "a writable file without places stays not set" "3:" "$(places list)"
rm -f "$CFG"
printf '%s' '{"vm":{"mode":"local"}}' >"$W/elsewhere" && ln -s "$W/elsewhere" "$CFG"
check "a linked file without places stays not set" "3:" "$(places list)"
rm -f "$CFG"

[ "$fails" = 0 ]
