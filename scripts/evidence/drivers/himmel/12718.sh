#!/usr/bin/env bash
# evidence: the T3 id check keeps its repeat bound below the macOS regex limit of 255 with its 512 character cap intact, and the antigravity adapter runs its launcher through the shell it resolves itself!
# not-shown: a real macOS regcomp run and a real bash 3.2 run (the Mac mini ran the t3-guard-conformance suite there)
# mutate: scripts/hooks/antigravity-hook-adapter.sh::std_sh="$(unset -f sh; command -p -v sh)" || std_sh=/bin/sh
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

lib="$PWD/scripts/hooks/t3-maintainer-lib.sh"
[ -f "$lib" ] || fail "t3-maintainer-lib.sh is missing"
fn="$(sed -n '/^t3m_id_wellformed() {$/,/^}$/p' "$lib")"
[ -n "$fn" ] || fail "t3m_id_wellformed not found"

echo "1. no regex repeat bound above 255 in the id check (macOS regcomp refuses it)"
max=0
while read -r n; do
    [ "$n" -gt "$max" ] && max="$n"
done < <(printf '%s\n' "$fn" | grep -oE '\{[0-9]*,[0-9]+\}' | sed -E 's/^\{[0-9]*,([0-9]+)\}$/\1/')
echo "   largest repeat bound: $max"
[ "$max" -le 255 ] || fail "repeat bound $max is above the macOS limit of 255"

echo "2. the id check still accepts 512 characters, refuses 513 and refuses a bad character"
eval "$fn"
ok512="$(printf 'a%.0s' $(seq 1 512))"
ok513="${ok512}a"
t3m_id_wellformed "$ok512" || fail "a 512 character id is refused"
t3m_id_wellformed "id:%-x" || fail "a plain id is refused"
t3m_id_wellformed "$ok513" && fail "a 513 character id is accepted"
t3m_id_wellformed "bad id" && fail "an id with a space is accepted"
t3m_id_wellformed "" && fail "an empty id is accepted"
echo "   512 accepted, 513 refused, space refused, empty refused"

echo "3. the adapter runs run-node.sh through the shell it resolves with command -p -v sh"
adapter="$PWD/scripts/hooks/antigravity-hook-adapter.sh"
afn="$(sed -n '/^run_node_launcher() {$/,/^}$/p' "$adapter")"
[ -n "$afn" ] || fail "run_node_launcher not found"
w="$(mktemp -d "${TMPDIR:?}/ev-12718.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/scripts/hooks" "$w/scripts/lib"
: > "$w/scripts/hooks/run-hook-with-bash.js"
printf 'echo "launched:$#"\n' > "$w/scripts/lib/run-node.sh"
eval "$afn"
# shellcheck disable=SC2034  # read by the run_node_launcher body evaluated above
PRIMARY_ROOT="$w"
out="$(run_node_launcher a b)" || fail "the launcher did not run (exit $?)"
echo "   $out"
[ "$out" = "launched:3" ] || fail "the launcher output is '$out', not launched:3"
echo "EVIDENCE-CLAIM holds"
exit 0
