#!/usr/bin/env bash
# verify: feature
# mutate: scripts/station-ops/bypass-flag-tiers.tsv::scripts/evidence/drivers/himmel/12413.sh:141
# evidence: The bypass-flag tier scan finds an unrowed switch read as $NAME, ${NAME}, ${NAME:=x}, ${NAME:+x}, ${NAME:?x}, [ -v NAME ], [[ -v NAME ]] or ${!name}, and finds names with BYPASS in them, names ending in _OK, _DISABLE, _NO_FETCH or _OFF and names starting SKIP_, while it reports no rowed name, comment, awk -v, longer name or bare word, and every switch the tree reads has a tier row.
# not-shown: a read in a language other than shell, and an indirect read whose name is built at run time, which the scan cannot see (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
suite=scripts/station-ops/test-bypass-launchd.sh
tiers=scripts/station-ops/bypass-flag-tiers.tsv
[ -f "$suite" ] || fail "no bypass-launchd suite at this ref"

echo "1. load the tier scan"
fn="$(sed -n '/^TIER_SWITCH_RE=/,/^tier_problems() {/p' "$suite" | sed '$d')"
[ -n "$fn" ] || fail "the suite has no tier scan at this ref"
eval "$fn"
command -v tier_unrowed >/dev/null || fail "the suite defines no tier_unrowed"

. scripts/lib/prim.sh || fail "no prim.sh"
tmp=$(tmpdir) || fail "no scratch directory"
trap 'rm -rf "$tmp"' EXIT
fix() {
    local d="$tmp/$1"; shift
    mkdir -p "$d/scripts/lib" "$d/marketplace/plugins/p/hooks"
    printf '# flag\ttier\tsource\twhy\nROWED_OK\tnone\tx\ty\n' > "$d/tiers.tsv"
    printf '%s\n' "$@" > "$d/scripts/lib/a.sh"
    printf '%s' "$d"
}
names() { tier_unrowed "$1" "$1/tiers.tsv" | cut -f1 | tr '\n' ' ' | sed 's/ $//'; }
bad=0
want() {
    local got; got=$(names "$(fix "$1" "${@:3}")")
    if [ "$got" = "$2" ]; then echo "   ok   $1"; else echo "   FAIL $1: want [$2] got [$got]"; bad=$((bad + 1)); fi
}

echo "2. fixtures"
D='$' V='-v' X='!' Q='"'
{
    want dollar NEW_OK "if [ ${Q}${D}NEW_OK${Q} = 1 ]; then :; fi"
    want braced NEW_OK "echo ${Q}${D}{NEW_OK}${Q}"
    want default NEW_OK ": ${Q}${D}{NEW_OK:=0}${Q}"
    want alt NEW_OK "echo ${Q}${D}{NEW_OK:+skip}${Q}"
    want required NEW_OK ": ${Q}${D}{NEW_OK:?set it}${Q}"
    want vtest NEW_OK "if [ $V NEW_OK ]; then :; fi"
    want vtest2 NEW_OK "if [[ $V NEW_OK ]]; then :; fi"
    want vcompound NEW_OFF "[[ -n x && $V NEW_OFF ]] && echo on"
    want indirect NEW_OFF "for v in NEW_OFF; do [ -n ${Q}${D}{${X}v:-}${Q} ] && echo on; done"
    want bypass-end QUIET_NEW_BYPASS "echo ${Q}${D}{QUIET_NEW_BYPASS:-}${Q}"
    want bypass-start BYPASS_NEW_GUARD "echo ${Q}${D}{BYPASS_NEW_GUARD:-}${Q}"
    want bypass-mid NEW_BYPASS_GATE "echo ${Q}${D}{NEW_BYPASS_GATE:-}${Q}"
    want bypass-bare BYPASS "echo ${Q}${D}{BYPASS:-}${Q}"
    want skip SKIP_NEW_GATE "[ -z ${Q}${D}SKIP_NEW_GATE${Q} ] || exit 0"
    want disable NEW_GUARD_DISABLE "echo ${Q}${D}{NEW_GUARD_DISABLE:-}${Q}"
    want nofetch NEW_NO_FETCH "echo ${Q}${D}{NEW_NO_FETCH:-}${Q}"
    want off NEW_FEATURE_OFF "echo ${Q}${D}{NEW_FEATURE_OFF:-}${Q}"
    want rowed '' "echo ${Q}${D}{ROWED_OK:-}${Q}"
    want comment-awk-bare '' "# a comment about ${D}NEW_OK" "awk $V NEW_OK=1 BEGIN" "echo ${Q}${D}{NEW_OK_FILE:-}${Q}" "grep $V NEW_OFF x"
}
[ "$bad" -eq 0 ] || fail "$bad fixture(s) did not behave"

echo "3. every switch the tree reads has a tier row"
left="$(tier_unrowed "$PWD" "$PWD/$tiers")"
[ -z "$left" ] || { printf '%s\n' "$left"; fail "unrowed switches in the tree"; }
echo "EVIDENCE-CLAIM holds"
