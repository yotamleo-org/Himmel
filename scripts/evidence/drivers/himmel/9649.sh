#!/usr/bin/env bash
# evidence: chief.sh next cuts a direction line it shortened earlier again, so the Current direction index holds its byte budget across successions, and prints the overrun when the per-ruling floor holds it over
# verify: fix
# mutate: scripts/handover/chief/chief.sh::rows.append((ln, ln[:dm.end()], ln[dm.end():])); continue
set -u
# not-shown: a real chief doc at takeover and the live Read tool token count (https://docs.anthropic.com/en/docs/claude-code/overview); the rulings are synthetic

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
w="$(mktemp -d "${TMPDIR:?}/ev-9649.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/bucket" "$w/bucket2" || fail "fixture folders"
eval "$(sed -n '/^compress_direction() {/,/^}/p' scripts/handover/chief/chief.sh)" || fail "compress_direction not found"
word="$(printf 'ruling text %.0s' $(seq 1 50))"
rulings() { local i; for i in $(seq "$1" "$2"); do printf 'OPERATOR 11-05 AB (BINDING, carry to every successor; decision %d): %s\n\n' "$((900 + i))" "$word"; done; }
index_bytes() ( export LC_ALL=C; awk '/^OPERATOR / { n += length($0) + 1 } END { print n + 0 }' )

one="$(rulings 1 30 | compress_direction "$w/bucket" 2026-12-16 2>"$w/e1")" || fail "the first succession failed"
b1="$(printf '%s\n' "$one" | index_bytes)"
echo "first succession: 30 rulings, index $b1 bytes (budget 12000)"
two="$({ printf '%s\n\n' "$one"; rulings 31 60; } | compress_direction "$w/bucket" 2026-12-16 2>"$w/e2")" || fail "the second succession failed"
b2="$(printf '%s\n' "$two" | index_bytes)"
echo "second succession: 60 rulings, index $b2 bytes (budget 12000)"
[ "$b2" -le 12000 ] || fail "the index after 30 more rulings is $b2 bytes, over 12000: the earlier shortened lines were not cut again"
! grep -q 'over its .*-byte budget' "$w/e2" || fail "an index within its budget printed an overrun"
c2="$(printf '%s\n' "$two" | grep -c '^OPERATOR ')"
[ "$c2" -eq 60 ] || fail "the second succession holds $c2 rulings, not 60"
printf '%s\n' "$two" | grep -q '^OPERATOR 11-05 AB, decision 901' || fail "the earliest ruling, decision 901, is not in the second succession"
printf '%s\n' "$two" | grep -q '^OPERATOR 11-05 AB, decision 960' || fail "the newest ruling, decision 960, is not in the second succession"
first_bytes() { grep '^OPERATOR ' | head -n 30 | LC_ALL=C awk '{ n += length($0) + 1 } END { print n + 0 }'; }
f1="$(printf '%s\n' "$one" | first_bytes)"
f2="$(printf '%s\n' "$two" | first_bytes)"
[ "$f2" -lt "$f1" ] || fail "the first 30 rulings are $f2 bytes after the second succession, not shorter than $f1"
echo "first 30 rulings: $f1 bytes then $f2 bytes after the second succession, all 60 rulings present"

rulings 1 200 | compress_direction "$w/bucket2" 2026-12-16 2>"$w/e3" >/dev/null || fail "the 200-ruling succession failed"
grep -E 'Current direction index is [0-9]+ bytes for 200 rulings, over its 12000-byte budget' "$w/e3" || fail "200 rulings held over the budget by the floor printed no overrun"
echo "EVIDENCE-CLAIM holds"
exit 0
